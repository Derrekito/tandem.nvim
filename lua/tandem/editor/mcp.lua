--- The MCP messages a tool server has to answer. No transport, no editor access.
local tools = require("tandem.editor.tools")

local M = {}

local PROTOCOL = "2025-06-18"
local LATER = {} -- returned by a method that will call reply(result) itself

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

--- The tools that make sense for this workspace: not every one may touch your windows.
local function offered(workspace)
  return vim.tbl_filter(function(tool)
    return not tool.drives or workspace.drive ~= nil
  end, tools)
end

methods["tools/list"] = function(workspace)
  return {
    tools = vim.tbl_map(function(tool)
      return { name = tool.name, description = tool.description, inputSchema = tool.inputSchema }
    end, offered(workspace)),
  }
end

methods["tools/call"] = function(workspace, params, reply)
  for _, tool in ipairs(offered(workspace)) do
    if tool.name == params.name then
      local function finish(text, err)
        reply(result_text(text or err, text == nil))
      end
      local ok, text, err = pcall(tool.run, workspace, params.arguments or {}, finish)
      if not ok then
        return result_text("internal error: " .. tostring(text), true)
      elseif text == nil and err == nil then
        return LATER
      end
      return result_text(text or err, text == nil)
    end
  end
  return nil, { code = -32602, message = "unknown tool: " .. tostring(params.name) }
end

--- Answer one JSON-RPC message, with callback(reply), at once or later. A notification
--- gets nil.
function M.handle(workspace, message, callback)
  if message.id == nil then
    return callback(nil)
  end
  local reply = { jsonrpc = "2.0", id = message.id }
  local method = methods[message.method]
  if method then
    reply.result, reply.error = method(workspace, message.params or {}, function(result)
      reply.result = result
      callback(reply)
    end)
    if reply.result == LATER then
      return
    end
  else
    reply.error = { code = -32601, message = "unknown method: " .. tostring(message.method) }
  end
  callback(reply)
end

return M
