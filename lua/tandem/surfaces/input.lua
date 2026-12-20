--- A line to type messages in that stays where it is, and grows as you write.
local Input = {}
Input.__index = Input

local M = {}

local ns = vim.api.nvim_create_namespace("tandem.input")
local MAX_HEIGHT = 8
local count = 0

--- hint          shown while it is empty
--- on_submit     called with what you wrote
--- on_leave      called for Esc in normal mode
function M.new(spec)
  local buf = vim.api.nvim_create_buf(false, true)
  count = count + 1
  vim.api.nvim_buf_set_name(buf, ("tandem-input://%d/message"):format(count))
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].filetype = "tandem_input"
  local self = setmetatable({ bufnr = buf, _hint = spec.hint }, Input)

  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    if text ~= "" then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
      self:_fit()
      spec.on_submit(text)
    end
  end
  vim.keymap.set({ "n", "i" }, "<CR>", submit, { buffer = buf })
  vim.keymap.set("i", "<C-j>", "<C-g>u<CR>", { buffer = buf })
  vim.keymap.set("i", "<S-CR>", "<C-g>u<CR>", { buffer = buf })
  vim.keymap.set("n", "<Esc>", spec.on_leave, { buffer = buf })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = buf,
    callback = function()
      self:_fit()
    end,
  })
  return self
end

function Input:window()
  return vim.api.nvim_buf_is_valid(self.bufnr) and vim.fn.win_findbuf(self.bufnr)[1] or nil
end

function Input:_fit()
  local lines = vim.api.nvim_buf_get_lines(self.bufnr, 0, -1, false)
  vim.api.nvim_buf_clear_namespace(self.bufnr, ns, 0, -1)
  if #lines == 1 and lines[1] == "" then
    vim.api.nvim_buf_set_extmark(self.bufnr, ns, 0, 0, {
      virt_text = { { self._hint, "TandemHint" } },
      virt_text_pos = "overlay",
    })
  end
  local win = self:window()
  if win then
    local height = vim.api.nvim_win_text_height(win, {}).all
    vim.api.nvim_win_set_height(win, math.min(math.max(height, 1), MAX_HEIGHT))
  end
end

--- Open it below window `above`.
function Input:open(above)
  local win = vim.api.nvim_open_win(self.bufnr, false, { split = "below", win = above, height = 1 })
  for name, value in pairs({
    wrap = true,
    linebreak = true,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    cursorline = false,
    scrolloff = 0,
    winbar = "",
    winfixheight = true,
  }) do
    vim.wo[win][0][name] = value
  end
  self:_fit()
end

function Input:focus()
  vim.api.nvim_set_current_win(self:window())
  vim.cmd("startinsert!")
end

return M
