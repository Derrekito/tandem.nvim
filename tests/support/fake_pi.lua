-- Speaks just enough of `pi --mode rpc` to test the driver without a model.
-- Run as: nvim -l fake_pi.lua <pi flags>. Understands the prompts in conformance.lua.
local flags = {}
for i = 1, #arg do
  flags[arg[i]] = arg[i + 1] or true
end

if flags["--model"] == "broken" then
  io.stderr:write("no such model\n")
  os.exit(1)
end

local function read_history(path)
  local f = path and io.open(path)
  return f and vim.json.decode(f:read("a")) or {}
end

local history = read_history(flags["--session"] or flags["--fork"])
-- Must outlive this process, which rules out vim.fn.tempname().
local new_file = ("%s/fake-pi-%d.json"):format(vim.env.TMPDIR or "/tmp", vim.fn.getpid())
local file = flags["--session"] or (not flags["--no-session"] and new_file) or nil
local current

local function out(record)
  -- Split each record across two writes: readers must not assume whole lines.
  local line = vim.json.encode(record) .. "\n"
  io.stdout:write(line:sub(1, 7))
  io.stdout:flush()
  io.stdout:write(line:sub(8))
  io.stdout:flush()
end

local function assistant(text, stop, err)
  local content = { { type = "text", text = text } }
  return { role = "assistant", content = content, stopReason = stop or "stop", errorMessage = err }
end

local function settle(message, aborted)
  out({ type = "message_end", message = message })
  out({ type = "agent_end", messages = {}, willRetry = false })
  out({ type = "agent_settled", aborted = aborted or false })
  current = nil
end

local function delta(text)
  out({ type = "message_update", assistantMessageEvent = { type = "text_delta", delta = text } })
end

local function reply(text)
  delta(text)
  settle(assistant(text))
end

local prompts = {
  hello = function()
    delta("hello ")
    delta("back")
    settle(assistant("hello back"))
  end,
  count = function()
    reply("prompts: " .. #history)
  end,
  tool = function()
    out({ type = "tool_execution_start", toolCallId = "t1", toolName = "read", args = { path = "a.lua" } })
    out({ type = "tool_execution_end", toolCallId = "t1", toolName = "read", result = {}, isError = false })
    reply("read it")
  end,
  fail = function()
    settle(assistant("", "error", "model unavailable"))
  end,
  ask = function()
    out({ type = "extension_ui_request", id = "q1", method = "confirm", title = "Run it?", message = "rm x" })
  end,
}

local commands = {
  get_state = function()
    local provider, id = (type(flags["--model"]) == "string" and flags["--model"] or "fake/small"):match("^(.-)/(.+)$")
    return { sessionFile = file, model = { provider = provider, id = id } }
  end,
  get_available_models = function()
    return {
      models = { { provider = "fake", id = "small", name = "Small" }, { provider = "fake", id = "big", name = "Big" } },
    }
  end,
  clear_queue = function()
    return {}
  end,
  steer = function(command)
    vim.schedule(function()
      reply("steered: " .. command.message)
    end)
    return { disposition = "queued" }
  end,
  abort = function()
    if current and current ~= "stuck" then
      settle(assistant("", "aborted"), true)
    end
  end,
}

local function handle(command)
  if command.type == "extension_ui_response" then
    return reply(command.confirmed and "allowed" or "declined")
  end
  if command.type == "prompt" then
    if command.message == "crash" then
      io.stderr:write("boom\n")
      os.exit(3)
    end
    history[#history + 1] = command.message
    if file then
      local f = assert(io.open(file, "w"))
      f:write(vim.json.encode(history))
      f:close()
    end
    current = command.message
    out({ type = "response", id = command.id, command = "prompt", success = true, data = { disposition = "started" } })
    out({ type = "agent_start" })
    out({ type = "message_start", message = assistant("") })
    if prompts[current] then
      prompts[current]()
    end
    return
  end
  local data = commands[command.type](command)
  out({ type = "response", id = command.id, command = command.type, success = true, data = data })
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
