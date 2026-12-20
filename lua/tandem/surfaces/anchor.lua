--- The place in the code something is about. It moves along when the code does, and
--- carries what tandem shows there: a spinner after the line, text below it.
local spinner = require("tandem.surfaces.spinner")

local Anchor = {}
Anchor.__index = Anchor

local M = {}

M.ns = vim.api.nvim_create_namespace("tandem.anchor")

--- Anchor to the selection, which is ended, or else to the cursor's line.
function M.here()
  local bufnr = vim.api.nvim_get_current_buf()
  local row, column = unpack(vim.api.nvim_win_get_cursor(0))
  local first, last = row, row
  local selected = M.selecting()
  if selected then
    local other = vim.fn.line("v")
    first, last = math.min(row, other), math.max(row, other)
    vim.cmd.normal({ "\27", bang = true })
  end
  local self = setmetatable({ bufnr = bufnr, selected = selected, column = column + 1 }, Anchor)
  self._range = vim.api.nvim_buf_set_extmark(bufnr, M.ns, first - 1, 0, {
    end_row = last,
    strict = false,
    right_gravity = false, -- lines added right above are part of it, such as a new target or decorator
  })
  return self
end

function M.selecting()
  return vim.api.nvim_get_mode().mode:match("^[vV\22]") ~= nil
end

--- First and last line as they are now, or nil when the buffer or mark is gone.
function Anchor:lines()
  if not vim.api.nvim_buf_is_loaded(self.bufnr) then
    return nil
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(self.bufnr, M.ns, self._range, { details = true })
  if not mark[1] then
    return nil
  end
  local first = math.min(mark[1] + 1, vim.api.nvim_buf_line_count(self.bufnr))
  return first, math.max(mark[3].end_row or 0, first)
end

--- Grow to include changed lines { from, to } (0-based, end exclusive) if they touch.
function Anchor:cover(range)
  local first, last = self:lines()
  if not first or range.from > last or range.to < first - 1 then
    return
  end
  vim.api.nvim_buf_set_extmark(self.bufnr, M.ns, math.min(first - 1, range.from), 0, {
    id = self._range,
    end_row = math.max(last, range.to),
    strict = false,
    right_gravity = false,
  })
end

--- Highlight the lines while you type a request about them.
function Anchor:highlight(on)
  local first, last = self:lines()
  if first then
    vim.api.nvim_buf_set_extmark(self.bufnr, M.ns, first - 1, 0, {
      id = self._range,
      end_row = last,
      strict = false,
      right_gravity = false,
      hl_group = on and "Visual" or nil,
      hl_eol = on,
    })
  end
end

--- Place, move or remove one of the extra marks this anchor shows things with.
function Anchor:_mark(name, row, opts)
  if opts then
    opts.id = self[name]
    self[name] = vim.api.nvim_buf_set_extmark(self.bufnr, M.ns, row - 1, 0, opts)
  elseif self[name] then
    if vim.api.nvim_buf_is_valid(self.bufnr) then
      vim.api.nvim_buf_del_extmark(self.bufnr, M.ns, self[name])
    end
    self[name] = nil
  end
end

--- Animate `text` after the line; nil stops. `on_frame` is called with each frame's text.
function Anchor:status(text, on_frame)
  self._on_frame = on_frame
  self._spin = self._spin or spinner.new(function(shown)
    local first = self:lines()
    if first then
      self:_mark("_spinner", first, { virt_text = { { shown, "TandemStatus" } }, virt_text_pos = "eol" })
      if self._on_frame then
        self._on_frame(shown)
      end
    end
  end)
  self._spin:set(text)
  if not text then
    self:_mark("_spinner")
  end
end

--- Show virtual lines below the code; nil removes them.
function Anchor:below(virt_lines)
  local _, last = self:lines()
  self:_mark("_below", last and math.min(last, vim.api.nvim_buf_line_count(self.bufnr)), last and virt_lines and {
    virt_lines = virt_lines,
  })
end

function Anchor:remove()
  self:status(nil)
  self:_mark("_below")
  self:_mark("_range")
end

return M
