--- A conversation as Markdown you can edit, and back.
local fences = require("tandem.util.fences")

local M = {}

M.YOU, M.AGENT = "### You", "### Agent"

--- turns: list of { request, text }.
function M.to_lines(turns)
  local out = {}
  local function add(heading, text)
    if #out > 0 then
      out[#out + 1] = ""
    end
    local lines = vim.split(vim.trim(text), "\n", { plain = true })
    vim.list_extend(out, { heading, "" })
    vim.list_extend(out, lines)
    local last = fences.find(lines)
    last = last[#last]
    if last and not last.close then -- or it would swallow what comes after
      out[#out + 1] = last.indent .. last.mark
    end
  end
  for _, turn in ipairs(turns) do
    if turn.request ~= "" then
      add(M.YOU, turn.request)
    end
    add(M.AGENT, turn.text)
  end
  return out
end

--- What is left after editing. Either half of an exchange may be gone, and text before
--- the first heading counts as the agent's.
function M.from_lines(lines)
  local turns, turn, part = {}, nil, "text"
  for _, line in ipairs(lines) do
    local heading = vim.trim(line)
    if heading == M.YOU or (heading == M.AGENT and not (turn and part == "request")) then
      turn = { request = {}, text = {} }
      turns[#turns + 1] = turn
      part = heading == M.YOU and "request" or "text"
    elseif heading == M.AGENT then
      part = "text"
    else
      if not turn then
        turn = { request = {}, text = {} }
        turns[1] = turn
      end
      table.insert(turn[part], line)
    end
  end
  local out = {}
  for _, t in ipairs(turns) do
    local request, text = vim.trim(table.concat(t.request, "\n")), vim.trim(table.concat(t.text, "\n"))
    if request ~= "" or text ~= "" then
      out[#out + 1] = { request = request, text = text }
    end
  end
  return out
end

--- The same for two conversations exactly when an agent would be told the same.
function M.key(turns)
  return table.concat(M.to_lines(turns), "\n")
end

return M
