-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- question: a small window that asks a person to allow something.
--
--   local win, why = question.show(name, asks, text, on_answer, said)
--   if win then win:run() end
--
-- `name` is the window's title, `asks` the question and `text` what it means.
-- `on_answer` gets true for Allow, and false for Don't Allow or Escape. `said`
-- begins the line that prints where the two buttons are. `yes` and `no` are
-- other words for them.

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme
local W, PAD, FOOT = 420, 20, 58
local question = {}

function question.show(name, asks, text, on_answer, said, yes, no)
  local room = W - 2 * PAD
  local win, why = ui.window{ title = name, w = W, h = 162, centre = true }

  if not win then return nil, why end

  -- Measured once the window is open, which is when its fonts are here.
  local head = ui.wrapped(asks, room, "heading")
  local body = ui.wrapped(text, room, "ui")
  local H = PAD + #head * (gfx.height("heading") + 2) + 8 + #body * (gfx.height("ui") + 4) + FOOT

  win:resize(W, H)

  local words = ui.view{ x = 0, y = 0, w = W, h = H - FOOT }

  function words:draw(g)
    local y = PAD

    g:fill(0, 0, self.w, self.h, theme.window)

    for _, line in ipairs(head) do
      g:text(PAD, y, line, theme.text, theme.window, "heading")
      y = y + gfx.height("heading") + 2
    end

    y = y + 8

    for _, line in ipairs(body) do
      g:text(PAD, y, line, theme.text_dim, theme.window, "ui")
      y = y + gfx.height("ui") + 4
    end
  end

  win:add(words)

  local function answer(on)
    on_answer(on)
    win:close()
  end

  local allow = ui.button{ text = yes or "Allow", go = true, on_click = function() answer(true) end }
  local deny = ui.button{ text = no or "Don't Allow", on_click = function() answer(false) end }

  allow.x, allow.y = W - PAD - allow.w, H - FOOT + 14
  deny.x, deny.y = allow.x - 10 - deny.w, allow.y
  win:add(deny)
  win:add(allow)

  function win:on_key(c)
    if c == 27 then answer(false) return true end
    return false
  end

  print(("%s: asks at %d,%d and %d,%d"):format(said, deny.x + deny.w // 2, deny.y + deny.h // 2,
        allow.x + allow.w // 2, allow.y + allow.h // 2))
  return win
end

return question
