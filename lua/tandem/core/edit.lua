--- Line edits written against an older version of a buffer.
---
--- An edit is { start_line, end_line, text }: 1-based, inclusive, replacing those
--- lines. end_line = start_line - 1 inserts before start_line; text "" deletes.
--- Internally a change is { from, to, lines }: the half-open, 0-based range
--- nvim_buf_set_lines takes.
local M = {}

local function hunks(old, new)
  local function join(lines)
    return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
  end
  return vim.text.diff(join(old), join(new), { result_type = "indices" })
end

--- A diff hunk's start is the line before it when that side is empty.
local function range_of(start, count)
  local from = count == 0 and start or start - 1
  return from, from + count
end

local function is_line(n)
  return type(n) == "number" and n % 1 == 0
end

--- Validate edits against the text they were written for.
--- Returns changes sorted top to bottom, or nil and an error the agent can act on.
function M.parse(edits, line_count)
  if type(edits) ~= "table" or #edits == 0 then
    return nil, "edits must be a non-empty list"
  end
  local changes = {}
  for _, edit in ipairs(edits) do
    local first, last = edit.start_line, edit.end_line
    if not (is_line(first) and is_line(last) and type(edit.text) == "string") then
      return nil, "each edit needs whole numbers start_line and end_line, and a string text"
    end
    if first < 1 or last < first - 1 or last > line_count then
      return nil, ("lines %d-%d are not in this version, which has %d lines"):format(first, last, line_count)
    end
    local text = edit.text:gsub("\r\n", "\n"):gsub("\n$", "")
    changes[#changes + 1] = {
      from = first - 1,
      to = last,
      lines = edit.text == "" and {} or vim.split(text, "\n", { plain = true }),
    }
  end
  table.sort(changes, function(a, b)
    return a.from < b.from or (a.from == b.from and a.to < b.to)
  end)
  for i = 2, #changes do
    local before, after = changes[i - 1], changes[i]
    if after.from < before.to or (after.from == before.from and after.to == before.to) then
      return nil, ("edits overlap at line %d; combine them"):format(after.from + 1)
    end
  end
  return changes
end

--- Move changes written for `old` onto `new`, the same buffer later on.
--- Refuses when the lines a change replaces were themselves changed.
function M.rebase(changes, old, new)
  local moved = {}
  local between = hunks(old, new)
  for _, change in ipairs(changes) do
    local shift = 0
    for _, hunk in ipairs(between) do
      local from, to = range_of(hunk[1], hunk[2])
      if to <= change.from then
        shift = shift + hunk[4] - hunk[2]
      elseif from < change.to then
        return nil, ("lines %d-%d were changed by the user in the meantime"):format(change.from + 1, change.to)
      end
    end
    moved[#moved + 1] = { from = change.from + shift, to = change.to + shift, lines = change.lines }
  end
  return moved
end

--- Cut each change down to the lines that really differ, so marks, folds and the
--- cursor survive a rewrite that repeats most of a function.
function M.minimise(changes, lines)
  local small = {}
  for _, change in ipairs(changes) do
    for _, hunk in ipairs(hunks(vim.list_slice(lines, change.from + 1, change.to), change.lines)) do
      local from, to = range_of(hunk[1], hunk[2])
      local new_from, new_to = range_of(hunk[3], hunk[4])
      small[#small + 1] = {
        from = change.from + from,
        to = change.from + to,
        lines = vim.list_slice(change.lines, new_from + 1, new_to),
      }
    end
  end
  return small
end

--- Apply changes to a buffer. Returns the { from, to } ranges the new lines occupy.
function M.apply(bufnr, changes)
  for i = #changes, 1, -1 do
    vim.api.nvim_buf_set_lines(bufnr, changes[i].from, changes[i].to, true, changes[i].lines)
  end
  local ranges, shift = {}, 0
  for _, change in ipairs(changes) do
    local from = change.from + shift
    ranges[#ranges + 1] = { from = from, to = from + #change.lines }
    shift = shift + #change.lines - (change.to - change.from)
  end
  return ranges
end

return M
