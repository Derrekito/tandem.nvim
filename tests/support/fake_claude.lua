-- Speaks just enough of `claude --print --input-format stream-json` to test the driver
-- without a model. Understands the prompts in conformance.lua, and:
--   flags   replies with its arguments      system  replies with the appended system prompt
--   token   replies with the tools' token
local history, current, appended = {}, nil, nil
local model = "fake/small"
for i = 1, #arg do
  model = arg[i] == "--model" and arg[i + 1] or model
end

local function out(message)
  -- Split each message across two writes: readers must not assume whole lines.
  local line = vim.json.encode(message) .. "\n"
  io.stdout:write(line:sub(1, 7))
  io.stdout:flush()
  io.stdout:write(line:sub(8))
  io.stdout:flush()
end

local function finish(fields)
  current = nil
  out(vim.tbl_extend("force", { type = "result", subtype = "success", is_error = false, stop_reason = "end_turn" }, fields))
end

local function delta(text)
  out({ type = "stream_event", event = { type = "content_block_delta", delta = { type = "text_delta", text = text } } })
end

local function reply(text)
  delta(text)
  finish({ result = text })
end

local prompts = {
  hello = function()
    delta("hello ")
    delta("back")
    finish({ result = "hello back" })
  end,
  count = function()
    reply("prompts: " .. #history)
  end,
  tool = function()
    local use = { type = "tool_use", id = "t1", name = "read", input = { path = "a.lua" } }
    out({ type = "assistant", message = { content = { use } } })
    out({ type = "user", message = { content = { { type = "tool_result", tool_use_id = "t1" } } } })
    reply("read it")
  end,
  fail = function()
    finish({ is_error = true, result = "model unavailable" })
  end,
  ask = function()
    local request = { subtype = "can_use_tool", tool_name = "Bash", title = "Run it?", input = { command = "rm x" } }
    out({ type = "control_request", request_id = "q1", request = request })
  end,
  flags = function()
    reply(table.concat(arg, "\n"))
  end,
  system = function()
    reply(appended or "nothing")
  end,
  token = function()
    reply(vim.env.TANDEM_TOOLS_TOKEN or "nothing")
  end,
}

local function respond(id, response)
  out({ type = "control_response", response = { subtype = "success", request_id = id, response = response } })
end

local controls = {
  initialize = function(id, request)
    if model == "broken" then
      local failure = { subtype = "error", request_id = id, error = "cannot start" }
      return out({ type = "control_response", response = failure })
    end
    appended = request.appendSystemPrompt
    respond(id, {
      models = {
        { value = "default", resolvedModel = "fake/small", displayName = "Default" },
        { value = "fake/small", resolvedModel = "fake/small", displayName = "Small" },
        { value = "big", resolvedModel = "fake/big", displayName = "Big" },
      },
    })
  end,
  interrupt = function(id)
    respond(id, {})
    if current and current ~= "stuck" then
      finish({ subtype = "error_during_execution", is_error = true })
    end
  end,
}

local function handle(message)
  if message.type == "control_request" then
    return controls[message.request.subtype](message.request_id, message.request)
  elseif message.type == "control_response" then
    local answer = message.response.response
    return reply(answer.behavior == "allow" and answer.updatedInput.command == "rm x" and "allowed" or "declined")
  end
  local text = message.message.content[1].text
  if text == "crash" then
    io.stderr:write("boom\n")
    os.exit(3)
  end
  history[#history + 1] = text
  current = text
  out({ type = "system", subtype = "init", model = model })
  out({ type = "stream_event", event = { type = "message_start" } })
  if prompts[text] then
    prompts[text]()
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
