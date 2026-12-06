-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **Wi-Fi's arcs, filled to the signal** (`docs/wifi.html`, the Deskbar's
-- legend; `docs/statusicons.html`, roadmap 6zl): one drawing for every
-- place that shows a network - the Network window's rows, quick settings'
-- list and the Deskbar's strip - so the three say a signal the same way.
--
--   local arcs = use("/Kosmos/Libraries/wifiarcs.lua")
--   arcs.draw(g, x, y, size, bars, ink, dim)     -- 0 to 3 arcs in `ink`
--   arcs.draw(g, x, y, size, 3, amber, nil, "joining")   -- dashed
--   arcs.draw(g, x, y, size, 0, ink, nil, "off")         -- struck through
--
-- **Drawn, not a picture.** The line icons are Lucide's, rendered once per
-- size by a browser (`tools/lineicons.py`), and Lucide has a Wi-Fi of each
-- strength but no way to grey the arcs a weak signal lacks while the dot
-- stays: the mockup's arcs are two inks in one glyph. So they are three
-- polylines and a dot in the view's coordinates, Lucide's geometry in its
-- 24-unit box - the dot at (12, 19), the arcs about it at radii 5, 9.2 and
-- 13.4, 45 degrees either side of straight up - scaled to `size`.

local M = {}

local RADII = { 5, 9.2, 13.4 }
local SPAN = math.rad(45)
local STEPS = 10

-- The points of one arc, flat, in the box at `x, y` scaled by `k`.
local function arc_points(x, y, k, r, from, to)
  local xy = {}

  for i = 0, STEPS do
    local a = from + (to - from) * i / STEPS

    xy[#xy + 1] = x + (12 + r * math.sin(a)) * k
    xy[#xy + 1] = y + (19 - r * math.cos(a)) * k
  end

  return xy
end

--
-- `bars` arcs from the inside out in `ink`, the rest in `dim` (or left out
-- when `dim` is nil); `how` "joining" draws every arc dashed in `ink`, and
-- "off" every arc in `ink` and a stroke across them, the mockup's "Off, or
-- nothing joined".
--
function M.draw(g, x, y, size, bars, ink, dim, how)
  local k = size / 24
  local width = math.max(1.5, 2 * k)
  local dot = math.max(1.5, 1.6 * k)

  for i, r in ipairs(RADII) do
    local colour = (how or i <= (bars or 0)) and ink or dim

    if colour then
      if how == "joining" then
        -- Dashes: the arc in five pieces, every other one drawn.
        for d = 0, 4, 2 do
          local from = -SPAN + 2 * SPAN * d / 5
          local to = -SPAN + 2 * SPAN * (d + 1) / 5

          g:polyline(arc_points(x, y, k, r, from, to), width, colour)
        end
      else
        g:polyline(arc_points(x, y, k, r, -SPAN, SPAN), width, colour)
      end
    end
  end

  g:fill_round(math.floor(x + 12 * k - dot + 0.5), math.floor(y + 19 * k - dot + 0.5),
               math.floor(2 * dot + 0.5), math.floor(2 * dot + 0.5), ink,
               math.floor(dot + 0.5))

  if how == "off" then
    g:polyline({ x + 3 * k, y + 3 * k, x + 21 * k, y + 21 * k }, width, ink)
  end
end

--
-- **The padlock**, for a network that needs a password, beside a row's
-- name: the line icon `secure` (Lucide's `lock`), as the mockup draws it.
--
function M.lock(g, x, y, size, ink)
  g:line_icon(x, y, "secure", ink, size or 15)
end

return M
