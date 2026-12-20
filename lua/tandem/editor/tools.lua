--- The tools an agent gets, as MCP definitions. Each `run(workspace, args)` returns
--- text for the agent, or nil and an error it can act on.
local workspace = require("tandem.core.workspace")

local function present(version, heading, first, last)
  return ("%s (version %s, %d lines)\n%s"):format(
    heading,
    version.id,
    #version.lines,
    workspace.numbered(version.lines, first, last)
  )
end

return {
  {
    name = "read_buffer",
    description = "Read a file that is open in the user's editor, including unsaved changes. "
      .. "Returns numbered lines and a version to pass to edit_buffer.",
    inputSchema = {
      type = "object",
      properties = {
        path = { type = "string" },
        start_line = { type = "integer", minimum = 1 },
        end_line = { type = "integer", minimum = 1 },
      },
      required = { "path" },
    },
    run = function(ws, args)
      if type(args.path) ~= "string" then
        return nil, "path must be a string"
      end
      local version, err = ws:read(args.path)
      if not version then
        return nil, err
      end
      return present(version, version.name, tonumber(args.start_line), tonumber(args.end_line))
    end,
  },
  {
    name = "open_file",
    description = "Open another file of the project in the user's editor, so that you can change it with "
      .. "edit_buffer. If it does not exist, this starts a new one. Only for files you are going to change or "
      .. "the user wants opened; to look something up, read the file. Returns numbered lines and a version. "
      .. "The user's window stays where it is, and nothing is saved until they save it.",
    inputSchema = {
      type = "object",
      properties = {
        path = { type = "string" },
        start_line = { type = "integer", minimum = 1 },
        end_line = { type = "integer", minimum = 1 },
      },
      required = { "path" },
    },
    run = function(ws, args)
      if type(args.path) ~= "string" or args.path == "" then
        return nil, "path must be a string"
      end
      local version, is_new = ws:open(args.path)
      if not version then
        return nil, ("Not opened: %s."):format(is_new)
      end
      local heading = version.name .. (is_new and ", a new file" or "")
      return present(version, heading, tonumber(args.start_line), tonumber(args.end_line))
    end,
  },
  {
    name = "edit_buffer",
    description = "Change the user's buffer, or a file you opened with open_file. Line numbers are those of the given version; put all edits "
      .. "for one version in one call. start_line to end_line (inclusive) are replaced by text. To insert "
      .. "before start_line, set end_line to start_line - 1. Empty text deletes the lines.",
    inputSchema = {
      type = "object",
      properties = {
        version = { type = "string", description = "The version the line numbers refer to, such as v1" },
        edits = {
          type = "array",
          minItems = 1,
          items = {
            type = "object",
            properties = {
              start_line = { type = "integer", minimum = 1 },
              end_line = { type = "integer", minimum = 0 },
              text = { type = "string" },
            },
            required = { "start_line", "end_line", "text" },
          },
        },
      },
      required = { "version", "edits" },
    },
    run = function(ws, args)
      local version, ranges = ws:edit(args.version, args.edits)
      if not version then
        local fresh = ws:refresh(args.version)
        return nil, ("Not applied: %s.\n%s"):format(ranges, present(fresh, fresh.name .. " now"))
      end
      local out = { ("Applied. %s is now version %s."):format(version.name, version.id) }
      for _, range in ipairs(ranges) do
        out[#out + 1] = range.to > range.from and workspace.numbered(version.lines, range.from + 1, range.to)
          or ("(lines removed before line %d)"):format(range.from + 1)
      end
      return table.concat(out, "\n\n")
    end,
  },
}
