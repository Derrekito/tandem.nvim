--- opencode, over `opencode acp`. https://opencode.ai/docs/permissions
---
--- Holding it to reading, as tried with 2.6.4. tests/opencode_live_spec.lua checks it again.
---  * It runs as an agent of our own, which is denied everything and then allowed a few
---    things. What is denied it does not even see, whatever your own config allows.
---  * The project's own config could redefine that agent, and its plugins run code, so
---    project config is off. That would drop its AGENTS.md too, so we name it ourselves.
local instructions = require("tandem.util.instructions")

local M = { cmd = "opencode", read_only = true }

-- Each by its full name: a server called tandem_x would also match tandem_*.
M.OUR_TOOLS = {
  "tandem_read_buffer",
  "tandem_open_file",
  "tandem_edit_buffer",
  "tandem_search_project",
  "tandem_look_around",
  "tandem_show_place",
  "tandem_list_places",
  "tandem_bookmark",
  "tandem_close_window",
  "tandem_go_back",
  "tandem_propose_command",
}

local function rule(action, resource, effect)
  return { action = action, resource = resource, effect = effect }
end

function M.permissions()
  local rules = { rule("*", "*", "deny") }
  for _, action in ipairs(vim.list_extend({ "read", "glob", "grep", "external_directory" }, M.OUR_TOOLS)) do
    rules[#rules + 1] = rule(action, "*", "allow")
  end
  -- opencode asks before it reads these. Here that is a no.
  rules[#rules + 1] = rule("read", "*.env", "deny")
  rules[#rules + 1] = rule("read", "*.env.*", "deny")
  rules[#rules + 1] = rule("read", "*.env.example", "allow")
  return rules
end

function M.launch(opts, config)
  local settings = { model = opts.model or config.model }
  local env = {}
  if opts.read_only then
    settings.share = "disabled"
    settings.default_agent = "tandem"
    settings.agents = {
      tandem = { description = "Works inside the editor", mode = "primary", permissions = M.permissions() },
    }
    settings.instructions = instructions(opts.cwd or vim.uv.cwd())
    env.OPENCODE_CONFIG_PROJECT_DISABLE = "1"
  end
  env.OPENCODE_CONFIG_CONTENT = vim.json.encode(settings)
  return { argv = vim.list_extend({ "acp" }, config.args or {}), env = env }
end

function M.tool_name(call)
  local name = call.name or call.title or "tool"
  return vim.list_contains(M.OUR_TOOLS, name) and name:gsub("^tandem_", "tandem__") or name
end

function M.forget(cmd, _, id)
  if id then
    return { cmd, "--standalone", "session", "delete", id } -- or it would start its background service
  end
end

return M
