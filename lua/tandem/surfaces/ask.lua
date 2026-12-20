--- Put an agent's question to the user. Dismissing it declines.
local M = {}

function M.show(event, answer)
  local title = event.title .. (event.message and ("\n" .. event.message) or "")
  if event.kind == "input" then
    vim.ui.input({ prompt = title .. ": ", default = event.default }, answer)
  elseif event.kind == "select" then
    vim.ui.select(event.options, { prompt = title }, answer)
  else
    vim.ui.select({ "Yes", "No" }, { prompt = title }, function(choice)
      answer(choice == "Yes")
    end)
  end
end

return M
