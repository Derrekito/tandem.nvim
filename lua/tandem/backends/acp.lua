--- Any agent that speaks the Agent Client Protocol (ACP) on stdin and stdout. One
--- process per session. Protocol: https://agentclientprotocol.com
---
--- What differs between agents is in a profile (acp/<agent>.lua):
---   cmd               the program
---   read_only         whether it can be held to reading, by what launch() sets up
---   model_by_request  set if the model is chosen by a request, not by launch()
---   launch(opts, config)   how to start it; opts as in core/backend.lua:
---                       argv    arguments after the program
---                       env     more environment variables (optional)
---                       cwd     the folder to work in, if not the project's (optional)
---                       about   what to tell the agent before anything else (optional)
---   tool_name(call)   the name of the tool behind a tool call; tandem__<tool> for ours
---                     and for nothing else, as those are allowed without asking
---   forget(cmd, launched, id, pid)   the command that deletes what the agent saved of a
---                     session, given the program, what launch() returned, and its
---                     process; id is nil if it never got that far, and the command may
---                     be too. Leave out forget if nothing is saved

local jsonl = require("tandem.util.jsonl")

local CLOSE_GRACE_MS = 2000
local RETRY_MS = 1000
local METHOD_NOT_FOUND = -32601
-- What tool_name() calls our tools.
local OUR_TOOLS = "^tandem__"

-- What agents saved is deleted when nvim quits, all at once. Doing it as each session
-- ends would trip up the next one: grok's command for it swaps grok's config files,
-- and an agent that starts at that moment refuses to.
local running = {} -- by process: a function that returns the command to delete its session
local leftovers = {} -- such commands for those that have ended

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("tandem.acp", {}),
  callback = function()
    local commands = leftovers
    leftovers = {}
    for _, forgetting in pairs(running) do
      commands[#commands + 1] = forgetting()
    end
    if #commands == 0 then
      return
    end
    local script = vim.tbl_map(function(command)
      return table.concat(vim.tbl_map(vim.fn.shellescape, command), " ")
    end, commands)
    table.insert(script, 1, "sleep 2") -- nvim does not wait for agents to exit
    pcall(vim.system, { "sh", "-c", table.concat(script, "\n") }, { detach = true })
  end,
})

local function reason(err)
  return type(err.data) == "string" and err.data or err.message or "unknown error"
end

local function choose(options, kinds)
  for _, kind in ipairs(kinds) do
    for _, option in ipairs(options) do
      if option.kind == kind then
        return { outcome = "selected", optionId = option.optionId }
      end
    end
  end
  return { outcome = "cancelled" }
end

--- The models on offer and the current one. ACP has had two ways to say so.
local function models_of(session)
  if session.models then
    local list = vim.tbl_map(function(model)
      return { id = model.modelId, name = model.name or model.modelId }
    end, session.models.availableModels or {})
    return list, session.models.currentModelId
  end
  for _, option in ipairs(session.configOptions or {}) do
    if option.category == "model" then
      local list = vim.tbl_map(function(model)
        return { id = model.value, name = model.name or model.value }
      end, option.options or {})
      return list, option.currentValue
    end
  end
  return {}
end

--- Turns session updates into tandem events. Holds only what one run needs.
local function translator(profile, emit)
  local self = { text = "" }
  local replies, is_new_reply = 0, true
  local names = {}
  local on = {}

  function self.reset()
    self.text, replies, is_new_reply, names = "", 0, true, {}
  end

  function on.agent_message_chunk(update)
    if update.content.type ~= "text" then
      return
    end
    if is_new_reply then
      replies, is_new_reply, self.text = replies + 1, false, ""
    end
    self.text = self.text .. update.content.text
    emit({ type = "text", text = update.content.text, message = replies })
  end

  local function finish(update)
    if names[update.toolCallId] and (update.status == "completed" or update.status == "failed") then
      emit({
        type = "tool",
        phase = "end",
        id = update.toolCallId,
        name = names[update.toolCallId],
        failed = update.status == "failed",
      })
      names[update.toolCallId] = nil
    end
  end

  function on.tool_call(update)
    is_new_reply = true -- what is said after using a tool is another message
    names[update.toolCallId] = profile.tool_name(update)
    emit({
      type = "tool",
      phase = "start",
      id = update.toolCallId,
      name = names[update.toolCallId],
      args = update.rawInput,
    })
    finish(update)
  end

  on.tool_call_update = finish

  function self.update(update)
    if on[update.sessionUpdate] then
      on[update.sessionUpdate](update)
    end
  end

  return self
end

local function open(profile, config, opts, emit)
  local cmd = config.cmd or profile.cmd
  local process, launched, session_id, models
  local stderr = ""
  local next_id, waiting = 0, {}
  local questions = {} -- the options of each permission request, by its id
  local queued -- a prompt sent before the session was there
  local is_first = true
  local has_retried = false

  local function write(message)
    message.jsonrpc = "2.0"
    -- The process may be gone already; its exit is reported separately.
    pcall(process.write, process, jsonl.encode(message))
  end

  local function request(method, params, on_result)
    next_id = next_id + 1
    waiting[next_id] = on_result
    write({ id = next_id, method = method, params = params })
  end

  local translate = translator(profile, emit)

  local function prompt(text)
    -- Not every agent has a place for standing instructions, so they go first.
    if is_first and (opts.instructions or launched.about) then
      local standing = (launched.about and launched.about .. "\n" or "") .. (opts.instructions or "")
      text = "Standing instructions:\n" .. vim.trim(standing) .. "\n\n" .. text
    end
    is_first = false
    translate.reset()
    emit({ type = "started" })
    request("session/prompt", {
      sessionId = session_id,
      prompt = { { type = "text", text = text } },
    }, function(result, err)
      if err then
        return emit({ type = "error", message = reason(err) })
      elseif result.stopReason == "refusal" then
        return emit({ type = "error", message = "the model refused" })
      elseif result.stopReason:match("^max_") then
        emit({ type = "notice", level = "warning", message = "the answer was cut off: it reached a limit" })
      end
      emit({ type = "done", text = translate.text, cancelled = result.stopReason == "cancelled" })
    end)
  end

  local on_request = {}

  on_request["session/request_permission"] = function(message)
    local call, options = message.params.toolCall, message.params.options
    local function reply(outcome)
      write({ id = message.id, result = { outcome = outcome } })
    end
    if opts.tools and profile.tool_name(call):match(OUR_TOOLS) then
      return reply(choose(options, { "allow_once", "allow_always" }))
    elseif opts.read_only then
      return reply(choose(options, { "reject_once", "reject_always" }))
    end
    questions[message.id] = options
    emit({ type = "approval", id = message.id, kind = "confirm", title = call.title or "Allow this?" })
  end

  local function receive(message)
    if message.method and message.id ~= nil then
      local answer = on_request[message.method]
      if answer then
        return answer(message)
      end
      return write({ id = message.id, error = { code = METHOD_NOT_FOUND, message = "not supported" } })
    elseif message.method == "session/update" then
      return translate.update(message.params.update)
    end
    local on_result = waiting[message.id]
    if on_result then
      waiting[message.id] = nil
      on_result(message.result, message.error)
    end
  end

  --- The command that removes what the agent saved of this session, if it should go.
  local function forgetting()
    if opts.ephemeral and profile.forget then
      return profile.forget(cmd, launched, session_id, process.pid)
    end
  end

  local failure, is_closing
  local start -- starts the process and the session

  local function on_exit(exit)
    running[process] = nil
    leftovers[#leftovers + 1] = forgetting()
    if not (session_id or is_closing or has_retried) then
      has_retried = true
      return vim.defer_fn(function()
        local err = not is_closing and start()
        if err then
          emit({ type = "exit", message = err })
        end
      end, RETRY_MS)
    end
    local why = failure or vim.trim(stderr)
    emit({ type = "exit", message = why ~= "" and why or ("%s exited with code %d"):format(cmd, exit.code) })
  end

  local function spawn()
    stderr, waiting, failure = "", {}, nil
    local read = jsonl.reader(receive, function(line)
      local what = ("unreadable output from %s: %s"):format(cmd, line:sub(1, 200))
      emit({ type = "notice", level = "warning", message = what })
    end)
    local prepared, plan = pcall(profile.launch, opts, config)
    if not prepared then
      return ("could not prepare %s: %s"):format(cmd, plan)
    end
    launched = plan
    local started, result = pcall(vim.system, vim.list_extend({ cmd }, launched.argv), {
      cwd = launched.cwd or opts.cwd,
      env = launched.env,
      stdin = true,
      stdout = function(_, chunk)
        if chunk then
          read(chunk)
        end
      end,
      stderr = function(_, chunk)
        stderr = (stderr .. (chunk or "")):sub(-4000)
      end,
    }, on_exit)
    if not started then
      return ("could not start %s: %s"):format(cmd, result)
    end
    process = result
    running[process] = forgetting
  end

  local function give_up(err)
    failure = reason(err)
    pcall(process.kill, process, "sigterm")
  end

  -- Two agents starting at the same moment can get in each other's way: grok swaps its
  -- own config files as it starts. So one that fails before it has a session gets another try.
  function start()
    local err = spawn()
    if err then
      return err
    end
    request("initialize", {
      protocolVersion = 1,
      clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
      clientInfo = { name = "tandem.nvim", version = "0" },
    }, function(_, init_err)
      if init_err then
        return give_up(init_err)
      end
      request("session/new", {
        cwd = launched.cwd or opts.cwd or vim.uv.cwd(),
        mcpServers = opts.tools and {
          {
            type = "http",
            name = "tandem",
            url = opts.tools.url,
            headers = { { name = "Authorization", value = "Bearer " .. opts.tools.token } },
          },
        } or {},
      }, function(session, err)
        if err then
          return give_up(err)
        end
        local current
        models, current = models_of(session)
        local function ready()
          session_id = session.sessionId
          emit({ type = "ready", model = current })
          if queued then
            local text = queued
            queued = nil
            prompt(text)
          end
        end
        local model = profile.model_by_request and (opts.model or config.model)
        if not model then
          return ready()
        end
        request("session/set_model", { sessionId = session.sessionId, modelId = model }, function(_, model_err)
          if model_err then
            return give_up(model_err)
          end
          current = model
          ready()
        end)
      end)
    end)
  end

  local err = start()
  if err then
    return nil, err
  end

  return {
    send = function(text)
      if session_id then
        prompt(text)
      else
        queued = text
      end
    end,

    cancel = function()
      if queued then
        queued = nil
        emit({ type = "done", text = "", cancelled = true })
      else
        write({ method = "session/cancel", params = { sessionId = session_id } })
      end
    end,

    answer = function(id, value)
      local options = questions[id]
      questions[id] = nil
      local outcome = { outcome = "cancelled" }
      if value ~= nil then
        outcome = choose(options, value and { "allow_once" } or { "reject_once" })
      end
      write({ id = id, result = { outcome = outcome } })
    end,

    -- Known once the session is there, which is when tandem asks.
    models = function(callback)
      if not models or #models == 0 then
        return callback(nil, cmd .. " does not list its models")
      end
      callback(models)
    end,

    close = function()
      is_closing = true
      pcall(process.write, process, nil) -- end of input: shut down in order
      vim.defer_fn(function()
        pcall(process.kill, process, "sigterm")
      end, CLOSE_GRACE_MS / 2)
      vim.defer_fn(function()
        if not process:is_closing() then
          process:kill("sigkill")
        end
      end, CLOSE_GRACE_MS)
    end,
  }
end

local M = {}

--- `profile` is described above. `config`: cmd, args (extra arguments), model.
function M.driver(profile, config)
  return {
    capabilities = { tools = true, read_only = profile.read_only, models = true },
    open = function(opts, emit)
      return open(profile, config or {}, opts, emit)
    end,
  }
end

return M
