--- A small box at the cursor to type a request in.
local back = require("tandem.surfaces.back")

local M = {}

local WIDTH, MAX_HEIGHT = 64, 12

--- on_submit(text) or on_cancel() is called once, after the box is gone and you are
--- back in the window you came from, with opts.resume also in that mode and place. Returns a function to change the title.
function M.open(opts)
  local origin = vim.api.nvim_get_current_win()
  local was_inserting = vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
  local go_back = back()
  local cursor = vim.api.nvim_win_get_cursor(origin)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "tandem_prompt"

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = math.min(WIDTH, vim.o.columns - 4),
    height = 1,
    style = "minimal",
    border = "rounded",
    title = " " .. opts.title .. " ",
    footer = " Enter send · Ctrl-J new line · Esc Esc close ",
    footer_pos = "right",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true

  local finished = false
  local function finish(callback, ...)
    if finished then
      return
    end
    finished = true
    vim.cmd.stopinsert()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if go_back() then
      -- stopinsert takes effect after this, and then moves the cursor left in this
      -- window, so put things back in the next cycle.
      vim.schedule(function()
        if not opts.resume or vim.api.nvim_get_current_win() ~= origin then
          return
        end
        pcall(vim.api.nvim_win_set_cursor, origin, cursor)
        if was_inserting then
          vim.cmd(opts.at_line_end and "startinsert!" or "startinsert")
        end
      end)
    end
    callback(...)
  end

  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    if text == "" then
      finish(opts.on_cancel)
    else
      finish(opts.on_submit, text)
    end
  end
  local function cancel()
    finish(opts.on_cancel)
  end

  vim.keymap.set({ "n", "i" }, "<CR>", submit, { buffer = buf })
  vim.keymap.set("i", "<C-j>", "<C-g>u<CR>", { buffer = buf })
  vim.keymap.set("i", "<S-CR>", "<C-g>u<CR>", { buffer = buf })
  vim.keymap.set("n", "<Esc>", cancel, { buffer = buf })
  vim.keymap.set("n", "q", cancel, { buffer = buf })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = buf,
    callback = function()
      local height = vim.api.nvim_win_text_height(win, {}).all
      vim.api.nvim_win_set_height(win, math.min(math.max(height, 1), MAX_HEIGHT))
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, callback = cancel })

  vim.cmd.startinsert()
  return function(title)
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_set_config(win, { title = " " .. title .. " " })
    end
  end
end

return M
