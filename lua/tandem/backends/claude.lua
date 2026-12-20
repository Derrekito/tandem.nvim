--- Claude Code: the `claude` program as Anthropic ships it, run headless. One process
--- per session. https://code.claude.com/docs/en/headless, and for the messages
--- https://code.claude.com/docs/en/agent-sdk/typescript
---
--- Holding it to reading, as tried with 2.1.353. tests/claude_live_spec.lua checks it again.
---  * --restricted ignores your settings and the project's, hooks included, and keeps its
---    file tools inside the project. --strict-mcp-config does the same for MCP servers.
---  * That also leaves out CLAUDE.md and AGENTS.md, so those are sent along from here.

local instructions = require("tandem.util.instructions")
local jsonl = require("tandem.util.jsonl")

local CLOSE_GRACE_MS = 2000
local TOKEN = "TANDEM_TOOLS_TOKEN"

local function argv(config, opts)
  local cmd = { config.cmd or "claude", "--print", "--verbose", "--include-partial-messages" }
  vim.list_extend(cmd, { "--input-format", "stream-json", "--output-format", "stream-json" })
  vim.list_extend(cmd, { "--permission-mode", "manual", "--strict-mcp-config", "--disable-slash-commands", "--no-chrome" })
  if opts.read_only then
    vim.list_extend(cmd, { "--restricted", "--tools", "Read,Grep,Glob", "--permission-prompts", "none" })
  else
    -- Headless, it does not ask whether you trust the project, so leave its settings out.
    vim.list_extend(cmd, { "--setting-sources", "user", "--permission-prompt-tool", "stdio" })
  end
  if opts.tools then
    -- Claude fills in the token itself. Here, anyone on this machine could read it.
    local headers = { Authorization = ("Bearer ${%s}"):format(TOKEN) }
    local server = { type = "http", url = opts.tools.url, headers = headers, alwaysLoad = true }
    vim.list_extend(cmd, { "--mcp-config", vim.json.encode({ mcpServers = { tandem = server } }) })
    vim.list_extend(cmd, { "--allowedTools", "mcp__tandem__*" })
  end
  if opts.ephemeral then
    cmd[#cmd + 1] = "--no-session-persistence"
  end
  local model = opts.model or config.model
  if model then
    vim.list_extend(cmd, { "--model", model })
  end
  return vim.list_extend(cmd, config.args or {})
end

--- What the project and tandem have to say, outermost first: the nearest has the last word.
local function standing(opts)
  local parts, seen = {}, {}
  if opts.read_only then
    for _, file in vim.iter(instructions(opts.cwd or vim.uv.cwd(), { "AGENTS.md", "CLAUDE.md" })):rev():enumerate() do
      local real = vim.uv.fs_realpath(file)
      if real and not seen[real] then -- one is often a link to the other
        seen[real] = true
        parts[#parts + 1] = ("From %s:\n%s"):format(file, vim.fn.readblob(real))
      end
    end
  end
  parts[#parts + 1] = opts.instructions
  return #parts > 0 and table.concat(parts, "\n\n") or nil
end

--- The models on offer by their full names, and the one in use. Claude lists its default
--- as an entry of its own, which is the same as one of the others.
local function models_of(list, wanted)
  local models, seen, current = {}, {}, nil
  local function add(model, name)
    local id = model.resolvedModel or model.value
    if not seen[id] then
      seen[id] = true
      models[#models + 1] = { id = id, name = name or id }
    end
  end
  for _, model in ipairs(list) do
    if model.value ~= "default" then
      add(model, model.displayName)
    end
    if model.value == (wanted or "default") then
      current = model.resolvedModel or model.value
    end
  end
  for _, model in ipairs(list) do
    add(model)
  end
  return models, current or wanted
end

--- Turns Claude's messages into tandem events. Holds only what one run needs.
local function translator(emit)
  local self = { on = {} }
  local on, replies, names = self.on, 0, {}

  function self.reset()
    replies, names = 0, {}
  end

  function on.stream_event(message)
    local event = message.event
    if message.parent_tool_use_id then -- said by a subagent
      return
    elseif event.type == "message_start" then
      replies = replies + 1
    elseif event.type == "content_block_delta" and event.delta.type == "text_delta" then
      emit({ type = "text", text = event.delta.text, message = replies })
    end
  end

  local function blocks(message, type)
    local content = message.message.content
    return vim.iter(_G.type(content) == "table" and content or {}):filter(function(block)
      return block.type == type
    end)
  end

  function on.assistant(message)
    for block in blocks(message, "tool_use") do
      names[block.id] = block.name
      emit({ type = "tool", phase = "start", id = block.id, name = block.name, args = block.input })
    end
  end

  function on.user(message)
    for block in blocks(message, "tool_result") do
      local id = block.tool_use_id
      if names[id] then
        emit({ type = "tool", phase = "end", id = id, name = names[id], failed = block.is_error or false })
        names[id] = nil
      end
    end
  end

  return self
end

local function open(config, opts, emit)
  local process, models
  local stderr = ""
  local is_ready, queued = false, nil -- a prompt sent before claude was ready
  local is_working, cancel_wanted = false, false
  local next_id, waiting = 0, {}
  local questions = {} -- the input of each tool that waits for permission, by request

  local function write(message)
    -- The process may be gone already; its exit is reported separately.
    pcall(process.write, process, jsonl.encode(message))
  end

  local function request(body, on_response)
    next_id = next_id + 1
    local id = "tandem-" .. next_id
    waiting[id] = on_response
    write({ type = "control_request", request_id = id, request = body })
  end

  local function respond(id, response)
    write({ type = "control_response", response = { subtype = "success", request_id = id, response = response } })
  end

  local function deny(id)
    respond(id, { behavior = "deny", message = "The user declined this." })
  end

  local function interrupt()
    request({ subtype = "interrupt" }, function(response)
      if response.subtype == "error" then
        emit({ type = "notice", level = "warning", message = response.error })
      end
    end)
  end

  local translate = translator(emit)
  local on = translate.on

  local function prompt(text)
    is_working, cancel_wanted = false, false
    translate.reset()
    emit({ type = "started" })
    write({ type = "user", message = { role = "user", content = { { type = "text", text = text } } } })
  end

  function on.system(message)
    if message.subtype == "init" then -- comes at the start of every run
      is_working = true
      if cancel_wanted then
        interrupt()
      end
    end
  end

  function on.result(message)
    is_working = false
    if cancel_wanted then
      emit({ type = "done", text = "", cancelled = true })
    elseif message.is_error or message.subtype ~= "success" then
      local why = message.result or table.concat(message.errors or {}, "\n")
      emit({ type = "error", message = why ~= "" and why or "the model request failed" })
    elseif message.stop_reason == "refusal" then
      emit({ type = "error", message = "the model refused" })
    else
      if message.stop_reason == "max_tokens" then
        emit({ type = "notice", level = "warning", message = "the answer was cut off: it reached a limit" })
      end
      emit({ type = "done", text = message.result or "", cancelled = false })
    end
  end

  function on.control_request(message)
    local id, asked = message.request_id, message.request
    if asked.subtype ~= "can_use_tool" then
      local failure = { subtype = "error", request_id = id, error = "not supported" }
      return write({ type = "control_response", response = failure })
    elseif opts.read_only then
      return deny(id)
    end
    questions[id] = asked.input
    local what = asked.display_name or asked.tool_name
    local title = asked.title or (asked.description and ("%s: %s"):format(what, asked.description)) or what
    emit({ type = "approval", id = id, kind = "confirm", title = title })
  end

  function on.control_response(message)
    local response = message.response
    local on_response = waiting[response.request_id]
    if on_response then
      waiting[response.request_id] = nil
      on_response(response)
    end
  end

  local read = jsonl.reader(function(message)
    if on[message.type] then
      on[message.type](message)
    end
  end, function(line)
    emit({ type = "notice", level = "warning", message = "unreadable output from claude: " .. line:sub(1, 200) })
  end)

  local failure
  local append = standing(opts)
  local started, result = pcall(vim.system, argv(config, opts), {
    cwd = opts.cwd,
    env = { [TOKEN] = opts.tools and opts.tools.token, CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1" },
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
    local why = failure or vim.trim(stderr)
    emit({ type = "exit", message = why ~= "" and why or ("claude exited with code " .. exit.code) })
  end)
  if not started then
    return nil, "could not start claude: " .. tostring(result)
  end
  process = result

  request({ subtype = "initialize", appendSystemPrompt = append }, function(response)
    if response.subtype == "error" then
      failure = response.error
      return pcall(process.kill, process, "sigterm")
    end
    local current
    models, current = models_of(response.response.models or {}, opts.model or config.model)
    is_ready = true
    emit({ type = "ready", model = current })
    if queued then
      local text = queued
      queued = nil
      prompt(text)
    end
  end)

  return {
    send = function(text)
      if is_ready then
        prompt(text)
      else
        queued = text
      end
    end,

    -- An interrupt that overtakes its prompt would stop nothing, so it waits.
    cancel = function()
      if queued then
        queued = nil
        return emit({ type = "done", text = "", cancelled = true })
      end
      cancel_wanted = true
      if is_working then
        interrupt()
      end
    end,

    answer = function(id, value)
      local input = questions[id]
      questions[id] = nil
      if value then
        respond(id, { behavior = "allow", updatedInput = input })
      else
        deny(id)
      end
    end,

    -- Known once it is ready, which is when tandem asks.
    models = function(callback)
      if not models or #models == 0 then
        return callback(nil, "claude does not list its models")
      end
      callback(models)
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

--- `config`: cmd (default "claude"), args (extra flags), model.
function M.driver(config)
  return {
    capabilities = { tools = true, read_only = true, models = true },
    open = function(opts, emit)
      return open(config or {}, opts, emit)
    end,
  }
end

return M
