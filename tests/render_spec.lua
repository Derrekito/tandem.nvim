local render = require("tandem.surfaces.render")

describe("render", function()
  local function show(text, width)
    return vim.tbl_map(function(line)
      return (" "):rep(line.pad) .. render.text_of(line)
    end, render.markdown(text, width or 40, "Normal"))
  end

  it("hides markup and wraps what is left", function()
    assert.same({ "a bold and code word" }, show("a **bold** and `code` word", 20))
    assert.same({ "one two", "three" }, show("one **two three**", 10))
    assert.same({ "aaaaaaaaaa", "bbbbb" }, show("aaaaaaaaaabbbbb", 10))
    assert.same({ "Heading", "", "text" }, show("## Heading\n\ntext\n\n"))
  end)

  it("lays out lists and quotes with a hanging indent", function()
    assert.same({ "• one two", "  three", "  • nested" }, show("- one two three\n  - nested", 12))
    assert.same({ "1. one two", "   three" }, show("1. one two three", 12))
    assert.same({ "▎ one two", "▎ three" }, show("> one two three", 12))
    assert.same({ "• bold start" }, show("* **bold** start"))
  end)

  it("keeps code exact, without fences or the list's indent", function()
    local text = "1. Do:\n   ```make\n   all: check\n   \techo hi\n   ```\n   then"
    local lines = render.markdown(text, 40, "Normal")
    assert.same({ lang = "make" }, lines[2].block)
    assert.equals("all: check", render.text_of(lines[2]))
    assert.equals("\techo hi", render.text_of(lines[3]))
    assert.equals(lines[2].block, lines[3].block)
    assert.is_nil(lines[4].block)
    local long = "x = '" .. ("y "):rep(60) .. "'"
    assert.same({ "  " .. long }, show("```python\n" .. long .. "\n```", 20))
    assert.same({ '  {"a": "**b**"}' }, show('```json\n{"a": "**b**"}\n```'))
    assert.same({ "  [x](y) ```" }, show("````md\n[x](y) ```\n````"))
  end)

  it("colours code whatever the agent calls the language", function()
    local function groups(label, line)
      local out = {}
      for _, chunk in ipairs(render.markdown("```" .. label .. "\n" .. line .. "\n```", 40, "Normal")[1].chunks) do
        if type(chunk[2]) == "table" then
          out[#out + 1] = chunk[1] .. "=" .. chunk[2][2]
        end
      end
      return table.concat(out, " ")
    end
    assert.matches("local=@keyword", groups("lua", "local x"))
    assert.equals(groups("lua", "local x"), groups("Lua", "local x"))
    assert.matches("%[a%]=%a+", groups("ini", "[a]")) -- no parser, so from nvim's syntax files
    assert.matches("all", groups("makefile", "all: check"))
    assert.equals(groups("make", "all: check"), groups("Makefile", "all: check"))
    assert.equals("", groups("", "all: check"))
    assert.equals("", groups("nonsense", "all: check"))
  end)

  it("copes with code that is still being written", function()
    assert.same({ "Try", "  x = 1" }, show("Try\n```lua\nx = 1"))
    assert.same({ "Try" }, show("Try\n```"))
  end)

  it("lines up tables, or lists them when they are too wide", function()
    local text = "| Key | Does |\n|---|:--|\n| `a` | one |\n| bb | |"
    assert.same({ "Key │ Does", "────┼─────", "a   │ one", "bb  │ " }, show(text))
    assert.same({ "• Key: a", "  Does: one", "• Key: bb" }, show(text, 9))
  end)

  it("keeps the address of links", function()
    assert.same({ "see docs (https://x.y/z)" }, show("see [docs](https://x.y/z)"))
    assert.same({ "─────" }, show("---", 5))
  end)
end)
