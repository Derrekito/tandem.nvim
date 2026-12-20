--- The colours tandem uses, all of them yours to change.
local M = {}

function M.set()
  for name, link in pairs({
    TandemStatus = "DiagnosticInfo",
    TandemChanged = "DiffAdd",
    TandemShown = "Visual",
    TandemBorder = "FloatBorder",
    TandemRequest = "Title",
    TandemReply = "Normal",
    TandemBorderActive = "DiagnosticInfo",
    TandemError = "DiagnosticError",
    TandemHint = "Comment",
  }) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  -- Not a link: the window you step into shows NormalFloat as normal text.
  local float = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
  vim.api.nvim_set_hl(0, "TandemCode", { bg = float.bg, ctermbg = float.ctermbg, default = true })
end

return M
