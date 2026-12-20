--- Ask about, or for a change to, the code at the cursor, also while writing it.
---
--- Each request starts a thread that stays with its code: the latest answer appears
--- below it, and asking again on those lines continues the conversation. All of it is in
--- a buffer that can be opened in a split. A thread lives for as long as either place
--- shows it.
local conversation = require("tandem.core.conversation")
local request = require("tandem.core.request")
local anchor = require("tandem.surfaces.anchor")
local ask = require("tandem.surfaces.ask")
local changes = require("tandem.surfaces.changes")
local files = require("tandem.surfaces.files")
local highlights = require("tandem.surfaces.highlights")
local input = require("tandem.surfaces.input")
local key_name = require("tandem.surfaces.keyname")
local prompt = require("tandem.surfaces.prompt")
local reply = require("tandem.surfaces.reply")
local split = require("tandem.surfaces.split")

local M = {}

local INSTRUCTIONS = [[
You are working inside the user's Neovim, on the code at their cursor.
- Change code only with the edit_buffer tool. If the request needs a change in another file of the project, open that with open_file first; do not tell the user to make it themselves.
- You cannot write files or run commands. Your changes wait in the editor until the user saves them.
- The buffer may have unsaved changes, so trust it over the file on disk. Each request shows it as it is now.
- "this", "this warning", "this error" mean what is at the cursor; its diagnostics are listed in the request.
- The code may be unfinished because the user is in the middle of writing it. Complete or rewrite what they ask for and leave the rest alone, apart from what the change needs, such as an import.
- Every requirement in the request counts: signature, algorithm, checks. Follow the style of the surrounding code.
- If the request is a question, answer it and change nothing. The user can reply, for example to have you do it.
- Your final message is shown in a narrow column under the code. Answer first, briefly, in Markdown without headings. Put code in fenced blocks and always label the fence with the language, such as ```make, ```ini or ```bash; use ```text for anything else. After a change, one or two sentences are enough; if any part of the request was not done, say which and why.]]

-- thread = { anchor, conversation, split, input, hidden }
-- split: the whole conversation, in a window or not.
-- input: where you type below the split, once you have asked for it.
-- hidden: only its split shows it.
local threads = {}
local compose_key, chat_key

local function notify(message, level)
  vim.notify(message, level, { title = "tandem" })
end

local function reply_hint()
  return compose_key and (key_name(compose_key) .. " reply · ") or ""
end

-- Threads ---------------------------------------------------------------------

local function thread_at(bufnr, line)
  for i = #threads, 1, -1 do
    local first, last = threads[i].anchor:lines()
    if threads[i].anchor.bufnr == bufnr and not threads[i].hidden and first and line >= first and line <= last then
      return threads[i]
    end
  end
end

--- The thread whose split, or the input below that, is `bufnr`.
local function thread_of_split(bufnr)
  for _, thread in ipairs(threads) do
    for _, part in ipairs({ thread.split or {}, thread.input or {} }) do
      if part.bufnr == bufnr then
        return thread
      end
    end
  end
end

--- Put the input away; if you are in it, go to the split.
local function hide_input(thread)
  local win = thread.input and thread.input:window()
  if not win then
    return
  end
  local above = thread.split and thread.split:window()
  if win == vim.api.nvim_get_current_win() then
    vim.cmd.stopinsert()
    if above then
      vim.api.nvim_set_current_win(above)
    end
  end
  if not pcall(vim.api.nvim_win_close, win, true) and vim.api.nvim_buf_is_valid(thread.anchor.bufnr) then
    vim.api.nvim_win_set_buf(win, thread.anchor.bufnr) -- the last window cannot close
  end
end

--- End the conversation.
local function dismiss(thread)
  threads = vim.tbl_filter(function(other)
    return other ~= thread
  end, threads)
  thread.conversation:release()
  thread.anchor:remove()
  hide_input(thread)
  if thread.input and vim.api.nvim_buf_is_valid(thread.input.bufnr) then
    vim.api.nvim_buf_delete(thread.input.bufnr, { force = true })
  end
  if thread.split then
    thread.split:abandon()
  end
  M._sync_keys()
end

--- Take the answer away from under the code; that ends it unless a split shows it.
local function put_away(thread)
  if thread.split and thread.split:window() then
    thread.hidden = true
    thread.anchor:below(nil)
    M._sync_keys()
  else
    dismiss(thread)
  end
end

local function draw_below(thread)
  local turn = thread.conversation:latest() or { state = "done", request = "", text = "" }
  local bufnr = thread.anchor.bufnr
  if thread.hidden or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end
  -- While you type, text growing below would keep pushing your code around.
  if turn.state == "running" and vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
    return
  end
  if turn.state == "running" and turn.drawn == turn.text then
    return
  end
  turn.drawn = turn.text
  local lines = reply.virt_lines(bufnr, select(2, thread.anchor:lines()), turn, reply_hint() .. "Enter step in")
  thread.anchor:below(#lines > 0 and lines or nil)
  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(win) == bufnr then
    if thread_at(bufnr, vim.api.nvim_win_get_cursor(win)[1]) == thread then
      reply.reveal(win, #lines)
    end
  end
end

--- shown: what the spinner says, while there is one.
local function draw(thread, shown)
  if thread.split then
    thread.split:show(thread.conversation.turns, thread.conversation.running, shown)
  end
  draw_below(thread)
end

--- Give it the buffer with the whole conversation, if it has none.
local function ensure_split(thread)
  if not (thread.split and thread.split:valid()) then
    local name = vim.fs.basename(vim.api.nvim_buf_get_name(thread.anchor.bufnr))
    thread.split = split.new(name, function(turns)
      thread.conversation:edit(turns)
      draw_below(thread)
    end, function()
      hide_input(thread)
      if thread.hidden then
        dismiss(thread)
      end
    end)
    draw(thread)
  end
end

local function open_split(thread)
  ensure_split(thread)
  thread.split:open((compose_key and key_name(compose_key) .. " reply · " or "") .. "what you delete here, the agent forgets")
end

-- The agent -------------------------------------------------------------------

local function converse(thread)
  return conversation.new({
    buffer = thread.anchor.bufnr,
    instructions = INSTRUCTIONS,
    on_open = function(bufnr)
      files.opened(thread.anchor.bufnr, bufnr)
    end,
    on_edit = function(bufnr, ranges)
      for _, range in ipairs(bufnr == thread.anchor.bufnr and ranges or {}) do
        thread.anchor:cover(range)
      end
      files.changed(bufnr, ranges)
      changes.show(bufnr, ranges)
    end,
    on_status = function(text)
      thread.anchor:status(text, function(shown)
        draw(thread, shown)
      end)
    end,
    on_settled = function(turn)
      local is_empty = turn.state == "stopped" and turn.text == "" and #thread.conversation.turns == 1 and not thread.conversation:has_next()
      if is_empty and not (thread.split and thread.split:window()) then
        return dismiss(thread)
      end
      draw(thread)
      M._sync_keys()
    end,
    on_agent = function()
      if thread.on_agent then
        thread.on_agent()
      end
    end,
    on_question = ask.show,
  })
end

local function submit(thread, text)
  if thread.split then
    thread.split:sync()
  end
  thread.hidden = false
  local is_new = thread.conversation:say(text, function(words, version, earlier)
    local first, last = thread.anchor:lines()
    return request.build(words, version, {
      first = first,
      last = last,
      column = thread.anchor.column,
      selected = thread.anchor.selected,
    }, earlier)
  end)
  ensure_split(thread)
  if is_new then
    draw(thread)
    thread.split:to_latest()
  end
end

--- Say something in a thread, if its code is still there.
local function continue(thread, text)
  if thread.anchor:lines() then
    return submit(thread, text)
  end
  dismiss(thread)
  notify("the code this was about is gone", vim.log.levels.WARN)
end

--- Go to the input below the split.
local function open_input(thread)
  thread.input = thread.input
    or input.new({
      hint = ("Enter send · Ctrl-J new line · Esc Esc to the text%s"):format(
        chat_key and " · " .. key_name(chat_key) .. " hide" or ""
      ),
      on_submit = function(text)
        continue(thread, text)
      end,
      on_leave = function()
        local win = thread.split:window()
        if win then
          vim.api.nvim_set_current_win(win)
        end
      end,
    })
  if not thread.input:window() then
    local equalalways = vim.o.equalalways
    vim.o.equalalways = false -- or this would resize your other windows
    local ok = pcall(thread.input.open, thread.input, thread.split:window())
    vim.o.equalalways = equalalways
    if not ok then
      return notify("this window is too small for a chat", vim.log.levels.WARN)
    end
  end
  thread.input:focus()
end

-- What you can do -------------------------------------------------------------

--- In a split, type below it to go on with that conversation, or stop doing so.
--- Returns false if `bufnr` is not part of one.
function M.toggle_input(bufnr)
  local thread = thread_of_split(bufnr)
  if not thread then
    return false
  end
  if anchor.selecting() then
    vim.cmd.normal({ "\27", bang = true })
  end
  if thread.input and thread.input.bufnr == bufnr then
    hide_input(thread)
  else
    open_input(thread)
  end
  return true
end

--- Open the box. On lines with a thread it continues that; with a selection, or
--- anywhere else, it starts a new one. In a split it continues that conversation.
function M.open()
  highlights.set()
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local at_line_end = cursor[2] >= #vim.api.nvim_get_current_line()
  local in_split = thread_of_split(bufnr)
  if in_split and in_split.input and in_split.input.bufnr == bufnr then
    return in_split.input:focus()
  end
  if in_split and anchor.selecting() then
    vim.cmd.normal({ "\27", bang = true })
  end
  local thread = in_split or not anchor.selecting() and thread_at(bufnr, cursor[1]) or nil
  local is_new = thread == nil
  local title = "Reply"
  if thread then
    if not in_split then
      thread.anchor.column = cursor[2] + 1
    end
    title = thread.conversation.running and "Add to this request" or title
  else
    thread = { anchor = anchor.here() }
    thread.conversation = converse(thread)
    local first, last = thread.anchor:lines()
    title = thread.anchor.selected and ("Lines %d-%d"):format(first, last) or "At the cursor"
    thread.anchor:highlight(thread.anchor.selected)
    thread.conversation:start() -- now, so it is ready when you have finished typing
  end

  local function titled()
    return title .. " · " .. thread.conversation:agent_name()
  end
  local set_title = prompt.open({
    title = titled(),
    at_line_end = at_line_end,
    resume = not in_split,
    on_cancel = function()
      if is_new then
        dismiss(thread)
      end
    end,
    on_submit = function(text)
      if is_new and thread.anchor:lines() then
        thread.anchor:highlight(false)
        threads[#threads + 1] = thread
        vim.api.nvim_create_autocmd("BufUnload", {
          buffer = bufnr,
          once = true,
          callback = function()
            dismiss(thread)
          end,
        })
      end
      continue(thread, text)
    end,
  })
  thread.on_agent = function()
    set_title(titled())
  end
end

--- Stop every request running in the current buffer or split. Returns how many.
function M.stop()
  local count, bufnr = 0, vim.api.nvim_get_current_buf()
  for _, thread in ipairs(threads) do
    if thread.conversation.running and (thread.anchor.bufnr == bufnr or thread == thread_of_split(bufnr)) then
      thread.conversation:stop()
      count = count + 1
    end
  end
  return count
end

-- Enter on a line with an answer ------------------------------------------------

local borrowed -- { bufnr, saved = { key = mapping } } while the cursor is on one

local function give_back_keys()
  if not borrowed then
    return
  end
  local was = borrowed
  borrowed = nil
  if vim.api.nvim_buf_is_valid(was.bufnr) then
    vim.api.nvim_buf_call(was.bufnr, function()
      for key, mapping in pairs(was.saved) do
        pcall(vim.keymap.del, "n", key, { buffer = was.bufnr })
        if mapping.buffer == 1 then
          vim.fn.mapset("n", false, mapping)
        end
      end
    end)
  end
end

--- Map Enter only while the cursor is on an answered line, so that everywhere
--- else they do what they always did, your own mappings included.
function M._sync_keys()
  local bufnr = vim.api.nvim_get_current_buf()
  local thread = thread_at(bufnr, vim.api.nvim_win_get_cursor(0)[1])
  local wanted = thread and not thread.conversation.running
  if borrowed and wanted and borrowed.bufnr == bufnr then
    return
  end
  give_back_keys()
  if not wanted then
    return
  end

  borrowed = { bufnr = bufnr, saved = {} }
  local function borrow(key, action)
    borrowed.saved[key] = vim.fn.maparg(key, "n", false, true)
    vim.keymap.set("n", key, function()
      local current = thread_at(bufnr, vim.api.nvim_win_get_cursor(0)[1])
      if current then
        action(current)
      end
    end, { buffer = bufnr, nowait = true, desc = "Tandem: answer on this line" })
  end
  borrow("<CR>", function(current)
    reply.enter(bufnr, select(2, current.anchor:lines()), current.conversation.turns, {
      reply = { "r", compose_key },
      hint = key_name(compose_key or "r") .. " reply",
      on_reply = M.open,
      chat = chat_key,
      on_split = function()
        open_split(current)
      end,
      on_chat = function()
        open_split(current)
        open_input(current)
      end,
      on_quit = function()
        put_away(current)
      end,
    })
  end)
end

--- key, chat_key: what compose and the chat are mapped to, to name them in hints.
function M.setup(opts)
  compose_key, chat_key = opts.key, opts.chat_key
  local group = vim.api.nvim_create_augroup("tandem.compose", {})
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = group,
    callback = function()
      for _, thread in ipairs(threads) do
        local turn = thread.conversation:latest()
        if turn and vim.fn.bufwinid(thread.anchor.bufnr) ~= -1 then
          turn.drawn = nil
          draw_below(thread)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "CursorMoved", "TextChanged", "BufEnter", "InsertLeave" }, {
    group = group,
    callback = M._sync_keys,
  })
end

return M
