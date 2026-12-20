--- Talking with an agent over several turns: who said what, which agent remembers it,
--- and replacing that agent when it has to go. How it looks is up to a surface.
---
--- A turn is { request, text, state }, state being "running", "done", "stopped" or "error".
local task = require("tandem.core.task")
local transcript = require("tandem.core.transcript")

local Conversation = {}
Conversation.__index = Conversation

local M = {}

-- Every waiting agent is a process. Beyond this many the oldest is let go; its
-- conversation can still be continued, with a new agent that is told what was said.
local MAX_WAITING = 3
local waiting = {} -- conversations whose agent is idle, oldest first

--- buffer        the buffer the agent may edit, besides files it opens itself
--- instructions  standing instructions
--- on_open       (bufnr) the agent opened another file
--- on_edit       (bufnr, ranges) after the agent changed one of them
--- drive         what the agent may do to your windows; default: nothing
--- on_status     (text) what the agent is doing; nil when it has finished
--- on_settled    (turn) a turn has ended
--- on_agent      () what agent_name() returns may have changed
--- on_question   (event, answer) the agent needs permission; call answer(value)
function M.new(spec)
  -- _known is the conversation as the agent remembers it.
  return setmetatable({ turns = {}, running = false, _spec = spec, _known = "" }, Conversation)
end

local function not_waiting(conversation)
  waiting = vim.tbl_filter(function(other)
    return other ~= conversation
  end, waiting)
end

--- Let the agent go. The conversation can be continued.
function Conversation:release()
  local agent = self._task
  self._task, self.running, self._next = nil, false, nil
  not_waiting(self)
  if agent then
    agent:close()
  end
end

function Conversation:_status(text)
  self._doing = text
  self._spec.on_status(text and self._next and text .. " · your message is next" or text)
end

function Conversation:_settle(state, text)
  local turn = self.turns[#self.turns]
  self.running = false
  turn.state, turn.text = state, text
  self._known = transcript.key(self.turns)
  self:_status(nil)
  self._spec.on_settled(turn)
  local next = self._next
  if next then
    self._next = nil
    self:say(next.text, next.words)
  end
  if self._task and not self.running then
    not_waiting(self)
    waiting[#waiting + 1] = self
    if #waiting > MAX_WAITING then
      waiting[1]:release()
    end
  end
end

local on = {}

function on.ready(self, event)
  self.model = event.model
  self._spec.on_agent()
end

function on.started(self)
  self:_status("thinking")
end

function on.tool(self, event)
  local doing = event.name:match("edit_buffer$") and "writing" or "reading"
  self:_status(event.phase == "start" and doing or "thinking")
end

function on.text(self, event)
  local turn = self.turns[#self.turns]
  if turn.message ~= event.message then
    turn.message, turn.text = event.message, ""
  end
  turn.text = turn.text .. event.text
  self:_status("answering")
end

function on.approval(self, event)
  local agent = self._task
  self._spec.on_question(event, function(value)
    agent:answer(event.id, value)
  end)
end

function on.done(self, event)
  local text = vim.trim(event.text)
  self:_settle(event.cancelled and "stopped" or "done", text == "" and not event.cancelled and "Done." or text)
end

function on.error(self, event)
  self:_settle("error", event.message)
end

function on.closed(self)
  self:release()
end

--- Start the agent, which costs nothing until it is asked something. Doing so early
--- means it is ready when you have finished typing. Returns nil and why it cannot.
function Conversation:start()
  local agent, err
  agent, err = task.new({
    buffer = self._spec.buffer,
    instructions = self._spec.instructions,
    on_open = self._spec.on_open,
    on_edit = self._spec.on_edit,
    drive = self._spec.drive,
    on_event = function(event)
      if self._task == agent and on[event.type] then
        on[event.type](self, event)
      end
    end,
  })
  self._task, self._asked, self.model = agent, { harness = task.harness(), model = task.model() }, nil
  return agent, err
end

--- Whether the agent that was asked last is the one chosen now.
function Conversation:_is_current()
  return self._asked and self._asked.harness == task.harness() and self._asked.model == task.model()
end

--- Who is answering, or else who would be: "harness · model".
function Conversation:agent_name()
  local harness, model = task.harness(), task.model()
  if self._asked and (self.running or self:_is_current()) then
    harness, model = self._asked.harness, self.model or self._asked.model
  end
  return model and harness .. " · " .. model or harness
end

--- Whether something you said waits for the agent to finish.
function Conversation:has_next()
  return self._next ~= nil
end

--- Say something. While the agent is working it is added to what it is doing, or said
--- afterwards if the agent cannot take it.
--- words(text, version, earlier, workspace) puts it into a prompt: version is the buffer
--- as it is now, earlier the turns so far if this agent was not there for them.
--- Returns whether this began a new turn.
function Conversation:say(text, words)
  local turns = self.turns
  if self.running and self._task:steer(text) then
    turns[#turns].request = turns[#turns].request .. "\n" .. text
    return false
  elseif self.running then
    self._next = { text = self._next and self._next.text .. "\n" .. text or text, words = words }
    self:_status(self._doing)
    return false
  end

  if self._task and (not self:_is_current() or self._known ~= transcript.key(turns)) then
    self:release() -- another agent was chosen since, or the conversation edited
  end
  local earlier
  if not self._task then
    earlier = vim.list_slice(turns)
    local _, err = self:start()
    if err then
      turns[#turns + 1] = { request = text, text = "" }
      self:_settle("error", err)
      return true
    end
  end
  not_waiting(self)

  local prompt = words(text, self._task.workspace:snapshot(), earlier, self._task.workspace)
  turns[#turns + 1] = { request = text, text = "", state = "running" }
  self.running = true
  self:_status("starting")
  local run, why = self._task:run(prompt)
  if not run then
    self:_settle("error", why)
  end
  return true
end

--- Take over the turns that are left after editing them. An agent that remembers
--- something else is replaced when you next say something.
function Conversation:edit(turns)
  local before = self.turns
  self.turns = vim.tbl_map(function(turn)
    for _, old in ipairs(before) do
      if vim.trim(old.request) == turn.request and vim.trim(old.text) == turn.text then
        return old
      end
    end
    turn.state = "done"
    return turn
  end, turns)
end

function Conversation:latest()
  return self.turns[#self.turns]
end

function Conversation:stop()
  if self.running then
    self._task:cancel()
  end
end

return M
