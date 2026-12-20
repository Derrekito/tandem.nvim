--- The docked chat, driven by keystrokes in a separate nvim.
describe("chat", function()
  local child

  local function lua(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end

  local function keys(text)
    vim.rpcrequest(child, "nvim_input", text)
  end

  local function wait(code, message)
    local ok = vim.wait(5000, function()
      return lua("return " .. code)
    end, 5)
    assert(ok, (message or code) .. "; notes: " .. vim.inspect(lua("return notes")))
  end

  local function buffer()
    return lua("return vim.api.nvim_buf_get_lines(file, 0, -1, false)")
  end

  local function mode()
    return vim.rpcrequest(child, "nvim_get_mode").mode
  end

  local function ask(request)
    keys("<C-g>")
    wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
    keys(request .. "<CR>")
    wait("vim.api.nvim_get_current_buf() == file")
  end

  local function view(kind)
    return lua("return view(...)", kind)
  end

  local function wait_view(text, kind)
    vim.wait(5000, function()
      return view(kind):find(text, 1, true) ~= nil
    end, 5)
    assert.matches(vim.pesc(text), view(kind))
  end

  before_each(function()
    child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
    lua([[
      dofile("tests/support/scripted_child.lua")
      vim.cmd.edit(vim.fn.tempname() .. ".py")
      file = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(file, 0, -1, false, { "import json", "", "def top(orders, n", "", "end" })
      vim.api.nvim_win_set_cursor(0, { 3, 4 })
    ]])
  end)

  after_each(function()
    vim.fn.jobstop(child)
  end)


  local function log()
    return lua([[
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(b):match("^tandem://") then
          return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
        end
      end
      return ""
    ]])
  end

  local function wait_log(text)
    vim.wait(5000, function()
      return log():find(text, 1, true) ~= nil
    end, 5)
    assert.matches(vim.pesc(text), log())
  end

  local function windows()
    return lua("return #vim.api.nvim_tabpage_list_wins(0)")
  end

  local TYPING = "vim.bo.filetype == 'tandem_input' and vim.api.nvim_get_mode().mode == 'i'"

  local function open_chat()
    keys("<C-t>")
    wait(TYPING)
  end

  local function say(text)
    keys(text .. "<CR>")
    wait("prompts[#prompts] and prompts[#prompts]:find(" .. vim.inspect(text) .. ", 1, true) ~= nil")
  end

  local function settled()
    wait("(function() for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.api.nvim_buf_get_name(b):match('^tandem://') then return vim.bo[b].modifiable end end end)()")
  end

  it("chats below the buffer, and stays ready for the next message", function()
    open_chat()
    assert.equals(3, windows())
    say("is this right?")
    wait_log("answer 1 to: is this right?")
    say("and now?")
    wait_log("answer 2 to: and now?")
    wait(TYPING)
    assert.equals(1, lua("return opens"))
    assert.same({ "import json", "", "def top(orders, n", "", "end" }, buffer())
  end)

  it("shows the document once, then only what changed", function()
    open_chat()
    say("one")
    wait_log("answer 1")
    settled()
    assert.matches("Lines 1%-5:\n1\timport json\n", lua("return prompts[1]"))
    assert.matches("Cursor: line 3, column 5%. On screen: lines 1%-5", lua("return prompts[1]"))
    say("two")
    wait_log("answer 2")
    settled()
    assert.matches("It has not changed since version v1%.", lua("return prompts[2]"))
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    keys("ggdd")
    wait("vim.api.nvim_buf_line_count(file) == 4")
    open_chat()
    say("three")
    wait_log("answer 3")
    local prompt = lua("return prompts[3]")
    assert.matches("Changed since version v2", prompt)
    assert.matches("\n%-import json\n", prompt)
    assert.is_nil(prompt:find("Lines 1-", 1, true))
  end)

  it("edits the document, one undo step for each message", function()
    open_chat()
    say('edit [{"start_line":1,"end_line":1,"text":"first"}]')
    wait("vim.api.nvim_buf_get_lines(file, 0, 1, false)[1] == 'first'")
    settled()
    say('edit [{"start_line":2,"end_line":2,"text":"second"}]')
    wait("vim.api.nvim_buf_get_lines(file, 1, 2, false)[1] == 'second'")
    settled()
    wait(TYPING)
    keys("<Esc><Esc>u")
    wait("vim.api.nvim_buf_get_lines(file, 1, 2, false)[1] == ''")
    assert.equals("first", buffer()[1])
  end)

  it("hides and comes back with the conversation and what you were typing", function()
    open_chat()
    say("one")
    wait_log("answer 1")
    keys("half a thou")
    keys("<C-t>")
    wait("vim.api.nvim_get_current_buf() == file and vim.api.nvim_get_mode().mode == 'n'")
    assert.equals(1, windows())
    assert.equals(vim.NIL, lua("return closed"))
    open_chat()
    assert.equals(3, windows())
    say("ght")
    wait_log("half a thought")
    assert.equals(1, lua("return opens"))
  end)

  it("starts small and grows with the conversation, leaving room for the document", function()
    lua("vim.o.lines = 40")
    open_chat()
    local function heights()
      return lua([[
        local out = {}
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          out[vim.bo[vim.api.nvim_win_get_buf(w)].filetype] = vim.api.nvim_win_get_height(w)
        end
        return out
      ]])
    end
    assert.equals(3, heights().markdown)
    say("one")
    wait_log("answer 1")
    settled()
    assert.equals(8, heights().markdown)
    lua("reply_with = ('line\\n'):rep(80)")
    say("two")
    wait_log("line")
    settled()
    assert.is_true(heights().markdown > 12 and heights().markdown < 20, vim.inspect(heights()))
    assert.equals(1, heights().tandem_input)
  end)

  it("goes to the chat from the document, and back", function()
    open_chat()
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    assert.equals(3, windows())
    open_chat()
    assert.equals(3, windows())
    keys("<Esc><C-w>k")
    wait("vim.bo.filetype == 'markdown'")
    keys("<C-g>") -- the compose key
    wait(TYPING)
  end)

  it("forgets what you delete in the log", function()
    open_chat()
    say("secret")
    wait_log("answer 1")
    settled()
    keys("<Esc><C-w>k")
    wait("vim.bo.filetype == 'markdown'")
    keys("ggdG<C-g>")
    wait(TYPING)
    say("fresh")
    wait_log("answer 1 to: fresh")
    local prompt = lua("return prompts[2]")
    assert.is_nil(prompt:find("secret", 1, true))
    assert.matches("Lines 1%-5:", prompt) -- the new agent gets the whole document
    assert.equals(2, lua("return opens"))
  end)

  it("adds to a running message, and can be stopped", function()
    open_chat()
    say("hold")
    keys("half<C-s>") -- while typing, which it leaves alone
    settled()
    wait(TYPING)
    assert.equals("half", lua("return vim.api.nvim_get_current_line()"))
    keys("<C-u>")
    say("hold")
    keys("more<CR>")
    wait_log("steered: more")
  end)

  it("shows a newly chosen model at once, and lets you type on", function()
    lua("vim.ui.select = function(items, _, choose) choose(items[2]) end")
    open_chat()
    keys("half<C-y>")
    wait([[(function()
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.wo[w].winbar:find("fake/big", 1, true) then return true end
      end
    end)()]])
    wait(TYPING)
    keys(" more")
    wait("vim.api.nvim_get_current_line() == 'half more'")
  end)

  it("switches harness, and carries the conversation over", function()
    lua([[vim.ui.select = function(items, _, choose)
      offered = items
      choose("plain")
    end]])
    open_chat()
    say("one")
    wait_log("answer 1")
    settled()
    keys("<C-x>")
    wait([[(function()
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.wo[w].winbar:find(" plain ·", 1, true) then return true end
      end
    end)()]])
    assert.equals("scripted", lua("return offered[1]"))
    wait(TYPING)
    say("two")
    wait_log("answer 1 to: two")
    assert.matches("User: one\nYou: answer 1 to: one", lua("return prompts[2]"))
    assert.equals(2, lua("return opens"))
  end)

  it("says it afterwards if the agent cannot take it in while working", function()
    lua("require('tandem').harness('plain')")
    open_chat()
    say("hold")
    keys("then this<CR>and that<CR>")
    wait("view_log():find('your message is next', 1, true) ~= nil")
    assert.equals(1, lua("return #prompts"))
    keys("<C-s>")
    wait_log("answer 2 to: then this")
    assert.matches("^Request:\nthen this\nand that\n", lua("return prompts[2]"))
  end)

  it("starts a page when there is nothing to chat about", function()
    lua("vim.cmd.enew() vim.bo.buftype = 'nofile'")
    open_chat()
    say("plan")
    wait_log("answer 1 to: plan")
    assert.matches("Document: %[unnamed%] %(markdown%)", lua("return prompts[1]"))
  end)

  it("leaves :q to be about the document", function()
    open_chat()
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    local ok, err = pcall(lua, "vim.cmd.quit()") -- it has unsaved changes
    assert.is_false(ok)
    assert.matches("E37", err)
    assert.equals(1, windows())
    open_chat()
    say("still here")
    wait_log("still here")
  end)

  it("goes when the document is closed or deleted", function()
    lua("vim.cmd.vnew() other = vim.api.nvim_get_current_buf() vim.cmd.wincmd('p')")
    open_chat()
    say("one")
    wait_log("answer 1")
    settled()
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    lua("vim.cmd.close()")
    wait("#vim.api.nvim_tabpage_list_wins(0) == 1 and vim.api.nvim_get_current_buf() == other")
    assert.equals(vim.NIL, lua("return closed"))
    lua("vim.api.nvim_buf_delete(file, { force = true })")
    wait("closed == 1")
    assert.equals("", log())
  end)

  it("says so when there is no room", function()
    lua("vim.o.lines = 24 vim.cmd('split | split | split')")
    keys("<C-t>")
    wait("notes[1] == 'this window is too small for a chat'")
    assert.equals(4, windows())
  end)

  it("hides as a whole when one of its windows is closed", function()
    open_chat()
    keys("<Esc>:q<CR>")
    wait("#vim.api.nvim_tabpage_list_wins(0) == 1 and vim.api.nvim_get_current_buf() == file")
  end)
end)
