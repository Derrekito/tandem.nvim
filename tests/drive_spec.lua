--- The agent taking you around from the chat, driven by keystrokes in a separate nvim.
describe("drive", function()
  local child, root

  local function lua(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end

  local function keys(text)
    vim.rpcrequest(child, "nvim_input", text)
  end

  local function wait(code)
    local ok = vim.wait(5000, function()
      return lua("return " .. code)
    end, 5)
    assert(ok, ("%s; results: %s; notes: %s"):format(code, vim.inspect(lua("return results")), vim.inspect(lua("return notes"))))
  end

  local TYPING = "vim.bo.filetype == 'tandem_input' and vim.api.nvim_get_mode().mode == 'i'"

  local function settled()
    wait("(function() for _, b in ipairs(vim.api.nvim_list_bufs()) do if vim.api.nvim_buf_get_name(b):match('^tandem://') then return vim.bo[b].modifiable end end end)()")
  end

  --- Send a message once the agent is idle, and wait until it has answered.
  local function say(text)
    local before = lua("return #prompts")
    keys((text:gsub("<", "<lt>")) .. "<CR>")
    wait("#prompts > " .. before)
    settled()
  end

  --- Have the agent use a tool. Returns what it was told.
  local function use(name, args)
    say("use " .. vim.json.encode({ name, args or vim.empty_dict() }))
    wait("results and #results == 1")
    return lua("return results[1]")
  end

  --- The files on screen in this tab, left to right and top to bottom, with the cursor line.
  local function files()
    return lua([[
      local out = {}
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local b = vim.api.nvim_win_get_buf(w)
        if vim.bo[b].buftype == "" then
          out[#out + 1] = vim.fs.basename(vim.api.nvim_buf_get_name(b)) .. ":" .. vim.api.nvim_win_get_cursor(w)[1]
        end
      end
      return out
    ]])
  end

  local function windows()
    return lua("return #vim.api.nvim_tabpage_list_wins(0)")
  end

  --- The command that waits for an answer, as shown, or nil.
  local function asked()
    local shown = lua([[
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        local config = vim.api.nvim_win_get_config(w)
        if config.relative ~= "" and config.title then
          return config.title[1][1] .. table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
        end
      end
    ]])
    return shown ~= vim.NIL and shown or nil
  end

  local function wait_asked()
    vim.wait(5000, function()
      return asked() ~= nil
    end, 5)
    return assert(asked(), "nothing was asked")
  end

  local function last_prompt()
    return lua("return prompts[#prompts]")
  end

  before_each(function()
    root = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. ("/drive%d"):format(vim.uv.hrtime())
    vim.fn.mkdir(root .. "/.git", "p")
    local numbered = {}
    for i = 1, 60 do
      numbered[i] = "line " .. i
    end
    for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do
      vim.fn.writefile(numbered, root .. "/" .. name)
    end
    child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
    lua([[
      dofile("tests/support/scripted_child.lua")
      vim.o.lines, vim.o.columns = 50, 160
      vim.fn.chdir(...)
      vim.cmd.edit("a.txt")
      file = vim.api.nvim_get_current_buf()
    ]], root)
    keys("<C-t>")
    wait(TYPING)
  end)

  after_each(function()
    vim.fn.jobstop(child)
    vim.fn.delete(root, "rf")
  end)

  it("shows a place in the window you are in, and the chat stays", function()
    assert.matches("now has b.txt in window %d+, at line 30", use("show_place", { path = "b.txt", start_line = 30, end_line = 32 }))
    assert.same({ "b.txt:30" }, files())
    assert.equals(3, windows())
    wait(TYPING)
    local lit = lua("return #vim.api.nvim_buf_get_extmarks(vim.fn.bufnr('b.txt'), vim.api.nvim_get_namespaces()['tandem.shown'], 0, -1, {})")
    assert.equals(3, lit)
    assert.matches("now has a.txt", use("go_back"))
    assert.same({ "a.txt:1" }, files())
    assert.matches("nothing to go back", use("go_back"))
  end)

  it("opens splits, closes them, and goes back", function()
    use("show_place", { path = "b.txt", start_line = 5, where = "vertical" })
    assert.same({ "a.txt:1", "b.txt:5" }, files())
    local side = lua("return vim.fn.win_screenpos(vim.fn.bufwinid('b.txt'))[2] > vim.fn.win_screenpos(vim.fn.bufwinid('a.txt'))[2]")
    assert.is_true(side)
    use("show_place", { path = "c.txt", start_line = 7, where = "horizontal" })
    assert.same({ "a.txt:1", "b.txt:5", "c.txt:7" }, files())
    wait(TYPING)
    use("go_back")
    assert.same({ "a.txt:1", "b.txt:5" }, files())
    assert.equals("Closed.", use("close_window", { window = lua("return vim.fn.bufwinid('b.txt')") }))
    assert.same({ "a.txt:1" }, files())
    assert.matches("only window", use("close_window", { window = lua("return vim.fn.bufwinid('a.txt')") }))
    assert.matches("this chat", use("close_window", { window = lua("return vim.api.nvim_get_current_win()") }))
    wait(TYPING)
  end)

  it("takes the chat along when the window above it closes, and to another tab", function()
    use("show_place", { path = "b.txt", where = "vertical" })
    use("close_window", { window = lua("return vim.fn.bufwinid('a.txt')") })
    assert.same({ "b.txt:1" }, files())
    assert.equals(3, windows())
    wait(TYPING)
    lua("gate_use = true")
    keys("use " .. vim.json.encode({ "show_place", { path = "c.txt", start_line = 9, where = "tab" } }) .. "<CR>half")
    wait("vim.api.nvim_get_current_line() == 'half'")
    lua("gate_use = false")
    wait("#vim.api.nvim_list_tabpages() == 2")
    settled()
    wait(TYPING)
    keys(" more")
    wait("vim.api.nvim_get_current_line() == 'half more'")
    keys("<C-u>")
    assert.equals(2, lua("return #vim.api.nvim_list_tabpages()"))
    assert.same({ "c.txt:9" }, files())
    assert.equals(3, windows())
    wait(TYPING)
    use("go_back")
    assert.equals(1, lua("return #vim.api.nvim_list_tabpages()"))
    assert.same({ "b.txt:1" }, files())
    wait(TYPING)
  end)

  it("knows which file you are in, and may change that one", function()
    use("show_place", { path = "b.txt", start_line = 12 })
    say("what is this file?")
    local prompt = last_prompt()
    assert.matches("Document: a.txt", prompt)
    assert.matches("The user is now in another file.-: b.txt", prompt)
    assert.matches("Cursor: line 12, column 1", prompt)
    local version = prompt:match("mean: b.txt %b(), version (v%d+)")
    use("edit_buffer", { version = version, edits = { { start_line = 1, end_line = 1, text = "mine" } } })
    assert.equals("mine", lua("return vim.api.nvim_buf_get_lines(vim.fn.bufnr('b.txt'), 0, 1, false)[1]"))
    assert.equals("line 1", vim.fn.readfile(root .. "/b.txt")[1])
    say("and now?")
    assert.matches("b.txt.-Changed since version", last_prompt())
  end)

  it("does not send a file with secrets along because you are in it", function()
    vim.fn.writefile({ "KEY=hush" }, root .. "/.env")
    lua("vim.fn.win_execute(vim.fn.bufwinid(file), 'edit .env')")
    say("what is this file?")
    assert.is_nil(last_prompt():find("hush", 1, true))
    assert.matches("Document: a.txt", last_prompt())
  end)

  it("is still there when you go to another file yourself, until you close that", function()
    keys("<Esc><Esc>")
    wait("vim.api.nvim_get_current_buf() == file")
    keys(":edit c.txt<CR>")
    wait("vim.fs.basename(vim.api.nvim_buf_get_name(0)) == 'c.txt'")
    assert.equals(3, windows())
    keys("<C-t>")
    wait(TYPING)
    assert.equals(3, windows())
    assert.equals(1, lua("return opens"))
    keys("<Esc><Esc>")
    wait("vim.fs.basename(vim.api.nvim_buf_get_name(0)) == 'c.txt'")
    lua("vim.cmd('rightbelow vsplit b.txt | wincmd p')")
    keys(":quit<CR>")
    wait("#vim.api.nvim_tabpage_list_wins(0) == 1")
    assert.same({ "b.txt:1" }, files())
  end)

  it("sees the windows, and lists places", function()
    use("show_place", { path = "b.txt", start_line = 4, where = "vertical" })
    local seen = use("look_around")
    assert.matches("window %d+: a.txt, cursor on line 1, lines 1%-%d+ on screen\n", seen)
    assert.matches("window %d+: b.txt, cursor on line 4, .- <%- the user is here", seen)
    assert.matches("%- this chat", seen)
    assert.matches("Open files:\n%- a.txt\n%- b.txt", seen)
    local told = use("list_places", {
      title = "uses",
      places = {
        { path = "a.txt", line = 3, text = "here" },
        { path = "c.txt", line = 8, text = "and here" },
        { path = "gone.txt", line = 1, text = "x" },
      },
    })
    assert.equals("Listed 2.\nLeft out: gone.txt does not exist", told)
    assert.equals(2, lua("return #vim.fn.getqflist()"))
    assert.equals("tandem: uses", lua("return vim.fn.getqflist({ title = 0 }).title"))
    wait(TYPING)
    lua("vim.cmd.cnext()")
    assert.is_true(vim.list_contains(files(), "c.txt:8"), vim.inspect(files()))
  end)

  it("does not go outside the project, or to what is not there", function()
    vim.fn.writefile({ "KEY=1" }, root .. "/.env")
    assert.matches("^refused: .*outside the project", use("show_place", { path = "/etc/hosts" }))
    assert.matches("^refused: .*secrets", use("show_place", { path = ".env" }))
    assert.matches("^refused: .*does not exist", use("show_place", { path = "nope.txt" }))
    assert.equals(0, lua("return vim.fn.bufexists('nope.txt')"))
    assert.matches("^refused: .*no such window", use("show_place", { path = "b.txt", window = 4242 }))
    assert.same({ "a.txt:1" }, files())
  end)

  it("keeps a harpoon list, if there is one", function()
    assert.matches("no harpoon list", use("bookmark", { action = "add" }))
    lua([[
      local items = {}
      local function name() return vim.fs.basename(vim.api.nvim_buf_get_name(0)) end
      local list = {
        length = function() return #items end,
        get = function(_, i) return items[i] and { value = items[i] } end,
        add = function() if not vim.list_contains(items, name()) then items[#items + 1] = name() end end,
        remove = function() items = vim.tbl_filter(function(item) return item ~= name() end, items) end,
      }
      package.loaded.harpoon = { list = function() return list end }
    ]])
    assert.equals("a.txt is now in the harpoon list", use("bookmark", { action = "add" }))
    assert.equals("a.txt was already in the harpoon list", use("bookmark", { action = "add" }))
    assert.equals("b.txt is now in the harpoon list", use("bookmark", { action = "add", path = "b.txt" }))
    assert.matches("Harpoon list:\n%- a.txt\n%- b.txt$", use("look_around"))
    assert.equals("a.txt is no longer in the harpoon list", use("bookmark", { action = "remove" }))
  end)

  describe("a suggested command", function()
    local function propose(kind, text)
      return use("propose_command", { kind = kind, command = text })
    end

    it("runs in a shell only after a yes, and the agent gets the output", function()
      assert.matches("will be asked", propose("shell", "echo ran > out.txt; echo hello; exit 3"))
      assert.matches("in a shell, in .-drive%d+%? echo ran > out.txt; echo hello; exit 3$", wait_asked())
      wait(TYPING)
      local covered = lua([[
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.api.nvim_buf_get_name(b):match("^tandem://") then
            local last = vim.fn.screenpos(w, vim.api.nvim_buf_line_count(b), 1).row
            return vim.fn.win_screenpos(w)[1] + vim.api.nvim_win_get_height(w) - 1 - last
          end
        end
      ]])
      assert.equals(3, covered) -- the box is below what the agent said about it
      assert.is_nil(vim.uv.fs_stat(root .. "/out.txt"))
      keys("y<CR>")
      wait("prompts[#prompts]:find('exited with code 3', 1, true) ~= nil")
      assert.matches("^Request:\nyes, run `echo ran > out.txt; echo hello; exit 3`\n\n.-code 3%. Output:\nhello\n", last_prompt())
      assert.same({ "ran" }, vim.fn.readfile(root .. "/out.txt"))
      assert.is_nil(asked())
    end)

    it("runs in the file window in nvim", function()
      propose("nvim", "normal! 20G\nset number")
      assert.equals(" Run this in Neovim? normal! 20G\nset number", wait_asked())
      keys("yes<CR>")
      wait("prompts[#prompts]:find('It ran.', 1, true) ~= nil")
      assert.same({ "a.txt:20" }, files())
      wait(TYPING)
      settled()
      propose("nvim", "nosuchcommand")
      wait_asked()
      keys("y<CR>")
      wait("prompts[#prompts]:find('It failed: .*nosuchcommand') ~= nil")
    end)

    it("does not run after a no, or after anything else", function()
      for _, answer in ipairs({ "n", "yes but not like that", "why?" }) do
        propose("shell", "touch made.txt")
        wait_asked()
        say(answer)
        assert.matches(answer == "n" and "does not want the command" or "did not run", last_prompt())
        assert.is_nil(asked())
      end
      say("y") -- too late
      assert.is_nil(vim.uv.fs_stat(root .. "/made.txt"))
    end)

    it("is one at a time, and one you can read", function()
      say("use " .. vim.json.encode({
        "propose_command", { kind = "shell", command = "true" },
        "propose_command", { kind = "shell", command = "false" },
      }))
      assert.matches("one at a time", lua("return results[2]"))
      wait_asked()
      say("no")
      assert.matches("too long", propose("shell", ("x"):rep(3000)))
      assert.matches("cannot be seen", propose("shell", "echo \27[2K hidden"))
      assert.matches("cannot be seen", propose("shell", "echo \226\128\174 reversed"))
      assert.is_nil(asked())
    end)

    it("waits while the chat is hidden, and goes when the agent is stopped", function()
      propose("shell", "true")
      wait_asked()
      keys("<C-t>")
      wait("#vim.api.nvim_tabpage_list_wins(0) == 1")
      assert.is_nil(asked())
      keys("<C-t>")
      wait(TYPING)
      assert.matches("true$", wait_asked())
    end)

    it("can be stopped with everything it started, while you go on talking", function()
      propose("shell", "echo begun; sleep 60 & echo $! > pid; wait")
      wait_asked()
      keys("y<CR>")
      wait("view_log():find('running echo begun', 1, true) ~= nil and vim.uv.fs_stat('pid') ~= nil")
      vim.wait(1000, function()
        return #vim.fn.readfile(root .. "/pid") == 1
      end, 5)
      local pid = tonumber(vim.fn.readfile(root .. "/pid")[1])
      say("meanwhile")
      keys("<C-s>")
      wait("prompts[#prompts]:find('The user stopped it. Output:\\nbegun', 1, true) ~= nil")
      vim.wait(2000, function()
        return vim.uv.kill(pid, 0) ~= 0
      end, 5)
      assert.are_not.equal(0, (vim.uv.kill(pid, 0)))
    end)
  end)
end)
