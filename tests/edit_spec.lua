local edit = require("tandem.core.edit")

local function change(from, to, lines)
  return { from = from, to = to, lines = lines }
end

describe("edit.parse", function()
  it("understands replace, insert and delete", function()
    assert.same(
      { change(0, 0, { "top" }), change(1, 3, { "a", "b" }), change(3, 4, {}) },
      edit.parse({
        { start_line = 4, end_line = 4, text = "" },
        { start_line = 2, end_line = 3, text = "a\nb\n" },
        { start_line = 1, end_line = 0, text = "top" },
      }, 4)
    )
    assert.same({ change(0, 0, { "" }) }, edit.parse({ { start_line = 1, end_line = 0, text = "\n" } }, 1))
  end)

  it("rejects what it cannot apply", function()
    local bad = {
      {},
      { { start_line = 1, end_line = 1 } },
      { { start_line = 1.5, end_line = 2, text = "" } },
      { { start_line = 0, end_line = 1, text = "" } },
      { { start_line = 3, end_line = 1, text = "" } },
      { { start_line = 1, end_line = 9, text = "" } },
      { { start_line = 1, end_line = 3, text = "" }, { start_line = 2, end_line = 4, text = "" } },
      { { start_line = 2, end_line = 1, text = "a" }, { start_line = 2, end_line = 1, text = "b" } },
    }
    for _, edits in ipairs(bad) do
      local changes, err = edit.parse(edits, 5)
      assert.is_nil(changes)
      assert.is_string(err)
    end
  end)
end)

describe("edit.rebase", function()
  local old = { "a", "b", "c", "d" }
  local target = { change(1, 3, { "X" }) } -- b, c

  it("follows lines that moved", function()
    assert.same({ change(3, 5, { "X" }) }, edit.rebase(target, old, { "1", "2", "a", "b", "c", "d" }))
    assert.same({ change(0, 2, { "X" }) }, edit.rebase(target, old, { "b", "c", "d" }))
    assert.same({ change(1, 3, { "X" }) }, edit.rebase(target, old, { "a", "b", "c", "d", "e" }))
    assert.same({ change(2, 4, { "X" }) }, edit.rebase(target, old, { "a", "new", "b", "c", "d" }))
  end)

  it("refuses lines that were changed", function()
    for _, new in ipairs({ { "a", "b", "C", "d" }, { "a", "b", "new", "c", "d" }, { "a", "b", "d" }, {} }) do
      local moved, err = edit.rebase(target, old, new)
      assert.is_nil(moved)
      assert.matches("lines 2%-3 were changed", err)
    end
  end)
end)

describe("edit.minimise and apply", function()
  it("give the same text as applying the whole edit, whatever the edit", function()
    math.randomseed(7)
    local function random_lines(n)
      local lines = {}
      for i = 1, n do
        lines[i] = ("xyz"):sub(math.random(3)):sub(1, 1)
      end
      return lines
    end
    local buf = vim.api.nvim_create_buf(false, true)
    for _ = 1, 500 do
      local lines = random_lines(math.random(8))
      local from = math.random(0, #lines)
      local to = math.random(from, #lines)
      local new = random_lines(math.random(0, 5))
      local expected = vim.list_slice(lines, 1, from)
      vim.list_extend(expected, new)
      vim.list_extend(expected, lines, to + 1)

      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      local ranges = edit.apply(buf, edit.minimise({ change(from, to, new) }, lines))
      local got = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      assert.same(#expected == 0 and { "" } or expected, got)
      for _, range in ipairs(ranges) do
        assert.is_true(range.from >= from and range.to <= from + #new)
      end
    end
  end)
end)
