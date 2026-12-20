--- Finds the fenced code blocks in Markdown.
local M = {}

local function opening(line)
  local indent, mark, label = line:match("^(%s*)(```+)%s*([^%s`]*)[^`]*$")
  if not mark then
    indent, mark, label = line:match("^(%s*)(~~~+)%s*(%S*)")
  end
  return indent, mark, label
end

--- List of { open, close, indent, mark, label }, open and close being the lines of the
--- fences. A block that is still being written has no close.
function M.find(lines)
  local out, block = {}, nil
  for i, line in ipairs(lines) do
    if block then
      local mark = vim.trim(line)
      if vim.startswith(mark, block.mark) and mark == block.mark:sub(1, 1):rep(#mark) then
        block.close, block = i, nil
      end
    else
      local indent, mark, label = opening(line)
      if mark then
        block = { open = i, indent = indent, mark = mark, label = label }
        out[#out + 1] = block
      end
    end
  end
  return out
end

return M
