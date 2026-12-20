--- The tools an agent gets, as MCP definitions. Each `run(workspace, args, finish)` returns
--- text for the agent, or nil and an error it can act on. If it returns neither, it calls
--- finish with them later. Those with `drives` need a workspace that may drive the editor.
local search = require("tandem.editor.search")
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
  {
    name = "search_project",
    description = "Search the project on disk: for text in its files, with `pattern` (a regular expression), or for "
      .. "files by name, with only `glob`. Skips ignored files. Returns path:line:text, or paths.",
    inputSchema = {
      type = "object",
      properties = {
        pattern = { type = "string" },
        glob = { type = "string", description = "Only files that match, such as *.lua or src/**/*.ts" },
        path = { type = "string", description = "A folder of the project; default: all of it" },
      },
    },
    run = function(ws, args, finish)
      if type(args.pattern) ~= "string" and type(args.glob) ~= "string" then
        return nil, "give a pattern, a glob, or both"
      end
      local folder, why = ws:folder(args.path)
      if not folder then
        return nil, why
      end
      -- Short paths start from where the agent works, as they do for the other tools.
      local prefix = folder ~= vim.uv.fs_realpath(ws:cwd()) and folder .. "/" or ""
      search(folder, { pattern = args.pattern, glob = args.glob, prefix = prefix }, finish)
    end,
  },
  {
    name = "look_around",
    drives = true,
    description = "See the user's windows, with their numbers, files and the lines on screen, the files that are open, "
      .. "and their harpoon list if they have one.",
    inputSchema = { type = "object", properties = vim.empty_dict() },
    run = function(ws)
      return ws.drive.look()
    end,
  },
  {
    name = "show_place",
    drives = true,
    description = "Take the user to a file, at the given lines, which are highlighted: exactly those it is about, such as the "
      .. "function they asked for. Only when they asked for that or agreed "
      .. "to it. `where` is how they want it: here (in the window they are in), vertical (a split to the right), "
      .. "horizontal (a split below) or tab. The cursor stays in the chat.",
    inputSchema = {
      type = "object",
      properties = {
        path = { type = "string" },
        start_line = { type = "integer", minimum = 1 },
        end_line = { type = "integer", minimum = 1 },
        where = { type = "string", enum = { "here", "vertical", "horizontal", "tab" } },
        window = { type = "integer", description = "Start from this window instead, by its number in look_around" },
      },
      required = { "path" },
    },
    run = function(ws, args)
      if type(args.path) ~= "string" or args.path == "" then
        return nil, "path must be a string"
      end
      local bufnr, is_new = ws:load(args.path)
      if not bufnr then
        return nil, ("Not shown: %s."):format(is_new)
      elseif is_new then
        vim.api.nvim_buf_delete(bufnr, { force = true })
        return nil, args.path .. " does not exist"
      end
      return ws.drive.show(bufnr, {
        first = tonumber(args.start_line),
        last = tonumber(args.end_line),
        where = args.where or "here",
        window = tonumber(args.window),
      })
    end,
  },
  {
    name = "list_places",
    drives = true,
    description = "Put several places in the user's quickfix list and open it, for them to step through, such as everywhere "
      .. "something is used.",
    inputSchema = {
      type = "object",
      properties = {
        title = { type = "string" },
        places = {
          type = "array",
          minItems = 1,
          items = {
            type = "object",
            properties = {
              path = { type = "string" },
              line = { type = "integer", minimum = 1 },
              text = { type = "string", description = "What is there, in a few words, or the line itself" },
            },
            required = { "path", "line", "text" },
          },
        },
      },
      required = { "title", "places" },
    },
    run = function(ws, args)
      local items, left_out = {}, {}
      for _, place in ipairs(type(args.places) == "table" and args.places or {}) do
        local path, why = ws:find(tostring(place.path))
        if path then
          items[#items + 1] = { filename = path, lnum = tonumber(place.line) or 1, text = tostring(place.text or "") }
        else
          left_out[#left_out + 1] = why
        end
      end
      local notes = #left_out > 0 and "\nLeft out: " .. table.concat(left_out, "; ") or ""
      if #items == 0 then
        return nil, "There was nothing to list." .. notes
      end
      ws.drive.list(tostring(args.title or "places"), items)
      return ("Listed %d."):format(#items) .. notes
    end,
  },
  {
    name = "bookmark",
    drives = true,
    description = "Add a file to the user's harpoon list, or remove it. Without a path: the file they are in.",
    inputSchema = {
      type = "object",
      properties = {
        path = { type = "string" },
        action = { type = "string", enum = { "add", "remove" } },
      },
      required = { "action" },
    },
    run = function(ws, args)
      local bufnr
      if args.path and args.path ~= "" then
        local is_new
        bufnr, is_new = ws:load(args.path)
        if not bufnr then
          return nil, is_new
        end
      end
      return ws.drive.bookmark(bufnr, args.action)
    end,
  },
  {
    name = "close_window",
    drives = true,
    description = "Close one of the user's windows, by its number in look_around. The file stays open, and unsaved changes "
      .. "are kept.",
    inputSchema = {
      type = "object",
      properties = { window = { type = "integer" } },
      required = { "window" },
    },
    run = function(ws, args)
      return ws.drive.close(tonumber(args.window))
    end,
  },
  {
    name = "go_back",
    drives = true,
    description = "Undo the last show_place that is still in effect: back to where the user was, or the split or tab closed.",
    inputSchema = { type = "object", properties = vim.empty_dict() },
    run = function(ws)
      return ws.drive.back()
    end,
  },
  {
    name = "propose_command",
    drives = true,
    description = "For what no other tool does: suggest one command, which runs only if the user says yes. kind is nvim, for "
      .. "Ex commands (one per line), or shell, for a command in the project's folder, such as running its tests. They "
      .. "see the exact command once you have finished, so call this last, say in a sentence what it is for, and stop. "
      .. "Its output comes with their next message.",
    inputSchema = {
      type = "object",
      properties = {
        kind = { type = "string", enum = { "nvim", "shell" } },
        command = { type = "string" },
      },
      required = { "kind", "command" },
    },
    run = function(ws, args)
      if args.kind ~= "nvim" and args.kind ~= "shell" then
        return nil, "kind must be nvim or shell"
      elseif type(args.command) ~= "string" or vim.trim(args.command) == "" then
        return nil, "command must be a string"
      end
      return ws.drive.propose({ kind = args.kind, text = vim.trim(args.command), cwd = ws:cwd() })
    end,
  },
}
