--- A conversation in a window of its own, as Markdown you can edit. Its text is the
--- conversation: what you delete there is gone from it.
local transcript = require("tandem.core.transcript")
local fences = require("tandem.util.fences")
local code = require("tandem.surfaces.code")

local Split = {}
Split.__index = Split

local M = {}

local ns = vim.api.nvim_create_namespace("tandem.split")
local SIDE_BY_SIDE = 140 -- columns the code window needs to be split sideways
local count = 0

--- name      what it is about, for the buffer name
--- on_edit   called with the turns that are left when you have changed the text
--- on_close  called when its last window has closed
function M.new(name, on_edit, on_close)
  count = count + 1
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, ("tandem://%d/%s (tandem)"):format(count, name))
  vim.bo[buf].bufhidden = "hide"
  local self = setmetatable({ bufnr = buf, _on_edit = on_edit }, Split)
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    buffer = buf,
    callback = function()
      self:sync()
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", { buffer = buf, callback = vim.schedule_wrap(function()
    if not self:window() then
      on_close()
    end
  end) })
  return self
end

function Split:valid()
  return vim.api.nvim_buf_is_loaded(self.bufnr)
end

--- A window showing it, or nil.
function Split:window()
  return self:valid() and vim.fn.win_findbuf(self.bufnr)[1] or nil
end

--- Colour the blocks nvim's Markdown highlighting leaves plain.
local function colour_code(buf, lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, block in ipairs(fences.find(lines)) do
    if not code.is_native(block.label) then
      local source = vim.list_slice(lines, block.open + 1, (block.close or #lines + 1) - 1)
      for i, chunks in ipairs(code.highlight(source, block.label, "TandemReply") or {}) do
        local col = 0
        for _, chunk in ipairs(chunks) do
          if type(chunk[2]) == "table" then
            vim.api.nvim_buf_set_extmark(buf, ns, block.open + i - 1, col, {
              end_col = col + #chunk[1],
              hl_group = chunk[2][2],
            })
          end
          col = col + #chunk[1]
        end
      end
    end
  end
end

--- Pick up what you changed.
function Split:sync()
  if not self:valid() or vim.api.nvim_buf_get_changedtick(self.bufnr) == self._tick then
    return
  end
  self._tick = vim.api.nvim_buf_get_changedtick(self.bufnr)
  local lines = vim.api.nvim_buf_get_lines(self.bufnr, 0, -1, true)
  colour_code(self.bufnr, lines)
  self._on_edit(transcript.from_lines(lines))
end

--- Bring the text up to date. While an answer is being written it cannot be edited.
--- One undo takes out a whole exchange. Returns whether the text changed.
function Split:show(turns, running, status)
  if not self:valid() then
    return
  end
  local buf = self.bufnr
  local new = transcript.to_lines(turns)
  local old = vim.api.nvim_buf_get_lines(buf, 0, -1, true)
  local is_changed = not vim.deep_equal(new, old) and not (#new == 0 and #old == 1 and old[1] == "")
  if is_changed then
    local same = 0
    while same < #new and new[same + 1] == old[same + 1] do
      same = same + 1
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_call(buf, function()
      if self._writing then
        pcall(vim.cmd.undojoin)
      end
      vim.api.nvim_buf_set_lines(buf, same, -1, true, vim.list_slice(new, same + 1))
    end)
    colour_code(buf, new)
  end
  self._writing = running
  vim.bo[buf].modifiable = not running
  self._tick = vim.api.nvim_buf_get_changedtick(buf)

  if not status and #turns > 0 and turns[#turns].state == "stopped" then
    status = "  stopped"
  end
  local row = self:_last(transcript.AGENT)
  if status and row then
    self._status = vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
      id = self._status,
      virt_text = { { status, "TandemStatus" } },
      virt_text_pos = "eol",
    })
  elseif self._status then
    vim.api.nvim_buf_del_extmark(buf, ns, self._status)
    self._status = nil
  end
  return is_changed
end

function Split:_last(heading)
  local lines = vim.api.nvim_buf_get_lines(self.bufnr, 0, -1, true)
  for row = #lines, 1, -1 do
    if lines[row] == heading then
      return row
    end
  end
end

--- Put the latest exchange at the top of its window.
function Split:to_latest()
  local win = self:window()
  local row = win and (self:_last(transcript.YOU) or self:_last(transcript.AGENT))
  if row then
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zt")
    end)
  end
end

--- Keep the end in view while it is being written; after that, the start of an answer
--- that does not fit. Leaves the window alone while you are in it.
function Split:follow(running)
  local win = self:window()
  if not win or win == vim.api.nvim_get_current_win() then
    return
  end
  vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(self.bufnr), 0 })
  vim.api.nvim_win_call(win, function()
    vim.cmd("normal! zb")
  end)
  local answer = not running and self:_last(transcript.AGENT)
  if answer and answer < vim.fn.line("w0", win) then
    vim.api.nvim_win_set_cursor(win, { answer, 0 })
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zt")
    end)
  end
end

--- Have the end of the text `rows` above the bottom of its window, for what will cover that.
function Split:lift(rows)
  local win = self:window()
  if win then
    vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(self.bufnr), 0 })
    vim.api.nvim_win_call(win, function()
      vim.cmd(("normal! zb%d\5"):format(rows))
    end)
  end
end

function Split:set_hint(hint)
  local win = self:window()
  if win then
    vim.wo[win][0].winbar = "%#TandemHint# " .. hint:gsub("%%", "%%%%")
  end
end

--- Go to its window, opening one if there is none: next to the current window, or
--- where `place` (as for nvim_open_win) says. With enter = false you stay where you are.
function Split:open(hint, place, enter)
  local win = self:window()
  if win then
    return enter ~= false and vim.api.nvim_set_current_win(win)
  end
  if not place then
    local wide = vim.api.nvim_win_get_width(0) >= SIDE_BY_SIDE
    place = { split = wide and "right" or "below", win = 0 }
  end
  win = vim.api.nvim_open_win(self.bufnr, enter ~= false, place)
  for name, value in pairs({
    wrap = true,
    linebreak = true,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    scrolloff = 0, -- so that the latest exchange can be at the top
  }) do
    vim.wo[win][0][name] = value
  end
  self:set_hint(hint)
  if vim.bo[self.bufnr].filetype == "" then
    vim.bo[self.bufnr].filetype = "markdown" -- now, so that plugins find its window
  end
  self:to_latest()
end

--- Its conversation is over. Leave the text for as long as you are looking at it.
function Split:abandon()
  if self:window() then
    vim.bo[self.bufnr].bufhidden = "wipe"
    vim.bo[self.bufnr].modifiable = true
  elseif vim.api.nvim_buf_is_valid(self.bufnr) then
    vim.api.nvim_buf_delete(self.bufnr, { force = true })
  end
end

return M
