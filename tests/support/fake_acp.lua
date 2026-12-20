-- Speaks just enough of ACP, the way grok, opencode and agy do, to test the driver without a model.
-- Run as: nvim -l fake_acp.lua <their flags>. Understands the prompts in conformance.lua.
if vim.list_contains(arg, "delete") then
  local log = vim.env.FAKE_ACP_LOG
  if log then
    vim.fn.writefile({ table.concat(arg, " ", 1, #arg) }, log, "a")
  end
  os.exit(0)
end

-- Dies the first time, as if another agent were starting at the same moment.
local refuse
local flaky = vim.env.FAKE_ACP_FLAKY
if flaky and not vim.uv.fs_stat(flaky) then
  vim.fn.writefile({}, flaky)
  if vim.env.FAKE_ACP_FLAKY_HOW == "exit" then
    io.stderr:write("config is missing\n")
    os.exit(1)
  end
  refuse = "config is missing"
end
if vim.env.FAKE_ACP_DEAD then
  io.stderr:write("cannot start\n")
  os.exit(1)
end

local model = "fake/small"
for i = 1, #arg do
  model = arg[i] == "--model" and arg[i + 1] or model
end
-- opencode is configured by the environment, and lists its models in another way.
local settings = vim.env.OPENCODE_CONFIG_CONTENT and vim.json.decode(vim.env.OPENCODE_CONFIG_CONTENT)
model = settings and settings.model or model

local prompts, current, servers = 0, nil, nil

local function out(message)
  message.jsonrpc = "2.0"
  -- Split each message across two writes: readers must not assume whole lines.
  local line = vim.json.encode(message) .. "\n"
  io.stdout:write(line:sub(1, 7))
  io.stdout:flush()
  io.stdout:write(line:sub(8))
  io.stdout:flush()
end

local function update(fields)
  out({ method = "session/update", params = { sessionId = "s1", update = fields } })
end

local function say(text)
  update({ sessionUpdate = "agent_message_chunk", content = { type = "text", text = text } })
end

local function finish(reason)
  local id = current.id
  current = nil
  out({ id = id, result = { stopReason = reason or "end_turn" } })
end

local function reply(text)
  say(text)
  finish()
end

local function use(tool, input)
  update({ sessionUpdate = "tool_call", toolCallId = "t1", title = tool, rawInput = input })
  update({ sessionUpdate = "tool_call_update", toolCallId = "t1", title = "Read it", status = "in_progress" })
  update({ sessionUpdate = "tool_call_update", toolCallId = "t1", title = "Read it", status = "completed" })
end

local function ask(input)
  out({
    id = "q1",
    method = "session/request_permission",
    params = {
      sessionId = "s1",
      toolCall = { toolCallId = "t2", title = "Run it?", rawInput = input },
      options = {
        { optionId = "always", kind = "allow_always" },
        { optionId = "yes", kind = "allow_once" },
        { optionId = "no", kind = "reject_once" },
      },
    },
  })
end

local on_prompt = {
  hello = function()
    say("hello ")
    say("back")
    finish()
  end,
  count = function()
    reply("prompts: " .. prompts)
  end,
  tool = function()
    use("read", { path = "a.lua" })
    reply("read it")
  end,
  narrate = function()
    say("before")
    use("read", { path = "a.lua" })
    reply("after")
  end,
  fail = function()
    local id = current.id
    current = nil
    out({ id = id, error = { code = -32603, message = "Internal error", data = "model unavailable" } })
  end,
  ask = function()
    ask({ command = "rm x" })
  end,
  ["ask tandem"] = function()
    ask({ tool_name = "tandem__edit_buffer" })
  end,
  model = function()
    reply(model)
  end,
  folder = function()
    reply(vim.uv.cwd())
  end,
  servers = function()
    reply(servers[1].type .. " " .. servers[1].headers[1].value)
  end,
}

local on = {}

function on.initialize(message)
  out({ id = message.id, result = { protocolVersion = 1, agentCapabilities = vim.empty_dict() } })
end

on["session/new"] = function(message)
  if refuse then
    return out({ id = message.id, error = { code = -32603, message = "Internal error", data = refuse } })
  end
  if model == "broken" then
    local err = { code = -32602, message = "Invalid params", data = "Cannot use this model: broken" }
    return out({ id = message.id, error = err })
  end
  servers = message.params.mcpServers
  assert(vim.islist(servers), "mcpServers must be a list")
  local names = { { "fake/small", "Small" }, { "fake/big", "Big" } }
  local function list(key)
    return vim.tbl_map(function(entry)
      return { [key] = entry[1], name = entry[2] }
    end, names)
  end
  local result = { sessionId = "s1" }
  if settings then
    result.configOptions = { { category = "model", currentValue = model, options = list("value") } }
  else
    result.models = { currentModelId = model, availableModels = list("modelId") }
  end
  out({ id = message.id, result = result })
end

on["session/set_model"] = function(message)
  if message.params.modelId == "broken" then
    local err = { code = -32602, message = "Invalid params", data = "Cannot use this model: broken" }
    return out({ id = message.id, error = err })
  end
  model = message.params.modelId
  out({ id = message.id, result = vim.empty_dict() })
end

on["session/prompt"] = function(message)
  local text = message.params.prompt[1].text
  if text == "crash" then
    io.stderr:write("boom\n")
    os.exit(3)
  end
  prompts = prompts + 1
  current = { id = message.id, text = text }
  if on_prompt[text] then
    on_prompt[text]()
  elseif text:match("echo$") then
    reply(text)
  end
end

on["session/cancel"] = function()
  if current and current.text ~= "stuck" then
    finish("cancelled")
  end
end

local function handle(message)
  if message.method then
    return on[message.method](message)
  end
  local outcome = message.result.outcome
  if current then -- not if it was cancelled meanwhile
    reply(outcome.optionId == "yes" and "allowed" or "declined")
  end
end

local stdin, buffer, open = vim.uv.new_pipe(), "", true
stdin:open(0)
stdin:read_start(function(_, chunk)
  if not chunk then
    open = false
    return
  end
  buffer = buffer .. chunk
  for line in buffer:gmatch("(.-)\n") do
    vim.schedule(function()
      local ok, err = pcall(handle, vim.json.decode(line))
      if not ok then
        io.stderr:write(err .. "\n")
        os.exit(1)
      end
    end)
  end
  buffer = buffer:match("[^\n]*$")
end)
vim.wait(60000, function()
  return not open
end, 5)
