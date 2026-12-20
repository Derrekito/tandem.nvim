--- Choose one from a list that may be long.

--- Returns a function that goes back to typing, if that is what you are doing now.
local function typing_resumer()
  if vim.api.nvim_get_mode().mode:sub(1, 1) ~= "i" then
    return function() end
  end
  local win, cursor = vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(0)
  return vim.schedule_wrap(function()
    if vim.api.nvim_get_current_win() ~= win then
      return
    end
    local is_at_end = cursor[2] >= #vim.api.nvim_get_current_line()
    vim.api.nvim_win_set_cursor(win, cursor)
    vim.cmd.startinsert({ bang = is_at_end })
  end)
end

--- items       the choices
--- title       what they are
--- format      (item) how to show one
--- on_choice   (item) not called if you leave without choosing
return function(spec)
  local resume_typing = typing_resumer()
  -- vim.ui.select is a numbered list unless something replaced it, which is no way to
  -- find one of a hundred. Telescope searches, if you have it.
  local ok, pickers = pcall(require, "telescope.pickers")
  if not ok then
    return vim.ui.select(spec.items, { prompt = spec.title, format_item = spec.format }, function(item)
      if item then
        spec.on_choice(item)
      end
      resume_typing()
    end)
  end
  local actions = require("telescope.actions")
  pickers
    .new({}, {
      prompt_title = spec.title .. " for tandem",
      finder = require("telescope.finders").new_table({
        results = spec.items,
        entry_maker = function(item)
          return { value = item, display = spec.format(item), ordinal = spec.format(item) }
        end,
      }),
      sorter = require("telescope.config").values.generic_sorter({}),
      attach_mappings = function(prompt_bufnr)
        vim.api.nvim_create_autocmd("BufWinLeave", { buffer = prompt_bufnr, once = true, callback = resume_typing })
        actions.select_default:replace(function()
          local entry = require("telescope.actions.state").get_selected_entry()
          actions.close(prompt_bufnr)
          if entry then
            spec.on_choice(entry.value)
          end
        end)
        return true
      end,
    })
    :find()
end
