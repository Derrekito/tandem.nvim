--- An agent without a model, for testing everything above the contract.
--- Understands the prompts listed in conformance.lua.
local histories, next_token = {}, 0

local function open(opts, emit)
  emit({ type = "ready", model = opts.model or "fake/small" })
  local history = vim.deepcopy(histories[opts.resume or opts.fork] or {})
  local token
  if not opts.ephemeral then
    next_token = next_token + 1
    token = opts.resume or ("fake-" .. next_token)
  end
  local mode

  local function reply(text)
    emit({ type = "text", text = text, message = 1 })
    emit({ type = "done", text = text, cancelled = false })
  end

  return {
    send = function(prompt)
      history[#history + 1] = prompt
      if token then
        histories[token] = vim.deepcopy(history)
      end
      mode = prompt
      if prompt == "crash" then
        return emit({ type = "exit", message = "boom" })
      end
      emit({ type = "started" })
      if prompt == "hello" then
        emit({ type = "text", text = "hello ", message = 1 })
        emit({ type = "text", text = "back", message = 1 })
        emit({ type = "done", text = "hello back", cancelled = false })
      elseif prompt == "count" then
        reply("prompts: " .. #history)
      elseif prompt == "tool" then
        emit({ type = "tool", phase = "start", id = "t1", name = "read", args = { path = "a.lua" } })
        emit({ type = "tool", phase = "end", id = "t1", name = "read", failed = false })
        reply("read it")
      elseif prompt == "fail" then
        emit({ type = "error", message = "model unavailable" })
      elseif prompt == "ask" then
        emit({ type = "approval", id = "q1", kind = "confirm", title = "Run it?", message = "rm x" })
      end
    end,
    steer = function(text)
      reply("steered: " .. text)
    end,
    cancel = function()
      if mode ~= "stuck" then
        emit({ type = "done", text = "", cancelled = true })
      end
    end,
    answer = function(_, value)
      reply(value and "allowed" or "declined")
    end,
    token = function()
      return token and histories[token] and token
    end,
    models = function(callback)
      vim.schedule(function()
        callback({ { id = "fake/small", name = "Small" }, { id = "fake/big", name = "Big" } })
      end)
    end,
    close = function() end,
  }
end

return { capabilities = { steer = true, fork = true, resume = true, models = true }, open = open }
