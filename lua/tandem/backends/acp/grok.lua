--- Grok, over `grok agent stdio`. Its guide: ~/.grok/docs/user-guide.
---
--- Holding it to reading, as tried with 2.0.25. tests/grok_live_spec.lua checks it again.
---  * In this mode it ignores --tools and --permission-mode. Deny rules do hold, also
---    for its subagents and code execution, and whatever your own config allows.
---  * It brings your other MCP servers and its hosted connectors, such as mail. Deny
---    wins over allow, so "only ours" has to be said as "not any other".
---  * The sandbox comes on top: the kernel lets it write to its own folder and /tmp only.
---
--- Deleting a session leaves its prompts in the project's prompt_history.jsonl, under
--- ~/.grok/sessions. Grok has no setting for that, and the file is not ours alone.
local M = { cmd = "grok", read_only = true }

--- Patterns that together match every name that does not start with `prefix`.
local function all_but(prefix)
  local patterns = {}
  for i = 1, #prefix do
    patterns[i] = ("%s[!%s]*"):format(prefix:sub(1, i - 1), prefix:sub(i, i))
  end
  return patterns
end

function M.denied()
  local rules = { "Bash", "Edit", "Task", "WebFetch" }
  for _, pattern in ipairs(all_but("tandem__")) do
    rules[#rules + 1] = ("MCPTool(%s)"):format(pattern)
  end
  return rules
end

function M.launch(opts, config)
  local argv = { "--no-memory" }
  if opts.read_only then
    vim.list_extend(argv, { "--sandbox", "read-only" })
    for _, rule in ipairs(M.denied()) do
      vim.list_extend(argv, { "--deny", rule })
    end
  end
  vim.list_extend(argv, config.args or {})
  vim.list_extend(argv, { "agent", "--no-leader" })
  local model = opts.model or config.model
  if model then
    vim.list_extend(argv, { "--model", model })
  end
  argv[#argv + 1] = "stdio"
  return { argv = argv }
end

function M.tool_name(call)
  local input = type(call.rawInput) == "table" and call.rawInput or {}
  local tool = (call._meta or {})["x.ai/tool"] or {}
  return input.tool_name or tool.name or call.title or "tool"
end

-- `sessions delete` leaves the transcript, and the sandbox two empty placeholders named
-- after the process; so would deleting, if your config turns the sandbox on. Only what carries the name of this very session is removed.
local FORGET = [[
home=${GROK_HOME:-$HOME/.grok}
if [ -n "$2" ]; then
  "$1" --sandbox off sessions delete "$2"
  rm -rf -- "$home"/agent-host/projects/*/agent-transcripts/"$2"
fi
[ -s "$home/sandbox-blocked.$3" ] || rm -f -- "$home/sandbox-blocked.$3"
rmdir -- "$home/sandbox-blocked-dir.$3"
]]

function M.forget(cmd, _, id, pid)
  id = id or ""
  if id ~= "" and not id:match("^%x+%-%x+%-%x+%-%x+%-%x+$") then -- never let a strange id near rm
    return { cmd, "sessions", "delete", id }
  end
  return { "sh", "-c", FORGET, "sh", cmd, id, tostring(pid) }
end

return M
