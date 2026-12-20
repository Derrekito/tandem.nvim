--- Wires the parts together, and the public API. The only file that knows which
--- backends exist and how agents reach the editor.
local backend = require("tandem.core.backend")
local task = require("tandem.core.task")

local M = {}

local config = {
  backend = "pi",
  backends = { pi = {}, grok = {}, opencode = {}, agy = {}, claude = {} },
  keys = { compose = nil, chat = nil, stop = nil, model = nil, harness = nil, files = nil },
  bookmark = nil, -- (bufnr) for files the agent opens; nil: harpoon if there, false: nothing
}

local function is_installed(name)
  return function()
    return vim.fn.executable(config.backends[name].cmd or name) == 1
  end
end

backend.register("pi", function()
  return require("tandem.backends.pi").driver(config.backends.pi)
end, is_installed("pi"))

for _, name in ipairs({ "grok", "opencode", "agy" }) do
  backend.register(name, function()
    return require("tandem.backends.acp").driver(require("tandem.backends.acp." .. name), config.backends[name])
  end, is_installed(name))
end

backend.register("claude", function()
  return require("tandem.backends.claude").driver(config.backends.claude)
end, is_installed("claude"))

function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
  require("tandem.surfaces.compose").setup({ key = config.keys.compose, chat_key = config.keys.chat })
  if config.keys.compose then
    vim.keymap.set({ "n", "x", "i" }, config.keys.compose, M.compose, { desc = "Tandem: ask or change code here" })
  end
  require("tandem.surfaces.chat").setup({ key = config.keys.chat })
  if config.keys.chat then
    vim.keymap.set({ "n", "x", "i" }, config.keys.chat, M.chat, { desc = "Tandem: chat about this buffer" })
  end
  if config.keys.stop then
    vim.keymap.set({ "n", "x", "i" }, config.keys.stop, M.stop, { desc = "Tandem: stop" })
  end
  if config.keys.model then
    vim.keymap.set({ "n", "x", "i" }, config.keys.model, function()
      M.model()
    end, { desc = "Tandem: choose model" })
  end
  if config.keys.harness then
    vim.keymap.set({ "n", "x", "i" }, config.keys.harness, function()
      M.harness()
    end, { desc = "Tandem: choose harness" })
  end
  require("tandem.surfaces.files").setup({ key = config.keys.files, bookmark = config.bookmark })
  if config.keys.files then
    vim.keymap.set({ "n", "x", "i" }, config.keys.files, M.files, { desc = "Tandem: files the agent opened" })
  end
end

--- Open a session with the configured agent. Options: see core/backend.lua.
function M.open(opts)
  return backend.open(config.backend, opts)
end

task.configure({
  open = backend.open,
  harnesses = backend.available,
  default_harness = function()
    return config.backend
  end,
  serve = function(workspace)
    return require("tandem.editor.server").serve(workspace)
  end,
})

--- Ask about, or for a change to, the code at the cursor or the selection. In a chat,
--- go to where you type instead.
function M.compose()
  if not require("tandem.surfaces.chat").focus_from(vim.api.nvim_get_current_buf()) then
    require("tandem.surfaces.compose").open()
  end
end

--- Open a chat below this buffer, or go to it. From the chat, hide it. In the split of a
--- conversation, the same but with that conversation.
function M.chat()
  if not require("tandem.surfaces.compose").toggle_input(vim.api.nvim_get_current_buf()) then
    require("tandem.surfaces.chat").toggle()
  end
end

--- Use another harness from now on, until nvim quits. Without a name, pick from a list.
--- Conversations already started carry on with it.
function M.harness(name)
  if name then
    return task.use_harness(name)
  end
  require("tandem.surfaces.harnesses").open()
end

--- Use another model from now on, until nvim quits. Without a name, pick from a list.
--- Conversations already started carry on with it.
function M.model(name)
  if name then
    return task.use_model(name)
  end
  require("tandem.surfaces.models").open()
end

--- Go to a file the agent opened, or back to where you were.
function M.files()
  require("tandem.surfaces.files").jump()
end

--- Stop what is running in this buffer.
function M.stop()
  return require("tandem.surfaces.compose").stop() + require("tandem.surfaces.chat").stop()
end

return M
