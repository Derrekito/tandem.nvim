--- The registry of agents, and the only way the rest of tandem reaches one.
---
--- A driver is a table:
---   capabilities = { steer, fork, resume, tools, read_only, models }   booleans
---   open(opts, emit) -> conn | nil, err
---
--- A connection provides plain functions. core/session.lua decides when they may
--- be called, so a driver does not have to guard against misuse:
---   send(prompt)        start a run
---   steer(text)         add guidance mid-run (capability `steer`)
---   cancel()            stop the run; still emit its `done`
---   answer(id, value)   reply to an `approval`; nil declines
---   token()             resume token or nil (capabilities `resume`, `fork`)
---   models(callback)    see session:models (capability `models`)
---   close()             release everything, promptly, even mid-run
---
--- `emit(event)` takes the events listed in core/session.lua without `run`, plus
--- `{ type = "exit", message }` when the agent is gone. It is safe to call from
--- anywhere, including libuv callbacks.

local session = require("tandem.core.session")

local M = {}
local loaders, is_installed = {}, {}

--- `load()` returns the driver. It runs on first use, so listing a backend costs nothing.
--- `installed()` says whether it can be used here; without it, it always can.
function M.register(name, load, installed)
  loaders[name], is_installed[name] = load, installed
end

--- The names of those that can be used here.
function M.available()
  return vim.tbl_filter(function(name)
    return not is_installed[name] or is_installed[name]()
  end, vim.tbl_keys(loaders))
end

local function check(name, driver)
  assert(type(driver.open) == "function", name .. ": driver needs open()")
  assert(type(driver.capabilities) == "table", name .. ": driver needs capabilities")
  return driver
end

--- Open a session. Every option is optional:
---   cwd           directory the agent works in
---   model         model name, in the agent's own spelling
---   instructions  extra system instructions
---   ephemeral     keep no record; rules out resume and fork
---   resume        token from `session:token()`
---   tools         { url, token } of an MCP server (HTTP, bearer token) to use
---   read_only     the agent may read files but not write them or run commands;
---                 `tools` still work
--- Returns nil and an error if the agent cannot be started.
function M.open(name, opts)
  opts = opts or {}
  if not loaders[name] then
    return nil, ("unknown backend %q"):format(name)
  end
  local driver = check(name, loaders[name]())
  -- Going ahead without one of these would do something else than was asked.
  for _, needed in ipairs({ "resume", "tools", "read_only" }) do
    if opts[needed] and not driver.capabilities[needed] then
      return nil, ("%s does not support %s"):format(name, needed)
    end
  end
  return session.new({
    capabilities = driver.capabilities,
    cancel_timeout = opts.cancel_timeout,
    open_driver = function(emit)
      return driver.open(opts, emit)
    end,
    reopen = function(token)
      return M.open(name, vim.tbl_extend("force", opts, { fork = token, resume = false }))
    end,
  })
end

return M
