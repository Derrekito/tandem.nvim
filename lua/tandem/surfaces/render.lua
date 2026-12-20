--- Lays out Markdown for reading, as lines that can be shown as virtual text or put
--- in a buffer with the same look.
---
--- A line is { chunks, pad, block }:
---   chunks  list of { text, highlight }: the line's real text, what you would copy
---   pad     columns to its left that are only for show
---   block   for code: { lang }, the block it belongs to; its lines' text is the exact source
local fences = require("tandem.util.fences")
local code = require("tandem.surfaces.code")
local markdown = require("tandem.surfaces.markdown")

local M = {}

local CODE_PAD = 2
local TABSTOP = 8

local width_of = vim.fn.strdisplaywidth

function M.text_of(line)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, line.chunks))
end

--- Remove `n` bytes from the front of a chunk list.
local function drop(chunks, n)
  local out = {}
  for _, chunk in ipairs(chunks) do
    local text = chunk[1]
    if n < #text then
      out[#out + 1] = { text:sub(n + 1), chunk[2] }
    end
    n = math.max(n - #text, 0)
  end
  return out
end

--- Split chunks into words, each a list of chunks, since a word can change
--- highlight halfway. Words too long for a line are cut.
local function words_of(chunks, room)
  local words, word, used = {}, nil, 0
  local function finish()
    words[#words + 1], word, used = word, nil, 0
  end
  for _, chunk in ipairs(chunks) do
    for space, text in chunk[1]:gmatch("(%s*)(%S*)") do
      if space ~= "" and word then
        finish()
      end
      while text ~= "" do
        local part = text
        if used + width_of(part) > room then
          part = vim.fn.strcharpart(text, 0, math.max(room - used, 1))
        end
        word = word or {}
        word[#word + 1] = { part, chunk[2] }
        used = used + width_of(part)
        text = text:sub(#part + 1)
        if text ~= "" then
          finish()
        end
      end
    end
  end
  if word then
    finish()
  end
  return words
end

--- Wrap chunks to `width`. `first` and `rest` are chunks to start the first and the
--- following lines with, of equal width.
function M.wrap(chunks, width, first, rest, base)
  local indent = 0
  for _, chunk in ipairs(first) do
    indent = indent + width_of(chunk[1])
  end
  local room = math.max(width - indent, 10)
  local out, line, used = {}, vim.list_slice(first), 0
  for _, word in ipairs(words_of(chunks, room)) do
    local size = 0
    for _, chunk in ipairs(word) do
      size = size + width_of(chunk[1])
    end
    if used > 0 and used + 1 + size > room then
      out[#out + 1] = { chunks = line, pad = 0 }
      line, used = vim.list_slice(rest), 0
    end
    if used > 0 then
      line[#line + 1] = { " ", base }
      used = used + 1
    end
    vim.list_extend(line, word)
    used = used + size
  end
  out[#out + 1] = { chunks = line, pad = 0 }
  return out
end

local function cells_of(text)
  local cells = {}
  for cell in text:gsub("^%s*|", ""):gsub("|%s*$", ""):gmatch("([^|]*)|?") do
    cells[#cells + 1] = vim.trim(cell)
  end
  if cells[#cells] == "" then
    cells[#cells] = nil -- gmatch ends with an empty match
  end
  return cells
end

--- Lay out table rows (lists of cells, the first being the header), or return nil if
--- they do not fit.
local function table_lines(rows, width, base)
  local widths = {}
  for _, row in ipairs(rows) do
    for i, cell in ipairs(row) do
      widths[i] = math.max(widths[i] or 0, width_of(cell))
    end
  end
  local total = 3 * (#widths - 1)
  for _, w in ipairs(widths) do
    total = total + w
  end
  if total > width then
    return nil
  end
  local out = {}
  for i, row in ipairs(rows) do
    local chunks = {}
    for c, w in ipairs(widths) do
      local cell = row[c] or ""
      local padding = c < #widths and (" "):rep(w - width_of(cell)) or ""
      chunks[#chunks + 1] = { cell .. padding, i == 1 and "TandemRequest" or base }
      if c < #widths then
        chunks[#chunks + 1] = { " │ ", "TandemBorder" }
      end
    end
    out[#out + 1] = { chunks = chunks, pad = 0 }
    if i == 1 then
      local rule = vim.tbl_map(function(w)
        return ("─"):rep(w)
      end, widths)
      out[#out + 1] = { chunks = { { table.concat(rule, "─┼─"), "TandemBorder" } }, pad = 0 }
    end
  end
  return out
end

local function is_separator(line)
  return line ~= nil and line:match("^[%s|:%-]+$") ~= nil and line:match("%-") ~= nil and line:match("|") ~= nil
end

--- Show where links go: the address is worth copying, and hiding it loses it.
local function spell_out_links(line)
  if line:find("`", 1, true) then
    return line
  end
  return (line:gsub("!?%[([^%]]+)%]%((%S-)%)", function(text, url)
    return text == url and url or ("%s (%s)"):format(text, url)
  end))
end

--- Lay out `text`, `width` columns wide. `base` is the highlight of plain text.
function M.markdown(text, width, base)
  local source, blocks, inside = vim.split(text, "\n", { plain = true }), {}, {}
  for _, block in ipairs(fences.find(source)) do
    blocks[block.open] = block
    for row = block.open, block.close or #source do
      inside[row] = true
    end
  end
  for row, line in ipairs(source) do
    source[row] = inside[row] and line or spell_out_links(line)
  end
  local styled = markdown.highlight(source, base, { conceal = true })

  local out = {}
  local function add(lines)
    vim.list_extend(out, lines)
  end

  local i = 1
  while i <= #source do
    local line, chunks = source[i], styled[i]

    if blocks[i] then
      local fence = blocks[i]
      local block, lines = { lang = fence.label }, {}
      for row = i + 1, (fence.close or #source + 1) - 1 do
        -- A block in a list is indented with it; that is not part of the code.
        local extra = math.min(#source[row]:match("^%s*"), #fence.indent)
        lines[#lines + 1] = source[row]:sub(extra + 1)
      end
      local coloured = code.highlight(lines, fence.label, base)
      for n, plain in ipairs(lines) do
        out[#out + 1] = {
          chunks = coloured and coloured[n] or { { plain, base } },
          pad = #fence.indent + CODE_PAD,
          block = block,
        }
      end
      i = fence.close or #source
    elseif line:match("|") and is_separator(source[i + 1]) then
      local first, rows = i, {}
      while i <= #source and source[i]:match("|") do
        if i ~= first + 1 then
          rows[#rows + 1] = cells_of(M.text_of({ chunks = styled[i] }))
        end
        i = i + 1
      end
      i = i - 1
      local lines = table_lines(rows, width, base)
      if lines then
        add(lines)
      else -- too wide: one line per cell, under its heading
        for r = 2, #rows do
          for c, cell in ipairs(rows[r]) do
            if cell ~= "" then
              local name = { { (rows[1][c] or "") .. ": ", "TandemRequest" }, { cell, base } }
              add(M.wrap(name, width, { { c == 1 and "• " or "  ", base } }, { { "  ", base } }, base))
            end
          end
        end
      end
    elseif line:match("^%s*[-*_][-*_%s]+$") and #line:gsub("%s", "") >= 3 then
      add({ { chunks = { { ("─"):rep(width), "TandemBorder" } }, pad = 0 } })
    elseif line:match("^#+%s") then
      local plain = M.text_of({ chunks = chunks }):gsub("^#+%s*", "")
      add(M.wrap({ { plain, "TandemRequest" } }, width, {}, {}, base))
    else
      local indent = line:match("^%s*")
      local bullet = line:match("^%s*([-*+]%s+)")
      local number = line:match("^%s*(%d+[.)]%s+)")
      local quote = line:match("^%s*(>%s?)")
      local body = M.text_of({ chunks = chunks })
      local lead = #body:match("^%s*")
      local first, rest = { { indent, base } }, { { indent, base } }
      if bullet or number then
        local shown = bullet and "• " or number
        -- Highlighting can conceal the marker, so measure what is there.
        lead = #(body:match("^%s*[-*+]%s+") or body:match("^%s*%d+[.)]%s+") or body:match("^%s*"))
        first = { { indent, base }, { shown, "TandemBorder" } }
        rest = { { indent .. (" "):rep(width_of(shown)), base } }
      elseif quote then
        lead = #(body:match("^%s*>%s?") or "")
        first = { { indent, base }, { "▎ ", "TandemBorder" } }
        rest = first
      end
      add(M.wrap(drop(chunks, lead), width, first, rest, base))
    end
    i = i + 1
  end

  while #out > 0 and not out[#out].block and vim.trim(M.text_of(out[#out])) == "" do
    out[#out] = nil
  end
  return out
end

--- A line as virtual text, with its padding, filled to `width` if it is code.
function M.virtual(line, width)
  local base = line.block and "TandemCode" or nil
  local chunks = line.pad > 0 and { { (" "):rep(line.pad), base } } or {}
  local used = line.pad
  for _, chunk in ipairs(line.chunks) do
    local hl = chunk[2]
    if base then
      hl = vim.list_extend({ base }, type(hl) == "table" and vim.list_slice(hl, 2) or {})
    end
    -- nvim does not align tabs in virtual text, so do it here as a buffer would.
    local text = chunk[1]:gsub("([^\t]*)(\t?)", function(before, tab)
      used = used + width_of(before)
      local fill = tab ~= "" and TABSTOP - used % TABSTOP or 0
      used = used + fill
      return before .. (" "):rep(fill)
    end)
    chunks[#chunks + 1] = { text, hl }
  end
  if base and used < width then
    chunks[#chunks + 1] = { (" "):rep(width - used), base }
  end
  return chunks
end

--- Fill `bufnr` with lines, looking the same as their virtual form.
function M.to_buffer(bufnr, ns, lines)
  vim.bo[bufnr].tabstop = TABSTOP
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, true, vim.tbl_map(M.text_of, lines))
  for row, line in ipairs(lines) do
    local col = 0
    for _, chunk in ipairs(line.chunks) do
      if chunk[2] and chunk[1] ~= "" then
        for _, group in ipairs(type(chunk[2]) == "table" and chunk[2] or { chunk[2] }) do
          vim.api.nvim_buf_set_extmark(bufnr, ns, row - 1, col, { end_col = col + #chunk[1], hl_group = group })
        end
      end
      col = col + #chunk[1]
    end
    if line.pad > 0 then
      vim.api.nvim_buf_set_extmark(bufnr, ns, row - 1, 0, {
        virt_text = { { (" "):rep(line.pad) } },
        virt_text_pos = "inline",
        right_gravity = false,
      })
    end
    if line.block then
      vim.api.nvim_buf_set_extmark(bufnr, ns, row - 1, 0, { line_hl_group = "TandemCode" })
    end
  end
end

return M
