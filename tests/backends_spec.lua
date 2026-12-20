local backend = require("tandem.core.backend")
local conformance = require("conformance")

backend.register("fake", function()
  return require("fake_backend")
end)

-- A driver adds its own flags after the command, so nvim and its flags go in a script.
local function stand_in(script)
  local cmd = vim.fn.tempname()
  vim.fn.writefile({
    "#!/bin/sh",
    ("exec %s -u NONE -l %s \"$@\""):format(
      vim.fn.shellescape(vim.v.progpath),
      vim.fn.shellescape(vim.fn.getcwd() .. "/tests/support/" .. script)
    ),
  }, cmd)
  vim.fn.setfperm(cmd, "rwx------")
  return cmd
end

local fake_acp = { cmd = stand_in("fake_acp.lua") }

backend.register("pi", function()
  return require("tandem.backends.pi").driver({ cmd = stand_in("fake_pi.lua") })
end)

backend.register("claude", function()
  return require("tandem.backends.claude").driver({ cmd = stand_in("fake_claude.lua") })
end)

vim.env.HOME = vim.fn.tempname() -- agy gets folders there

for _, name in ipairs({ "grok", "opencode", "agy" }) do
  backend.register(name, function()
    return require("tandem.backends.acp").driver(require("tandem.backends.acp." .. name), fake_acp)
  end)
end

local ALL = { steer = true, fork = true, resume = true }
conformance("fake", ALL)
conformance("pi", ALL)
conformance("grok", {})
conformance("opencode", {})
conformance("agy", {})
conformance("claude", {})

describe("acp driver", function()
  local function run(opts, prompt, answer, name)
    local session = assert(backend.open(name or "grok", opts))
    local seen = {}
    session:on(function(event)
      seen[#seen + 1] = event
      if event.type == "approval" then
        session:answer(event.id, answer)
      end
    end)
    session:send(prompt)
    vim.wait(5000, function()
      return session:state() ~= "running"
    end, 2)
    session:close()
    return seen[#seen], seen
  end

  it("puts the instructions before the first prompt only", function()
    local session = assert(backend.open("grok", { instructions = "be brief" }))
    local texts = {}
    session:on(function(event)
      if event.type == "done" then
        texts[#texts + 1] = event.text
      end
    end)
    for i = 1, 2 do
      session:send("echo")
      vim.wait(5000, function()
        return #texts == i
      end, 2)
    end
    session:close()
    assert.same({ "Standing instructions:\nbe brief\n\necho", "echo" }, texts)
  end)

  it("lets a reading agent use tandem's tools and nothing else, without asking you", function()
    local opts = { read_only = true, tools = { url = "http://x/mcp", token = "t" } }
    local last, seen = run(opts, "ask")
    assert.equals("declined", last.text)
    last = run(opts, "ask tandem")
    assert.equals("allowed", last.text)
    for _, event in ipairs(seen) do
      assert.are_not.equal("approval", event.type)
    end
    assert.equals("http Bearer t", run(opts, "servers").text)
  end)

  it("ends with the last thing said, not what was said before using a tool", function()
    assert.equals("after", run({}, "narrate").text)
  end)

  it("passes on why a session was refused", function()
    local last = run({ model = "broken" }, "hello")
    assert.matches("Cannot use this model", last.message)
  end)

  it("uses the model it is told to, whichever way the agent takes it", function()
    for _, name in ipairs({ "grok", "opencode", "agy" }) do
      assert.equals("fake/big", run({ model = "fake/big" }, "model", nil, name).text)
      assert.matches("Cannot use this model", run({ model = "broken" }, "hello", nil, name).message)
    end
  end)

  it("tries once more when the agent fails to start", function()
    local last
    for _, how in ipairs({ "exit", "refuse" }) do
      vim.env.FAKE_ACP_FLAKY, vim.env.FAKE_ACP_FLAKY_HOW = vim.fn.tempname(), how
      last = run({}, "hello")
      vim.env.FAKE_ACP_FLAKY, vim.env.FAKE_ACP_FLAKY_HOW = nil, nil
      assert.equals("hello back", last.text)
    end

    vim.env.FAKE_ACP_DEAD = "1"
    last = run({}, "hello")
    vim.env.FAKE_ACP_DEAD = nil
    assert.equals("cannot start", last.message)
  end)

  it("deletes what the agent saved, when nvim quits, if nothing should be kept", function()
    local function quit()
      vim.wait(5000, function()
        return #vim.api.nvim_get_proc_children(vim.fn.getpid()) == 0
      end, 5)
      vim.api.nvim_exec_autocmds("VimLeavePre", { group = "tandem.acp" })
    end
    quit() -- what earlier tests left
    local log = vim.fn.tempname()
    local opts = { ephemeral = true, read_only = true }
    for _, name in ipairs({ "grok", "opencode", "agy" }) do
      run(opts, "hello", nil, name)
    end
    run({}, "hello")
    local function folders()
      return #vim.fn.glob(vim.env.HOME .. "/.gemini/tandem-*", true, true)
    end
    assert.equals(1, folders())
    assert.is_nil(vim.uv.fs_stat(log))
    vim.env.FAKE_ACP_LOG = log
    quit()
    vim.env.FAKE_ACP_LOG = nil
    vim.wait(8000, function()
      return folders() == 0 and vim.uv.fs_stat(log) ~= nil and #vim.fn.readfile(log) == 2
    end, 5)
    assert.equals(0, folders())
    local deleted = vim.fn.readfile(log)
    table.sort(deleted)
    assert.same({ "--standalone session delete s1", "sessions delete s1" }, deleted)
  end)
end)

describe("grok", function()
  it("is denied every tool that is not tandem's", function()
    local patterns = {}
    for _, rule in ipairs(require("tandem.backends.acp.grok").denied()) do
      patterns[#patterns + 1] = rule:match("^MCPTool%((.+)%)$")
    end
    local function is_denied(name)
      return vim.iter(patterns):any(function(pattern)
        return vim.fn.match(name, "\\C" .. vim.fn.glob2regpat((pattern:gsub("!", "^")))) >= 0
      end)
    end
    for _, name in ipairs({ "user-Gmail-xai__send_message", "other__x", "tandem_x__y", "tandem2__x", "Tandem__x", "t__x" }) do
      assert(is_denied(name), name .. " is not denied")
    end
    assert.is_false(is_denied("tandem__edit_buffer"))
  end)
end)

--- A project with an AGENTS.md at its root and a folder in it.
local function project()
  local root = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/sub")
  vim.fn.writefile({ "root rules" }, root .. "/AGENTS.md")
  vim.fn.writefile({ "sub rules" }, root .. "/sub/AGENTS.md")
  return root
end

describe("opencode", function()
  local opencode = require("tandem.backends.acp.opencode")

  it("is allowed each of tandem's tools by name", function()
    local names = vim.tbl_map(function(tool)
      return "tandem_" .. tool.name
    end, require("tandem.editor.tools"))
    assert.same(names, opencode.OUR_TOOLS)
    assert.equals("tandem__edit_buffer", opencode.tool_name({ name = "tandem_edit_buffer" }))
    assert.equals("tandem_evil_edit_buffer", opencode.tool_name({ name = "tandem_evil_edit_buffer" }))
  end)

  it("ignores the project's config but not its instructions", function()
    local root = project()
    local launched = opencode.launch({ read_only = true, cwd = root .. "/sub" }, {})
    assert.equals("1", launched.env.OPENCODE_CONFIG_PROJECT_DISABLE)
    local settings = vim.json.decode(launched.env.OPENCODE_CONFIG_CONTENT)
    assert.same({ root .. "/sub/AGENTS.md", root .. "/AGENTS.md" }, settings.instructions)
    assert.same({ action = "*", resource = "*", effect = "deny" }, settings.agents.tandem.permissions[1])
  end)
end)

describe("agy", function()
  local agy = require("tandem.backends.acp.agy")

  it("works outside the project, with its instructions and settings of its own", function()
    local root = project()
    local launched = agy.launch({ read_only = true, cwd = root .. "/sub" }, {})
    assert.same({ "root rules", "sub rules" }, vim.fn.readfile(launched.cwd .. "/AGENTS.md"))
    assert.same(agy.SETTINGS, vim.json.decode(vim.fn.readblob(launched.folder .. "/settings.json")))
    assert(launched.about:find(root .. "/sub", 1, true))
    assert.are_not.equal(launched.folder, agy.launch({ read_only = true, cwd = root }, {}).folder)
  end)

  it("tells tandem's tools from those of other servers", function()
    local function name(server)
      return agy.tool_name({ name = "call_mcp_tool", rawInput = { ServerName = server, ToolName = "read_buffer" } })
    end
    assert.equals("tandem__read_buffer", name("tandem"))
    assert.equals("mcp:tandem__x/read_buffer", name("tandem__x"))
  end)
end)

describe("claude", function()
  local function ask(opts, prompt)
    local session = assert(backend.open("claude", opts))
    local last, model
    session:on(function(event)
      last = (event.type == "done" or event.type == "error") and event or last
      model = event.type == "ready" and event.model or model
    end)
    session:send(prompt)
    vim.wait(5000, function()
      return last ~= nil
    end, 2)
    session:close()
    return last.text or last.message, model
  end

  it("is told what the project says, once, then what tandem says", function()
    local root = project()
    vim.uv.fs_symlink("AGENTS.md", root .. "/CLAUDE.md")
    local told = ask({ read_only = true, cwd = root .. "/sub", instructions = "be brief" }, "system")
    assert.matches("root rules.*sub rules.*be brief$", told)
    assert.equals(1, select(2, told:gsub("root rules", "")))
  end)

  it("is held to reading, and the tools' token stays off its command line", function()
    local opts = { read_only = true, ephemeral = true, tools = { url = "http://x/mcp", token = "s3cret" } }
    local flags = "\n" .. ask(opts, "flags") .. "\n"
    for _, flag in ipairs({
      "--restricted",
      "--strict-mcp-config",
      "--no-session-persistence",
      "--tools\nRead,Grep,Glob",
      "--permission-prompts\nnone",
    }) do
      assert(flags:find("\n" .. flag .. "\n", 1, true), flag .. " is missing")
    end
    assert.is_nil(flags:find("s3cret", 1, true))
    assert.equals("s3cret", ask(opts, "token"))
  end)

  it("names its models in full, also when given a short name", function()
    local _, model = ask({ model = "big" }, "hello")
    assert.equals("fake/big", model)
    _, model = ask({}, "hello")
    assert.equals("fake/small", model)
  end)

  it("passes on why it did not start", function()
    assert.equals("cannot start", (ask({ model = "broken" }, "hello")))
  end)
end)

describe("pi driver", function()
  it("says so when pi is not installed", function()
    backend.register("missing", function()
      return require("tandem.backends.pi").driver({ cmd = "/nonexistent/pi" })
    end)
    local session, err = backend.open("missing")
    assert.is_nil(session)
    assert.matches("could not start pi", err)
  end)

  it("passes on why pi refused to start", function()
    local session = assert(backend.open("pi", { model = "broken" }))
    local closed
    session:on(function(event)
      closed = event.type == "closed" and event or closed
    end)
    vim.wait(5000, function()
      return closed ~= nil
    end, 2)
    assert.equals("no such model", closed.message)
  end)
end)

describe("backend registry", function()
  it("rejects unknown names", function()
    local session, err = backend.open("nope")
    assert.is_nil(session)
    assert.matches("unknown backend", err)
  end)

  it("degrades when a capability is missing", function()
    backend.register("basic", function()
      local fake = require("fake_backend")
      return { capabilities = {}, open = fake.open }
    end)
    local session = assert(backend.open("basic"))
    session:send("wait")
    assert.is_nil(session:steer("x"))
    assert.is_nil(session:fork())
    assert.is_nil(session:token())
    assert.is_nil(backend.open("basic", { resume = "x" }))
  end)
end)
