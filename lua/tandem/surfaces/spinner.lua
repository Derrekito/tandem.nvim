--- Animates a status text. Modelled on agent-mode.nvim's spinner.lua (MIT, see CREDITS.md).
local Spinner = {}
Spinner.__index = Spinner

local M = {}

local FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local FRAME_MS = 100

--- on_frame(text) is called with every frame, text being what to show.
function M.new(on_frame)
  return setmetatable({ _on_frame = on_frame, _frame = 0 }, Spinner)
end

--- Change what it says; nil stops it, with no more frames.
function Spinner:set(text)
  self._text = text
  if not text then
    if self._timer then
      self._timer:close()
      self._timer = nil
    end
    return
  end
  if not self._timer then
    self._timer = assert(vim.uv.new_timer())
    self._timer:start(0, FRAME_MS, vim.schedule_wrap(function()
      if self._text then
        self._frame = self._frame % #FRAMES + 1
        self._on_frame(("  %s %s"):format(FRAMES[self._frame], self._text))
      end
    end))
  end
end

return M
