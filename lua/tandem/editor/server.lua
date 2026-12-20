--- Serves workspaces to agents as MCP over HTTP, on localhost only.
---
--- One listener for the whole nvim. The bearer token says which workspace a call
--- is for, so an agent can only reach the task it was started for.
local mcp = require("tandem.editor.mcp")

local M = {}

local MAX_REQUEST = 16 * 1024 * 1024
local REASONS = {
  [200] = "OK",
  [202] = "Accepted",
  [400] = "Bad Request",
  [401] = "Unauthorized",
  [405] = "Method Not Allowed",
  [411] = "Length Required",
  [413] = "Content Too Large",
}

local listener, port
local workspaces = {}

--- Take one request off `buffer`. Returns it and the rest, or nil if incomplete.
--- A request that cannot be read has `refuse`, the status to send before hanging up.
local function take_request(buffer)
  local _, head_end = buffer:find("\r\n\r\n", 1, true)
  if not head_end then
    return #buffer > MAX_REQUEST and { refuse = 413 } or nil, buffer
  end
  local request = { method = buffer:match("^(%u+) "), headers = {} }
  for name, value in buffer:sub(1, head_end):gmatch("\r\n([^:\r\n]+):[ \t]*([^\r\n]*)") do
    request.headers[name:lower()] = value
  end
  if request.headers["transfer-encoding"] then
    return { refuse = 411 }, ""
  end
  local length = tonumber(request.headers["content-length"] or 0)
  if not length or length > MAX_REQUEST then
    return { refuse = 413 }, ""
  end
  if #buffer < head_end + length then
    return nil, buffer
  end
  request.body = buffer:sub(head_end + 1, head_end + length)
  return request, buffer:sub(head_end + length + 1)
end

--- Calls answer(status, body), at once or later; not every answer has a body.
local function respond(request, answer)
  if request.refuse then
    return answer(request.refuse)
  end
  local workspace = workspaces[(request.headers.authorization or ""):match("^Bearer (%x+)$") or ""]
  if not workspace then
    return answer(401)
  end
  if request.method ~= "POST" then
    return answer(405)
  end
  local ok, message = pcall(vim.json.decode, request.body, { luanil = { object = true, array = true } })
  if not ok or type(message) ~= "table" then
    return answer(400)
  end
  mcp.handle(workspace, message, function(reply)
    answer(reply and 200 or 202, reply and vim.json.encode(reply))
  end)
end

local function serve_client(client)
  local buffer = ""
  local function hang_up()
    if not client:is_closing() then
      client:close()
    end
  end
  client:read_start(function(err, chunk)
    if err or not chunk then
      return hang_up()
    end
    buffer = buffer .. chunk
    while true do
      local request
      request, buffer = take_request(buffer)
      if not request then
        return
      end
      vim.schedule(function()
        if client:is_closing() then
          return
        end
        respond(request, function(status, body)
          if client:is_closing() then
            return
          end
          client:write(("HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"):format(
            status,
            REASONS[status],
            #(body or ""),
            body or ""
          ))
        end)
        if request.refuse then
          client:shutdown(hang_up)
        end
      end)
      if request.refuse then
        return client:read_stop()
      end
    end
  end)
end

local function listen()
  if listener then
    return
  end
  listener = assert(vim.uv.new_tcp())
  assert(listener:bind("127.0.0.1", 0))
  assert(listener:listen(16, function(err)
    if err then
      return
    end
    local client = assert(vim.uv.new_tcp())
    listener:accept(client)
    serve_client(client)
  end))
  port = listener:getsockname().port
end

--- Offer `workspace` until `stop()` is called.
function M.serve(workspace)
  listen()
  local token = assert(vim.uv.random(24)):gsub(".", function(c)
    return ("%02x"):format(c:byte())
  end)
  workspaces[token] = workspace
  return {
    url = ("http://127.0.0.1:%d/mcp"):format(port),
    token = token,
    stop = function()
      workspaces[token] = nil
    end,
  }
end

return M
