-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- The mini player (`docs/player.html`, section 9): a player's window folded
-- to its cover, its song, three buttons and the time bar. It draws and is
-- pressed; what is playing and what a button does are the application's.
--
--   local mini = miniplayer.view{
--     now = function() return { title =, by =, badge =, at =, length =, playing = } end,
--     cover = function(g, x, y, size) end,
--     act = function(name) end,       -- "prev", "play", "next"
--     seek = function(part) end,      -- 0 to 1
--     open = function() end,          -- the cover or the song's name clicked
--     menu = function() return items end }

local ui = use("/Kosmos/Libraries/ui.lua")
local clock = use("/Kosmos/Libraries/clock.lua")

local miniplayer = { W = 380, H = 118 }

local PAD, COVER, GAP = 14, 64, 12

local function inside(r, x, y)
  return x >= r.x - 4 and x < r.x + r.w + 4 and y >= r.y - 4 and y < r.y + r.h + 4
end

-- The three buttons, drawn centred on `x`, `y`: `size` tall, in `ink`.
function miniplayer.glyph(g, name, x, y, size, ink)
  local x0, y0 = x - size // 2, y - size // 2
  local bar = math.max(2, size // 6)

  if name == "pause" then
    g:fill(x0 + 1, y0, bar + 1, size, ink)
    g:fill(x0 + size - bar - 2, y0, bar + 1, size, ink)
  elseif name == "play" then
    g:triangle(x0 + 1, y0, x0 + 1, y0 + size, x0 + size, y0 + size / 2, ink)
  elseif name == "next" then
    g:triangle(x0, y0, x0, y0 + size, x0 + size - bar - 1, y0 + size / 2, ink)
    g:fill(x0 + size - bar, y0, bar, size, ink)
  else
    g:fill(x0, y0, bar, size, ink)
    g:triangle(x0 + size, y0, x0 + size, y0 + size, x0 + bar + 1, y0 + size / 2, ink)
  end
end

-- Where everything is in a view `w` wide.
local function places(w)
  local x, y = PAD + COVER + GAP, PAD + 38
  local side = 40

  return {
    song = { x = PAD, y = PAD, w = w - 2 * PAD, h = 34 },
    cover = { x = PAD, y = PAD, w = COVER, h = COVER },
    prev = { x = x, y = y + 5, w = 18, h = 18 },
    play = { x = x + 30, y = y, w = 28, h = 28 },
    next = { x = x + 70, y = y + 5, w = 18, h = 18 },
    bar = { x = PAD + side, y = PAD + COVER + 17, w = w - 2 * (PAD + side), h = 4 },
  }
end

function miniplayer.view(spec)
  local v = ui.view{ x = 0, y = 0, w = miniplayer.W, h = miniplayer.H,
                     follow = { "left", "right", "top", "bottom" } }

  v.focusable = true

  function v:draw(g)
    local theme = ui.theme
    local at = places(self.w)
    local now = spec.now()
    local x = at.prev.x
    local room = self.w - PAD - x

    g:fill(0, 0, self.w, self.h, theme.raised)
    g:frame_round(0, 0, self.w, self.h, theme.line, theme.radius.window)
    spec.cover(g, at.cover.x, at.cover.y, COVER)

    g:text(x, PAD, ui.fitted(now.title or "Nothing playing", room, "text"),
           now.title and theme.text or theme.text_dim, nil, "text")
    if now.by then
      g:text(x, PAD + gfx.height("text") + 1, ui.fitted(now.by, room, "ui"), theme.text_dim, nil, "ui")
    end

    miniplayer.glyph(g, "prev", at.prev.x + 9, at.prev.y + 9, 13, theme.text)
    g:fill_round(at.play.x, at.play.y, at.play.w, at.play.h, theme.text, at.play.w // 2)
    miniplayer.glyph(g, now.playing and "pause" or "play",
                     at.play.x + 14 + (now.playing and 0 or 1), at.play.y + 14, 12, theme.raised)
    miniplayer.glyph(g, "next", at.next.x + 9, at.next.y + 9, 13, theme.text)

    if now.badge then
      local bw = gfx.measure(now.badge, "ui")

      g:text(self.w - PAD - bw, at.play.y + (28 - gfx.height("ui")) // 2, now.badge,
             theme.text_dim, nil, "ui")
    end

    local b, length = at.bar, now.length or 0
    local part = self.held or (length > 0 and math.min(1, (now.at or 0) / length)) or 0
    local ty = b.y + 2 - gfx.height("ui") // 2
    local total = clock.duration(length)

    g:text(PAD, ty, clock.duration(self.held and self.held * length or now.at or 0),
           theme.text_dim, nil, "ui")
    g:text(self.w - PAD - gfx.measure(total, "ui"), ty, total, theme.text_dim, nil, "ui")
    g:fill_round(b.x, b.y, b.w, b.h, theme.track, 2)
    g:fill_round(b.x, b.y, math.floor(b.w * part), b.h, theme.text, 2)
    if now.title then g:fill_round(b.x + math.floor(b.w * part) - 5, b.y - 3, 10, 10, theme.text, 5) end
  end

  -- What a click at `x`, `y` does: its key and the function, or nil.
  local function target(x, y)
    local at = places(v.w)

    for _, name in ipairs({ "prev", "play", "next" }) do
      if inside(at[name], x, y) then return name, function() spec.act(name) end end
    end

    if inside(at.cover, x, y) or inside(at.song, x, y) then return "song", spec.open end

    return nil
  end

  -- A press on the bar is held until it is let go; one on nothing moves the
  -- window, which has no title bar to take hold of.
  function v:mouse(action, x, y)
    local b = places(self.w).bar

    if action == "press" and inside(b, x, y) or self.held then
      self.held = math.max(0, math.min(1, (x - b.x) / b.w))

      if action == "release" then
        spec.seek(self.held)
        self.held = nil
      end

      return true
    end

    if action == "press" and not target(x, y) then
      fs.send("/Running/wm", { type = "move_begin", window = self.window.handle, x = x, y = y })
      return true
    end

    return ui.click(self, action, x, y, target)
  end

  function v:on_context(x, y)
    local win = self.window

    win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, spec.menu())
    return true
  end

  return v
end

return miniplayer
