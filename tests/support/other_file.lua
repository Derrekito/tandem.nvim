--- Has the configured agent, a real one, change a file other than the one it was asked in.
return function(cwd)
  vim.fn.mkdir(cwd .. "/.git") -- makes it a project of its own
  vim.fn.writefile({ "# Names", "", "- plum" }, cwd .. "/names.md")
  vim.cmd.edit(cwd .. "/notes.txt")
  local ended
  local agent = assert(require("tandem.core.task").new({
    buffer = vim.api.nvim_get_current_buf(),
    cwd = cwd,
    on_event = function(event)
      ended = (event.type == "done" or event.type == "error") and event or ended
    end,
  }))
  local where = { line = 1, column = 1, top = 1, bottom = 1 }
  local words = "Add an item 'fig' at the end of the list in names.md. Change nothing else."
  agent:run(require("tandem.core.request").chat(words, { version = agent.workspace:snapshot(), focus = where }))
  vim.wait(120000, function()
    return ended ~= nil
  end, 5)
  print(vim.inspect(ended))
  local other = vim.fn.bufnr(cwd .. "/names.md")
  assert.are_not.equal(-1, other)
  assert.same({ "# Names", "", "- plum", "- fig" }, vim.api.nvim_buf_get_lines(other, 0, -1, false))
  assert.same({ "# Names", "", "- plum" }, vim.fn.readfile(cwd .. "/names.md"))
  agent:close()
  vim.cmd("%bwipeout!")
end
