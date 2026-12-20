--- The rules in core/session.lua, checked against a backend. Every backend must pass.
---
--- The agent under test must react to these prompts:
---   hello  streams "hello " and "back"     count  replies "prompts: N" for the whole history
---   tool   uses a tool called "read"       wait   runs until steered or cancelled
---   ask    asks to confirm, then replies   stuck  like wait, but ignores cancel
---          "allowed" or "declined"         fail   the model errors
---   crash  the agent dies with "boom"
local backend = require("tandem.core.backend")

---
--- A backend without `steer`, `fork` or `resume` is let off the rules about those.
return function(name, capabilities)
  local function it_if(capability, what, test)
    if capabilities[capability] then
      it(what, test)
    end
  end

  describe(name .. " conformance", function()
    local open_sessions

    local function watch(session)
      local seen = {}
      open_sessions[#open_sessions + 1] = session
      session:on(function(event)
        seen[#seen + 1] = event
      end)
      return seen
    end

    local function open(opts)
      local session = assert(backend.open(name, opts))
      return session, watch(session)
    end

    local function find(seen, type, run)
      for _, event in ipairs(seen) do
        if event.type == type and (not run or event.run == run) then
          return event
        end
      end
    end

    local function wait_for(seen, type, run)
      vim.wait(5000, function()
        return find(seen, type, run) ~= nil
      end, 2)
      return find(seen, type, run) or error(("no %s event; saw %s"):format(type, vim.inspect(seen)))
    end

    local function ask(session, seen, prompt)
      return wait_for(seen, "done", assert(session:send(prompt)))
    end

    local function endings(seen)
      return #vim.tbl_filter(function(event)
        return event.type == "done" or event.type == "error"
      end, seen)
    end

    before_each(function()
      open_sessions = {}
    end)

    after_each(function()
      for _, session in ipairs(open_sessions) do
        session:close()
      end
    end)

    it("streams a reply, then finishes once", function()
      local session, seen = open()
      local run = session:send("hello")
      assert.equals("running", session:state())
      assert.same({}, seen) -- nothing arrives from inside send()
      wait_for(seen, "ready")
      local done = wait_for(seen, "done", run)
      assert.equals("hello back", done.text)
      assert.is_false(done.cancelled)
      local text = ""
      for _, event in ipairs(seen) do
        assert(event.run == run or event.type == "ready")
        text = text .. (event.type == "text" and event.text or "")
      end
      assert.equals("hello back", text)
      assert.is_true(find(seen, "started", run) ~= nil)
      assert.equals(1, endings(seen))
      assert.equals("idle", session:state())
    end)

    it("says which model it uses, and which there are", function()
      local session, seen = open({ model = "fake/big" })
      assert.equals("fake/big", wait_for(seen, "ready").model)
      local models
      session:models(function(list)
        models = list
      end)
      vim.wait(5000, function()
        return models ~= nil
      end, 2)
      assert.same({ { id = "fake/small", name = "Small" }, { id = "fake/big", name = "Big" } }, models)
    end)

    it("remembers earlier runs", function()
      local session, seen = open()
      ask(session, seen, "hello")
      assert.equals("prompts: 2", ask(session, seen, "count").text)
    end)

    it("refuses a second prompt while running", function()
      local session = open()
      session:send("wait")
      local run, err = session:send("hello")
      assert.is_nil(run)
      assert.equals("session is running", err)
    end)

    it("reports tool use", function()
      local session, seen = open()
      ask(session, seen, "tool")
      local tools = vim.tbl_filter(function(event)
        return event.type == "tool"
      end, seen)
      assert.same({ "start", "end" }, { tools[1].phase, tools[2].phase })
      assert.equals("read", tools[1].name)
      assert.same({ path = "a.lua" }, tools[1].args)
      assert.equals(tools[1].id, tools[2].id)
      assert.is_false(tools[2].failed)
    end)

    it_if("steer", "steers a run", function()
      local session, seen = open()
      local run = session:send("wait")
      wait_for(seen, "started", run)
      assert.is_true(session:steer("left"))
      assert.equals("steered: left", wait_for(seen, "done", run).text)
      assert.is_nil(session:steer("too late"))
    end)

    it("cancels a run and stays usable", function()
      local session, seen = open()
      local run = session:send("wait")
      wait_for(seen, "started", run)
      session:cancel()
      session:cancel()
      assert.is_true(wait_for(seen, "done", run).cancelled)
      assert.equals(1, endings(seen))
      assert.equals("hello back", ask(session, seen, "hello").text)
    end)

    it("cancels a run straight after sending it", function()
      local session, seen = open()
      local run = session:send("wait")
      session:cancel()
      assert.is_true(wait_for(seen, "done", run).cancelled)
    end)

    it("closes an agent that ignores cancel", function()
      local session, seen = open({ cancel_timeout = 100 })
      local run = session:send("stuck")
      wait_for(seen, "started", run)
      session:cancel()
      assert.is_true(wait_for(seen, "done", run).cancelled)
      assert.is_string(wait_for(seen, "closed").message)
      assert.equals("closed", session:state())
    end)

    it("passes questions on and takes one answer", function()
      for answer, reply in pairs({ [true] = "allowed", [false] = "declined" }) do
        local session, seen = open()
        local run = session:send("ask")
        local question = wait_for(seen, "approval", run)
        assert.equals("confirm", question.kind)
        assert.equals("Run it?", question.title)
        assert.is_true(session:answer(question.id, answer))
        assert.is_false(session:answer(question.id, true))
        assert.equals(reply, wait_for(seen, "done", run).text)
      end
    end)

    it("declines questions when nobody is listening", function()
      local session = assert(backend.open(name))
      session:send("ask")
      vim.wait(5000, function()
        return session:state() == "idle"
      end, 2)
      assert.equals("idle", session:state())
      local seen = watch(session)
      assert.equals("prompts: 2", ask(session, seen, "count").text)
    end)

    it("reports a failed model call and stays usable", function()
      local session, seen = open()
      local run = session:send("fail")
      assert.equals("model unavailable", wait_for(seen, "error", run).message)
      assert.equals("hello back", ask(session, seen, "hello").text)
    end)

    it("reports a crash as an error, then closes", function()
      local session, seen = open()
      local run = session:send("crash")
      assert.equals("boom", wait_for(seen, "error", run).message)
      wait_for(seen, "closed")
      assert.equals("closed", seen[#seen].type)
      assert.equals(1, endings(seen))
      assert.is_nil(session:send("hello"))
    end)

    it("ends the run when closed mid-way, with closed last", function()
      local session, seen = open()
      local run = session:send("wait")
      wait_for(seen, "started", run)
      session:close()
      wait_for(seen, "closed")
      assert.is_true(find(seen, "done", run).cancelled)
      vim.wait(100)
      assert.equals("closed", seen[#seen].type)
    end)

    it_if("fork", "forks into an independent session", function()
      local session, seen = open()
      assert.is_nil(session:fork())
      ask(session, seen, "hello")
      local fork = assert(session:fork())
      local fork_seen = watch(fork)
      assert.equals("prompts: 2", ask(fork, fork_seen, "count").text)
      assert.equals("prompts: 3", ask(fork, fork_seen, "count").text)
      assert.equals("prompts: 2", ask(session, seen, "count").text)
    end)

    it_if("resume", "resumes from a token", function()
      local session, seen = open()
      assert.is_nil(session:token())
      ask(session, seen, "hello")
      local token = session:token()
      session:close()
      local resumed, resumed_seen = open({ resume = token })
      assert.equals("prompts: 2", ask(resumed, resumed_seen, "count").text)
    end)

    it("leaves nothing to resume when ephemeral", function()
      local session, seen = open({ ephemeral = true })
      ask(session, seen, "hello")
      assert.is_nil(session:token())
      assert.is_nil(session:fork())
    end)

    it("runs sessions side by side", function()
      local slow = open()
      slow:send("wait")
      local quick, seen = open()
      assert.equals("hello back", ask(quick, seen, "hello").text)
      assert.equals("running", slow:state())
    end)
  end)
end
