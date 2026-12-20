vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:append(vim.env.PLENARY_DIR or (vim.fn.stdpath("data") .. "/lazy/plenary.nvim"))
package.path = vim.fn.getcwd() .. "/tests/support/?.lua;" .. package.path
vim.cmd.runtime("plugin/plenary.vim")
vim.o.swapfile = false
