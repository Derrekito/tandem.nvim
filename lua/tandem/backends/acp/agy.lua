--- Antigravity's CLI, over `agy acp`. https://antigravity.google/docs/cli/permissions
---
--- Holding it to reading, as tried with 1.6.1. tests/agy_live_spec.lua checks it again.
---  * In this mode it ignores --settings, and runs whatever your own settings allow
---    without asking. So each session gets a data folder of its own, next to agy's, with
---    settings of its own. Its deny rules hold, also for subagents. The login is shared.
---  * It runs the hooks and MCP servers of the project it works in without asking whether
---    you trust it. So it works in an empty folder, and is told where the project is.
---  * Other MCP servers can only be refused when it asks, and that ends its turn.
---
--- Deleting the data folder is all it takes to forget a session.
local instructions = require("tandem.util.instructions")

local M = { cmd = "agy", read_only = true, model_by_request = true }

M.SETTINGS = {
  permissions = {
    allow = { "mcp(tandem/*)", "read_file(*)" },
    deny = {
      "write_file(*)",
      "command(*)",
      "unsandboxed(*)",
      "read_url(*)",
      "execute_url(*)",
      "download_url(*)",
    },
  },
  toolPermission = "request-review",
  agentMode = "",
}

local ABOUT = [[
The project is in %s, not in your working directory. Use absolute paths.
You can read files, and find them with search_project of the tandem MCP server. You cannot list folders, run commands, write files or open web pages. Subagents cannot either, so do not start any.
Its other tools work too, also for changing files.
]]

local count = 0

function M.launch(opts, config)
  if not opts.read_only then
    return { argv = vim.list_extend({ "acp" }, config.args or {}) }
  end
  count = count + 1
  local name = ("tandem-%d-%d-%d"):format(os.time(), vim.uv.os_getpid(), count)
  local folder = vim.fs.joinpath(vim.env.HOME, ".gemini", name)
  local work = folder .. "/work"
  vim.fn.mkdir(work, "p", tonumber("700", 8))
  vim.fn.writefile({ vim.json.encode(M.SETTINGS) }, folder .. "/settings.json")
  local project = opts.cwd or vim.uv.cwd()
  -- Outermost first, so that the nearest has the last word.
  for _, file in vim.iter(instructions(project)):rev():enumerate() do
    vim.fn.writefile(vim.fn.readfile(file), work .. "/AGENTS.md", "a")
  end
  return {
    argv = vim.list_extend({ "acp", "--app-data-dir", name }, config.args or {}),
    cwd = work,
    about = ABOUT:format(project),
    folder = folder,
  }
end

function M.tool_name(call)
  local input = type(call.rawInput) == "table" and call.rawInput or {}
  if call.name == "call_mcp_tool" then
    local is_ours = input.ServerName == "tandem"
    return ("%s%s"):format(is_ours and "tandem__" or ("mcp:%s/"):format(input.ServerName), input.ToolName)
  end
  return call.name or call.title or "tool"
end

function M.forget(_, launched)
  if launched.folder then
    return { "rm", "-rf", "--", launched.folder }
  end
end

return M
