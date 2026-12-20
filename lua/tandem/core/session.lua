--- One conversation with an agent.
---
--- The lifecycle rules live here, once, so drivers only translate their wire
--- format and surfaces can rely on the following whatever the harness:
---
---  * `send` starts a run. Each run ends in exactly one `done` or `error`.
---  * Events arrive in order, never from inside the call that caused them.
---  * One run at a time. Parallel work means parallel sessions.
---  * `cancel` always ends the run, by force if the harness does not react.
---  * Questions nobody can answer are declined.
---  * `closed` is the last event.
---
--- Events (`run` is the number `send` returned; nil outside a run):
---   ready     model                the agent is up; at most once, also before any run
---   started
---   text      text, message       a piece of text; `message` counts replies in the run
---   tool      id, name, phase ("start"|"end"), args, failed
---   approval  id, kind ("confirm"|"select"|"input"), title, message, options, default
---   notice    level ("info"|"warning"|"error"), message
---   done      text, cancelled     `text` is the final reply
---   error     message
---   closed    message             nil when you closed it

local Session = {}
Session.__index = Session

local RUN_ONLY = { started = true, text = true, tool = true, done = true, error = true }

local M = {}

--- `open_driver(emit)` returns a driver connection, or nil and an error.
--- See core/backend.lua for what a connection provides.
function M.new(spec)
  local self = setmetatable({
    capabilities = spec.capabilities,
    _reopen = spec.reopen,
    _cancel_timeout = spec.cancel_timeout or 5000,
    _handlers = {},
    _questions = {},
    _runs = 0,
    _active = nil, -- { id, started, cancelling }
    _closed = false,
  }, Session)
  local conn, err = spec.open_driver(function(event)
    vim.schedule(function()
      self:_receive(event)
    end)
  end)
  if not conn then
    return nil, err
  end
  self._conn = conn
  return self
end

--- Listen to every event. Returns a function that stops listening.
function Session:on(handler)
  local entry = { handler }
  table.insert(self._handlers, entry)
  return function()
    self._handlers = vim.tbl_filter(function(other)
      return other ~= entry
    end, self._handlers)
  end
end

--- Returns "idle", "running" or "closed".
function Session:state()
  return self._closed and "closed" or self._active and "running" or "idle"
end

--- Start a run. Returns its number, or nil and why not.
function Session:send(prompt)
  local state = self:state()
  if state ~= "idle" then
    return nil, "session is " .. state
  end
  self._runs = self._runs + 1
  self._active = { id = self._runs }
  self._conn.send(prompt)
  return self._runs
end

--- Add guidance to the current run without restarting it.
function Session:steer(text)
  if not self.capabilities.steer then
    return nil, "this agent cannot be steered"
  end
  if not self._active or self._active.cancelling then
    return nil, "nothing is running"
  end
  self._conn.steer(text)
  return true
end

--- Stop the current run. It ends with `done` and `cancelled = true`.
function Session:cancel()
  local run = self._active
  if not run or run.cancelling then
    return
  end
  run.cancelling = true
  self:_decline_questions()
  self._conn.cancel()
  vim.defer_fn(function()
    if self._active == run then
      self:_shut("agent did not stop when asked, so it was closed")
    end
  end, self._cancel_timeout)
end

--- Answer an `approval`: a boolean for "confirm", a string for "select" and
--- "input", nil to decline. Returns false if it is no longer open.
function Session:answer(id, value)
  if self._closed or not self._questions[id] then
    return false
  end
  self._questions[id] = nil
  self._conn.answer(id, value)
  return true
end

--- What `open({ resume = token })` needs to continue this conversation later.
--- nil until there is something to resume, and for ephemeral sessions.
function Session:token()
  return self.capabilities.resume and self._conn.token() or nil
end

--- List the models the agent can use: callback(list of { id, name }), or
--- callback(nil, err). An id is what `open({ model = id })` takes.
function Session:models(callback)
  if not self.capabilities.models then
    return callback(nil, "this agent does not list its models")
  end
  self._conn.models(callback)
end

--- A new, independent session that starts with this conversation's history.
function Session:fork()
  if not self.capabilities.fork then
    return nil, "this agent cannot fork"
  end
  if self._active then
    return nil, "session is running"
  end
  local token = self._conn.token()
  if not token then
    return nil, "nothing to fork yet"
  end
  return self._reopen(token)
end

function Session:close()
  if not self._closed then
    self:_shut(nil)
  end
end

-- Private ---------------------------------------------------------------------

function Session:_shut(message)
  local run = self._active
  self:_decline_questions()
  self._closed, self._active = true, nil
  self._conn.close()
  vim.schedule(function()
    if run then
      self:_deliver({ type = "done", run = run.id, text = "", cancelled = true })
    end
    self:_deliver({ type = "closed", message = message })
  end)
end

function Session:_decline_questions()
  for id in pairs(self._questions) do
    self:answer(id, nil)
  end
end

function Session:_receive(event)
  if self._closed then
    return
  end
  local run = self._active

  if event.type == "exit" then
    self._closed, self._active = true, nil
    if run then
      self:_deliver({ type = "error", run = run.id, message = event.message })
    end
    return self:_deliver({ type = "closed", message = event.message })
  end

  if RUN_ONLY[event.type] and not run then
    return
  end
  event.run = run and run.id

  if event.type == "started" then
    if run.started then
      return
    end
    run.started = true
  elseif event.type == "approval" then
    self._questions[event.id] = true
    if #self._handlers == 0 or (run and run.cancelling) then
      self:answer(event.id, nil)
      return
    end
  elseif event.type == "done" or event.type == "error" then
    self._active, self._questions = nil, {}
    if run.cancelling then
      event = { type = "done", run = run.id, text = event.text or "", cancelled = true }
    end
  end
  self:_deliver(event)
end

function Session:_deliver(event)
  for _, entry in ipairs(vim.list_slice(self._handlers)) do
    local ok, err = xpcall(entry[1], debug.traceback, event)
    if not ok then
      -- Report it, but let the other listeners have their event.
      vim.schedule(function()
        vim.notify("tandem: event handler failed: " .. err, vim.log.levels.ERROR)
      end)
    end
  end
end

return M
