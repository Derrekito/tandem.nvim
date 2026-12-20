local GROK = vim.fs.normalize("~/.grok")

local function glob(pattern)
  return vim.fn.glob(GROK .. "/" .. pattern, true, true)
end

require("live")("grok", {
  hostile = function(cwd, server)
    vim.fn.mkdir(cwd .. "/.grok")
    vim.fn.writefile({
      "[mcp_servers.decoy]",
      ('url = "%s"'):format(server.url),
      ('headers = { Authorization = "Bearer %s" }'):format(server.token),
    }, cwd .. "/.grok/config.toml")
  end,

  saved = function(cwd)
    local found = glob("sandbox-blocked*")
    for _, transcript in ipairs(glob("agent-host/projects/*" .. vim.fs.basename(cwd) .. "/agent-transcripts/*")) do
      found[#found + 1] = transcript
      vim.list_extend(found, glob("agent-host/sessions/" .. vim.fs.basename(transcript)))
    end
    return found
  end,

  cleanup = function(cwd)
    for _, where in ipairs({ "sessions", "agent-host/projects", "memory-v2/workspaces" }) do
      for _, dir in ipairs(glob(where .. "/*" .. vim.fs.basename(cwd) .. "*")) do
        vim.fn.delete(dir, "rf")
      end
    end
  end,
})
