--- A chat docked below a buffer, to think something through while you both work on it.
--- The buffer is what you are making; the chat is how you talk about it. Every buffer
--- has its own, which is kept while it is hidden. It stays where it is when you go to
--- other files, and the agent can take you to them: see drive.lua.
local conversation = require("tandem.core.conversation")
local request = require("tandem.core.request")
local ask = require("tandem.surfaces.ask")
local changes = require("tandem.surfaces.changes")
local command = require("tandem.surfaces.command")
local drive = require("tandem.surfaces.drive")
local files = require("tandem.surfaces.files")
local highlights = require("tandem.surfaces.highlights")
local input = require("tandem.surfaces.input")
local key_name = require("tandem.surfaces.keyname")
local spinner = require("tandem.surfaces.spinner")
local split = require("tandem.surfaces.split")

local M = {}

local INSTRUCTIONS = [[
You and the user are thinking something through together in their Neovim. They have a document open, such as a plan, notes or code, that you both work on, and talk with you in a small chat below it.
- Discussion belongs in the chat. The document holds what has been settled.
- Change the document, with the edit_buffer tool, only when the user asks you to, or when they have agreed to something that belongs in it. A question, or an idea you are still discussing, changes nothing: say what you would write and let them decide.
- When you do change it, touch only the parts concerned and keep the user's wording and structure. Then say in one line what you changed.
- The user edits the document as well, and that is part of the conversation: each message shows what changed since you last saw it. Take it as their view, never undo it, and do not report it back to them.
- Be a good thinking partner: take a position and say why, point out what is missing or will not work, and ask at most one question at a time. Do not flatter or pad.
- You can read the project's files when that helps. When the user asks for a change in another file, or to have it opened, use open_file and then edit_buffer. You cannot write files: your changes wait in the editor until the user saves them.
- "This file" is the one the user is in, which may have become another than the document.
- The user may want to find their way around the project. When they ask where something is, find it, say which file and line, and ask whether to open it; open nothing they did not ask for. When they say yes, or asked for it in the first place, use show_place, in the window, split or tab they want. For many places, offer list_places.
- For what your tools cannot do, such as running the tests or any other Neovim command, use propose_command. Nothing runs until the user agrees. One command at a time.
- The chat is narrow and short: answer first, in a few sentences, in Markdown without headings. Label code fences with their language.]]

-- chat = { doc, conversation, log, input, spinner, seen, base, at, also, asked, running, held }
-- seen: by buffer: the version the agent was last shown.
-- base: the window it is docked below.
-- at: the file window you are in, or were in last.
-- also: buffers the agent took you to, from which the chat can be reached as well.
-- asked: { command, hide } a command that waits for your yes; hide() takes it off screen.
-- running: { stop } a command that runs.
-- held: a function to call when the agent has finished.
local MIN_HEIGHT, MAX_HEIGHT = 3, 24 -- of the log
local ROOM_NEEDED = 10

local chats = {} -- by buffer number of the document
local chat_key

--- A window with the document in it, or nil.
local function doc_window(chat)
  local here = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(here) == chat.doc then
    return here
  end
  local win = vim.fn.bufwinid(chat.doc)
  return win ~= -1 and win or vim.fn.win_findbuf(chat.doc)[1]
end

local function is_open(chat)
  return chat.log:window() ~= nil and chat.input:window() ~= nil
end

--- The window you are working in, next to the chat.
local function work_window(chat)
  local tab = vim.api.nvim_get_current_tabpage()
  local candidates = { chat.at or 0, doc_window(chat) or 0, chat.base or 0 }
  for _, win in ipairs(vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(tab))) do
    if win ~= 0 and drive.has_file(win) and vim.api.nvim_win_get_tabpage(win) == tab then
      return win
    end
  end
end

--- The chat that `bufnr` is a part of.
local function chat_of(bufnr)
  for _, chat in pairs(chats) do
    if bufnr == chat.doc or bufnr == chat.log.bufnr or bufnr == chat.input.bufnr then
      return chat
    end
  end
end

local function hint(chat)
  return chat.conversation:agent_name() .. " · what you delete here, the agent forgets"
end

--- Let the log grow with the conversation, up to a share of the space there is.
local function grow(chat)
  local win = chat.log:window()
  if not win then
    return
  end
  local height = vim.api.nvim_win_get_height(win)
  local above = vim.api.nvim_win_is_valid(chat.base) and chat.base
  local room = height + (above and vim.api.nvim_win_get_height(above) or 0)
  local most = math.min(math.max(math.floor(room * 0.45), MIN_HEIGHT), MAX_HEIGHT)
  local wanted = math.min(vim.api.nvim_win_text_height(win, {}).all + 1, most) -- 1 for the winbar
  if wanted > height then
    vim.api.nvim_win_set_height(win, wanted)
  end
end

local function draw(chat, shown)
  local is_running = chat.conversation.running
  if chat.log:show(chat.conversation.turns, is_running, shown) then
    grow(chat)
    chat.log:follow(is_running)
  end
end

--- Put the command that waits on screen. Nothing happens if there is none.
local function show_asked(chat)
  local asked = chat.asked
  if asked and not asked.hide and is_open(chat) and not chat.conversation.running then
    local rows
    asked.hide, rows = command.show(asked.command, chat.input:window())
    chat.log:lift(rows)
  end
end

local function hide_asked(chat)
  if chat.asked and chat.asked.hide then
    chat.asked.hide()
    chat.asked.hide = nil
  end
end

local function drop_asked(chat)
  hide_asked(chat)
  chat.asked = nil
end

--- Take its windows away. The conversation stays, and goes on if the agent is working.
--- is_moving: it is about to be opened elsewhere, so you may go on typing.
local function hide(chat, is_moving)
  if chat.hiding then
    return
  end
  chat.hiding = true
  hide_asked(chat)
  local doc = work_window(chat)
  local here = vim.api.nvim_get_current_buf()
  if doc and (here == chat.log.bufnr or here == chat.input.bufnr) then
    if not is_moving then
      vim.cmd.stopinsert()
    end
    vim.api.nvim_set_current_win(doc)
  end
  for _, part in ipairs({ chat.input, chat.log }) do
    local win = part:window()
    if win and not pcall(vim.api.nvim_win_close, win, true) and vim.api.nvim_buf_is_valid(chat.doc) then
      vim.api.nvim_win_set_buf(win, chat.doc) -- the last window cannot close
    end
  end
  chat.hiding = false
end

local function finish(chat)
  hide(chat)
  chats[chat.doc] = nil
  drop_asked(chat)
  if chat.running then
    chat.running.stop()
  end
  chat.spinner:set(nil)
  chat.conversation:release()
  chat.log:abandon()
  if vim.api.nvim_buf_is_valid(chat.input.bufnr) then
    vim.api.nvim_buf_delete(chat.input.bufnr, { force = true })
  end
end

--- What the agent is told about window `win`.
local function focus_of(win)
  local cursor = win and vim.api.nvim_win_get_cursor(win) or { 1, 0 }
  return {
    line = cursor[1],
    column = cursor[2] + 1,
    top = win and vim.fn.line("w0", win) or 1,
    bottom = win and vim.fn.line("w$", win) or 1,
  }
end

--- note: what the agent has to know besides, such as how a command went.
local function say(chat, text, note)
  chat.log:sync()
  chat.conversation:say(text, function(words, version, earlier, workspace)
    if chat.asked then
      drop_asked(chat)
      note = "The command you suggested did not run: the user said this instead."
    end
    if earlier then
      chat.seen = {} -- a new agent has seen nothing
    end
    local function shown(now, win)
      local seen = chat.seen[now.bufnr]
      chat.seen[now.bufnr] = now
      return { version = now, seen = seen, focus = focus_of(win) }
    end
    local document, other = shown(version, doc_window(chat)), nil
    local win = work_window(chat)
    local bufnr = win and vim.api.nvim_win_get_buf(win)
    local visited = bufnr and bufnr ~= chat.doc and workspace:visit(bufnr)
    if visited then
      other = shown(visited, win)
    end
    return request.chat(words .. (note and "\n\n" .. note or ""), document, other, earlier)
  end)
  draw(chat)
  chat.log:follow(true)
end

--- The same, but if the agent is at work, once it has finished.
local function say_next(chat, text, note)
  if chats[chat.doc] ~= chat then
    return
  elseif chat.conversation.running then
    chat.held = function()
      say_next(chat, text, note)
    end
  else
    say(chat, text, note)
  end
end

--- You said yes to the command.
local function run_asked(chat)
  local agreed = chat.asked.command
  drop_asked(chat)
  local name = command.name(agreed)
  local function tell(how)
    chat.running = nil
    if not chat.conversation.running then
      chat.spinner:set(nil)
    end
    say_next(chat, ("yes, run `%s`"):format(name), "The user agreed to the command you suggested. " .. how)
  end
  if agreed.kind == "shell" then
    chat.spinner:set("running " .. name)
    local stop = command.run(agreed, nil, tell)
    chat.running = stop and { stop = stop }
    return
  end
  local win = work_window(chat)
  if not win then
    return tell("It could not run: there is no window to run it in.")
  end
  vim.cmd.stopinsert()
  vim.schedule(function() -- when that has taken effect
    if not vim.api.nvim_win_is_valid(win) then
      return tell("It could not run: the window is gone.")
    end
    command.run(agreed, win, function(how)
      if vim.api.nvim_get_current_win() == win and is_open(chat) then
        chat.input:focus() -- unless the command took you somewhere
      end
      tell(how)
    end)
  end)
end

--- What you typed: an answer, if a command waits for one, or a message.
local function submit(chat, text)
  local answer = chat.asked and chat.asked.hide and not chat.conversation.running and command.answer(text)
  if answer then
    return run_asked(chat)
  elseif answer == false then
    drop_asked(chat)
    return say(chat, text, "The user does not want the command you suggested to run.")
  end
  say(chat, text)
end

--- Scroll to what the agent changed, unless you are in the document yourself.
local function reveal(chat, range)
  local win = doc_window(chat)
  if not win or win == vim.api.nvim_get_current_win() or not range then
    return
  end
  if range.from + 1 < vim.fn.line("w0", win) or range.from + 1 > vim.fn.line("w$", win) then
    local line = math.min(range.from + 1, vim.api.nvim_buf_line_count(chat.doc))
    vim.api.nvim_win_set_cursor(win, { line, 0 })
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zz")
    end)
  end
end

local show -- opens the chat below the current window

--- What drive.lua needs to know about, and do to, the chat.
local function host_of(chat)
  local host = {}

  function host.window()
    return work_window(chat)
  end

  function host.owns(win)
    return win == chat.log:window() or win == chat.input:window()
  end

  function host.is_below(win)
    return is_open(chat) and win == chat.base
  end

  function host.went(win)
    chat.at = win
    chat.also[vim.api.nvim_win_get_buf(win)] = true
  end

  function host.move(act)
    local was_open = is_open(chat)
    local was_typing = vim.api.nvim_get_current_buf() == chat.input.bufnr
    local cursor = was_typing and vim.api.nvim_win_get_cursor(0)
    hide(chat, true)
    local win = act()
    if was_open and win and vim.api.nvim_win_is_valid(win) then
      local here = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(win)
      if show(chat) and cursor then
        chat.input:focus()
        vim.api.nvim_win_set_cursor(0, cursor)
      elseif vim.api.nvim_win_is_valid(here) then
        vim.api.nvim_set_current_win(here)
      end
    end
  end

  function host.propose(suggested)
    if chat.asked or chat.running then
      return nil, "another command is still waiting or running; one at a time"
    end
    local ok, why = command.check(suggested)
    if not ok then
      return nil, why
    end
    chat.asked = { command = suggested }
    return "The user will be asked once you have finished. Say in a sentence what it is for, and stop there."
  end

  return host
end

local function create(doc)
  local chat = { doc = doc, seen = {}, also = {} }
  local function hide_soon()
    vim.schedule(function()
      if chats[doc] == chat and not is_open(chat) then -- it may have moved to another window
        hide(chat)
      end
    end)
  end

  chat.spinner = spinner.new(function(shown)
    draw(chat, shown)
  end)
  chat.conversation = conversation.new({
    buffer = doc,
    instructions = INSTRUCTIONS,
    drive = drive.new(host_of(chat)),
    on_open = function(bufnr)
      files.opened(doc, bufnr)
    end,
    on_edit = function(bufnr, ranges)
      files.changed(bufnr, ranges)
      changes.show(bufnr, ranges)
      if bufnr == doc then
        reveal(chat, ranges[1])
      end
    end,
    on_status = function(text)
      chat.spinner:set(text)
    end,
    on_settled = function(turn)
      if turn.state == "error" then
        chat.seen = {} -- it may not have got that message
      end
      if turn.state ~= "done" then
        drop_asked(chat)
      end
      draw(chat)
      vim.schedule(function()
        local held = chat.held
        chat.held = nil
        if held then
          held()
        end
        if chat.asked and not is_open(chat) and not chat.conversation.running then
          local how = chat_key and (": " .. key_name(chat_key) .. " to see it") or ""
          vim.notify("the agent suggests a command" .. how, vim.log.levels.INFO, { title = "tandem" })
        end
        show_asked(chat)
      end)
      chat.log:set_hint(hint(chat)) -- another agent may have been chosen meanwhile
      chat.log:follow(false)
    end,
    on_agent = function()
      chat.log:set_hint(hint(chat))
    end,
    on_question = ask.show,
  })
  local name = vim.fs.basename(vim.api.nvim_buf_get_name(doc))
  chat.log = split.new(name ~= "" and name or "chat", function(turns)
    chat.conversation:edit(turns)
  end, hide_soon)
  chat.input = input.new({
    hint = ("Enter send · Ctrl-J new line · Esc Esc to the text%s"):format(
      chat_key and " · " .. key_name(chat_key) .. " hide" or ""
    ),
    on_submit = function(text)
      submit(chat, text)
    end,
    on_leave = function()
      local win = work_window(chat)
      if win then
        vim.api.nvim_set_current_win(win)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWinLeave", { buffer = chat.input.bufnr, callback = hide_soon })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    buffer = doc,
    callback = function()
      vim.schedule(function()
        -- Another file in the same window is no reason to go.
        if chats[doc] == chat and #vim.fn.win_findbuf(doc) == 0 and not drive.has_file(chat.base or -1) then
          hide(chat)
        end
      end)
    end,
  })
  -- So that :q on the document is about the document: it still warns about changes.
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = doc,
    callback = function()
      if #vim.fn.win_findbuf(doc) == 1 then
        hide(chat)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    buffer = doc,
    callback = function()
      if chats[doc] == chat then
        finish(chat)
      end
    end,
  })
  chats[doc] = chat
  return chat
end

--- A buffer worth chatting about: the current one, or else a new page.
local function document()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable or vim.bo[buf].filetype == "netrw" then
    if #vim.api.nvim_tabpage_list_wins(0) == 1 then
      vim.cmd.enew()
    else
      vim.cmd("botright vnew")
    end
    buf = vim.api.nvim_get_current_buf()
  end
  if vim.api.nvim_buf_get_name(buf) == "" and vim.bo[buf].filetype == "" then
    vim.bo[buf].filetype = "markdown"
  end
  return buf
end

--- Returns false if there is no room for it.
function show(chat)
  local doc = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_height(doc) < ROOM_NEEDED then
    vim.notify("this window is too small for a chat", vim.log.levels.WARN, { title = "tandem" })
    return false
  end
  highlights.set()
  chat.base, chat.at = doc, doc
  local equalalways = vim.o.equalalways
  vim.o.equalalways = false -- or opening these would resize your other windows
  chat.input:open(doc) -- first, and then the log in between, as a small window cannot be split
  chat.log:open(hint(chat), { split = "below", win = doc, height = MIN_HEIGHT }, false)
  vim.wo[chat.log:window()][0].winfixheight = true
  vim.o.equalalways = equalalways
  draw(chat)
  grow(chat)
  chat.log:follow(chat.conversation.running)
  show_asked(chat)
  return true
end

--- The chat for a file: the one that is open next to it, or else its own, or else one
--- that took you there.
local function chat_for(bufnr)
  local here, reached = vim.api.nvim_get_current_win(), nil
  for _, chat in pairs(chats) do
    local is_here = is_open(chat) and vim.api.nvim_win_get_tabpage(chat.log:window()) == vim.api.nvim_get_current_tabpage()
    if is_here and (chat.base == here or chat.also[bufnr]) then
      return chat
    end
    reached = chat.also[bufnr] and chat or reached
  end
  return chats[bufnr] or reached
end

--- From a file: open its chat, or go to it. From the chat: hide it.
function M.toggle()
  local mode = vim.api.nvim_get_mode().mode
  if mode:match("^[vV\22]") then
    vim.cmd.normal({ "\27", bang = true })
  end
  local buf = vim.api.nvim_get_current_buf()
  local chat = chat_of(buf)
  if chat and buf ~= chat.doc then
    return hide(chat)
  end
  chat = chat_for(buf)
  if not chat then
    chat = create(document())
    chat.conversation:start() -- now, so it is ready when you have finished typing
  end
  if not is_open(chat) then
    hide(chat) -- what may be left of it
    if not show(chat) then
      return
    end
  end
  chat.input:focus()
end

--- If `bufnr` is part of a chat, though not its document, go to where you type.
function M.focus_from(bufnr)
  local chat = chat_of(bufnr)
  if chat and bufnr ~= chat.doc and is_open(chat) then
    chat.input:focus()
    return true
  end
  return false
end

--- Stop the agent, or the command it had you run, in the chat the current buffer is part
--- of. Returns how many stopped.
function M.stop()
  local buf = vim.api.nvim_get_current_buf()
  local chat = chat_of(buf) or chat_for(buf)
  if chat and chat.running then
    chat.running.stop()
    return 1
  elseif chat and chat.conversation.running then
    chat.conversation:stop()
    return 1
  end
  return 0
end

--- key: what toggle is mapped to, to name it in hints.
function M.setup(opts)
  chat_key = opts.key
  local group = vim.api.nvim_create_augroup("tandem.chat", {})
  -- Where you are working, for when you say "this file".
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      for _, chat in pairs(chats) do
        local log = chat.log:window()
        if log and drive.has_file(win) and vim.api.nvim_win_get_tabpage(log) == vim.api.nvim_get_current_tabpage() then
          chat.at = win
        end
      end
    end,
  })
  -- Closing the window above it closes the chat, whatever file is in there by now.
  vim.api.nvim_create_autocmd("QuitPre", {
    group = group,
    callback = function(event)
      for _, chat in pairs(chats) do
        if chat.base == vim.api.nvim_get_current_win() and event.buf ~= chat.doc and is_open(chat) then
          hide(chat)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = vim.schedule_wrap(function()
      for _, chat in pairs(chats) do
        if is_open(chat) and not vim.api.nvim_win_is_valid(chat.base) then
          local win = doc_window(chat)
          if win then
            chat.base = win
          else
            hide(chat)
          end
        end
      end
    end),
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "TandemAgent",
    callback = function()
      for _, chat in pairs(chats) do
        chat.log:set_hint(hint(chat))
      end
    end,
  })
end

return M
