local jsonl = require("tandem.util.jsonl")

describe("jsonl", function()
  local records, bad, feed

  before_each(function()
    records, bad = {}, {}
    feed = jsonl.reader(function(record)
      records[#records + 1] = record
    end, function(line)
      bad[#bad + 1] = line
    end)
  end)

  it("reassembles records from any chunking", function()
    local stream = '{"a":1}\n{"b":"x\u{2028}y"}\r\n\n{"c":null}\n'
    for size = 1, #stream do
      records = {}
      for i = 1, #stream, size do
        feed(stream:sub(i, i + size - 1))
      end
      assert.same({ { a = 1 }, { b = "x\u{2028}y" }, {} }, records)
    end
  end)

  it("reports lines that are not objects and carries on", function()
    feed('oops\n3\n{"a":1}\n')
    assert.same({ "oops", "3" }, bad)
    assert.same({ { a = 1 } }, records)
  end)
end)
