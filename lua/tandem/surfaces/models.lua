--- Choose the model for requests from now on, out of those the harness in use has.
local task = require("tandem.core.task")
local pick = require("tandem.surfaces.pick")

local M = {}

function M.open()
  task.models(function(models, current)
    if not models then
      return vim.notify(current, vim.log.levels.ERROR, { title = "tandem" })
    end
    -- The one in use first, so Enter keeps it.
    table.sort(models, function(a, b)
      if (a.id == current) ~= (b.id == current) then
        return a.id == current
      end
      return a.id < b.id
    end)
    pick({
      title = "Model",
      items = models,
      format = function(model)
        return ("%s %s  (%s)"):format(model.id == current and "●" or " ", model.id, model.name)
      end,
      on_choice = function(choice)
        task.use_model(choice.id)
        vim.schedule(function() -- after the picker is gone, or its redraw wipes this
          vim.notify("tandem now uses " .. choice.id)
        end)
      end,
    })
  end)
end

return M
