--- The MCP messages a tool server has to answer. No transport, no editor access.
local tools = require("tandem.editor.tools")

local M = {}

local PROTOCOL = "2025-06-18"

local function result_text(text, failed)
  return { content = { { type = "text", text = text } }, isError = failed }
end

local methods = {}

function methods.initialize(_, params)
  return {
    protocolVersion = params.protocolVersion or PROTOCOL,
    capabilities = { tools = vim.empty_dict() },
    serverInfo = { name = "tandem", version = "0.1.0" },
  }
end

function methods.ping()
  return vim.empty_dict()
end

methods["tools/list"] = function()
  return {
    tools = vim.tbl_map(function(tool)
      return { name = tool.name, description = tool.description, inputSchema = tool.inputSchema }
    end, tools),
  }
end

methods["tools/call"] = function(workspace, params)
  for _, tool in ipairs(tools) do
    if tool.name == params.name then
      local ok, text, err = pcall(tool.run, workspace, params.arguments or {})
      if not ok then
        return result_text("internal error: " .. tostring(text), true)
      end
      return result_text(text or err, text == nil)
    end
  end
  return nil, { code = -32602, message = "unknown tool: " .. tostring(params.name) }
end

--- Answer one JSON-RPC message. Returns nil for notifications, which get no reply.
function M.handle(workspace, message)
  if message.id == nil then
    return nil
  end
  local reply = { jsonrpc = "2.0", id = message.id }
  local method = methods[message.method]
  if method then
    reply.result, reply.error = method(workspace, message.params or {})
  else
    reply.error = { code = -32601, message = "unknown method: " .. tostring(message.method) }
  end
  return reply
end

return M
