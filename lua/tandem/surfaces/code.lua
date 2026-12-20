--- Colours code by the label on its fence, which an agent may spell in many ways, with
--- tree-sitter or, for languages without a parser, nvim's older syntax files.
local markdown = require("tandem.surfaces.markdown")

local M = {}

local FILETYPES = {
  console = "sh",
  csharp = "cs",
  docker = "dockerfile",
  golang = "go",
  shell = "sh",
  viml = "vim",
}

local function parser_for(filetype)
  local lang = vim.treesitter.language.get_lang(filetype) or filetype
  local ok, found = pcall(vim.treesitter.language.add, lang)
  if ok and found and vim.treesitter.query.get(lang, "highlights") then
    return lang
  end
end

local function match(filename)
  local ok, filetype = pcall(vim.filetype.match, { filename = filename })
  return ok and filetype or nil
end

--- Whether nvim's own Markdown highlighting knows the label.
function M.is_native(label)
  return label ~= "" and parser_for(label:lower()) ~= nil
end

--- Returns "parser" or "syntax" and its name, or nil if the label says nothing.
local function resolve(label)
  local name = label:lower():match("^[%w_+#-]+")
  if not name then
    return nil
  end
  local guesses = { name }
  for _, filetype in pairs({ FILETYPES[name] or false, match("x." .. name) or false, match(label) or false }) do
    if filetype then
      guesses[#guesses + 1] = filetype
    end
  end
  for _, filetype in ipairs(guesses) do
    local lang = parser_for(filetype)
    if lang then
      return "parser", lang
    end
  end
  for _, filetype in ipairs(guesses) do
    if #vim.api.nvim_get_runtime_file("syntax/" .. filetype .. ".vim", false) > 0 then
      return "syntax", filetype
    end
  end
end

local function with_syntax(lines, filetype, base)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, true, lines)
  local out = {}
  local ok = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent runtime! syntax/" .. filetype .. ".vim")
    for row, line in ipairs(lines) do
      local chunks, current = {}, nil
      for col = 1, #line do
        local group = vim.fn.synIDattr(vim.fn.synIDtrans(vim.fn.synID(row, col, 1)), "name")
        if group ~= current then
          chunks[#chunks + 1] = { "", group ~= "" and { base, group } or base }
          current = group
        end
        chunks[#chunks][1] = chunks[#chunks][1] .. line:sub(col, col)
      end
      out[row] = #chunks > 0 and chunks or { { "", base } }
    end
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  return ok and out or nil
end

-- Answers are drawn again and again while they stream in.
local cache, cached = {}, 0

--- Chunks { text, highlight } for each line, or nil if the language is not known.
function M.highlight(lines, label, base)
  local key = table.concat({ label, base, table.concat(lines, "\n") }, "\0")
  if cache[key] == nil then
    if cached >= 100 then
      cache, cached = {}, 0
    end
    local how, name = resolve(label)
    local result
    if how == "parser" then
      result = markdown.highlight(lines, base, { lang = name })
    elseif how == "syntax" then
      result = with_syntax(lines, name, base)
    end
    cache[key], cached = result or false, cached + 1
  end
  return cache[key] and vim.deepcopy(cache[key]) or nil
end

return M
