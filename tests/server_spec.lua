local server = require("tandem.editor.server")
local workspace = require("tandem.core.workspace")

describe("editor tools over HTTP", function()
  local buf, offer, token

  local function post(body, args)
    local cmd = { "curl", "-s", "--noproxy", "*", "-w", "\n%{http_code}", offer.url, "--data-binary", "@-" }
    vim.list_extend(cmd, { "-H", "Authorization: Bearer " .. token })
    local out
    vim.system(vim.list_extend(cmd, args or {}), { stdin = body }, function(result)
      out = result.stdout
    end)
    vim.wait(5000, function()
      return out ~= nil
    end, 2)
    local text, status = out:match("^(.*)\n(%d+)$")
    return tonumber(status), text ~= "" and vim.json.decode(text) or nil
  end

  local function call(name, arguments)
    local message = { jsonrpc = "2.0", id = 1, method = "tools/call", params = { name = name, arguments = arguments } }
    local status, reply = post(vim.json.encode(message))
    assert.equals(200, status)
    return reply.result.content[1].text, reply.result.isError
  end

  before_each(function()
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".lua")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
    offer = server.serve(workspace.new({ buffer = buf }))
    token = offer.token
  end)

  after_each(function()
    offer.stop()
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("introduces itself and lists tools", function()
    local _, hello = post('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}')
    assert.equals("2025-03-26", hello.result.protocolVersion)
    assert.equals(202, (post('{"jsonrpc":"2.0","method":"notifications/initialized"}')))
    local _, list = post('{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
    local names = vim.tbl_map(function(tool)
      return tool.name
    end, list.result.tools)
    assert.same({ "read_buffer", "open_file", "edit_buffer", "search_project" }, names)
    local _, reply = post('{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"propose_command"}}')
    assert.matches("unknown tool", reply.error.message)
  end)

  it("has told opencode the names of all tools", function()
    local names = vim.tbl_map(function(tool)
      return "tandem_" .. tool.name
    end, require("tandem.editor.tools"))
    assert.same(names, require("tandem.backends.acp.opencode").OUR_TOOLS)
  end)

  it("reads unsaved text, then edits it", function()
    local text, failed = call("read_buffer", { path = vim.api.nvim_buf_get_name(buf) })
    assert.is_false(failed)
    assert.matches("version v1, 3 lines", text)
    assert.matches("2\ttwo", text)
    text, failed = call("edit_buffer", { version = "v1", edits = { { start_line = 2, end_line = 2, text = "TWO" } } })
    assert.is_false(failed)
    assert.matches("now version v2", text)
    assert.same({ "one", "TWO", "three" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("shows the agent the current text when an edit is refused", function()
    call("read_buffer", { path = vim.api.nvim_buf_get_name(buf) })
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "mine" })
    local text, failed = call("edit_buffer", { version = "v1", edits = { { start_line = 2, end_line = 2, text = "X" } } })
    assert.is_true(failed)
    assert.matches("changed by the user", text)
    assert.matches("version v2.*2\tmine", text)
    assert.same({ "one", "mine", "three" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("only edits the buffer it was given, until it opens another", function()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(other, vim.fn.tempname())
    call("read_buffer", { path = vim.api.nvim_buf_get_name(other) })
    local text, failed = call("edit_buffer", { version = "v1", edits = { { start_line = 1, end_line = 1, text = "X" } } })
    assert.is_true(failed)
    assert.matches("open it with open_file first", text)
    assert.same({ "" }, vim.api.nvim_buf_get_lines(other, 0, -1, false))
    vim.api.nvim_buf_delete(other, { force = true })
  end)

  describe("open_file", function()
    local root, cwd

    local function write(path, text)
      vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
      vim.fn.writefile(vim.split(text, "\n"), root .. "/" .. path, "b")
      return root .. "/" .. path
    end

    local function refuses(path, why)
      local text, failed = call("open_file", { path = path })
      assert.is_true(failed, path .. " was opened")
      assert.matches(why, text)
    end

    before_each(function()
      cwd = vim.fn.getcwd()
      root = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/p" .. vim.uv.hrtime()
      vim.fn.mkdir(root .. "/.git", "p")
      vim.fn.chdir(root)
      vim.api.nvim_buf_set_name(buf, root .. "/a.lua")
      offer.stop()
      offer = server.serve(workspace.new({ buffer = buf, cwd = root }))
      token = offer.token
    end)

    after_each(function()
      vim.fn.chdir(cwd)
      vim.fn.delete(root, "rf")
    end)

    it("opens a file in the background to edit it, without saving", function()
      local path, win = write("sub/b.lua", "one\ntwo\n"), vim.api.nvim_get_current_buf()
      local text, failed = call("open_file", { path = "sub/b.lua" })
      assert.is_false(failed)
      assert.matches("^sub/b.lua %(version v1, 2 lines%)", text)
      text, failed = call("edit_buffer", { version = "v1", edits = { { start_line = 2, end_line = 2, text = "TWO" } } })
      assert.is_false(failed)
      assert.matches("sub/b.lua is now version v2", text)
      local other = vim.fn.bufnr(path)
      assert.same({ "one", "TWO" }, vim.api.nvim_buf_get_lines(other, 0, -1, false))
      assert.is_true(vim.bo[other].modified and vim.bo[other].buflisted)
      assert.same({ "one", "two" }, vim.fn.readfile(path))
      assert.equals(win, vim.api.nvim_get_current_buf())
      -- A refused edit shows the file it was for, not the one the task began in.
      vim.api.nvim_buf_set_lines(other, 0, 1, false, { "mine" })
      text, failed = call("edit_buffer", { version = "v2", edits = { { start_line = 1, end_line = 1, text = "X" } } })
      assert.is_true(failed)
      assert.matches("sub/b.lua now.*1\tmine", text)
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    it("takes short paths from where the agent works, also when nvim has moved on", function()
      write("b.lua", "one\n")
      vim.fn.chdir(cwd)
      local text, failed = call("open_file", { path = "b.lua" })
      assert.is_false(failed)
      assert.matches("1\tone", text)
      vim.api.nvim_buf_delete(vim.fn.bufnr(root .. "/b.lua"), { force = true })
    end)

    it("starts a new file, if its folder is there", function()
      local text, failed = call("open_file", { path = "new.lua" })
      assert.is_false(failed)
      assert.matches("new.lua, a new file", text)
      assert.is_nil(vim.uv.fs_stat(root .. "/new.lua"))
      vim.api.nvim_buf_delete(vim.fn.bufnr(root .. "/new.lua"), { force = true })
      refuses("nowhere/new.lua", "does not exist")
    end)

    it("stays inside the project, links included", function()
      local outside = vim.fn.tempname()
      vim.fn.writefile({ "x" }, outside)
      vim.uv.fs_symlink(outside, root .. "/link.lua")
      vim.uv.fs_symlink("/nowhere/x", root .. "/dangling.lua")
      vim.uv.fs_symlink(vim.fs.dirname(outside), root .. "/linked")
      refuses("/etc/hosts", "outside the project")
      refuses("../beside.txt", "outside the project")
      refuses("link.lua", "outside the project")
      refuses("linked/new.lua", "outside the project")
      refuses("dangling.lua", "broken link")
      write(".git/hooks/pre-commit", "x")
      refuses(".git/hooks/pre-commit", "off limits")
      refuses(".git/config", "off limits")
      refuses(vim.uv.os_homedir() .. "/.profile-x", "outside the project")
    end)

    it("does not take your home for a project", function()
      local home = vim.env.HOME
      vim.env.HOME = root
      vim.fn.delete(root .. "/.git", "rf")
      write("secret.txt", "x")
      local ok, err = pcall(refuses, "secret.txt", "outside the project")
      vim.env.HOME = home
      assert(ok, err)
    end)

    it("leaves secrets, folders and binaries alone, unless you have them open", function()
      local env = write(".env", "KEY=1\n")
      write("a.bin", "a\nb")
      vim.fn.writefile(vim.fn.readblob(vim.v.progpath, 0, 4096), root .. "/a.bin", "b")
      refuses(".env", "secrets")
      refuses("a.bin", "not text")
      refuses("sub/..", "not a file")
      local mine = vim.fn.bufadd(env)
      vim.fn.bufload(mine)
      vim.bo[mine].buflisted = true
      local _, failed = call("open_file", { path = ".env" })
      assert.is_false(failed)
      vim.api.nvim_buf_delete(mine, { force = true })
    end)

    for _, has_ripgrep in ipairs({ true, false }) do
      it("searches the project with " .. (has_ripgrep and "ripgrep" or "git"), function()
        local executable = vim.fn.executable
        if has_ripgrep and executable("rg") == 0 then
          return
        end
        vim.fn.executable = function(name)
          return name == "rg" and not has_ripgrep and 0 or executable(name)
        end
        vim.fn.delete(root .. "/.git", "rf")
        vim.system({ "git", "init", "-q", root }):wait()
        write("a.lua", "local function login()\nend\n")
        write("sub/deep/b.lua", "login()\n")
        write("sub/c.txt", "login here\n")
        write(".env", "login=1\n")
        write("sub/.env.local", "login=1\n")
        write(".gitignore", "ignored\n")
        write("ignored", "login\n")
        local function search(args)
          local text, failed = call("search_project", args)
          assert.is_false(failed, text)
          local found = vim.split(text, "\n")
          assert.equals(("In %s:"):format(args.path and root .. "/" .. args.path or root), table.remove(found, 1))
          table.sort(found)
          return found
        end
        local ok, err = pcall(function()
          assert.same(
            { "a.lua:1:local function login()", "sub/c.txt:1:login here", "sub/deep/b.lua:1:login()" },
            search({ pattern = "login" })
          )
          assert.same({ "sub/deep/b.lua:1:login()" }, search({ pattern = "login", glob = "sub/**/*.lua" }))
          assert.same({ "a.lua", "sub/deep/b.lua" }, search({ glob = "*.lua" }))
          assert.same({ root .. "/sub/c.txt:1:login here" }, search({ pattern = "login h", path = "sub" }))
          assert.matches("^Nothing found", (call("search_project", { pattern = "nowhere" })))
          assert.matches("^Nothing found", (call("search_project", { glob = ".env*" })))
          assert.matches("^Nothing found", (call("search_project", { pattern = "--files" })))
          local text, failed = call("search_project", { pattern = "x", path = "/etc" })
          assert.is_true(failed)
          assert.matches("outside the project", text)
          text, failed = call("search_project", { pattern = "(" })
          assert.is_true(failed)
          assert.matches("the search failed", text)
          write("many.txt", ("login\n"):rep(500))
          assert.matches("the first 200:", (call("search_project", { pattern = "login" })))
        end)
        vim.fn.executable = executable
        assert(ok, err)
      end)
    end

    it("does not open what another program is editing", function()
      local path = write("busy.txt", "x\n")
      vim.o.swapfile = true
      local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE" }, { rpc = true })
      vim.rpcrequest(child, "nvim_exec_lua", "vim.cmd.edit(...) vim.cmd('normal! ax') vim.cmd.preserve()", { path })
      refuses("busy.txt", "another program")
      vim.fn.jobstop(child)
      vim.o.swapfile = false
      assert.equals(0, vim.fn.bufexists(path))
    end)
  end)

  it("handles a body that arrives in pieces", function()
    local long = ("x"):rep(300000)
    call("read_buffer", { path = vim.api.nvim_buf_get_name(buf) })
    local _, failed = call("edit_buffer", { version = "v1", edits = { { start_line = 1, end_line = 1, text = long } } })
    assert.is_false(failed)
    assert.equals(300000, #vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
  end)

  it("turns away strangers, finished tasks and nonsense", function()
    local ping = '{"jsonrpc":"2.0","id":1,"method":"ping"}'
    assert.equals(400, (post("nope")))
    assert.equals(405, (post(ping, { "-X", "DELETE" })))
    assert.equals(411, (post(ping, { "-H", "Transfer-Encoding: chunked" })))
    token = ("0"):rep(48)
    assert.equals(401, (post(ping)))
    token = offer.token
    assert.equals(200, (post(ping)))
    offer.stop()
    assert.equals(401, (post(ping)))
  end)
end)
