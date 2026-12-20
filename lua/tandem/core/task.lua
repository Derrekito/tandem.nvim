--- One thing you asked for: a session, what it may touch, and how it ends.
local workspace = require("tandem.core.workspace")

local Task = {}
Task.__index = Task

local M = {}

-- Filled in by tandem/init.lua, so that core names neither a harness nor a transport.
local deps = {}

--- deps.open(harness, opts)  opens a session
--- deps.serve(workspace)     offers a workspace as tools; returns { url, token, stop }
--- deps.harnesses()          names of those that can be used
--- deps.default_harness()    the one to use unless another is chosen
function M.configure(new)
  deps = new
end

-- What was chosen while working. Each harness keeps its own choice of model; without
-- one, that is left to the harness's own settings.
local chosen_harness
local chosen_models = {}

-- For whatever shows the names.
local function announce()
  vim.api.nvim_exec_autocmds("User", { pattern = "TandemAgent" })
end

function M.harness()
  return chosen_harness or deps.default_harness()
end

function M.harnesses()
  return deps.harnesses()
end

function M.use_harness(name)
  chosen_harness = name
  announce()
end

function M.model()
  return chosen_models[M.harness()]
end

function M.use_model(id)
  chosen_models[M.harness()] = id
  announce()
end

--- callback(models, current), or callback(nil, err). Costs no tokens.
function M.models(callback)
  local session, err = deps.open(M.harness(), { ephemeral = true, read_only = true, model = M.model() })
  if not session then
    return callback(nil, err)
  end
  local current, finished
  local function finish(...)
    if not finished then
      finished = true
      session:close()
      callback(...)
    end
  end
  session:on(function(event)
    if event.type == "ready" then
      current = event.model
      session:models(function(models, why)
        finish(models, models and current or why)
      end)
    elseif event.type == "closed" then
      finish(nil, event.message)
    end
  end)
end

--- Start the agent without asking it anything yet, which costs no tokens.
---   buffer        the buffer it may edit, besides files it opens itself
---   cwd           default: nvim's
---   instructions  standing instructions for this kind of task
---   on_event      receives session events
---   on_open       receives (bufnr) of another file it opens
---   on_edit       receives (bufnr, ranges)
---   drive         what it may do to your windows; default: nothing
--- The agent can read the project but not run commands or write files itself.
--- Returns nil and an error if it cannot be started.
function M.new(spec)
  local self = setmetatable({}, Task)
  local cwd = spec.cwd or vim.fn.getcwd()
  self.workspace = workspace.new({
    buffer = spec.buffer,
    cwd = cwd,
    on_open = spec.on_open,
    on_edit = spec.on_edit,
    drive = spec.drive,
  })
  self._tools = deps.serve(self.workspace)
  local session, err = deps.open(M.harness(), {
    cwd = cwd,
    instructions = spec.instructions,
    model = M.model(),
    ephemeral = true,
    read_only = true,
    tools = { url = self._tools.url, token = self._tools.token },
  })
  if not session then
    self._tools.stop()
    return nil, err
  end
  self._session = session
  session:on(function(event)
    if event.type == "closed" then
      self._tools.stop()
    end
    spec.on_event(event)
  end)
  return self
end

--- What the agent changes in one run is one undo step in each buffer.
function Task:run(prompt)
  self.workspace:new_step()
  return self._session:send(prompt)
end

--- Add to the current run. Returns true if the agent took it.
function Task:steer(text)
  return self._session:steer(text)
end

function Task:answer(id, value)
  return self._session:answer(id, value)
end

function Task:cancel()
  self._session:cancel()
end

function Task:close()
  self._tools.stop() -- at once: nothing may be edited after this
  self._session:close()
end

return M
