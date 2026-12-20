--- Newline-delimited JSON: one object per LF-terminated line.
local M = {}

--- Returns a function to feed raw stdout chunks. It calls `on_record(table)` for
--- each complete line and `on_bad(line)` for lines that are not JSON objects.
function M.reader(on_record, on_bad)
  local partial = {}
  return function(chunk)
    local from = 1
    while true do
      local lf = chunk:find("\n", from, true)
      if not lf then
        break
      end
      partial[#partial + 1] = chunk:sub(from, lf - 1)
      local line = table.concat(partial):gsub("\r$", "")
      partial = {}
      from = lf + 1
      if line ~= "" then
        local ok, record = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
        if ok and type(record) == "table" then
          on_record(record)
        else
          on_bad(line)
        end
      end
    end
    if from <= #chunk then
      partial[#partial + 1] = chunk:sub(from)
    end
  end
end

function M.encode(record)
  return vim.json.encode(record) .. "\n"
end

return M
