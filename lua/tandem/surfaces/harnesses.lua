--- Choose the harness for requests from now on.
local task = require("tandem.core.task")
local pick = require("tandem.surfaces.pick")

local M = {}

function M.open()
  local current = task.harness()
  local names = task.harnesses()
  -- The one in use first, so Enter keeps it.
  table.sort(names, function(a, b)
    if (a == current) ~= (b == current) then
      return a == current
    end
    return a < b
  end)
  pick({
    title = "Harness",
    items = names,
    format = function(name)
      return (name == current and "● " or "  ") .. name
    end,
    on_choice = function(name)
      task.use_harness(name)
      vim.schedule(function() -- after the picker is gone, or its redraw wipes this
        vim.notify("tandem now uses " .. name)
      end)
    end,
  })
end

return M
