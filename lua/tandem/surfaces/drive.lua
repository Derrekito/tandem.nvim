--- What an agent may do to your windows from a chat, as the functions its tools call.
--- Each returns text for the agent, or nil and why not. None of them moves your cursor
--- out of the chat, closes the chat, or loses unsaved changes.
local files = require("tandem.surfaces.files")
local workspace = require("tandem.core.workspace")

local M = {}

local ns = vim.api.nvim_create_namespace("tandem.shown")
local MAX_LIST_HEIGHT = 10
local lit -- the buffer with highlighted lines

local function is_floating(win)
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

--- Whether a window has a file in it, rather than a list, a tree or a chat.
function M.has_file(win)
  return vim.api.nvim_win_is_valid(win) and not is_floating(win) and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == ""
end

local function unlight()
  if lit and vim.api.nvim_buf_is_valid(lit) then
    vim.api.nvim_buf_clear_namespace(lit, ns, 0, -1)
  end
  lit = nil
end

--- Put lines first..last in view and highlight them, until you move there or edit.
local function light(win, first, last)
  unlight()
  if not first then
    return
  end
  local bufnr = vim.api.nvim_win_get_buf(win)
  local count = vim.api.nvim_buf_line_count(bufnr)
  first = math.min(first, count)
  last = math.min(math.max(last or first, first), count)
  vim.api.nvim_win_set_cursor(win, { first, 0 })
  vim.api.nvim_win_call(win, function()
    local fits = last - first < vim.api.nvim_win_get_height(win) / 2
    vim.cmd("normal! zv" .. (fits and "zz" or "zt"))
  end)
  for row = first - 1, last - 1 do
    vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { line_hl_group = "TandemShown" })
  end
  lit = bufnr
  vim.api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "TextChanged" }, {
    group = vim.api.nvim_create_augroup("tandem.shown", {}),
    buffer = bufnr,
    callback = function()
      if vim.api.nvim_win_get_cursor(0)[1] ~= first or vim.api.nvim_get_mode().mode ~= "n" then
        unlight()
        return true
      end
    end,
  })
end

local function describe_window(win, marks)
  local bufnr = vim.api.nvim_win_get_buf(win)
  local line = vim.api.nvim_win_get_cursor(win)[1]
  return ("- window %d: %s, cursor on line %d, lines %d-%d on screen%s%s"):format(
    win,
    vim.bo[bufnr].buftype == "" and workspace.name_of(bufnr) or ("a %s window"):format(vim.bo[bufnr].buftype),
    line,
    vim.fn.line("w0", win),
    vim.fn.line("w$", win),
    vim.bo[bufnr].modified and vim.bo[bufnr].buftype == "" and ", unsaved changes" or "",
    marks
  )
end

--- host: the chat it drives from
---   host.window()        the file window you are in, or were in last
---   host.owns(win)       whether that is one of the chat's own windows
---   host.is_below(win)   whether the chat is docked below that window
---   host.went(win)       you were taken to a place in `win`
---   host.move(act)       take the chat away, call act(), and open it again below the
---                        window that returns; nil leaves it as it was
---   host.propose(command)
function M.new(host)
  local self = {}
  local trail = {} -- functions that undo a show(), latest last; false if it is too late

  local function tell(win)
    local bufnr = vim.api.nvim_win_get_buf(win)
    return ("The user now has %s in window %d, at line %d."):format(
      workspace.name_of(bufnr),
      win,
      vim.api.nvim_win_get_cursor(win)[1]
    )
  end

  function self.look()
    local out, here = {}, host.window()
    for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
      out[#out + 1] = ("Tab %d%s:"):format(i, tab == vim.api.nvim_get_current_tabpage() and ", the current one" or "")
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
        if host.owns(win) then
          out[#out + 1] = "- this chat"
        elseif not is_floating(win) then
          out[#out + 1] = describe_window(win, win == here and " <- the user is here" or "")
        end
      end
    end
    out[#out + 1] = "Open files:"
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      if vim.bo[bufnr].buflisted and vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) ~= "" then
        out[#out + 1] = "- " .. workspace.name_of(bufnr) .. (vim.bo[bufnr].modified and ", unsaved changes" or "")
      end
    end
    local marked = files.bookmarks()
    if marked then
      out[#out + 1] = "Harpoon list:" .. (#marked == 0 and " empty" or "")
      for _, name in ipairs(marked) do
        out[#out + 1] = "- " .. name
      end
    end
    return table.concat(out, "\n")
  end

  local ways = {}

  function ways.here(bufnr, from)
    if from == vim.api.nvim_get_current_win() and vim.api.nvim_get_mode().mode:match("^[iR]") then
      return nil, "the user is typing in that window; use a split, or ask"
    end
    local before, view = vim.api.nvim_win_get_buf(from), nil
    vim.api.nvim_win_call(from, function()
      view = vim.fn.winsaveview()
      vim.cmd("normal! m'") -- so that CTRL-O comes back as well
    end)
    vim.api.nvim_win_set_buf(from, bufnr)
    return from, function()
      if M.has_file(from) and vim.api.nvim_buf_is_valid(before) then
        vim.api.nvim_win_set_buf(from, before)
        vim.api.nvim_win_call(from, function()
          vim.fn.winrestview(view)
        end)
        return from
      end
    end
  end

  local function split(side)
    return function(bufnr, from)
      local win = vim.api.nvim_open_win(bufnr, false, { split = side, win = from })
      return win, function()
        if vim.api.nvim_win_is_valid(win) and self.close(win) then
          return vim.api.nvim_win_is_valid(from) and from or host.window()
        end
      end
    end
  end
  ways.vertical, ways.horizontal = split("right"), split("below")

  function ways.tab(bufnr, from)
    local win
    host.move(function()
      vim.cmd("tab split")
      win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(win, bufnr)
      return win
    end)
    return win, function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_is_valid(from) and #vim.api.nvim_list_tabpages() > 1 then
        local tab = vim.api.nvim_win_get_tabpage(win)
        host.move(function()
          vim.api.nvim_set_current_win(from)
          vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(tab))
          return from
        end)
        return from
      end
    end
  end

  --- place: { first, last, where, window }
  function self.show(bufnr, place)
    local from = place.window or host.window()
    if not from or not M.has_file(from) then
      return nil, place.window and "there is no such window with a file in it" or "there is no window to show it in"
    end
    local way = ways[place.where]
    if not way then
      return nil, "where must be here, vertical, horizontal or tab"
    end
    vim.bo[bufnr].buflisted = true
    local ok, win, undo = pcall(way, bufnr, from)
    if not ok or not win then
      return nil, "Not shown: " .. tostring(ok and undo or win)
    end
    trail[#trail + 1] = undo
    light(win, place.first, place.last)
    host.went(win)
    return tell(win)
  end

  function self.back()
    while #trail > 0 do
      local ok, win = pcall(table.remove(trail))
      if ok and win then
        unlight()
        host.went(win)
        return tell(win)
      end
    end
    return nil, "there is nothing to go back from"
  end

  function self.close(win)
    if not win or not vim.api.nvim_win_is_valid(win) or is_floating(win) then
      return nil, "there is no window with that number; see look_around"
    elseif host.owns(win) then
      return nil, "that is this chat; the user can hide it themselves"
    end
    local others = vim.tbl_filter(function(other)
      return other ~= win and M.has_file(other)
    end, vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)))
    if #others == 0 and M.has_file(win) then
      return nil, "that is the only window with a file in it"
    end
    local ok, err
    local function close()
      ok, err = pcall(vim.api.nvim_win_close, win, false)
      return ok and others[1] or win
    end
    if host.is_below(win) then
      host.move(close)
    else
      close()
    end
    if not ok then
      return nil, "Not closed: " .. err
    end
    return "Closed."
  end

  function self.list(title, items)
    vim.fn.setqflist({}, " ", { title = "tandem: " .. title, items = items })
    local win = vim.api.nvim_get_current_win()
    local is_typing = vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
    vim.cmd(("botright copen %d"):format(math.min(#items, MAX_LIST_HEIGHT)))
    vim.api.nvim_set_current_win(win)
    if is_typing then
      vim.cmd.startinsert({ bang = vim.api.nvim_win_get_cursor(win)[2] >= #vim.api.nvim_get_current_line() })
    end
  end

  function self.bookmark(bufnr, action)
    if not bufnr then
      local win = host.window()
      bufnr = win and vim.api.nvim_win_get_buf(win)
    end
    if not bufnr or vim.api.nvim_buf_get_name(bufnr) == "" then
      return nil, "the user is not in a file that has a name"
    end
    return files.bookmark(bufnr, action)
  end

  self.propose = host.propose
  return self
end

return M
