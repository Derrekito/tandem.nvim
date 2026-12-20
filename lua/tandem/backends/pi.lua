--- Pi, driven over `pi --mode rpc`. One process per session.
--- Protocol: rpc.md, rpc-commands.md, json.md and rpc-extension-ui.md in Pi's docs.

local jsonl = require("tandem.util.jsonl")

local CLOSE_GRACE_MS = 2000
local HERE = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2)))
local BRIDGE = vim.fs.joinpath(HERE, "pi_bridge.ts")
local READ_ONLY_TOOLS = "read,grep,find,ls"

local DIALOGS = { confirm = "confirm", select = "select", input = "input", editor = "input" }

local function argv(config, opts)
  local cmd = vim.list_extend({ config.cmd or "pi", "--mode", "rpc" }, config.args or {})
  local function flag(name, value)
    if value then
      vim.list_extend(cmd, { name, value })
    end
  end
  flag("--model", opts.model or config.model)
  flag("--append-system-prompt", opts.instructions)
  if opts.tools then
    flag("--extension", BRIDGE)
  end
  if opts.read_only then
    flag("--tools", READ_ONLY_TOOLS .. (opts.tools and ",mcp__tandem__*" or ""))
  end
  if opts.ephemeral then
    cmd[#cmd + 1] = "--no-session"
  else
    flag("--session", opts.resume)
    flag("--fork", opts.fork)
  end
  return cmd
end

local function model_id(model)
  return model.provider .. "/" .. model.id
end

local function text_of(message)
  local parts = {}
  for _, block in ipairs(type(message.content) == "table" and message.content or {}) do
    if block.type == "text" then
      parts[#parts + 1] = block.text
    end
  end
  return table.concat(parts)
end

--- Turns Pi's records into tandem events. Holds only what one run needs.
local function translator(emit)
  local replies, last = 0, nil
  local on = {}

  function on.agent_start()
    emit({ type = "started" })
  end

  function on.message_start(record)
    if record.message.role == "assistant" then
      replies = replies + 1
    end
  end

  function on.message_update(record)
    local update = record.assistantMessageEvent
    if update.type == "text_delta" then
      emit({ type = "text", text = update.delta, message = replies })
    end
  end

  function on.message_end(record)
    if record.message.role == "assistant" then
      last = record.message
    end
  end

  function on.tool_execution_start(record)
    emit({ type = "tool", phase = "start", id = record.toolCallId, name = record.toolName, args = record.args })
  end

  function on.tool_execution_end(record)
    emit({
      type = "tool",
      phase = "end",
      id = record.toolCallId,
      name = record.toolName,
      failed = record.isError or false,
    })
  end

  -- agent_end can be followed by retries or queued work; this one is final.
  function on.agent_settled(record)
    local final = last or {}
    replies, last = 0, nil
    if final.stopReason == "error" and not record.aborted then
      emit({ type = "error", message = final.errorMessage or "the model request failed" })
    else
      emit({ type = "done", text = text_of(final), cancelled = record.aborted or false })
    end
  end

  function on.extension_error(record)
    emit({ type = "notice", level = "warning", message = ("%s: %s"):format(record.extensionPath, record.error) })
  end

  function on.extension_ui_request(record)
    if record.method == "notify" then
      emit({ type = "notice", level = record.notifyType or "info", message = record.message })
    elseif DIALOGS[record.method] then
      emit({
        type = "approval",
        id = record.id,
        kind = DIALOGS[record.method],
        title = record.title,
        message = record.message,
        options = record.options,
        default = record.prefill,
      })
    end
  end

  return function(record)
    if on[record.type] then
      on[record.type](record)
    end
  end
end

local function open(config, opts, emit)
  local process
  local stderr = ""
  local session_file
  local accepted, abort_wanted = false, false
  local next_id, waiting = 0, {}

  local function write(record)
    -- The process may be gone already; its exit is reported separately.
    pcall(process.write, process, jsonl.encode(record))
  end

  local function request(command, on_response)
    next_id = next_id + 1
    command.id = "tandem-" .. next_id
    waiting[command.id] = on_response
    write(command)
  end

  local function warn_on_failure(response)
    if not response.success then
      emit({ type = "notice", level = "warning", message = response.error })
    end
  end

  local function abort()
    -- Pi carries on with queued messages after an abort, so drop them first.
    request({ type = "clear_queue" }, warn_on_failure)
    request({ type = "abort" }, warn_on_failure)
  end

  local translate = translator(emit)
  local read = jsonl.reader(function(record)
    if record.type ~= "response" then
      return translate(record)
    end
    local on_response = waiting[record.id]
    if on_response then
      waiting[record.id] = nil
      on_response(record)
    end
  end, function(line)
    emit({ type = "notice", level = "warning", message = "unreadable output from pi: " .. line:sub(1, 200) })
  end)

  local started, result = pcall(vim.system, argv(config, opts), {
    cwd = opts.cwd,
    env = opts.tools and { TANDEM_TOOLS_URL = opts.tools.url, TANDEM_TOOLS_TOKEN = opts.tools.token } or nil,
    stdin = true,
    stdout = function(_, chunk)
      if chunk then
        read(chunk)
      end
    end,
    stderr = function(_, chunk)
      stderr = (stderr .. (chunk or "")):sub(-4000)
    end,
  }, function(exit)
    local why = vim.trim(stderr)
    emit({ type = "exit", message = why ~= "" and why or ("pi exited with code " .. exit.code) })
  end)
  if not started then
    return nil, "could not start pi: " .. tostring(result)
  end
  process = result

  request({ type = "get_state" }, function(response)
    if response.success then
      session_file = response.data.sessionFile
      emit({ type = "ready", model = response.data.model and model_id(response.data.model) })
    end
  end)

  return {
    send = function(prompt)
      accepted, abort_wanted = false, false
      request({ type = "prompt", message = prompt }, function(response)
        accepted = true
        if not response.success then
          emit({ type = "error", message = response.error })
        elseif response.data and response.data.disposition == "handled" then
          emit({ type = "done", text = "", cancelled = false })
        elseif abort_wanted then
          abort()
        end
      end)
    end,

    steer = function(text)
      request({ type = "steer", message = text }, warn_on_failure)
    end,

    -- An abort that overtakes its prompt would stop nothing, so it waits.
    cancel = function()
      if accepted then
        abort()
      else
        abort_wanted = true
      end
    end,

    answer = function(id, value)
      local reply = { type = "extension_ui_response", id = id }
      if value == nil then
        reply.cancelled = true
      elseif type(value) == "boolean" then
        reply.confirmed = value
      else
        reply.value = value
      end
      write(reply)
    end,

    models = function(callback)
      request({ type = "get_available_models" }, vim.schedule_wrap(function(response)
        if not response.success then
          return callback(nil, response.error)
        end
        callback(vim.tbl_map(function(model)
          return { id = model_id(model), name = model.name or model.id }
        end, response.data.models))
      end))
    end,

    -- Pi writes the file with the first reply; before that there is no history.
    token = function()
      return session_file and vim.uv.fs_stat(session_file) and session_file or nil
    end,

    close = function()
      pcall(process.write, process, nil) -- end of input: shut down in order
      pcall(process.kill, process, "sigterm")
      vim.defer_fn(function()
        if not process:is_closing() then
          process:kill("sigkill")
        end
      end, CLOSE_GRACE_MS)
    end,
  }
end

local M = {}

--- `config`: cmd (default "pi"), args (extra flags), model.
function M.driver(config)
  return {
    capabilities = { steer = true, fork = true, resume = true, tools = true, read_only = true, models = true },
    open = function(opts, emit)
      return open(config or {}, opts, emit)
    end,
  }
end

return M
