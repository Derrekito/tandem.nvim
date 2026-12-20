--- A chat docked below a buffer, to think something through while you both work on it.
--- The buffer is what you are making; the chat is how you talk about it. Every buffer
--- has its own, which is kept while it is hidden.
local conversation = require("tandem.core.conversation")
local request = require("tandem.core.request")
local ask = require("tandem.surfaces.ask")
local changes = require("tandem.surfaces.changes")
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
- You can read the project's files when that helps. When the user asks for a change in another file, or to have it opened, use open_file and then edit_buffer. You cannot write files or run commands: your changes wait in the editor until the user saves them.
- The chat is narrow and short: answer first, in a few sentences, in Markdown without headings. Label code fences with their language.]]

-- chat = { doc, conversation, log, input, spinner, seen }
-- seen: the document as the agent was last shown it.
local MIN_HEIGHT, MAX_HEIGHT = 3, 24 -- of the log
local ROOM_NEEDED = 10

local chats = {} -- by buffer number of the document
local chat_key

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
  local doc = doc_window(chat)
  local room = height + (doc and vim.api.nvim_win_get_height(doc) or 0)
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

--- Take its windows away. The conversation stays, and goes on if the agent is working.
local function hide(chat)
  if chat.hiding then
    return
  end
  chat.hiding = true
  local doc = doc_window(chat)
  local here = vim.api.nvim_get_current_buf()
  if doc and (here == chat.log.bufnr or here == chat.input.bufnr) then
    vim.cmd.stopinsert()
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
  chat.spinner:set(nil)
  chat.conversation:release()
  chat.log:abandon()
  if vim.api.nvim_buf_is_valid(chat.input.bufnr) then
    vim.api.nvim_buf_delete(chat.input.bufnr, { force = true })
  end
end

local function say(chat, text)
  chat.log:sync()
  chat.conversation:say(text, function(words, version, earlier)
    local win = doc_window(chat)
    local cursor = win and vim.api.nvim_win_get_cursor(win) or { 1, 0 }
    local seen = not earlier and chat.seen or nil -- a new agent has seen nothing
    chat.seen = version
    return request.chat(words, version, seen, {
      line = cursor[1],
      column = cursor[2] + 1,
      top = win and vim.fn.line("w0", win) or 1,
      bottom = win and vim.fn.line("w$", win) or 1,
    }, earlier)
  end)
  draw(chat)
  chat.log:follow(true)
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

local function create(doc)
  local chat = { doc = doc }
  local function hide_soon()
    vim.schedule(function()
      if chats[doc] == chat then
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
        chat.seen = nil -- it may not have got that message
      end
      draw(chat)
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
      say(chat, text)
    end,
    on_leave = function()
      local win = doc_window(chat)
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
        if chats[doc] == chat and #vim.fn.win_findbuf(doc) == 0 then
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
local function show(chat)
  local doc = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_height(doc) < ROOM_NEEDED then
    vim.notify("this window is too small for a chat", vim.log.levels.WARN, { title = "tandem" })
    return false
  end
  highlights.set()
  local equalalways = vim.o.equalalways
  vim.o.equalalways = false -- or opening these would resize your other windows
  chat.input:open(doc) -- first, and then the log in between, as a small window cannot be split
  chat.log:open(hint(chat), { split = "below", win = doc, height = MIN_HEIGHT }, false)
  vim.wo[chat.log:window()][0].winfixheight = true
  vim.o.equalalways = equalalways
  draw(chat)
  grow(chat)
  chat.log:follow(chat.conversation.running)
  return true
end

--- From the document: open its chat, or go to it. From the chat: hide it.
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

--- Stop the agent in the chat the current buffer is part of. Returns how many stopped.
function M.stop()
  local chat = chat_of(vim.api.nvim_get_current_buf())
  if chat and chat.conversation.running then
    chat.conversation:stop()
    return 1
  end
  return 0
end

--- key: what toggle is mapped to, to name it in hints.
function M.setup(opts)
  chat_key = opts.key
  vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("tandem.chat", {}),
    pattern = "TandemAgent",
    callback = function()
      for _, chat in pairs(chats) do
        chat.log:set_hint(hint(chat))
      end
    end,
  })
end

return M
