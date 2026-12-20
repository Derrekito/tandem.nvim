local transcript = require("tandem.core.transcript")

describe("transcript", function()
  local turns = { { request = "a\nb", text = "one\n\n# not a turn" }, { request = "c", text = "" } }

  it("comes back the same", function()
    assert.same(turns, transcript.from_lines(transcript.to_lines(turns)))
    assert.same({}, transcript.from_lines(transcript.to_lines({})))
  end)

  it("makes sense of what is left after deleting parts", function()
    local function parse(text)
      return transcript.from_lines(vim.split(text, "\n"))
    end
    assert.same({}, parse("\n\n"))
    assert.same({ { request = "", text = "loose" } }, parse("loose"))
    assert.same({ { request = "q", text = "" }, { request = "r", text = "x" } }, parse("### You\nq\n### You\nr\n### Agent\nx"))
    assert.same({ { request = "", text = "x" }, { request = "", text = "y" } }, parse("### Agent\nx\n### Agent\ny"))
    assert.same({ { request = "q", text = "x" } }, parse("### You\nq\n### Agent\nx\n### You\n\n### Agent\n"))
  end)

  it("closes a code block that was cut off", function()
    assert.equals("```", transcript.to_lines({ { request = "q", text = "```lua\nx" } })[9])
  end)
end)
