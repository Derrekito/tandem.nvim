--- The other files an agent opened for you, and the way between them and where you were.
--- They are opened in the background: no window changes under your hands.
local key_name = require("tandem.surfaces.keyname")
local pick = require("tandem.surfaces.pick")

local M = {}

local ns = vim.api.nvim_create_namespace("tandem.files")
local opened = {} -- buffer numbers, the one you went to last first
local marks = {} -- by buffer: where the agent last changed it, until you have been there
local jump_key, bookmark

local function notify(message, level)
  vim.notify(message, level, { title = "tandem" })
end

local function name_of(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name ~= "" and vim.fn.fnamemodify(name, ":~:.") or "[unnamed]"
end

--- Harpoon's list, if you have harpoon 2.
local function harpoon_list()
  local ok, plugin = pcall(require, "harpoon")
  if ok and type(plugin) == "table" and plugin.list then
    return plugin:list()
  end
end

--- Puts a file in harpoon's list. Not having harpoon is fine.
local function harpoon(bufnr)
  local list = harpoon_list()
  if list then
    vim.api.nvim_buf_call(bufnr, function()
      list:add()
    end)
  end
end

--- The names in harpoon's list, or nil if that is not what you use.
function M.bookmarks()
  local list = bookmark == harpoon and harpoon_list()
  if not list then
    return nil
  end
  local names = {}
  for i = 1, list:length() do
    local item = list:get(i)
    if item then
      names[#names + 1] = item.value
    end
  end
  return names
end

--- Add a file to your bookmarks, or with action "remove" take it out. Returns what
--- happened, or nil and why not.
function M.bookmark(bufnr, action)
  local name = name_of(bufnr)
  local before = M.bookmarks()
  if not before then
    if action ~= "add" or not bookmark or bookmark == harpoon then
      return nil, "the user has no harpoon list"
    end
    local ok, err = pcall(bookmark, bufnr)
    if not ok then
      return nil, tostring(err)
    end
    return "Bookmarked " .. name
  end
  if action == "add" then
    harpoon(bufnr)
  else
    vim.api.nvim_buf_call(bufnr, function()
      harpoon_list():remove()
    end)
  end
  local changed = #M.bookmarks() ~= #before
  if action == "add" then
    return name .. (changed and " is now in the harpoon list" or " was already in the harpoon list")
  end
  return name .. (changed and " is no longer in the harpoon list" or " was not in the harpoon list")
end

local function to_front(bufnr)
  opened = vim.tbl_filter(function(other)
    return other ~= bufnr
  end, opened)
  table.insert(opened, 1, bufnr)
end

local function is_known(bufnr)
  return vim.list_contains(opened, bufnr)
end

--- The agent opened `bufnr` while working on `origin`.
function M.opened(origin, bufnr)
  if is_known(bufnr) and is_known(origin) then
    return
  end
  local is_new = not is_known(bufnr)
  for _, buf in ipairs({ bufnr, origin }) do
    to_front(buf)
  end
  for _, buf in ipairs({ origin, bufnr }) do
    if bookmark and vim.api.nvim_buf_get_name(buf) ~= "" then
      local ok, err = pcall(bookmark, buf)
      if not ok then
        notify(("could not bookmark %s: %s"):format(name_of(buf), err), vim.log.levels.WARN)
      end
    end
  end
  if is_new then
    local how = jump_key and (" · " .. key_name(jump_key) .. " goes there and back") or ""
    notify(("opened %s%s"):format(name_of(bufnr), how))
  end
end

--- The agent changed a file that may not be on screen: remember where, for when you go.
function M.changed(bufnr, ranges)
  if ranges[1] and vim.fn.bufwinid(bufnr) == -1 then
    local row = math.min(ranges[1].from, vim.api.nvim_buf_line_count(bufnr) - 1)
    marks[bufnr] = vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { id = marks[bufnr] })
  end
end

--- However you got to it: by this, harpoon or :buffer.
local function arrive(bufnr)
  if is_known(bufnr) then
    to_front(bufnr)
  end
  local mark = marks[bufnr]
  marks[bufnr] = nil
  if mark then
    local at = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, mark, {})
    vim.api.nvim_buf_del_extmark(bufnr, ns, mark)
    if at[1] then
      vim.api.nvim_win_set_cursor(0, { at[1] + 1, 0 })
      vim.cmd("normal! zz")
    end
  end
end

--- A window with a file in it: this one, or else the one you came from, or any.
local function file_window()
  local here = vim.api.nvim_get_current_win()
  local candidates = { here, vim.fn.win_getid(vim.fn.winnr("#")) }
  vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
  for _, win in ipairs(candidates) do
    if win ~= 0 and vim.api.nvim_win_get_config(win).relative == "" then
      if vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "" then
        return win
      end
    end
  end
end

local function go(win, bufnr)
  if not (vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end
  vim.cmd.stopinsert()
  vim.api.nvim_set_current_win(win)
  vim.cmd("normal! m'") -- so that CTRL-O comes back as well
  local ok, err = pcall(vim.api.nvim_win_set_buf, win, bufnr)
  if not ok then
    notify(err, vim.log.levels.ERROR)
  end
end

--- Go to another of these files: at once if there is only one, or else pick.
function M.jump()
  local win = file_window()
  if not win then
    return
  end
  local here = vim.api.nvim_win_get_buf(win)
  local others = vim.tbl_filter(function(bufnr)
    return bufnr ~= here and vim.api.nvim_buf_is_valid(bufnr)
  end, opened)
  if #others == 0 then
    return notify("the agent has not opened any files")
  elseif #others == 1 then
    return go(win, others[1])
  end
  pick({
    title = "File",
    items = others,
    format = function(bufnr)
      return name_of(bufnr) .. (vim.bo[bufnr].modified and " [+]" or "")
    end,
    on_choice = function(bufnr)
      vim.schedule(function() -- after the picker has closed and given back the window
        go(win, bufnr)
      end)
    end,
  })
end

--- key       what jump is mapped to, to name it
--- bookmark  (bufnr) called for a file the agent opens and the one you were in; false
---           for nothing; default: harpoon, if you have it
function M.setup(opts)
  jump_key = opts.key
  bookmark = harpoon
  if opts.bookmark ~= nil then
    bookmark = opts.bookmark
  end
  local group = vim.api.nvim_create_augroup("tandem.files", {})
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(event)
      if vim.api.nvim_get_current_buf() == event.buf then
        arrive(event.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = group,
    callback = function(event)
      marks[event.buf] = nil
      opened = vim.tbl_filter(function(bufnr)
        return bufnr ~= event.buf
      end, opened)
    end,
  })
end

return M
