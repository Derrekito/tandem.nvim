--- The instruction files that apply in `folder`: its own and those above it, up to the
--- project's root. Nearest first. `names` defaults to AGENTS.md.
return function(folder, names)
  local root = vim.fs.root(folder, ".git") or folder
  return vim.fs.find(names or "AGENTS.md", { path = folder, upward = true, stop = vim.fs.dirname(root), limit = math.huge })
end
