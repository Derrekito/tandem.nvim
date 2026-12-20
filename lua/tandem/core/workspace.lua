--- What one task may see and change in the editor.
---
--- Every text shown to the agent is a numbered version. Edits name the version
--- they were written for, so they still land correctly after you, or another
--- task, changed the buffer.
local edit = require("tandem.core.edit")
local project = require("tandem.core.project")

local Workspace = {}
Workspace.__index = Workspace

local M = {}

--- spec.buffer     the buffer that may be edited; others once the agent has opened them
--- spec.cwd        where the agent works, which its relative paths start from; default: nvim's
--- spec.on_open    called with (bufnr) when the agent opens another
--- spec.on_edit    called with (bufnr, ranges) after each edit; ranges are { from, to }
--- spec.drive      what the agent may do to your windows, if anything: see surfaces/drive.lua
function M.new(spec)
  return setmetatable({
    _buffer = spec.buffer,
    _cwd = spec.cwd or vim.fn.getcwd(),
    _on_open = spec.on_open or function() end,
    _on_edit = spec.on_edit or function() end,
    drive = spec.drive,
    _may_edit = { [spec.buffer] = true },
    _versions = {},
    _ticks = {}, -- by buffer: changedtick right after our last edit
  }, Workspace)
end

function M.name_of(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name ~= "" and vim.fn.fnamemodify(name, ":.") or "[unnamed]"
end

--- Number lines first..last of `lines`, the way the agent refers to them.
function M.numbered(lines, first, last)
  local out = {}
  for i = math.max(first or 1, 1), math.min(last or #lines, #lines) do
    out[#out + 1] = ("%d\t%s"):format(i, lines[i])
  end
  return table.concat(out, "\n")
end

--- Record a buffer's current text, unsaved changes included.
--- Returns { id, bufnr, name, lines }.
function Workspace:snapshot(bufnr)
  bufnr = bufnr or self._buffer
  local version = {
    id = "v" .. (vim.tbl_count(self._versions) + 1),
    bufnr = bufnr,
    name = M.name_of(bufnr),
    lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false),
  }
  self._versions[version.id] = version
  return version
end

--- The buffer of that version as it is now, or of the task if that one is gone.
function Workspace:refresh(id)
  local seen = self._versions[id]
  return self:snapshot(seen and vim.api.nvim_buf_is_loaded(seen.bufnr) and seen.bufnr or nil)
end

--- The loaded buffer that shows this file, if any.
local function find_open(path, cwd)
  local wanted = project.absolute(path, cwd)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      if vim.fs.normalize(vim.api.nvim_buf_get_name(bufnr)) == wanted or M.name_of(bufnr) == path then
        return bufnr
      end
    end
  end
end

--- Snapshot an open file by path, or return nil and why not.
function Workspace:read(path)
  local bufnr = find_open(path, self._cwd)
  if not bufnr then
    return nil, path .. " is not open in the editor; read the file instead, or use open_file to change it"
  end
  return self:snapshot(bufnr)
end

--- Returns the buffer, or nil and why not.
local function load_buffer(path)
  local existed = vim.fn.bufexists(path) == 1
  local bufnr = vim.fn.bufadd(path)
  local ok, err = pcall(function()
    vim.cmd(("silent call bufload(%d)"):format(bufnr))
  end)
  -- Other errors come from your autocommands; the text is there all the same.
  if not ok and tostring(err):match("E325") then
    vim.api.nvim_buf_delete(bufnr, { force = true, unload = existed })
    return nil, "another program is editing that file, or left a swap file behind"
  elseif not vim.api.nvim_buf_is_loaded(bufnr) then
    return nil, "that file could not be opened"
  end
  vim.bo[bufnr].buflisted = true
  return bufnr
end

--- Load a file of the project, without a window.
--- Returns the buffer and whether the file is new, or nil and why not.
function Workspace:load(path)
  local bufnr, is_new = find_open(path, self._cwd), false
  if not (bufnr and vim.bo[bufnr].buflisted) then -- if listed, you opened it yourself
    local full, why = project.resolve(path, self._buffer, self._cwd)
    if not full then
      return nil, why
    end
    is_new = why
    local err
    bufnr, err = find_open(full, self._cwd), nil
    if not bufnr then
      bufnr, err = load_buffer(full)
    end
    if not bufnr then
      return nil, err
    end
  end
  if vim.bo[bufnr].buftype ~= "" then
    return nil, path .. " is not a file"
  end
  return bufnr, is_new
end

--- The full path of an existing file of the project, or nil and why not.
function Workspace:find(path)
  local bufnr = find_open(path, self._cwd)
  if bufnr and vim.bo[bufnr].buflisted then
    return vim.api.nvim_buf_get_name(bufnr)
  end
  local full, why = project.resolve(path, self._buffer, self._cwd)
  if full and why then
    return nil, path .. " does not exist"
  end
  return full, why
end

--- The folder to search: the project, or `path` in it. Returns nil and why not.
function Workspace:folder(path)
  return project.folder(path, self._buffer, self._cwd)
end

function Workspace:cwd()
  return self._cwd
end

--- Snapshot a file the user has gone to, which may then be edited like the first. Returns
--- nil if it may hold secrets: being in it is not the same as showing it.
function Workspace:visit(bufnr)
  if project.is_private(vim.fs.basename(vim.api.nvim_buf_get_name(bufnr))) then
    return nil
  end
  self._may_edit[bufnr] = true
  return self:snapshot(bufnr)
end

--- Open a file of the project, so that it may be edited. Nothing is saved.
--- Returns a snapshot and whether the file is new, or nil and why not.
function Workspace:open(path)
  local bufnr, is_new = self:load(path)
  if not bufnr then
    return nil, is_new
  end
  if not self._may_edit[bufnr] then
    self._may_edit[bufnr] = true
    self._on_open(bufnr)
  end
  return self:snapshot(bufnr), is_new
end

--- Apply edits written for version `id`. They join the undo step of the edits before,
--- unless new_step was called or something else changed the buffer in between.
--- Returns the new version and the changed ranges, or nil and why not.
function Workspace:edit(id, edits)
  local seen = self._versions[id]
  if not seen then
    return nil, ("there is no version %s; use one you were given"):format(tostring(id))
  end
  local bufnr = seen.bufnr
  if not self._may_edit[bufnr] then
    return nil, ("%s may not be edited yet; open it with open_file first"):format(seen.name)
  end
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    return nil, "the user closed the buffer"
  end
  if not vim.bo[bufnr].modifiable then
    return nil, "the buffer is not modifiable"
  end

  local live = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local changes, err = edit.parse(edits, #seen.lines)
  if changes then
    changes, err = edit.rebase(changes, seen.lines, live)
  end
  if not changes then
    return nil, err
  end
  changes = edit.minimise(changes, live)

  local ranges = {}
  if #changes > 0 then
    vim.api.nvim_buf_call(bufnr, function()
      if self._ticks[bufnr] == vim.b.changedtick then
        vim.cmd.undojoin()
      else
        M.break_undo()
      end
      ranges = edit.apply(bufnr, changes)
      M.break_undo() -- what you type next is yours, not part of this step
    end)
    self._ticks[bufnr] = vim.api.nvim_buf_get_changedtick(bufnr)
    self._on_edit(bufnr, ranges)
  end
  return self:snapshot(bufnr), ranges
end

function Workspace:new_step()
  self._ticks = {}
end

--- End the current undo step, also in the middle of insert mode (:help undo-break).
function M.break_undo()
  vim.cmd("let &l:undolevels = &l:undolevels")
end

return M
