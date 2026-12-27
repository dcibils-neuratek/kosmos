-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- playcontrols: a play button, the time, and a bar to move along.
--
--   local controls = use("/Kosmos/Libraries/playcontrols.lua")
--   local at = controls.at(24, 300, 500)         -- where the parts go
--   controls.draw(g, at, player)
--   controls.press(at, player, x, y)             -- "play", "pause", "seek" or nil
--
-- `player` is what plays: `{ on, at, total, play, pause, seek }`, the first
-- three the state now and the rest functions. Preview's songs and films
-- are drawn with it.

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme

local controls = {}

-- "3:07", from seconds.
function controls.clock(seconds)
  seconds = math.max(0, math.floor(seconds or 0))
  return ("%d:%02d"):format(seconds // 60, seconds % 60)
end

-- The button and the bar, `w` wide from `x`, `y`.
function controls.at(x, y, w)
  return { button = { x = x, y = y, d = 34 },
           bar = { x = x + 34 + 12 + 40, y = y + 17, w = math.max(40, w - 34 - 12 - 80) } }
end

function controls.draw(g, at, p)
  local b, bar = at.button, at.bar

  g:fill_round(b.x, b.y, b.d, b.d, theme.text, b.d // 2)

  if p.on then
    g:fill(b.x + 11, b.y + 10, 4, 14, theme.window)
    g:fill(b.x + 19, b.y + 10, 4, 14, theme.window)
  else
    g:triangle(b.x + 13, b.y + 9, b.x + 13, b.y + 25, b.x + 25, b.y + 17, theme.window)
  end

  local now = math.min(p.total, p.at)
  local done = p.total > 0 and math.floor(bar.w * now / p.total) or 0

  g:text(bar.x - 40, bar.y - gfx.font.h // 2, controls.clock(now), theme.text_dim)
  g:fill_round(bar.x, bar.y - 2, bar.w, 4, theme.line_soft, 2)
  g:fill_round(bar.x, bar.y - 2, math.max(4, done), 4, theme.text, 2)
  g:text(bar.x + bar.w + 8, bar.y - gfx.font.h // 2, controls.clock(p.total), theme.text_dim)
end

-- A press at `x`, `y` done, and what it did. The button plays and pauses;
-- the bar goes to where it was pressed.
function controls.press(at, p, x, y)
  local b, bar = at.button, at.bar

  if x >= b.x and x < b.x + b.d and y >= b.y and y < b.y + b.d then
    if p.on then p.pause() else p.play() end
    return p.on and "pause" or "play"
  end

  if p.total > 0 and x >= bar.x and x < bar.x + bar.w and math.abs(y - bar.y) <= 8 then
    p.seek(p.total * (x - bar.x) / bar.w)
    return "seek"
  end
end

return controls
