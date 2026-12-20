--- Which files an agent may open, by path. A buffer you have open yourself is not
--- subject to this.
local M = {}

local MAX_BYTES = 1024 * 1024
local SNIFFED = 8192

--- The full path of what an agent that works in `cwd` calls `path`.
function M.absolute(path, cwd)
  path = vim.fs.normalize(path)
  return vim.fs.normalize(vim.startswith(path, "/") and path or vim.fs.joinpath(cwd, path))
end

--- Where the file is, links followed. A file that does not exist yet needs its folder.
local function locate(path, cwd)
  local full = M.absolute(path, cwd)
  local real = vim.uv.fs_realpath(full)
  if real then
    return real
  elseif vim.uv.fs_lstat(full) then
    return nil, path .. " is a broken link"
  end
  local folder = vim.uv.fs_realpath(vim.fs.dirname(full))
  if not folder then
    return nil, "the folder of " .. path .. " does not exist, and only the user can create it"
  end
  return vim.fs.joinpath(folder, vim.fs.basename(full))
end

--- The projects at hand: that of the buffer, and that of the agent's working directory.
local function roots(bufnr, cwd)
  local found = {}
  local function add(folder, fallback)
    local root = folder and vim.fs.root(folder, ".git") or fallback
    found[#found + 1] = root and vim.uv.fs_realpath(root)
  end
  local name = vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) or ""
  if name ~= "" then
    add(vim.fs.dirname(name), vim.fs.dirname(name))
  end
  add(cwd, cwd)
  -- Your home is not a project, nor is anything it is in.
  local home = vim.uv.fs_realpath(vim.uv.os_homedir())
  return vim.tbl_filter(function(root)
    return not (home and vim.fs.relpath(root, home))
  end, found)
end

--- The folder `path` inside one of those projects, or the project itself; or nil and why not.
function M.folder(path, bufnr, cwd)
  local found = roots(bufnr, cwd)
  if path == nil or path == "" then
    return found[#found], "there is no project here"
  end
  local real, err = locate(path, cwd)
  if not real then
    return nil, err
  end
  for _, root in ipairs(found) do
    if vim.fs.relpath(root, real) then
      return real
    end
  end
  return nil, path .. " is outside the project"
end

--- Whether a file of that name may hold secrets.
function M.is_private(name)
  return name == ".env" or name:match("^%.env%.") and name ~= ".env.example"
end

local function is_binary(path)
  local file = io.open(path, "rb")
  local start = file and file:read(SNIFFED) or ""
  if file then
    file:close()
  end
  return start:find("\0", 1, true) ~= nil
end

--- The full path of a text file that may be opened for a task on `bufnr`, whose agent
--- works in `cwd`, and whether it is new; or nil and why not.
function M.resolve(path, bufnr, cwd)
  local real, err = locate(path, cwd)
  if not real then
    return nil, err
  end
  local inside
  for _, root in ipairs(roots(bufnr, cwd)) do
    inside = inside or vim.fs.relpath(root, real)
  end
  if not inside then
    return nil, path .. " is outside the project; the user can open it themselves"
  elseif vim.list_contains(vim.split(real, "/"), ".git") then
    return nil, "files in .git are off limits"
  elseif M.is_private(vim.fs.basename(real)) then
    return nil, path .. " may hold secrets; the user can open it themselves"
  end
  local stat = vim.uv.fs_stat(real)
  if not stat then
    return real, true
  elseif stat.type ~= "file" then
    return nil, path .. " is not a file"
  elseif stat.size > MAX_BYTES or is_binary(real) then
    return nil, path .. " is too large, or not text"
  end
  return real, false
end

return M
