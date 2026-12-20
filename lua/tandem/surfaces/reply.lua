--- Shows a conversation. The latest answer sits under its code as virtual text, which
--- the cursor passes by. Stepping in puts a real window exactly over it, holding the
--- whole conversation, to move around in and copy from.
--- A turn is { request, text, state }, state being "running", "done", "stopped" or "error".
local back = require("tandem.surfaces.back")
local render = require("tandem.surfaces.render")

local M = {}

local BORDER = { "│ ", "TandemBorder" }
local MAX_WIDTH = 100
local ns = vim.api.nvim_create_namespace("tandem.reply")

--- How far the window can scroll up while the cursor stays on screen row `row`.
--- nvim treats a 'scrolloff' of more than half the window as half.
local function scrollable(win, row)
  local margin = math.min(vim.wo[win].scrolloff, math.floor(vim.api.nvim_win_get_height(win) / 2))
  return math.max(row - 1 - margin, 0)
end

--- Columns and rows that can be shown below `line`.
local function room(bufnr, line)
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    return 80, 20
  end
  local info = vim.fn.getwininfo(win)[1]
  local row = vim.fn.screenpos(win, line, 1).row - info.winrow + 1
  local rows = row > 0 and info.height - row + scrollable(win, row) or math.floor(info.height / 2)
  return math.min(info.width - info.textoff - 3, MAX_WIDTH), math.max(rows, 6)
end

local function request_lines(turn, width)
  local out = {}
  if turn.request == "" then -- deleted in the split
    return out
  end
  for _, text in ipairs(vim.split(turn.request, "\n", { plain = true })) do
    vim.list_extend(out, render.wrap({ { text, "TandemRequest" } }, width, {}, {}, "TandemRequest"))
  end
  return out
end

local function answer_lines(turn, width)
  if turn.text == "" then
    return {}
  end
  return render.markdown(turn.text, width, turn.state == "error" and "TandemError" or "TandemReply")
end

--- Virtual lines for the answer in `turn`, to go below `line`. nvim cannot scroll through
--- virtual lines, so a long one is cut to what fits; `hints` says how to see the rest.
function M.virt_lines(bufnr, line, turn, hints)
  local width, height = room(bufnr, line)
  local out = {}
  local function add(laid_out)
    out[#out + 1] = vim.list_extend({ BORDER }, render.virtual(laid_out, width))
  end
  local lines = answer_lines(turn, width)
  local fits = math.max(height - 2, 3)
  local hidden = #lines - fits
  -- While it is being written the end is the interesting part.
  local skip = turn.state == "running" and math.max(hidden, 0) or 0
  for i = 1 + skip, math.min(#lines, fits + skip) do
    add(lines[i])
  end
  if turn.state ~= "running" then
    local notes = {}
    if turn.state == "stopped" then
      notes[#notes + 1] = "stopped"
    end
    if hidden > 0 then
      notes[#notes + 1] = ("%d more lines"):format(hidden)
    end
    notes[#notes + 1] = hints
    out[#out + 1] = { { "╰ ", "TandemBorder" }, { table.concat(notes, " · "), "TandemHint" } }
  end
  return out
end

--- Scroll so that `count` virtual lines below the cursor's line are on screen.
function M.reveal(win, count)
  vim.api.nvim_win_call(win, function()
    local line = vim.fn.winline()
    local missing = count - (vim.api.nvim_win_get_height(win) - line)
    local by = math.min(missing, scrollable(win, line))
    if by > 0 then
      local before = vim.fn.winsaveview()
      vim.cmd.normal({ by .. "\5", bang = true }) -- CTRL-E
      -- Near the end of the buffer a big 'scrolloff' makes that move the cursor too.
      local after = vim.fn.winsaveview()
      if after.lnum ~= before.lnum then
        before.topline, before.topfill, before.skipcol = after.topline, after.topfill, after.skipcol
        vim.fn.winrestview(before)
      end
    end
  end)
end

--- Yank the code block the cursor is in, or else the next one, or the last one.
--- A real yank, so that 'clipboard' and your TextYankPost autocommands apply.
local function copy_code(win, lines)
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local first
  for i = row, #lines do
    first = first or (lines[i].block and i)
  end
  for i = row, 1, -1 do
    first = first or (lines[i].block and i)
  end
  if not first then
    return vim.notify("no code in this answer")
  end
  local block, last = lines[first].block, first
  while first > 1 and lines[first - 1].block == block do
    first = first - 1
  end
  while last < #lines and lines[last + 1].block == block do
    last = last + 1
  end
  vim.cmd(("silent %d,%dyank"):format(first, last))
  vim.hl.range(0, ns, "IncSearch", { first - 1, 0 }, { last - 1, -1 }, { timeout = 200 })
  local count = last - first + 1
  vim.notify(("copied %d line%s of code"):format(count, count == 1 and "" or "s"))
end

--- Step into the answer shown below `line` of `bufnr`, in the current window. What was said
--- before it is above.
--- opts.reply     keys that leave and call opts.on_reply
--- opts.hint      what to say about them
--- opts.on_split  called after leaving with s
--- opts.chat      key that leaves and calls opts.on_chat, if any
--- opts.on_quit   called after :q, which is how to be rid of the answer
function M.enter(bufnr, line, turns, opts)
  local code_win = vim.api.nvim_get_current_win()
  local go_back = back()
  local width, rows = room(bufnr, line)

  local lines, latest = {}, 1
  for i, turn in ipairs(turns) do
    if i > 1 then
      lines[#lines + 1] = { chunks = { { "", "TandemReply" } }, pad = 0 }
    end
    vim.list_extend(lines, request_lines(turn, width))
    latest = #lines + 1
    vim.list_extend(lines, answer_lines(turn, width))
  end
  -- As tall as what it covers, so nothing moves.
  local height = math.max(math.min(#lines - latest + 1, rows - 2), 1)
  M.reveal(code_win, height + 1)

  local buf = vim.api.nvim_create_buf(false, true)
  render.to_buffer(buf, ns, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "tandem_reply"

  local size = vim.api.nvim_win_text_height(code_win, { start_row = line - 1, end_row = line - 1 })
  local edge = "TandemBorderActive"
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = code_win,
    bufpos = { line - 1, 0 },
    row = size.all - size.fill,
    col = 0,
    width = width + 1,
    height = height,
    style = "minimal",
    border = { "", "", "", "", "", { " ", edge }, { "╰", edge }, { "│", edge } },
    footer = { { " c copy code · s split · " .. opts.hint .. " · Esc leave · :q remove", edge } },
    footer_pos = "left",
  })
  vim.wo[win].winhighlight = "NormalFloat:TandemReply,FoldColumn:TandemReply"
  vim.wo[win].foldcolumn = "1" -- the space the virtual text has after its edge
  vim.wo[win].wrap = false -- already wrapped, except for code
  vim.wo[win].scrolloff = 0
  vim.wo[win].cursorline = false
  vim.fn.winrestview({ topline = latest, lnum = latest, col = 0 })

  local is_quitting = false
  local function leave()
    is_quitting = false
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    go_back()
  end
  local function map(key, action)
    vim.keymap.set("n", key, action, { buffer = buf, nowait = true })
  end
  map("q", leave)
  map("<Esc>", leave)
  map("c", function()
    copy_code(win, lines)
  end)
  map("s", function()
    leave()
    opts.on_split()
  end)
  if opts.chat then
    map(opts.chat, function()
      leave()
      opts.on_chat()
    end)
  end
  for _, key in ipairs(opts.reply) do
    map(key, function()
      leave()
      opts.on_reply()
    end)
  end
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function()
      is_quitting = true
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      if is_quitting then
        vim.schedule(function()
          go_back()
          opts.on_quit()
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    once = true,
    callback = vim.schedule_wrap(function()
      if vim.api.nvim_win_is_valid(win) then
        is_quitting = false -- you went elsewhere, or a :qa was refused
        vim.api.nvim_win_close(win, true)
      end
    end),
  })
end

return M
