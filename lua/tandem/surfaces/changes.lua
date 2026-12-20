--- Highlights what the agent changed, until you next change the buffer yourself, undo
--- included.
local M = {}

local ns = vim.api.nvim_create_namespace("tandem.changed")

--- ranges: list of { from, to }, 0-based, end exclusive.
function M.show(bufnr, ranges)
  for _, range in ipairs(ranges) do
    if range.to > range.from then
      vim.api.nvim_buf_set_extmark(bufnr, ns, range.from, 0, {
        end_row = range.to,
        hl_group = "TandemChanged",
        hl_eol = true,
        strict = false,
      })
    end
  end
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = vim.api.nvim_create_augroup("tandem.changed." .. bufnr, {}),
    buffer = bufnr,
    callback = function()
      if vim.api.nvim_buf_get_changedtick(bufnr) ~= tick then
        vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
        return true
      end
    end,
  })
end

return M
