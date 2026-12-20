--- Call it before opening a window over the current one. Returns a function that goes
--- back to the current window, with CTRL-W p still leading where it did.
return function()
  local origin = vim.api.nvim_get_current_win()
  local before = vim.fn.win_getid(vim.fn.winnr("#"))
  return function()
    if not vim.api.nvim_win_is_valid(origin) then
      return false
    end
    if before ~= origin and vim.api.nvim_win_is_valid(before) then
      vim.cmd(("noautocmd call win_gotoid(%d)"):format(before))
    end
    vim.api.nvim_set_current_win(origin)
    return true
  end
end
