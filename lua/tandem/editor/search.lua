--- Searches a folder, with ripgrep or else git. Never in .git, nor in .env files.
local MAX_LINES, MAX_WIDTH = 200, 300
local TIMEOUT_MS = 20000

local function with_ripgrep(args)
  local cmd = { "rg", "--no-config", "--hidden", "--color=never", "--no-messages" }
  if args.pattern then
    vim.list_extend(cmd, { "--line-number", "--no-heading", "--with-filename", "--smart-case", "--max-columns=1000" })
  else
    cmd[#cmd + 1] = "--files"
  end
  if args.glob and args.glob ~= "" then
    cmd[#cmd + 1] = "--glob=" .. args.glob
  end
  vim.list_extend(cmd, { "--iglob=!.git", "--iglob=!.env", "--iglob=!.env.*" }) -- last, so that these win
  return vim.list_extend(cmd, args.pattern and { "--regexp=" .. args.pattern, "./" } or { "./" })
end

local function with_git(args)
  local files = { "--", args.glob and args.glob ~= "" and ":(glob)**/" .. args.glob or "." }
  vim.list_extend(files, { ":(exclude,icase,glob)**/.env", ":(exclude,icase,glob)**/.env.*" })
  local cmd = args.pattern and { "git", "grep", "--untracked", "-nIE", "--no-color", "-e", args.pattern }
    or { "git", "ls-files", "--cached", "--others", "--exclude-standard" }
  return vim.list_extend(cmd, files)
end

--- args: pattern, glob, or both; prefix: what to put before each path. Calls finish(text), or finish(nil, why).
return function(folder, args, finish)
  local cmd = vim.fn.executable("rg") == 1 and with_ripgrep(args) or with_git(args)
  local lines, rest, is_cut = {}, "", false
  local process
  local function read(_, chunk)
    rest = rest .. (chunk or "\n")
    for line in rest:gmatch("([^\n]+)\n") do
      if #lines == MAX_LINES then
        is_cut = true
        return process and process:kill("sigterm")
      end
      lines[#lines + 1] = ((args.prefix or "") .. line:gsub("^%./", "")):sub(1, MAX_WIDTH)
    end
    rest = rest:match("[^\n]*$")
  end
  local ok, started = pcall(vim.system, cmd, { cwd = folder, stdout = read, timeout = TIMEOUT_MS }, vim.schedule_wrap(function(result)
    if #lines == 0 then
      if result.code > 1 or result.signal ~= 0 then
        local why = vim.trim(result.stderr or "")
        return finish(nil, "the search failed: " .. (why ~= "" and why or "it took too long"))
      end
      return finish("Nothing found in " .. folder)
    end
    local head = ("In %s%s:\n"):format(folder, is_cut and (", the first %d"):format(MAX_LINES) or "")
    finish(head .. table.concat(lines, "\n"))
  end))
  if not ok then
    return finish(nil, "the search could not start: " .. tostring(started))
  end
  process = started
end
