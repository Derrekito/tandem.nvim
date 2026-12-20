--- The cursor box, driven by keystrokes in a separate nvim.
describe("compose", function()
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

  local function changed()
    return lua([[
      local ns = vim.api.nvim_get_namespaces()["tandem.changed"]
      return vim.tbl_map(function(m)
        return { m[2], m[4].end_row }
      end, vim.api.nvim_buf_get_extmarks(file, ns, 0, -1, { details = true }))
    ]])
  end

  local function leftovers()
    return lua("return #vim.api.nvim_buf_get_extmarks(file, -1, 0, -1, {})")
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

  it("applies an edit, highlights it, and undoes it in one step", function()
    ask('edit [{"start_line":1,"end_line":0,"text":"import heapq"},{"start_line":3,"end_line":3,"text":"def top(orders, n):"}]')
    wait_view("did it")
    assert.same({ "import heapq", "import json", "", "def top(orders, n):", "", "end" }, buffer())
    assert.same({ { 0, 1 }, { 3, 4 } }, changed())
    assert.equals("n", mode())
    keys("u")
    wait("vim.api.nvim_buf_line_count(file) == 5")
    assert.equals("def top(orders, n", buffer()[3])
    vim.wait(1000, function()
      return #changed() == 0
    end)
    assert.same({}, changed())
    assert.is_false(lua("return vim.bo[file].readonly"))
  end)

  it("keeps several edits by one task in one undo step", function()
    ask('each [{"start_line":1,"end_line":1,"text":"A"},{"start_line":5,"end_line":5,"text":"B"}]')
    wait_view("did it")
    assert.same({ "A", "", "def top(orders, n", "", "B" }, buffer())
    keys("u")
    wait("vim.api.nvim_buf_get_lines(file, 0, 1, false)[1] == 'import json'")
    assert.equals("end", buffer()[5])
  end)

  it("works while you are writing, without swallowing your typing", function()
    lua("gate = false")
    keys("A, m")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def top(orders, n, m'")
    ask('edit [{"start_line":1,"end_line":1,"text":"import heapq"}]')
    wait("vim.api.nvim_get_mode().mode == 'i'", "not back in insert mode")
    keys(", k")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def top(orders, n, m, k'")
    lua("gate = true")
    wait_view("did it")
    keys(")")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def top(orders, n, m, k)'")
    assert.equals("import heapq", buffer()[1])
    -- Undo takes back what you typed after, then the agent's edit, then the rest.
    keys("<Esc>u")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def top(orders, n, m, k'")
    assert.equals("import heapq", buffer()[1])
    keys("u")
    wait("vim.api.nvim_buf_get_lines(file, 0, 1, false)[1] == 'import json'")
    assert.equals("def top(orders, n, m, k", buffer()[3])
  end)

  it("puts the cursor back where it was", function()
    ask("why")
    wait_view("Enter step in")
    assert.same({ 3, 4 }, lua("return vim.api.nvim_win_get_cursor(0)"))
    keys("i<lt>")
    ask("again")
    wait("vim.api.nvim_get_mode().mode == 'i'")
    keys(">")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def <>top(orders, n'")
    keys("<C-g>")
    wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_mode().mode == 'i' and vim.api.nvim_get_current_buf() == file")
    keys("!")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'def <>!top(orders, n'")
  end)

  it("never overwrites lines you changed meanwhile", function()
    lua("gate = false")
    ask('edit [{"start_line":3,"end_line":3,"text":"theirs"}]')
    keys("ccmine<Esc>")
    wait("vim.api.nvim_buf_get_lines(file, 2, 3, false)[1] == 'mine'")
    lua("gate = true")
    wait_view("did it")
    assert.equals("mine", buffer()[3])
  end)

  it("tells the agent what you selected and what is unsaved", function()
    keys("ggVj")
    ask("what is this")
    wait_view("answer 1 to: what is this")
    local prompt = lua("return prompts[1]")
    assert.matches("^Request:\nwhat is this\n", prompt)
    assert.matches("Selected: lines 1%-2\n", prompt)
    assert.matches("version v1, 5 lines", prompt)
    assert.matches("3\tdef top%(orders, n", prompt)
    assert.is_true(lua("return opened.read_only and opened.ephemeral"))
  end)

  it("tells the agent about the warning you are looking at", function()
    lua([[
      vim.diagnostic.set(vim.api.nvim_create_namespace("lint"), file, {
        { lnum = 2, col = 0, message = "missing target", severity = 2, source = "checkmake", code = "minphony" },
        { lnum = 4, col = 0, message = "other", severity = 1 },
      })
    ]])
    ask("how do I deal with this warning")
    wait_view("answer 1")
    local prompt = lua("return prompts[1]")
    assert.matches("sees there:\n%- line 3, warn from checkmake %[minphony%]: missing target\n", prompt)
    assert.matches("elsewhere in the buffer:\n%- line 5, error: other\n", prompt)
  end)

  it("shows the answer under the code, not in the message area", function()
    ask("why")
    wait_view("Enter step in")
    assert.equals("3:│ answer 1 to: why\n3:╰ Ctrl-g reply · Enter step in", view())
    assert.equals("", view("spinner"))
    assert.same({}, lua("return notes"))
    assert.equals("", lua("return vim.fn.execute('messages')"))
    assert.equals("def top(orders, n", buffer()[3])
  end)

  it("continues the conversation on that line, and starts a new one elsewhere", function()
    ask("first")
    wait_view("Enter step in")
    ask("second")
    wait_view("answer 2 to: second")
    assert.equals(1, lua("return opens"))
    keys("gg")
    ask("elsewhere")
    wait_view("1:│ answer 1 to: elsewhere")
    wait_view("3:│ answer 2 to: second")
    assert.equals(2, lua("return opens"))
  end)

  it("opens the whole conversation, and replies from there", function()
    ask("first")
    wait_view("Enter step in")
    ask("second")
    wait_view("answer 2")
    wait_view("Enter step in")
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    assert.same(
      { "first", "answer 1 to: first", "", "second", "answer 2 to: second" },
      lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
    )
    ask("third")
    wait_view("answer 3 to: third")
  end)

  it("shows only the latest answer, and keeps everything said in a buffer", function()
    local function kept()
      return lua([[
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):match("^tandem://") then
            return vim.api.nvim_buf_get_lines(b, 0, -1, false)
          end
        end
      ]])
    end
    ask("first")
    wait_view("Enter step in")
    assert.same({ "### You", "", "first", "", "### Agent", "", "answer 1 to: first" }, kept())
    ask("hold")
    wait_view("thinking", "spinner")
    wait("not view():find('answer', 1, true)", "the old answer is still there")
    assert.equals("hold", kept()[11])
    assert.equals("answer 1 to: first", kept()[7])
    ask("second") -- goes to the agent at once
    wait_view("Enter step in")
    assert.equals("3:│ steered: second\n3:╰ Ctrl-g reply · Enter step in", view())
    assert.same({
      "### You", "", "first", "", "### Agent", "", "answer 1 to: first", "",
      "### You", "", "hold", "second", "", "### Agent", "", "steered: second",
    }, kept())
    assert.equals(1, lua("return #vim.api.nvim_list_wins()"))
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    assert.equals("steered: second", lua("return vim.api.nvim_get_current_line()"))
    keys("k")
    wait("vim.api.nvim_get_current_line() == 'second'")
    keys("<C-t>") -- go on in the chat
    wait("vim.bo.filetype == 'tandem_input' and vim.api.nvim_get_mode().mode == 'i'")
    keys("third<CR>")
    wait("view_log():find('thinking', 1, true) == nil")
    vim.wait(5000, function()
      return kept()[#kept()] == "answer 3 to: third"
    end, 5)
    assert.equals("", view())
    assert.equals("answer 1 to: first", kept()[7])
    assert.equals("answer 3 to: third", kept()[#kept()])
    keys("<Esc><Esc>:q<CR>") -- closing it puts the answer back under the code
    wait("#vim.api.nvim_list_wins() == 1 and vim.api.nvim_get_current_buf() == file")
    wait_view("answer 3 to: third")
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    keys(":q<CR>")
    wait("view() == ''")
    assert.equals(vim.NIL, kept())
  end)

  it("adds to a request that is still running", function()
    ask("hold")
    wait_view("thinking", "spinner")
    ask("also this")
    wait_view("steered: also this")
    assert.equals(1, lua("return opens"))
  end)

  it("lets idle agents go, and tells a new one what was said", function()
    for line = 1, 5 do
      keys(line .. "G")
      ask("q" .. line)
      wait_view(("%d:│ answer 1 to: q%d"):format(line, line))
    end
    wait("closed == 2")
    keys("1G")
    ask("again")
    wait_view("1:│ answer 1 to: again")
    local prompt = lua("return prompts[6]")
    assert.matches("Earlier in this conversation:\nUser: q1\nYou: answer 1 to: q1\n", prompt)
  end)

  it("shows a crash on the line and recovers when asked again", function()
    ask("die")
    wait_view("boom")
    ask("hello")
    wait_view("to: hello")
    assert.same({}, lua("return notes"))
  end)

  it("borrows Enter only on the answered line", function()
    lua([[
      hits = {}
      vim.keymap.set("n", "<Esc>", function() table.insert(hits, "global esc") end)
      vim.keymap.set("n", "<CR>", function() table.insert(hits, "buffer cr") end, { buffer = file })
    ]])
    ask("why")
    wait_view("Enter step in")
    keys("gg<Esc><CR>")
    wait("#hits == 2")
    assert.same({ "global esc", "buffer cr" }, lua("return hits"))
    keys("3G<Esc>")
    wait("#hits == 3")
    assert.matches("answer 1 to: why", view())
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    keys(":q<CR>")
    wait("view() == ''")
    keys("<CR>")
    wait("#hits == 4")
  end)

  it("keeps the answer when you leave it, and removes it with :q", function()
    ask("why")
    wait_view("Enter step in")
    for _, way in ipairs({ "<Esc>", "q", "<C-w>c", "<C-w>p", ":qa<CR><Esc>" }) do
      keys("<CR>")
      wait("vim.bo.filetype == 'tandem_reply'", way)
      keys(way)
      wait("vim.api.nvim_get_current_buf() == file and #vim.api.nvim_list_wins() == 1", way)
      vim.wait(30)
      assert.matches("answer 1 to: why", view(), way)
    end
    keys("<Esc><Esc>")
    assert.matches("answer 1 to: why", view())
    assert.equals(vim.NIL, lua("return closed"))

    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    keys(":q<CR>")
    wait("view() == ''", ":q did not remove it")
    wait("vim.api.nvim_get_current_buf() == file")
    assert.equals(0, leftovers())
    assert.equals(1, lua("return closed"))
  end)

  it("never writes the answer to the file", function()
    local path = vim.fn.tempname() .. ".py"
    lua("vim.cmd.file(...)", path)
    ask("why")
    wait_view("Enter step in")
    lua("vim.cmd('silent write!')")
    assert.same(buffer(), vim.fn.readfile(path))
  end)

  it("keeps a long answer readable", function()
    lua("vim.o.lines = 20")
    ask("x" .. (" word"):rep(300))
    wait_view("more lines")
    wait_view("Enter step in")
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
  end)

  it("steps into the answer exactly where it is shown, and out again", function()
    lua([[
      vim.o.columns, vim.o.lines, vim.o.termguicolors = 80, 24, true
      vim.api.nvim_set_hl(0, "@keyword", { fg = "#ff0000" }) -- what @keyword.lua falls back to
    ]])
    local function screen()
      return lua([[
        vim.cmd.redraw()
        local out = {}
        for row = 1, vim.o.lines - 2 do
          local line = ""
          for col = 1, vim.o.columns do line = line .. vim.fn.screenstring(row, col) end
          out[row] = line:gsub("%s+$", "")
        end
        return out
      ]])
    end
    lua("reply_with = ...", "Use **this**:\n\n```lua\nlocal x = 1\n\treturn x\n```\n- one `two`")
    ask("how")
    wait_view("Enter step in")
    local before = screen()
    assert.same({
      "def top(orders, n",
      "│ Use this:",
      "│",
      "│   local x = 1",
      "│         return x",
      "│ • one two",
    }, vim.list_slice(before, 3, 8))

    keys("j") -- moving on passes it by
    wait("vim.api.nvim_win_get_cursor(0)[1] == 4")
    keys("k<CR>")
    wait("vim.bo.filetype == 'tandem_reply'")
    local inside = screen()
    assert.same(vim.list_slice(before, 1, 8), vim.list_slice(inside, 1, 8))
    assert.matches("^╰ c copy code", inside[9])

    local word, code, prose = unpack(lua("return { vim.fn.screenattr(6, 5), vim.fn.screenattr(6, 50), vim.fn.screenattr(4, 50) }"))
    assert.are_not.equal(word, code, "code has no colour")
    assert.are_not.equal(code, prose, "code has no background")

    lua([[vim.fn.setreg("a", "old", "u")]]) -- what p puts is in another register
    keys("c")
    wait("vim.fn.getreg('\"') == 'local x = 1\\n\\treturn x\\n'", "code not copied")
    lua([[ -- a stand-in for the system clipboard, used by p with this setting
      local board = {}
      vim.g.clipboard = {
        name = "test",
        copy = { ["+"] = function(l, t) board = { l, t } end, ["*"] = function() end },
        paste = { ["+"] = function() return board end, ["*"] = function() return {} end },
      }
      vim.o.clipboard = "unnamedplus"
    ]])
    keys("c")
    wait("vim.fn.getreg('+') == 'local x = 1\\n\\treturn x\\n'", "code not on the clipboard")
    lua("vim.o.clipboard = ''")
    keys("yy")
    wait("vim.fn.getreg('\"') == 'Use this:\\n'", "line not copied")
    keys("<Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    assert.same({ 3, 4 }, lua("return vim.api.nvim_win_get_cursor(0)"))
    assert.same(before, screen())
  end)

  describe("in a split", function()
    local function text()
      return lua("return vim.api.nvim_buf_get_lines(doc, 0, -1, false)")
    end

    local function wait_text(wanted)
      wait(("table.concat(vim.api.nvim_buf_get_lines(doc, 0, -1, false), '\\n'):find(%q, 1, true) ~= nil"):format(wanted))
      wait("view('spinner') == ''")
      assert.equals("", view()) -- not under the code as well
    end

    local function open_split()
      keys("<CR>")
      wait("vim.bo.filetype == 'tandem_reply'")
      keys("s")
      wait("vim.bo.filetype == 'markdown'")
      lua("doc = vim.api.nvim_get_current_buf()")
    end

    local function ask_in_split(request)
      keys("<C-g>")
      wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
      keys(request .. "<CR>")
      wait("vim.api.nvim_get_current_buf() == doc")
    end

    before_each(function()
      ask("first")
      wait_view("Enter step in")
      ask("second")
      wait_view("answer 2")
      wait_view("Enter step in")
      open_split()
    end)

    it("shows the conversation and stays in step with it", function()
      assert.same({
        "### You", "", "first", "", "### Agent", "", "answer 1 to: first", "",
        "### You", "", "second", "", "### Agent", "", "answer 2 to: second",
      }, text())
      assert.equals(9, lua("return vim.api.nvim_win_get_cursor(0)[1]"))
      ask_in_split("third")
      wait_text("answer 3 to: third")
      assert.equals("answer 3 to: third", text()[23])
      assert.equals(17, lua("return vim.api.nvim_win_get_cursor(0)[1]"))
      assert.equals(1, lua("return opens"))
      assert.is_false(lua("return vim.bo[doc].modified and vim.bo[doc].buftype == ''"))

      keys("u") -- one exchange is one undo
      wait("vim.api.nvim_buf_line_count(doc) == 15")
      wait_text("answer 2 to: second")
      keys("<C-w>p")
      wait("vim.api.nvim_get_current_buf() == file")
      ask("from the code")
      wait_text("to: from the code")
      assert.matches("to: from the code", text()[23])
    end)

    it("makes the agent forget what you delete", function()
      keys("gg8dd")
      wait("vim.api.nvim_buf_line_count(doc) == 7")
      ask_in_split("third")
      wait_text("answer 1 to: third") -- a new agent
      local prompt = lua("return prompts[3]")
      assert.matches("Earlier in this conversation:\nUser: second\nYou: answer 2 to: second\n\n", prompt)
      assert.is_nil(prompt:find("first", 1, true))
      assert.equals(2, lua("return opens"))
    end)

    it("keeps the agent when an edit is undone", function()
      keys("gg8dd")
      wait("vim.api.nvim_buf_line_count(doc) == 7")
      keys("u")
      wait("vim.api.nvim_buf_line_count(doc) == 15")
      ask_in_split("third")
      wait_text("answer 3 to: third")
      assert.equals(1, lua("return opens"))
    end)

    it("can be emptied to start over", function()
      keys("ggdG")
      wait("vim.api.nvim_buf_line_count(doc) == 1")
      ask_in_split("anew")
      wait_text("answer 1 to: anew")
      assert.is_nil(lua("return prompts[3]"):find("Earlier", 1, true))
      assert.same({ "### You", "", "anew", "" }, vim.list_slice(text(), 1, 4))
    end)

    it("cannot be edited while an answer is coming, which can be stopped from there", function()
      ask_in_split("hold")
      wait("not vim.bo[doc].modifiable")
      wait("require('tandem').stop() == 1")
      wait("vim.bo[doc].modifiable")
      wait("view_log():find('stopped', 1, true) ~= nil")
    end)

    it("shows the answer in one place at a time", function()
      assert.equals("", view())
      keys("<C-w>p")
      wait("vim.api.nvim_get_current_buf() == file")
      keys("<CR>") -- to where it is
      wait("vim.api.nvim_get_current_buf() == doc")
      ask_in_split("third")
      wait_text("answer 3 to: third")
      keys(":q<CR>")
      wait("vim.api.nvim_get_current_buf() == file")
      wait_view("answer 3 to: third")
      assert.equals(vim.NIL, lua("return closed"))
      open_split()
      wait("view() == ''")
      assert.equals(23, #text())
      keys(":q<CR>")
      wait("vim.api.nvim_get_current_buf() == file")
      wait_view("Enter step in")
      keys("<CR>")
      wait("vim.bo.filetype == 'tandem_reply'")
      keys(":q<CR>")
      wait("closed == 1")
      assert.equals(0, leftovers())
    end)
  end)

  it("uses the room there is, whatever scrolloff says", function()
    lua("vim.o.lines = 30; vim.o.columns = 80; vim.o.scrolloff = 999")
    ask("x" .. (" word"):rep(60)) -- 5 lines asked, 5 answered
    wait_view("Enter step in")
    assert.is_nil(view():find("more lines"))
  end)

  it("leaves the cursor where it is near the end of a file", function()
    lua("vim.o.lines = 30; vim.o.columns = 80")
    lua("vim.api.nvim_buf_set_lines(file, 0, -1, false, vim.split(('line\\n'):rep(119) .. 'line', '\\n'))")
    for _, scrolloff in ipairs({ 0, 5, 999 }) do
      lua("vim.o.scrolloff = ...", scrolloff)
      for _, line in ipairs({ 120, 118, 110 }) do
        keys(line .. "G03l")
        ask("x" .. (" word"):rep(60))
        wait_view(line .. ":│ answer")
        wait_view("Enter step in")
        lua("vim.cmd.redraw()")
        local where = ("line %d, scrolloff %d"):format(line, scrolloff)
        assert.same({ line, 3 }, lua("return vim.api.nvim_win_get_cursor(0)"), where)
        local below = lua("return vim.api.nvim_win_get_height(0) - vim.fn.winline()")
        assert.is_true(below >= 6, where .. ": the answer is off screen")
        keys("<CR>")
        wait("vim.bo.filetype == 'tandem_reply'")
        keys(":q<CR>")
        wait("vim.api.nvim_get_current_buf() == file and view() == ''")
        assert.same({ line, 3 }, lua("return vim.api.nvim_win_get_cursor(0)"), where .. ", after stepping in")
      end
    end
  end)

  it("keeps a thread on lines it added above, and after undo", function()
    ask('edit [{"start_line":3,"end_line":3,"text":"@cached\\ndef top(orders, n):"}]')
    wait_view("did it")
    keys("3G")
    ask("now what")
    wait_view("answer 2 to: now what")
    assert.equals(1, lua("return opens"))
    keys("1Gu")
    wait("vim.api.nvim_buf_line_count(file) == 5")
    keys("<CR>")
    wait("vim.bo.filetype == 'tandem_reply'", "Enter did not open the thread")
  end)

  it("shows the answer below what it added", function()
    ask('edit [{"start_line":3,"end_line":3,"text":"a = 1\\n\\ndef top(orders, n):\\n  pass"}]')
    wait_view("6:│ did it")
  end)

  it("survives closing the buffer it answered in", function()
    ask("why")
    wait_view("Enter step in")
    lua("vim.cmd('bwipeout!')")
    wait("closed == 1")
    assert.equals(2, lua("return 1 + 1"))
  end)

  it("switches models, also within a conversation", function()
    lua([[vim.ui.select = function(items, opts, choose)
      offered = vim.tbl_map(opts.format_item, items)
      choose(items[2])
    end]])
    keys("<C-g>")
    wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
    wait("vim.inspect(vim.api.nvim_win_get_config(0).title):find('At the cursor · scripted · fake/small', 1, true)")
    keys("first<CR>")
    wait_view("Enter step in")
    keys("<C-y>")
    wait("#notes == 1")
    assert.same({ "● fake/small  (Small)", "  fake/big  (Big)" }, lua("return offered"))
    ask("second")
    wait_view("to: second")
    assert.equals("fake/big", lua("return opened.model"))
    assert.matches("User: first\nYou: answer 1 to: first", lua("return prompts[2]"))
  end)

  it("forgets the thread when the buffer goes away", function()
    ask("why")
    wait_view("Enter step in")
    lua("vim.cmd('enew | bwipeout! ' .. file)")
    wait("closed == 1")
  end)

  it("takes several lines", function()
    keys("<C-g>")
    wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
    keys("one<C-j>two")
    wait("vim.api.nvim_win_get_height(0) == 2")
    keys("<CR>")
    wait("#prompts == 1")
    assert.matches("^Request:\none\ntwo\n\nBuffer", lua("return prompts[1]"))
  end)

  it("closes without asking anything", function()
    for _, way in ipairs({ "<Esc><Esc>", "<CR>", "<Esc>q", "<Esc>:wincmd p<CR>" }) do
      lua("closed = 0")
      keys("<C-g>")
      wait("vim.bo.filetype == 'tandem_prompt' and vim.api.nvim_get_mode().mode == 'i'")
      keys(way)
      wait("vim.api.nvim_get_current_buf() == file and closed == 1", way)
      assert.equals(1, lua("return #vim.api.nvim_list_wins()"))
      assert.equals(0, leftovers())
    end
    assert.same({}, lua("return prompts"))
  end)

  it("animates while working, and stops", function()
    ask("hold")
    wait_view("thinking", "spinner")
    local frame = view("spinner")
    vim.wait(2000, function()
      return view("spinner") ~= frame
    end, 5)
    assert.are_not.equal(frame, view("spinner"))
    assert.matches("^3:  .+ thinking$", view("spinner"))
    assert.equals(1, lua("return require('tandem').stop()"))
    wait("view('spinner') == '' and view() == ''")
    assert.equals(0, leftovers())
    assert.equals(0, lua("return require('tandem').stop()"))
  end)

  describe("in other files", function()
    local folder

    local function other(name, line, text)
      vim.fn.writefile({ "1", "2", "3", "4", "5" }, folder .. "/" .. name)
      local path = folder .. "/" .. name
      ask(('other ["%s",{"start_line":%d,"end_line":%d,"text":"%s"}]'):format(path, line, line, text))
      wait(("vim.fn.bufnr('%s') ~= -1 and vim.bo[vim.fn.bufnr('%s')].modified"):format(path, path))
      wait_view("did it")
      return path
    end

    local function at()
      return lua("return { vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.api.nvim_win_get_cursor(0)[1] }")
    end

    before_each(function()
      folder = vim.fs.dirname(lua("return vim.api.nvim_buf_get_name(file)"))
    end)

    it("changes them in the background, and the key goes there and back", function()
      local before = buffer()
      other("b.txt", 4, "FOUR")
      assert.same(before, buffer())
      assert.same({ 3, 4 }, lua("return vim.api.nvim_win_get_cursor(0)"))
      assert.matches("^opened .*b%.txt · Ctrl%-b goes there and back$", lua("return notes[1]"))
      keys("<C-b>")
      wait("vim.api.nvim_get_current_buf() ~= file")
      assert.same({ "b.txt", 4 }, at())
      keys("gg<C-b>")
      wait("vim.api.nvim_get_current_buf() == file")
      assert.equals(3, at()[2])
      keys("<C-o>")
      wait("vim.api.nvim_get_current_buf() ~= file")
      assert.same({ "b.txt", 1 }, at()) -- where you left it, not where the agent was
      keys("u")
      wait("not vim.bo.modified")
    end)

    it("goes to the change however you get there", function()
      local path = other("b.txt", 5, "FIVE")
      lua("vim.cmd.buffer(...)", path)
      assert.same({ "b.txt", 5 }, at())
    end)

    it("lets you pick once there are several", function()
      other("b.txt", 1, "B")
      other("c.txt", 1, "C")
      lua("vim.ui.select = function(items, opts, choose) shown = vim.tbl_map(opts.format_item, items) choose(items[#items]) end")
      keys("<C-b>")
      wait("shown ~= nil and vim.api.nvim_get_current_buf() ~= file")
      assert.equals(2, #lua("return shown"))
      assert.matches("%[%+%]$", lua("return shown[1]"))
    end)

    it("bookmarks where you were and what it opened, in harpoon if there is one", function()
      lua([[
        added = {}
        local list = { add = function()
          table.insert(added, vim.fs.basename(vim.api.nvim_buf_get_name(0)) .. ":" .. vim.api.nvim_win_get_cursor(0)[1])
        end }
        package.loaded.harpoon = { list = function() return list end }
      ]])
      other("b.txt", 1, "B")
      local name = vim.fs.basename(lua("return vim.api.nvim_buf_get_name(file)"))
      assert.same({ name .. ":3", "b.txt:1" }, lua("return added"))
    end)
  end)

  describe("the chat key in a conversation", function()
    local TYPING = "vim.bo.filetype == 'tandem_input' and vim.api.nvim_get_mode().mode == 'i'"

    local function windows()
      return lua("return #vim.api.nvim_tabpage_list_wins(0)")
    end

    local function log()
      return lua([[
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):match("^tandem://") then
            return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
          end
        end
      ]])
    end

    before_each(function()
      ask("first")
      wait_view("Enter step in")
      keys("<CR>")
      wait("vim.bo.filetype == 'tandem_reply'")
    end)

    it("gives its split a place to type, and takes it away", function()
      keys("s")
      wait("vim.bo.filetype == 'markdown'")
      local buffers = lua("return #vim.fn.getbufinfo({ buflisted = 1 })")
      keys("<C-t>")
      wait(TYPING)
      assert.equals(3, windows())
      assert.equals(buffers, lua("return #vim.fn.getbufinfo({ buflisted = 1 })")) -- no new page
      keys("second<CR>")
      vim.wait(5000, function()
        return log():find("answer 2 to: second", 1, true) ~= nil
      end, 5)
      assert.matches("answer 1 to: first.*answer 2 to: second", log())
      assert.equals(1, lua("return opens"))
      wait(TYPING)
      keys("<C-g>") -- already where you type
      keys("x<C-t>")
      wait("vim.bo.filetype == 'markdown' and vim.api.nvim_get_mode().mode == 'n'")
      assert.equals(2, windows())
      keys("<C-t>")
      wait(TYPING)
      assert.equals("x", lua("return vim.api.nvim_get_current_line()"))
      keys("<Esc><Esc>:q<CR>")
      wait("#vim.api.nvim_tabpage_list_wins(0) == 1 and vim.api.nvim_get_current_buf() == file")
    end)

    it("works from inside the answer too", function()
      keys("<C-t>")
      wait(TYPING)
      assert.equals(3, windows())
    end)
  end)
end)
