--- Against the real pi and your configured model: `make test-live`.
--- Checks what a stand-in cannot: that pi still behaves the way fake_pi.lua claims.
if not vim.env.TANDEM_LIVE then
  return
end

local tandem = require("tandem")
local TIMEOUT = 60000

describe("pi live", function()
  local cwd

  local function open(opts)
    local session = assert(tandem.open(vim.tbl_extend("force", { cwd = cwd }, opts or {})))
    local seen = {}
    session:on(function(event)
      event.at = vim.uv.hrtime()
      seen[#seen + 1] = event
    end)
    local function wait_for(type, run)
      local found
      vim.wait(TIMEOUT, function()
        for _, event in ipairs(seen) do
          if event.type == type and (not run or event.run == run) then
            found = event
            return true
          end
        end
      end, 5)
      return found or error("no " .. type .. "; saw " .. vim.inspect(seen))
    end
    return session, wait_for, seen
  end

  local function report(label, from, to)
    print(("%s: %.1fs"):format(label, (to - from) / 1e9))
  end

  before_each(function()
    cwd = vim.fn.tempname()
    vim.fn.mkdir(cwd)
    tandem.setup({
      backends = {
        pi = { args = { "--no-extensions", "-e", vim.fn.getcwd() .. "/tests/support/confirm_bash.ts" } },
      },
    })
  end)

  it("streams, remembers, and forks", function()
    local session, wait_for = open()
    local t0 = vim.uv.hrtime()
    local first = session:send("The code word is plum. Reply with exactly: noted")
    local done = wait_for("done", first)
    report("first reply, including startup", t0, done.at)
    assert.matches("noted", done.text:lower())
    wait_for("text", first)

    local fork = assert(session:fork())
    local answer
    fork:on(function(event)
      answer = event.type == "done" and event or answer
    end)
    fork:send("What is the code word? One word.")
    vim.wait(TIMEOUT, function()
      return answer ~= nil
    end, 5)
    assert.matches("plum", answer.text:lower())
    assert.are_not.equal(session:token(), fork:token())

    t0 = vim.uv.hrtime()
    local second = wait_for("done", session:send("Reply with exactly: still here"))
    report("second reply, process already up", t0, second.at)
    assert.matches("still here", second.text:lower())
    fork:close()
    session:close()
  end)

  it("cancels mid-reply and carries on", function()
    local session, wait_for = open({ ephemeral = true })
    local run = session:send("Count from 1 to 2000 in words, one per line. No tools.")
    wait_for("text", run)
    local t0 = vim.uv.hrtime()
    session:cancel()
    local done = wait_for("done", run)
    report("cancel", t0, done.at)
    assert.is_true(done.cancelled)
    assert.matches("ok", wait_for("done", session:send("Stop counting. Reply with exactly: ok")).text:lower())
    session:close()
  end)

  it("cancels before pi has started", function()
    local session, wait_for = open({ ephemeral = true })
    local run = session:send("Count from 1 to 2000 in words, one per line. No tools.")
    session:cancel()
    assert.is_true(wait_for("done", run).cancelled)
    session:close()
  end)

  it("asks before acting, and no means no", function()
    for _, allow in ipairs({ true, false }) do
      local session, wait_for = open({ ephemeral = true })
      local file = cwd .. "/" .. tostring(allow)
      local run = session:send("Run this with bash, once, then reply done: touch " .. file)
      local question = wait_for("approval", run)
      assert.equals("confirm", question.kind)
      assert.matches("touch", question.message)
      assert.is_nil(vim.uv.fs_stat(file))
      session:answer(question.id, allow)
      wait_for("done", run)
      assert.equals(allow, vim.uv.fs_stat(file) ~= nil)
      session:close()
    end
  end)

  it("works with your own pi setup", function()
    tandem.setup({ backends = { pi = { args = {} } } })
    local session, wait_for, seen = open({ ephemeral = true })
    local t0 = vim.uv.hrtime()
    local done = wait_for("done", session:send("Reply with exactly: ok"))
    report("first reply with all your extensions", t0, done.at)
    assert.matches("ok", done.text:lower())
    for _, event in ipairs(seen) do
      if event.type == "notice" then
        print(event.level .. ": " .. event.message)
      end
    end
    session:close()
  end)

  it("finishes a function in an unsaved buffer", function()
    for label, args in pairs({ ["all your extensions"] = {}, ["no extensions"] = {
      "--no-extensions", "-e", "builtin:mcp",
    } }) do
      tandem.setup({ backends = { pi = { args = args } } })
      local path = cwd .. "/orders.py"
      vim.fn.writefile({ "stale" }, path)
      vim.cmd.edit({ path, bang = true })
      local lines = { "import json", "# unsaved marker", "", "def top_customers(orders, n" }
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.api.nvim_win_set_cursor(0, { 4, 10 })
      local function shown()
        local out = {}
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
          for _, line in ipairs(mark[4].virt_lines or {}) do
            out[#out + 1] = table.concat(vim.tbl_map(function(chunk)
              return chunk[1]
            end, line))
          end
        end
        return table.concat(out, "\n")
      end
      tandem.compose()
      vim.api.nvim_buf_set_lines(0, 0, -1, false, {
        "Finish this function. orders are dicts with customer and total.",
        "Return the n customers with the highest summed total as (customer, total) tuples.",
        "Use heapq.nlargest. Raise ValueError unless n is a positive int.",
      })
      local t0 = vim.uv.hrtime()
      local mapping = vim.fn.maparg("<CR>", "n", false, true)
      mapping.callback()
      vim.wait(TIMEOUT, function()
        return shown():find("Enter step in", 1, true) ~= nil
      end, 5)
      report("finish a function, " .. label, t0, vim.uv.hrtime())
      local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
      print(text .. "\n--- " .. shown())
      assert.matches("# unsaved marker", text)
      assert.same({ "stale" }, vim.fn.readfile(path))
      -- Run it, rather than trust the look of it.
      local check = text .. [=[

o = [{"customer": c, "total": t} for c, t in [("a", 1), ("b", 5), ("a", 7), ("c", 2)]]
assert [tuple(x) for x in top_customers(o, 2)] == [("a", 8), ("b", 5)]
for bad in (0, -1, 1.5, "2"):
    try:
        top_customers(o, bad)
    except ValueError:
        continue
    raise SystemExit(f"accepted {bad!r}")
]=]
      local result = vim.system({ "python3", "-I", "-" }, { stdin = check, text = true }):wait()
      assert.equals("", result.stderr)
      vim.cmd("silent undo")
      assert.same(lines, vim.api.nvim_buf_get_lines(0, 0, -1, false))
      vim.cmd("bwipeout!")
    end
  end)

  it("changes another file through tandem, in the editor only", function()
    tandem.setup({ backends = { pi = { args = {} } } }) -- without extensions it has no MCP
    require("other_file")(cwd)
  end)

  it("leaves no process behind", function()
    vim.wait(4000, function()
      return #vim.api.nvim_get_proc_children(vim.fn.getpid()) == 0
    end, 50)
    assert.same({}, vim.api.nvim_get_proc_children(vim.fn.getpid()))
  end)
end)
