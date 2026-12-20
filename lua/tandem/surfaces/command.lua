--- A command the agent suggests: put it to you exactly as it would run, and run it once
--- you have said yes.
---
--- command = { kind = "nvim" or "shell", text, cwd }
local M = {}

local ns = vim.api.nvim_create_namespace("tandem.command")
local MAX_LINES, MAX_BYTES = 20, 2000
local MAX_OUTPUT = 16 * 1024 -- bytes the agent is given, from the end
local running = {} -- process groups, to end with nvim

--- Whether you would be able to read all of it. Returns nil and why not.
function M.check(command)
  local text = command.text
  if #text > MAX_BYTES or select(2, text:gsub("\n", "")) >= MAX_LINES then
    return nil, "that is too long for the user to check; suggest something shorter"
  end
  local plain = text:gsub("[\n\t]", " ")
  if vim.fn.strtrans(plain) ~= plain then
    return nil, "it has characters that cannot be seen"
  end
  return true
end

--- One line, to name it by.
function M.name(command)
  local first, more = command.text:match("^([^\n]*)(.*)$")
  return (command.kind == "nvim" and not first:match("^:") and ":" or "") .. first .. (more ~= "" and " …" or "")
end

--- What an answer means: true, false, or nil if it is something else.
function M.answer(text)
  local word = vim.trim(text):lower():gsub("[.!]$", "")
  if word == "y" or word == "yes" then
    return true
  elseif word == "n" or word == "no" then
    return false
  end
end

--- Show it right above window `win`, without going there. Returns a function that takes
--- it away, and how many rows it covers.
function M.show(command, win)
  local lines = vim.split(command.text, "\n", { plain = true })
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  local width = math.max(vim.api.nvim_win_get_width(win) - 2, 20)
  local float = vim.api.nvim_open_win(buf, false, {
    relative = "win",
    win = win,
    anchor = "SW",
    row = 0,
    col = 0,
    width = width,
    height = 1,
    border = "rounded",
    style = "minimal",
    title = command.kind == "nvim" and " Run this in Neovim? " or (" Run this in a shell, in %s? "):format(
      vim.fn.fnamemodify(command.cwd, ":~")
    ),
    footer = " y Enter: run it · n Enter: no · or say something else ",
    footer_pos = "right",
  })
  vim.wo[float].wrap = true
  vim.wo[float].winhighlight = "FloatBorder:TandemBorderActive,NormalFloat:Normal,FloatTitle:TandemBorderActive"
  local prompt = command.kind == "nvim" and ":" or "$ "
  for row, line in ipairs(lines) do
    if command.kind == "shell" and row > 1 then
      prompt = "  "
    end
    if not (command.kind == "nvim" and line:match("^:")) then
      vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { virt_text = { { prompt, "TandemHint" } }, virt_text_pos = "inline" })
    end
  end
  local height = vim.api.nvim_win_text_height(float, {}).all
  vim.api.nvim_win_set_height(float, height)
  return function()
    if vim.api.nvim_win_is_valid(float) then
      vim.api.nvim_win_close(float, true)
    end
  end, height + 2
end

local function tail(text)
  text = vim.trim(text)
  if #text > MAX_OUTPUT then
    text = "(the start is left out)\n" .. text:sub(-MAX_OUTPUT):gsub("^[^\n]*\n", "")
  end
  return text ~= "" and "Output:\n" .. text or "It gave no output."
end

local function run_in_nvim(command, win, callback)
  vim.api.nvim_set_current_win(win)
  local ok, result = pcall(vim.api.nvim_exec2, command.text, { output = true })
  callback(ok and "It ran. " .. tail(result.output or "") or "It failed: " .. tostring(result))
end

local function run_in_shell(command, callback)
  local output, stopped, process = "", false, nil
  local function read(_, chunk)
    output = (output .. (chunk or "")):sub(-2 * MAX_OUTPUT)
  end
  local ok, started = pcall(vim.system, { "sh", "-c", command.text }, {
    cwd = command.cwd,
    stdout = read,
    stderr = read,
    detach = true, -- a group of its own, so that stopping it stops all of it
  }, vim.schedule_wrap(function(result)
    running[process.pid] = nil
    local how = stopped and "The user stopped it."
      or result.signal ~= 0 and ("It was ended by signal %d."):format(result.signal)
      or ("It exited with code %d."):format(result.code)
    callback(how .. " " .. tail(output))
  end))
  if not ok then
    callback("It could not start: " .. tostring(started))
    return
  end
  process = started
  running[process.pid] = true
  return function()
    stopped = true
    vim.uv.kill(-process.pid, "sigterm")
  end
end

--- Run it, an nvim command in window `win`, and tell callback(text) how it went. Returns
--- a function that stops it, if it can be.
function M.run(command, win, callback)
  if command.kind == "nvim" then
    return run_in_nvim(command, win, callback)
  end
  return run_in_shell(command, callback)
end

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("tandem.command", {}),
  callback = function()
    for pid in pairs(running) do
      vim.uv.kill(-pid, "sigterm")
    end
  end,
})

return M
