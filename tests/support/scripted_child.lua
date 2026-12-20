-- Runs inside the nvim that compose_spec.lua drives. Its "agent" does what the
-- request says, through the real tool server:
--   edit <json list of edits>   applies them in one call
--   each <json list of edits>   one call per edit, always against v1
--   other [path, edit...]       opens that file and applies the edits to it
--   use [name, args...]         calls those tools, one after another; results: _G.results
--   hold                        runs until stopped
--   die                         the agent crashes
--   anything else               streams "answer N to: <request>"
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.o.swapfile = false
_G.notes, _G.prompts, _G.gate = {}, {}, true
vim.notify = function(message)
  table.insert(_G.notes, message)
end

--- Everything tandem shows in the buffer: text below lines, or the spinner's.
function _G.view(kind)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(_G.file, -1, 0, -1, { details = true })) do
    for _, line in ipairs(kind == "spinner" and { m[4].virt_text } or m[4].virt_lines or {}) do
      out[#out + 1] = ("%d:"):format(m[2] + 1) .. table.concat(vim.tbl_map(function(chunk)
        return chunk[1]
      end, line))
    end
  end
  return table.concat(out, "\n")
end

--- What is shown in the log besides its text, such as the spinner.
function _G.view_log()
  local out = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):match("^tandem://") then
      out[#out + 1] = vim.inspect(vim.api.nvim_buf_get_extmarks(b, -1, 0, -1, { details = true }))
    end
  end
  return table.concat(out)
end

local function open(opts, emit)
  _G.opens = (_G.opens or 0) + 1
  emit({ type = "ready", model = opts.model or "fake/small" })
  local asked = 0
  _G.opened = opts
  local function use(name, arguments, next)
    local call = { name = name, arguments = arguments }
    local body = vim.json.encode({ jsonrpc = "2.0", id = 1, method = "tools/call", params = call })
    local auth = "Authorization: Bearer " .. opts.tools.token
    vim.system({ "curl", "-s", "--noproxy", "*", "-H", auth, "-d", body, opts.tools.url }, {}, vim.schedule_wrap(next))
  end
  local function edit(edits, next)
    use("edit_buffer", { version = "v1", edits = edits }, next)
  end
  local function done(text, cancelled)
    emit({ type = "done", text = text, cancelled = cancelled or false })
  end
  return {
    send = function(prompt)
      table.insert(_G.prompts, prompt)
      asked = asked + 1
      if prompt:match("^Request:\ndie\n") then
        return emit({ type = "exit", message = "boom" })
      end
      emit({ type = "started" })
      local verb, list = prompt:match("^Request:\n(%a+) (%[.-%])\n\n")
      if verb == "other" then
        local edits = vim.json.decode(list)
        use("open_file", { path = table.remove(edits, 1) }, function(opened)
          local version = vim.json.decode(opened.stdout).result.content[1].text:match("version (v%d+)")
          use("edit_buffer", { version = version, edits = edits }, function()
            done("did it")
          end)
        end)
      elseif verb == "use" then
        local calls = vim.json.decode(list)
        _G.results = {}
        local function step()
          local name = table.remove(calls, 1)
          if not name then
            return done("used them")
          end
          use(name, table.remove(calls, 1), function(answer)
            local result = vim.json.decode(answer.stdout).result
            table.insert(_G.results, (result.isError and "refused: " or "") .. result.content[1].text)
            step()
          end)
        end
        vim.schedule(function()
          vim.wait(5000, function() -- the test holds it until it has typed something
            return not _G.gate_use
          end, 2)
          step()
        end)
      elseif verb then
        local edits = vim.json.decode(list)
        local batches = verb == "each" and vim.tbl_map(function(e)
          return { e }
        end, edits) or { edits }
        local function step(i)
          if not batches[i] then
            return done("did it")
          end
          edit(batches[i], function()
            step(i + 1)
          end)
        end
        -- The test opens the gate once it has made its own changes.
        vim.schedule(function()
          vim.wait(0)
          local timer = assert(vim.uv.new_timer())
          timer:start(0, 2, vim.schedule_wrap(function()
            if _G.gate and not timer:is_closing() then
              timer:close()
              step(1)
            end
          end))
        end)
      elseif not prompt:match("^Request:\nhold\n") then
        local answer = _G.reply_with or ("answer %d to: %s"):format(asked, prompt:match("^Request:\n([^\n]*)"))
        emit({ type = "text", text = answer:sub(1, 5), message = 1 })
        emit({ type = "text", text = answer:sub(6), message = 1 })
        done(answer)
      end
    end,
    steer = function(text)
      done("steered: " .. text)
    end,
    cancel = function()
      done("", true)
    end,
    models = function(callback)
      vim.schedule(function()
        callback({ { id = "fake/big", name = "Big" }, { id = "fake/small", name = "Small" } })
      end)
    end,
    close = function()
      _G.closed = (_G.closed or 0) + 1
    end,
  }
end

require("tandem.core.backend").register("scripted", function()
  return { capabilities = { tools = true, read_only = true, steer = true, models = true }, open = open }
end)
-- The same, but it cannot take anything in while it is working.
require("tandem.core.backend").register("plain", function()
  return { capabilities = { tools = true, read_only = true, models = true }, open = open }
end)
require("tandem").setup({ backend = "scripted", bookmark = _G.bookmark, keys = { files = "<C-b>", harness = "<C-x>", compose = "<C-g>", chat = "<C-t>", stop = "<C-s>", model = "<C-y>" } })
