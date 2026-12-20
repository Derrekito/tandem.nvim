--- Puts a request into words: what you asked, and what you were looking at.
local workspace = require("tandem.core.workspace")

local M = {}

-- More than this around the cursor is left for the agent to read if it needs to.
local CONTEXT_LINES = 400
local MAX_DIAGNOSTICS = 20
local SMALL_DIFF = 2000 -- bytes; up to here it is worth sending even if the whole text is shorter

local function diagnostic_lines(bufnr, keep)
  local out = {}
  for _, d in ipairs(vim.diagnostic.get(bufnr)) do
    if keep(d.lnum + 1) and #out < MAX_DIAGNOSTICS then
      local severity = (vim.diagnostic.severity[d.severity] or "note"):lower()
      local source = d.source and (" from " .. d.source) or ""
      local code = d.code and (" [%s]"):format(d.code) or ""
      out[#out + 1] = ("- line %d, %s%s%s: %s"):format(d.lnum + 1, severity, source, code, d.message)
    end
  end
  return out
end

local function other_modified_buffers(bufnr)
  local names = {}
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.bo[other]
    if other ~= bufnr and vim.api.nvim_buf_is_loaded(other) and bo.modified and bo.buftype == "" then
      names[#names + 1] = workspace.name_of(other)
    end
  end
  return names
end

local function earlier_turns(earlier)
  return vim.tbl_map(function(turn)
    return ("User: %s\nYou: %s"):format(turn.request, turn.text)
  end, earlier or {})
end

local function describe(version)
  local filetype = vim.bo[version.bufnr].filetype
  return ("%s (%s), version %s, %d lines"):format(
    version.name,
    filetype ~= "" and filetype or "no filetype",
    version.id,
    #version.lines
  )
end

--- Collects paragraphs; add(heading, lines) leaves out empty ones.
local function paragraphs(request)
  local parts = { "Request:\n" .. request }
  return parts, function(heading, lines)
    if #lines > 0 then
      parts[#parts + 1] = heading .. "\n" .. table.concat(lines, "\n")
    end
  end
end

--- The lines around first..last, numbered.
local function excerpt(version, first, last)
  first, last = math.max(first - CONTEXT_LINES, 1), math.min(last + CONTEXT_LINES, #version.lines)
  return ("Lines %d-%d:"):format(first, last), { workspace.numbered(version.lines, first, last) }
end

--- version  from workspace:snapshot()
--- focus    { first, last, column, selected }
--- earlier  list of { request, text }, for an agent that was not there for them
function M.build(request, version, focus, earlier)
  local bufnr = version.bufnr
  local parts, add = paragraphs(request)
  add("Earlier in this conversation:", earlier_turns(earlier))
  parts[#parts + 1] = "Buffer: " .. describe(version)
  parts[#parts + 1] = focus.selected and ("Selected: lines %d-%d"):format(focus.first, focus.last)
    or ("Cursor: line %d, column %d"):format(focus.first, focus.column)

  local function in_focus(line)
    return line >= focus.first and line <= focus.last
  end
  add("Diagnostics the user sees there:", diagnostic_lines(bufnr, in_focus))
  add("Diagnostics elsewhere in the buffer:", diagnostic_lines(bufnr, function(line)
    return not in_focus(line)
  end))
  add("Also open with unsaved changes (use read_buffer):", other_modified_buffers(bufnr))

  add(excerpt(version, focus.first, focus.last))
  return table.concat(parts, "\n\n")
end

--- A whole file and where the user is in it: what changed since `seen`, if the agent was
--- shown it before, rather than everything again.
local function show_file(parts, add, heading, version, seen, focus)
  parts[#parts + 1] = heading .. describe(version)
  parts[#parts + 1] = ("Cursor: line %d, column %d. On screen: lines %d-%d"):format(
    focus.line,
    focus.column,
    focus.top,
    focus.bottom
  )
  add("Diagnostics the user sees at the cursor:", diagnostic_lines(version.bufnr, function(line)
    return line == focus.line
  end))

  if seen and vim.deep_equal(seen.lines, version.lines) then
    parts[#parts + 1] = ("It has not changed since version %s."):format(seen.id)
    return
  end
  if seen then
    local function join(lines)
      return table.concat(lines, "\n") .. "\n"
    end
    local diff = vim.text.diff(join(seen.lines), join(version.lines), { ctxlen = 2 })
    if #diff < math.max(#join(version.lines), SMALL_DIFF) then
      add(("Changed since version %s, your own edits included (read_buffer gives line numbers):"):format(seen.id), { diff })
      return
    end
  end
  add(excerpt(version, focus.line, focus.line))
end

--- For a message in a chat about a document, or about the project it is in.
--- document, at   { version, seen, focus }: seen is the version the agent was shown last, if
---                any, and focus { line, column, top, bottom } the cursor and the lines on
---                screen. `at` is the file the user is in, if that is another one
function M.chat(message, document, at, earlier)
  local parts, add = paragraphs(message)
  add("Earlier in this conversation:", earlier_turns(earlier))
  show_file(parts, add, "Document: ", document.version, document.seen, document.focus)
  if at then
    show_file(parts, add, "The user is now in another file, which is what \"this file\" and \"here\" mean: ", at.version, at.seen, at.focus)
  end
  add("Also open with unsaved changes (use read_buffer):", other_modified_buffers(document.version.bufnr))
  return table.concat(parts, "\n\n")
end

return M
