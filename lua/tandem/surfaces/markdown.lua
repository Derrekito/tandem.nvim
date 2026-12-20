--- Tree-sitter highlighting of Markdown, as chunks of virtual text.
---
--- Adapted from agent-mode.nvim, lua/agent_mode/answer.lua at 9680a10
--- (https://github.com/leostera/agent-mode.nvim).
--- Copyright (c) 2026 Leo Ostera, MIT License; see licenses/agent-mode.txt.

local M = {}

local function is_fence(line)
  return line:match("^%s*```") or line:match("^%s*~~~")
end

-- Captures that carry no colour of their own.
local SKIPPED_CAPTURES = { spell = true, nospell = true, conceal = true, none = true }

local function mark_concealed(hidden, node, line_count)
  local start_row, start_col, end_row, end_col = node:range()
  if start_row == end_row and start_row < line_count then
    for col = start_col + 1, end_col do
      hidden[start_row + 1][col] = true
    end
  end
end

--- The group that has the colour for a capture: @function.make, or else @function. nvim
--- does this itself, except in windows with 'winhighlight'.
local function group_for(name, lang)
  local group = "@" .. name .. "." .. lang
  while group and vim.tbl_isempty(vim.api.nvim_get_hl(0, { name = group, create = false })) do
    group = group:match("^(.+)%.[^.]+$")
  end
  return group or "@" .. name
end

local function mark_capture_group(groups, fences, lines, lang, name, node)
  local group = group_for(name, lang)
  local injected = lang ~= "markdown" and lang ~= "markdown_inline"
  local start_row, start_col, end_row, end_col = node:range()
  for row = start_row, math.min(end_row, #lines - 1) do
    -- An injected language's range can spill onto the closing fence.
    if not (injected and fences[row + 1]) then
      local line = lines[row + 1]
      local first = row == start_row and start_col or 0
      local last = row == end_row and end_col or #line
      for col = first + 1, math.min(last, #line) do
        groups[row + 1][col] = group
      end
    end
  end
end

local function collect_tree_highlights(tree, language_tree, text, lines, groups, hidden, fences, conceal)
  local lang = language_tree:lang()
  local query = vim.treesitter.query.get(lang, "highlights")
  if not query then
    return
  end
  for id, node, metadata in query:iter_captures(tree:root(), text, 0, -1) do
    local name = query.captures[id]
    local replacement = metadata and (metadata.conceal or (metadata[id] and metadata[id].conceal))
    -- Only Markdown's own markup: queries for code can conceal too, such as JSON quotes.
    if conceal and lang:match("^markdown") and name == "conceal" and (replacement == nil or replacement == "") then
      mark_concealed(hidden, node, #lines)
    elseif not SKIPPED_CAPTURES[name] and not name:match("^_") then
      mark_capture_group(groups, fences, lines, lang, name, node)
    end
  end
end

local function build_line_chunks(line, row_groups, row_hidden, base_group)
  local chunks = {}
  local start, current = 1, row_groups[1]
  local function flush(last)
    local piece = {}
    for col = start, last do
      if not row_hidden[col] then
        piece[#piece + 1] = line:sub(col, col)
      end
    end
    local hl = current and { base_group, current } or base_group
    chunks[#chunks + 1] = { table.concat(piece), hl }
  end
  for col = 2, #line + 1 do
    local group = row_groups[col]
    if col > #line or group ~= current then
      flush(col - 1)
      start, current = col, group
    end
  end
  if #chunks == 0 then
    chunks[1] = { "", base_group }
  end
  return chunks
end

--- Highlight `lines` as Markdown with tree-sitter, including injected
--- languages in fenced code blocks when their parsers are installed.
--- Returns, for each line, a list of virt_text chunks { text, hl_group }.
--- With `opts.conceal`, what the queries conceal (the ** around bold, the
--- backticks around code) is left out.
--- With `opts.lang` the lines are code in that language instead.
--- @param opts? { conceal: boolean, lang: string }
function M.highlight(lines, base_group, opts)
  local conceal = opts and opts.conceal
  local text = table.concat(lines, "\n")
  -- groups[row][byte] = highlight group; later captures and injected
  -- languages win, as in a buffer.
  local groups, hidden, fences = {}, {}, {}
  for row = 1, #lines do
    groups[row] = {}
    hidden[row] = {}
    fences[row] = not (opts and opts.lang) and is_fence(lines[row]) and true or false
  end

  local ok, parser = pcall(vim.treesitter.get_string_parser, text, opts and opts.lang or "markdown")
  if ok and parser then
    pcall(function()
      parser:parse(true)
      parser:for_each_tree(function(tree, language_tree)
        collect_tree_highlights(tree, language_tree, text, lines, groups, hidden, fences, conceal)
      end)
    end)
  end

  local result = {}
  for row, line in ipairs(lines) do
    result[row] = build_line_chunks(line, groups[row], hidden[row], base_group)
  end
  return result
end

return M
