-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The UI kit: a view tree, follow modes, and widgets.
--
--   local ui = use("/Kosmos/Libraries/ui.lua")
--
--   local win = ui.window{ title = "example", w = 400, h = 240 }
--   win:add(ui.label{ x = 12, y = 12, text = "Hello" })
--   win:add(ui.button{ x = 12, y = 40, w = 120, text = "Press me",
--                      on_click = function() ... end })
--   win:run()
--
--------------------------------------------------------------------------
-- What this is, and what it deliberately is not.
--
-- `ui.md` 16.2 and 16.6. A view is a rectangle with children and a draw
-- handler, and drawing produces *commands* rather than pixels: `gc:fill`
-- and `gc:text` append tables to a list, and `paint.lua` runs the list
-- into the window's own region, in this process, with the C primitives
-- (`ui.paint_ops`); the window manager is told only that a frame is
-- finished, and where. Nothing in Lua here touches a pixel or computes a
-- pixel offset - `gfx.md` 19.3, and the pitch is not width * 4.
--
-- The region holds two buffers and `commit` swaps them, so the window
-- server only ever shows a finished frame and nobody takes a lock - where
-- BeOS handed the application a pointer into the app_server's buffer with
-- a lock around it.
--------------------------------------------------------------------------

local theme = use("/Kosmos/Libraries/theme.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")

local ui = { theme = theme }

--
-- The two clock rates, asked once.
--
-- `sys.ticks()` is the counter and every timeout is in scheduler ticks, so
-- anything converting between them needs both. They are read on first use
-- rather than at load: this is a library, and a process that never opens a
-- window should not pay a `/Devices/cpu` read for it. The lazy default used to
-- do that read *every pass* of every window's loop, which is a syscall a
-- hundred times a second to learn a number that cannot change.
--
local cached_tick_hz, cached_per_tick

local function ui_tick_hz()
  if not cached_tick_hz then
    cached_tick_hz = (sys.info() or {}).tick_hz or 100
  end

  return cached_tick_hz
end

--
-- **How long "again" is**, for a second click: Preferences' double-click
-- speed (its Mouse page, `roadmap.md` 6zi), in the counter's ticks, read
-- from the machine rather than assumed. The window manager tells a window
-- the span when it opens and again when it changes (`clicks`), so nothing
-- here asks in the middle of a click. **A second until it is set**: the tree
-- measured why it is a whole second and not half of one under QEMU (its
-- comment, and `ui.md` 16.8c). Every double click in the kit - a tree's, a
-- list's, a header's - and those applications count themselves read this.
--
local double_click_ms = 1000
local cached_counter_hz

local function ui_again()
  if not cached_counter_hz then
    cached_counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  end

  return cached_counter_hz * double_click_ms // 1000
end

-- The same span for an application that counts its own presses - Maps' map,
-- Groove's knobs - so a double click is one speed everywhere.
function ui.double_click_ticks() return ui_again() end

-- The span, set: what the window manager said, held to what a person could
-- mean by a double click.
local function set_double_click(ms)
  ms = math.tointeger(tonumber(ms))

  if ms and ms >= 100 and ms <= 2000 then double_click_ms = ms end
end

local function ui_per_tick()
  if not cached_per_tick then
    local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

    cached_per_tick = math.max(1, hz // ui_tick_hz())
  end

  return cached_per_tick
end

-- The cell `gfx.font` gave when this file loaded. `ui.text` is the one
-- widget that still wraps and steps by it; every other asks `gfx.height()`.
local GW, GH = gfx.font.w, gfx.font.h

--
-- **The fixed layout** (`theme.metrics`, `roadmap.md` 5x): a row, a
-- button and a field are each the height `theme.metrics` says, whatever
-- face is in force. Widgets are those sizes; the words in them are placed by the face - centred in the
-- box by `gfx.height()`, asked when drawn - and a look's faces are chosen
-- to fit. `GH` is the face as it stood when this file loaded, and it used
-- to size rows too, which is how a larger face moved everything below it.
--
local ROW, BUTTON, FIELD = theme.metrics.row, theme.metrics.button,
                           theme.metrics.field

ui.metrics = theme.metrics

-- Where a line of words of the face in force starts, in a box `h` tall.
local function centred(h) return (h - gfx.height()) // 2 end

--------------------------------------------------------------------------
-- The graphics context.
--
-- Accumulates commands with an origin and a clip rectangle, so a view draws
-- in its own coordinates and cannot draw outside itself. The clip is
-- applied here rather than sent along, because the window manager's
-- primitives clip to the *window* and know nothing about views.
--------------------------------------------------------------------------

local gc = {}

--------------------------------------------------------------------------
-- A colour, resolved at the moment it is drawn.
--
-- Widgets take colours as either a number or the *name* of one in the
-- palette, and a name is looked up on every draw. That is what makes an
-- application follow a theme change.
--
-- The distinction matters because the obvious thing does not work:
-- `ui.label{ color = theme.text }` reads the palette once, at
-- construction, and freezes that number. The window then follows a theme
-- change while the label inside it does not - which is how a light theme
-- ended up with near-invisible headings, because they were still holding
-- the dark palette's near-white.
--
-- So: `ui.label{ color = "text_dim" }`, and the widget asks the palette
-- when it draws. A number still works and still means exactly that colour,
-- which is what an application wants when it is drawing something that is
-- not part of the theme at all.
--------------------------------------------------------------------------
--
-- **A window's ground under a glass look** (Liquid Glass LG4): while a
-- window the kit draws is painting and the look is glass, "window" is the
-- look's tint - its ground, and the ground every label and field names for
-- its words - so the whole window is one sheet of glass the window manager
-- frosts, rather than glass with a box of the old colour round each word.
-- What names a colour by number paints it as it is: an application that
-- fills its own ground by hand is an opaque island until it moves to the
-- kit (`docs/astra.md`, Liquid Glass).
--
local glass_ground = nil

local function shade(c)
  if type(c) == "string" then
    if glass_ground and c == "window" then return glass_ground end
    -- A panel more glass than the page beside it: the look's own tint, as
    -- the dock's, where the page's is the tint taken halfway to opaque.
    if glass_ground and c == "panel" then return theme.glass_tint end
    return theme[c]
  end
  return c
end

gc.__index = gc

local function new_gc()
  return setmetatable({ ops = {}, ox = 0, oy = 0,
                        cx = 0, cy = 0, cw = 1 << 30, ch = 1 << 30 }, gc)
end

-- What was drawn and where, in the window: `kind` "words" or "icon", kept
-- only while a script asks (`window:controls`). Cut to what is in sight.
function gc:note(kind, label, x, y, w, h)
  if not self.noted then return end

  local x0, y0 = math.max(x, self.cx), math.max(y, self.cy)
  local x1, y1 = math.min(x + w, self.cx + self.cw), math.min(y + h, self.cy + self.ch)

  if x1 > x0 and y1 > y0 then
    self.noted[#self.noted + 1] = { kind = kind, label = label,
                                    x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
  end
end

-- Enters a child's coordinate system, returning what is needed to leave it.
function gc:push(x, y, w, h)
  local saved = { self.ox, self.oy, self.cx, self.cy, self.cw, self.ch }

  self.ox = self.ox + x
  self.oy = self.oy + y

  -- The new clip is the intersection with the old one, in absolute
  -- coordinates. A child of a clipped parent is clipped by both, which is
  -- the whole point of a tree.
  local nx, ny = self.ox, self.oy
  local x0 = (nx > self.cx) and nx or self.cx
  local y0 = (ny > self.cy) and ny or self.cy
  local x1 = math.min(nx + w, self.cx + self.cw)
  local y1 = math.min(ny + h, self.cy + self.ch)

  self.cx, self.cy = x0, y0
  self.cw = (x1 > x0) and (x1 - x0) or 0
  self.ch = (y1 > y0) and (y1 - y0) or 0

  return saved
end

function gc:pop(saved)
  self.ox, self.oy, self.cx, self.cy, self.cw, self.ch =
    saved[1], saved[2], saved[3], saved[4], saved[5], saved[6]
end

function gc:fill(x, y, w, h, color)
  color = shade(color)
  local ax, ay = self.ox + x, self.oy + y

  -- Clipped here so the command that leaves is already inside the view. A
  -- rectangle entirely outside produces no command at all, which is the
  -- cheapest possible way to draw something invisible.
  local x0 = (ax > self.cx) and ax or self.cx
  local y0 = (ay > self.cy) and ay or self.cy
  local x1 = math.min(ax + w, self.cx + self.cw)
  local y1 = math.min(ay + h, self.cy + self.ch)

  if x1 <= x0 or y1 <= y0 then return end

  self.ops[#self.ops + 1] = { op = "fill", x = x0, y = y0,
                              w = x1 - x0, h = y1 - y0, color = color }
end

-- A colour over what is already drawn, by its own alpha: `0x80000000` is
-- the view half darkened. Clipped as `fill` is.
function gc:wash(x, y, w, h, color)
  color = shade(color)
  local ax, ay = self.ox + x, self.oy + y
  local x0 = (ax > self.cx) and ax or self.cx
  local y0 = (ay > self.cy) and ay or self.cy
  local x1 = math.min(ax + w, self.cx + self.cw)
  local y1 = math.min(ay + h, self.cy + self.ch)

  if x1 <= x0 or y1 <= y0 then return end

  self.ops[#self.ops + 1] = { op = "wash", x = x0, y = y0,
                              w = x1 - x0, h = y1 - y0, color = color }
end

--
-- A rounded rectangle, filled or outlined.
--
-- **Not clipped like `fill` is**, and that is the one difference worth
-- knowing. A rounded shape's corners belong to the whole control, so a
-- rectangle cut down to the visible part would round the *cut* - a button
-- half off the edge of a list would grow a corner in the middle of it. The
-- primitive clips itself against the surface, so what is lost is the view's
-- own clipping, and every caller here draws a control that is inside its
-- view already.
--
--
-- **Clipped like everything else**: the clip in force travels with the op,
-- and the shape is drawn into only that rectangle (`gfx.c`, `round_view`).
-- It did not, and a rounded card or button at a view's edge was drawn past
-- it - the wallpaper carousel's last card, to the window's border. A shape
-- wholly outside the clip is not sent at all.
--
local function round_op(self, kind, x, y, w, h, color, r)
  if w <= 0 or h <= 0 then return end

  local ax, ay = self.ox + x, self.oy + y

  if self.cw and (ax >= self.cx + self.cw or ay >= self.cy + self.ch
                  or ax + w <= self.cx or ay + h <= self.cy) then
    return
  end

  local o = { op = kind, x = ax, y = ay, w = w, h = h, color = shade(color), r = r or 0 }

  if self.cw and (ax < self.cx or ay < self.cy or ax + w > self.cx + self.cw
                  or ay + h > self.cy + self.ch) then
    o.cx, o.cy, o.cw, o.ch = self.cx, self.cy, self.cw, self.ch
  end

  self.ops[#self.ops + 1] = o
end

function gc:fill_round(x, y, w, h, color, r)
  round_op(self, "fill_round", x, y, w, h, color, r)
end

function gc:frame_round(x, y, w, h, color, r)
  round_op(self, "frame_round", x, y, w, h, color, r)
end

--
-- **The longest prefix of `s` that fits in `budget` pixels**, as a byte
-- count and the width it takes, or nil when the string is not valid UTF-8
-- and the caller has to fall back.
--
-- Measured rather than counted, and that is the whole point of it: a
-- proportional face has no cell, so there is no number of characters that
-- means a width. Binary search, so a label costs about four `gfx.measure`
-- calls and a line of a terminal about ten - and the case that matters,
-- text that fits, costs one and never comes here at all.
--
local function fits(s, face, budget)
  local n = utf8.len(s)

  if not n then return nil end

  local lo, hi = 0, n

  while lo < hi do
    local mid = (lo + hi + 1) // 2
    local stop = utf8.offset(s, mid + 1)
    local head = stop and s:sub(1, stop - 1) or s

    if gfx.measure(head, face) <= budget then lo = mid else hi = mid - 1 end
  end

  local stop = utf8.offset(s, lo + 1)
  local bytes = stop and (stop - 1) or #s

  return bytes, gfx.measure(s:sub(1, bytes), face)
end

--
-- `role` picks the face: "ui" when it is not given, "mono" for a terminal,
-- "text" for a paragraph.
--
-- It had no such argument, so every string an application drew went out as
-- an op with no role on it and the compositor drew all of them in the
-- widget font. Choosing a monospace font in the settings changed the
-- setting, changed nothing on screen, and reported success - the terminal
-- kept drawing in whatever the widgets were using, which for a
-- proportional face means the columns it is made of stop lining up.
--
-- Every face `ui.sized` has given out, by its number: the role and size it
-- is, so `gc:text` can send those instead of the number (below).
local sized_back = {}

-- `px` asks for that role's font at a size of its own, which is what a title
-- larger than the three roles needs. **A size crosses, never a face number**:
-- `gfx`'s `role_of` does take a number, so an index would resolve in the
-- compositor's process - where that slot was never loaded - and the text
-- would quietly come out in the 8x16 bitmap. Each side resolves the size
-- against its own pool instead, and measuring happens in the face that draws.
--
-- **And the rule is kept here, not by every caller** (`roadmap.md` 6zm).
-- The IDE's editor measured in the face `ui.sized` gave it and drew in it
-- too - a number - so the Kosmos IDE made larger came out in another font
-- (Diego, on the M700: "making the font larger in the ide changes the font
-- instead of making it larger as it does in the terminal app"). A number
-- `ui.sized` gave out is turned back into its role and size before it
-- becomes an op, so whatever a caller holds, what crosses is a size.
function gc:text(x, y, s, color, bg, role, px)
  color, bg = shade(color), shade(bg)
  local ax, ay = self.ox + x, self.oy + y
  local variant = nil

  if type(role) == "number" and sized_back[role] then
    role, px, variant = sized_back[role].role, sized_back[role].px,
                        sized_back[role].variant
  end

  local face = (px or variant) and ui.sized(role, px, variant) or role

  -- **Asked, not remembered.** `GH` above is `gfx.font.h` as it was when
  -- this file loaded, which is before a process has been told what the
  -- desktop's faces are - the same staleness that had the Deskbar
  -- measuring its own width in the wrong font (`testing.md` 18.122). One
  -- call, and it answers for the face this text is actually drawn in.
  local GH = gfx.height(face)

  if ay + GH <= self.cy or ay >= self.cy + self.ch then return end

  if self.noted then self:note("words", s, ax, ay, gfx.measure(s, face), GH) end

  --
  -- **Clipped by measuring, which it did by counting cells.**
  --
  -- Still by the character rather than the pixel - a half glyph is worse
  -- than a missing one, and the alternative is a clip rectangle in the
  -- blitter, which is `gfx`'s business and not this file's. What changed is
  -- how many characters that is: `room` was `width // GW`, one cell per
  -- character, and a cell is something only a bitmap font has.
  --
  -- It was exact for as long as every glyph was eight pixels wide, and the
  -- day the desktop's face became IBM Plex it started cutting the last
  -- character off anything whose *count* passed the box while its *width*
  -- sat well inside it: `New folder` in a 96-pixel button became `New
  -- folde` with twenty-five pixels to spare, `Delete` became `Delet`.
  --
  -- `fits` measures instead, and the text that fits - nearly all of it -
  -- pays one `gfx.measure` and no slicing at all.
  --
  local room = self.cx + self.cw - ax

  if room <= 0 then return end

  local shown = s

  --
  -- The left edge, when a view has been scrolled: drop whole characters
  -- until what is left starts at or after the clip, and move `ax` by what
  -- was dropped rather than by a multiple of anything.
  --
  if ax < self.cx then
    local want = self.cx - ax
    local bytes = fits(s, face, want)

    if bytes == nil then
      -- Not valid UTF-8, which a browser will hand over on purpose. The
      -- old cell arithmetic is wrong in the same old way rather than in a
      -- new one.
      local cell = math.max(1, gfx.measure("0", face))
      local skip = (want + cell - 1) // cell

      ax = ax + skip * cell
      shown = s:sub(skip + 1)
      room = self.cx + self.cw - ax
    else
      -- One character more than fits in `want`, so the first one shown
      -- begins at or past the clip rather than under it.
      local stop = utf8.offset(s, utf8.len(s:sub(1, bytes)) + 2)

      if stop == nil then return end

      ax = ax + gfx.measure(s:sub(1, stop - 1), face)
      shown = s:sub(stop)
      room = self.cx + self.cw - ax
    end

    if room <= 0 or shown == "" then return end
  end

  -- And the right edge, which is one measurement when the whole string
  -- fits and a search when it does not.
  if gfx.measure(shown, face) > room then
    local bytes = fits(shown, face, room)

    shown = bytes and shown:sub(1, bytes)
            or shown:sub(1, math.max(0, room //
                                        math.max(1, gfx.measure("0", face))))
  end

  if shown == "" then return end

  self.ops[#self.ops + 1] = { op = "text", x = ax, y = ay,
                              s = shown, color = color, bg = bg,
                              role = role, px = px, variant = variant }
end

--
-- A picture from `assets/`, composited.
--
-- Named, not carried: the op says which asset and the compositor loads it,
-- because a decoded 32x32 icon is four kilobytes and a message is two. That
-- is the same division as everywhere else here - this process decides what
-- is drawn, the process that owns the pixels draws it.
--
-- The clipping is the reason this is a verb rather than a line each caller
-- writes. `gc:fill` clips because a rectangle that runs out of its view
-- must not reach the compositor, and an image has the same problem with an
-- extra half: the *source* origin has to move with the destination, or an
-- icon scrolled half off the top of a list would draw its top half at the
-- top of the list rather than its bottom half.
--
--
-- **At a size, since 22 September.** `size` was how much of a 32-pixel
-- icon to show, so anything else was a crop - Music's speaker at 14 would
-- have been its top-left corner - and a 32-pixel Deskbar could only have
-- held its icons edge to edge (`roadmap.md` 5v). The icons come at 16,
-- 32 and 64 (`assets/icons/README.md`), so those three are drawn as
-- exported, pixel for pixel, and any other size is the 64 averaged down to
-- it (`stretch`'s `smooth`), which keeps an outline a nearest-neighbour
-- shrink would drop rows of.
--
-- **A shrunk icon is drawn whole or not at all**: `stretch` clips only
-- where it lands on the window, not to a view inside it, so one cut by its
-- view's edge would draw past it. Nothing that shrinks an icon scrolls.
--
local ICON_EXPORTS = { [16] = "16x16/", [32] = "", [64] = "64x64/" }

--
-- `fade`, when given, is how much of the picture shows, 0 to 255 over its
-- own alpha - the Deskbar's button breathing while its program starts.
--
function gc:icon(x, y, name, size, fade)
  size = size or 32

  local ax, ay = self.ox + x, self.oy + y
  local export = ICON_EXPORTS[size]

  self:note("icon", name, ax, ay, size, size)

  -- A path is a picture of 64 by 64 on the disk - an Android application's
  -- - drawn at any size.
  if name:sub(1, 1) == "/" then export = nil end

  if not export then
    if ax < self.cx or ay < self.cy or ax + size > self.cx + self.cw
       or ay + size > self.cy + self.ch or size <= 0 then
      return
    end

    self.ops[#self.ops + 1] = {
      op = "image", asset = name:sub(1, 1) == "/" and name or "64x64/" .. name,
      alpha = true, smooth = true,
      sx = 0, sy = 0, w = 64, h = 64,
      x = ax, y = ay, dw = size, dh = size, fade = fade,
    }

    return
  end

  local x0 = (ax > self.cx) and ax or self.cx
  local y0 = (ay > self.cy) and ay or self.cy
  local x1 = math.min(ax + size, self.cx + self.cw)
  local y1 = math.min(ay + size, self.cy + self.ch)

  if x1 <= x0 or y1 <= y0 then return end

  self.ops[#self.ops + 1] = {
    op = "image", asset = export .. name, alpha = true,
    sx = x0 - ax, sy = y0 - ay,
    w = x1 - x0, h = y1 - y0,
    x = x0, y = y0, fade = fade,
  }
end

--
-- **The mark on an application's icon that is not quite here**
-- (`docs/packages.md` P6, `docs/onrequest.html`): drawn over an icon of
-- `size` at `x`, `y`, by everything that shows one - the menu, the launcher
-- pad, the dock - so the arrow means one thing wherever it is.
--
-- `state` is `"offered"` (a blue arrow down: the server has it, a click
-- brings it), `"stale"` (an amber arrow up: made for another Kosmos, a
-- click brings this build's), or a number from 0 to 1 (a ring round the
-- icon, filled that far: it is on its way).
--
ui.MARK_OFFERED, ui.MARK_STALE = 0xff4f8df7, 0xfff2b233

-- How much of an offered application's picture shows: a little faded.
ui.OFFERED_FADE = 165

--
-- **A window's mark** (`ui.window`'s `badge`), over the bottom right of its
-- application's picture: the line icon of that name, light on a disc - a
-- deep violet for `private`, JetSki's private window (`docs/private.md`),
-- the look's accent for anything else.
--
ui.BADGE_COLOURS = { private = 0xff3b2a63 }

function gc:badge_mark(x, y, size, name)
  local d = 17
  local mx, my = x + size - d + 4, y + size - d + 4
  self:fill_round(mx, my, d, d, ui.BADGE_COLOURS[name] or ui.theme.accent, d // 2)
  self:line_icon(mx + 1, my + 1, name, 0xffffffff, 15)
end

--
-- **Waiting** (`docs/updating.html`): the same ring, dashed and empty -
-- an application the update at login has still to come to. Drawn over a
-- picture a little faded (`ui.OFFERED_FADE`), as an offered one is.
--
ui.MARK_WAITING = 0x6bffffff

function gc:install_mark(x, y, size, state)
  if state == "waiting" then
    local cx, cy, r = x + size / 2, y + size / 2, size / 2 + 2
    local dashes = math.max(8, math.floor(2 * math.pi * r / 11 + 0.5))

    for k = 0, dashes - 1 do
      local a0 = -math.pi / 2 + 2 * math.pi * k / dashes
      local a1 = a0 + 2 * math.pi / dashes * 0.36
      local seg = {}

      for j = 0, 3 do
        local a = a0 + (a1 - a0) * j / 3
        seg[#seg + 1], seg[#seg + 2] = cx + r * math.cos(a), cy + r * math.sin(a)
      end

      self:polyline(seg, 2, ui.MARK_WAITING)
    end

    return
  end

  if type(state) == "number" then
    local cx, cy, r = x + size / 2, y + size / 2, size / 2 + 2
    local track, done = {}, {}
    local steps = 40
    local upto = math.max(0, math.min(1, state))

    for i = 0, steps do
      local a = -math.pi / 2 + 2 * math.pi * i / steps
      local px, py = cx + r * math.cos(a), cy + r * math.sin(a)

      track[#track + 1], track[#track + 2] = px, py

      if i / steps <= upto then done[#done + 1], done[#done + 2] = px, py end
    end

    self:polyline(track, 2, 0x40ffffff)
    if #done >= 4 then self:polyline(done, 3, ui.MARK_OFFERED) end
    return
  end

  local stale = (state == "stale")
  local d = math.max(9, (size * 2) // 5)
  local mx, my = x + size - d + 3, y + size - d + 3
  local ink = stale and 0xff1f2430 or 0xffffffff
  local mid = mx + d / 2
  local head = math.max(2, d // 4)

  self:fill_round(mx - 1, my - 1, d + 2, d + 2, 0xff1f2430, (d + 2) // 2)
  self:fill_round(mx, my, d, d, stale and ui.MARK_STALE or ui.MARK_OFFERED, d // 2)

  local top, bottom = my + d * 0.24, my + d * 0.76
  local w = math.max(1.5, d / 7)

  if stale then
    self:polyline({ mid, bottom, mid, top + head }, w, ink)
    self:triangle(mid - head - 0.5, top + head + 0.5, mid + head + 0.5, top + head + 0.5, mid, top - 0.5, ink)
  else
    self:polyline({ mid, top, mid, bottom - head }, w, ink)
    self:triangle(mid - head - 0.5, bottom - head - 0.5, mid + head + 0.5, bottom - head - 0.5, mid, bottom + 0.5, ink)
  end
end

--
-- **A line icon, in a colour** (`roadmap.md` 5zp, `tools/lineicons.py`).
--
-- The mockups' small grey icons - a category in Preferences' sidebar, the
-- search and the menu in a header - carried as their coverage alone and
-- painted in whatever colour the caller names, so the same picture is the
-- grey of a row and the accent of the chosen one in every look.
--
-- Whole or not at all, like a shrunk `icon`: a 15-pixel glyph half off the
-- edge of a list is a smudge, and nothing that draws these scrolls.
--
function gc:line_icon(x, y, name, color, size)
  size = size or 15

  local ax, ay = self.ox + x, self.oy + y

  self:note("icon", name, ax, ay, size, size)

  if ax < self.cx or ay < self.cy or ax + size > self.cx + self.cw
     or ay + size > self.cy + self.ch then
    return
  end

  self.ops[#self.ops + 1] = {
    op = "tint", asset = ("line/%s-%d.png"):format(name, size),
    x = ax, y = ay, w = size, h = size, color = shade(color),
  }
end

-- A one-pixel frame, which is what this kit uses instead of a bevel.
--
-- A filled triangle, in the view's own coordinates.
--
-- The three points are given rather than a box and a direction, because the
-- shapes that want this are a play arrow, a disclosure arrow and a slider's
-- notch, and each wants its own proportions. `gfx` has taken doubles for
-- these since it was written, so a half pixel is expressible and the edges
-- come out where they were asked for.
--
-- Clipped by the view's rectangle like everything else: what falls outside
-- is not drawn, and the compositor clips again against the window.
--
function gc:triangle(x1, y1, x2, y2, x3, y3, color)
  local ax, ay = self.ox, self.oy
  local left = math.min(x1, x2, x3) + ax
  local right = math.max(x1, x2, x3) + ax
  local top = math.min(y1, y2, y3) + ay
  local bottom = math.max(y1, y2, y3) + ay

  if right <= self.cx or left >= self.cx + self.cw
     or bottom <= self.cy or top >= self.cy + self.ch then
    return
  end

  self.ops[#self.ops + 1] = {
    op = "triangle", color = shade(color),
    x1 = x1 + ax, y1 = y1 + ay,
    x2 = x2 + ax, y2 = y2 + ay,
    x3 = x3 + ax, y3 = y3 + ay,
  }
end

--
-- **A line through points**, `width` wide and round at its joints: `gfx`'s
-- `polyline`, which a window drawing through commands could not reach -
-- the LLM Monitor's arc from a token to where a head looks
-- (`docs/llmviz.html`). `xy` is flat, x then y.
--
-- **Clipped to the view**, each segment cut where it leaves the clip less
-- half the line's width, so a round end stays inside too; what is left
-- goes as one command a run. It was sent whole, and a card's line ran
-- across the window and out of it - Weather's 48 hours on the M700, 6
-- December 2026.
--
local function clip_segment(x0, y0, x1, y1, l, t, r, b)
  local dx, dy = x1 - x0, y1 - y0
  local a0, a1 = 0, 1

  -- Liang and Barsky's: each edge narrows [a0, a1], the part inside.
  local function edge(p_, q)
    if p_ == 0 then return q >= 0 end

    local u = q / p_

    if p_ < 0 then
      if u > a1 then return false end
      if u > a0 then a0 = u end
    else
      if u < a0 then return false end
      if u < a1 then a1 = u end
    end

    return true
  end

  if not (edge(-dx, x0 - l) and edge(dx, r - x0) and edge(-dy, y0 - t) and edge(dy, b - y0)) then
    return nil
  end

  return x0 + a0 * dx, y0 + a0 * dy, x0 + a1 * dx, y0 + a1 * dy, a0 > 0, a1 < 1
end

function gc:polyline(xy, width, color)
  local ax, ay = self.ox, self.oy
  local half = (width or 1) / 2
  local l, t = self.cx + half, self.cy + half
  local r, b = self.cx + self.cw - half, self.cy + self.ch - half

  if r <= l or b <= t then return end

  color = shade(color)

  local run = nil

  local function send()
    if run and #run >= 4 then
      self.ops[#self.ops + 1] = { op = "polyline", xy = run, width = width or 1, color = color }
    end

    run = nil
  end

  for i = 1, #xy - 3, 2 do
    local x0, y0, x1, y1, cut0, cut1 =
      clip_segment(xy[i] + ax, xy[i + 1] + ay, xy[i + 2] + ax, xy[i + 3] + ay, l, t, r, b)

    if not x0 then
      send()
    else
      if not run or cut0 then
        send()
        run = { x0, y0 }
      end

      run[#run + 1] = x1
      run[#run + 1] = y1

      if cut1 then send() end
    end
  end

  send()
end

--
-- **A shape filled through points**, anti-aliased: `gfx`'s `polygon`, for
-- a slanted plate (`docs/astra.md` S1) - the Deskbar's Kosmos button on
-- the Starlight look's amber. `xy` is flat, x then y; not clipped to the view, as
-- `polyline` is not, and one wholly outside the clip is not sent.
--
function gc:polygon(xy, color)
  local ax, ay = self.ox, self.oy
  local pts = {}
  local left, right, top, bottom = math.huge, -math.huge, math.huge, -math.huge

  for i = 1, #xy - 1, 2 do
    local x, y = xy[i] + ax, xy[i + 1] + ay

    pts[i], pts[i + 1] = x, y
    left, right = math.min(left, x), math.max(right, x)
    top, bottom = math.min(top, y), math.max(bottom, y)
  end

  if #pts < 6 or (self.cw and (right <= self.cx or left >= self.cx + self.cw
                               or bottom <= self.cy or top >= self.cy + self.ch)) then
    return
  end

  self.ops[#self.ops + 1] = { op = "polygon", xy = pts, color = shade(color) }
end

--
-- **A named picture, drawn at a size.**
--
-- `ui.image` is a widget: it holds a picture, pans it, and says so when there
-- is none. That is right for Photo and wrong inside a window that draws its
-- own layout - Music paints a cover into a square it has already decided the
-- size of, and when there is no cover it wants to paint something else there
-- rather than a placeholder saying so.
--
-- The whole picture, scaled to the box, through the same command `ui.image{
-- fit = true }` sends (`testing.md` 18.82).
--
function gc:picture(x, y, w, h, name)
  if not name or w <= 0 or h <= 0 then return end

  local ax, ay = self.ox + x, self.oy + y

  if ax + w <= self.cx or ax >= self.cx + self.cw
     or ay + h <= self.cy or ay >= self.cy + self.ch then
    return
  end

  local size = fs.send("/Running/wm", { type = "image_size", asset = name })

  if not size or (size.w or 0) <= 0 then return end

  self.ops[#self.ops + 1] = {
    op = "image", asset = name,
    sx = 0, sy = 0, w = size.w, h = size.h,
    x = ax, y = ay, dw = w, dh = h,
  }
end

--
-- **A lent surface, drawn at a size** (`ui.lend_picture`): its own width and
-- height given, since the window manager has never seen it to say them.
--
function gc:lent(x, y, w, h, name, sw, sh, alpha)
  if not name or w <= 0 or h <= 0 or (sw or 0) <= 0 or (sh or 0) <= 0 then return end

  local ax, ay = self.ox + x, self.oy + y

  if ax + w <= self.cx or ax >= self.cx + self.cw
     or ay + h <= self.cy or ay >= self.cy + self.ch then
    return
  end

  -- At its own size, cut to what is inside the clip: a command carries its
  -- source rectangle and is not clipped for it, so a page scrolled half out
  -- of its view would otherwise draw over what is above it.
  if w == sw and h == sh then
    local x0, y0 = math.max(ax, self.cx), math.max(ay, self.cy)
    local x1 = math.min(ax + w, self.cx + self.cw)
    local y1 = math.min(ay + h, self.cy + self.ch)

    if x1 <= x0 or y1 <= y0 then return end

    self.ops[#self.ops + 1] = {
      op = "image", asset = name, alpha = alpha, smooth = alpha,
      sx = x0 - ax, sy = y0 - ay, w = x1 - x0, h = y1 - y0,
      x = x0, y = y0,
    }
    return
  end

  self.ops[#self.ops + 1] = {
    op = "image", asset = name, alpha = alpha, smooth = alpha,
    sx = 0, sy = 0, w = sw, h = sh,
    x = ax, y = ay, dw = w, dh = h,
  }
end

function gc:frame(x, y, w, h, color)
  color = shade(color)
  self:fill(x, y, w, 1, color)
  self:fill(x, y + h - 1, w, 1, color)
  self:fill(x, y, 1, h, color)
  self:fill(x + w - 1, y, 1, h, color)
end

--------------------------------------------------------------------------
-- Edges, which is what `ui.md` 16.8b decided the look is made of.
--
-- Light on the top and left, dark on the bottom and right, and a thing is
-- raised. Swap them and it is sunken. That is the whole trick, and it is
-- worth being exact about why it is worth two commands: it is not shading,
-- it is a sentence. Raised means you can press this. Sunken means content
-- lives in here. Read from the corner of the eye, without looking straight
-- at it and without a label.
--
-- **Built from `gc:fill` rather than from the op list**, so they inherit
-- the clip and the origin for free and cannot drift from the one place that
-- knows how clipping works. Four fills, no new op, nothing new in the
-- window manager.
--
-- **Colour names, not numbers.** `shade` resolves a name at the moment it
-- draws, which is what lets a theme change repaint every widget without any
-- of them subscribing to anything - `ui.md` 16.9. Passing `theme.edge_light`
-- here would freeze this palette's grey into the widget, which is exactly
-- the bug that left a light theme with near-invisible headings.
--
-- One pixel, not two. A 1998 chamfer was two, and at these sizes the second
-- pixel reads as a blur rather than as depth: the tab is twenty pixels tall
-- and a button is smaller than that.
--------------------------------------------------------------------------

-- The two edges, given which way round they go.
local function bevel(g, x, y, w, h, top_left, bottom_right)
  if w < 2 or h < 2 then return end

  g:fill(x, y, w - 1, 1, top_left)          -- top
  g:fill(x, y, 1, h - 1, top_left)          -- left
  g:fill(x, y + h - 1, w, 1, bottom_right)  -- bottom
  g:fill(x + w - 1, y, 1, h, bottom_right)  -- right
end

-- Something you can press.
--
-- Two rings, not one, when there is room for two.
--
-- A single-pixel bevel reads as an outline at any distance; two read as a
-- moulded edge. That is the whole difference between a control that looks
-- drawn on and one that looks like it sticks out, and it is why every
-- interface of the period this system is arguing with - Motif, Windows 95,
-- Platinum - drew two. The outer ring is the hard one and the inner is the
-- soft one, so the light side goes white then face and the dark side goes
-- line then edge_dark: a bright corner, a shoulder, and then the face.
--
-- **Only when there is room.** A 14-pixel title-bar box or a checkbox with
-- two rings on each side has four pixels of bevel and six of anything else,
-- which does not read as moulded, it reads as a box with a hole in it. The
-- same systems drew thin bevels on small controls for the same reason.
--
-- Four more fills on a control that qualifies. `ui.md` 16.8b measured the
-- first ring at about four operations a window and called it free; this is
-- the second helping of the same, and a window has tens of controls rather
-- than hundreds.
--
local DOUBLE_MIN = 16

--
-- How round a control is in a flat look.
--
-- Seven points, the drawings' `.btn`, `.drop` and `.field` since 24
-- September - it was six, and a control's corner a pixel tighter than the
-- dropdown beside it is the kind of difference that reads as two kits.
-- Small enough that a 16-pixel checkbox does not become a circle, and the
-- primitive clamps it to half the shorter side, so a control too small to
-- take it comes out square rather than wrong.
--
local CONTROL_R = theme.radius.control

--
-- **A flat look draws a hairline where a dimensional one draws a bevel.**
--
-- Diego, 23 September 2026: "the endeavor theme uses flat shading and our
-- theme uses bevels in the deskbar and else, lets use flat shading like the
-- mockups". `theme.flat` is a look's own property (`theme.lua`), so
-- Endeavour, Plex and Night are one line each and the three dimensional
-- looks - Plex Night, Classic and Studio - are untouched.
--
-- One rule for both: raised and sunken are the same rectangle in a flat
-- look, because the whole idea of the two is *light*, and a surface with no
-- light has nothing to say about which way it faces. What separates a
-- control from its ground is then the line alone - which is why the look
-- that wants this has `line` and `line_soft` a shade apart rather than the
-- deep grey a bevelled one needs.
--
function gc:raised(x, y, w, h, face)
  --
  -- **A flat look's control is its rounded shape and nothing square.** This
  -- filled the square first and the rounded shape over it, so the square's
  -- corners stayed behind every control in the control's own colour -
  -- nearly nothing for a white button on a pale window, and a square of
  -- accent behind a pressed one. Diego, 24 September, of Reader's Open
  -- while its Open window was up: "the roiunded buttons ... have some rect
  -- bacgrkound behind them which maked them look weird".
  --
  if theme.flat then
    if face then self:fill_round(x, y, w, h, face, CONTROL_R) end

    self:frame_round(x, y, w, h, theme.line_soft, CONTROL_R)
    return
  end

  if face then self:fill(x, y, w, h, face) end

  if w >= DOUBLE_MIN and h >= DOUBLE_MIN then
    bevel(self, x, y, w, h, "edge_light", "line")
    bevel(self, x + 1, y + 1, w - 2, h - 2, face or "raised", "edge_dark")
  else
    bevel(self, x, y, w, h, "edge_light", "edge_dark")
  end
end

-- Something you can put things in.
function gc:sunken(x, y, w, h, face)
  -- Rounded and nothing square, in a flat look, as `raised` says.
  if theme.flat then
    if face then self:fill_round(x, y, w, h, face, CONTROL_R) end

    self:frame_round(x, y, w, h, theme.line_soft, CONTROL_R)
    return
  end

  if face then self:fill(x, y, w, h, face) end

  if w >= DOUBLE_MIN and h >= DOUBLE_MIN then
    bevel(self, x, y, w, h, "edge_dark", "edge_light")
    bevel(self, x + 1, y + 1, w - 2, h - 2, "line", face or "window")
  else
    bevel(self, x, y, w, h, "edge_dark", "edge_light")
  end
end

--
-- A separator: two lines that read as a scored groove rather than as a
-- drawn line. Horizontal when it is wider than it is tall.
--
function gc:groove(x, y, w, h)
  if (w or 1) >= (h or 1) then
    self:fill(x, y, w, 1, "edge_dark")
    self:fill(x, y + 1, w, 1, "edge_light")
  else
    self:fill(x, y, 1, h, "edge_dark")
    self:fill(x + 1, y, 1, h, "edge_light")
  end
end

--------------------------------------------------------------------------
-- Scrollbars.
--
-- Drawn *into* a widget rather than added beside it as a child view, and
-- that is a decision rather than a shortcut. `view:hit` returns the deepest
-- child and a press grabs it until release, so a scrollbar that were a
-- child of a list would take the press and the list would never learn the
-- drag happened - and the two would then need to talk to each other about
-- a scroll position they both already have.
--
-- So a well that scrolls draws its own bar and answers its own clicks in
-- the coordinates it already has. One widget, one scroll position.
--
-- Sunken trough, raised thumb: `ui.md` 16.8b, and here it is doing real
-- work rather than decoration. Which part of a scrollbar you can drag is
-- exactly the question the two edges answer.
--------------------------------------------------------------------------

--
-- **Wide enough to hit.** Fourteen pixels was a bar you aimed at rather
-- than reached for, and a scrollbar is the one control in a window that is
-- always used with the pointer and never with the keyboard - so the size
-- of the target *is* the design.
--
-- Sixteen is Mac OS 8 and 9's, which is where the arrows at each end come
-- from and where the sunken-trough-and-raised-thumb vocabulary comes from
-- too. Taking the width from somewhere else while taking everything else
-- from there is how a control ends up looking almost right.
--
-- It costs sixteen columns of every well that scrolls, which is the trade:
-- two columns of content for a bar somebody can use without aiming.
--
local SCROLL_W = 16

--
-- **One scrollbar, the pill, in every look** (`roadmap.md` 6u). Diego, 27
-- September, seeing the IDE's thin one: "Why scrollbars here look flat and
-- in other apps look different?", then "Let's just have 1 scrollbars style
-- go all the os", and "pill". They differed three ways: the flat looks drew
-- the thumb alone, Classic and Studio a sunken trough, a raised thumb with a
-- grip and an arrow button at each end, and a bar under sixty pixels dropped
-- its arrows; the browser drew its own. So there is one: the thumb, a pill,
-- over the list's own ground, and the column it stands in pages when it is
-- clicked above or below it. The arrows went with the trough - they were
-- what scrolled by a single row, which the wheel does now.
--
--
-- Where everything is, or nil when it all fits and there is no bar.
--
-- One function for the drawing, the hit test and the drag, because they have
-- to agree and the way they stop agreeing is you click one thing and another
-- one moves - the same reason `boxes_x` exists in the window manager.
--
-- `top` is one-based, like the rest of the list code.
--
local function thumb_of(h, total, shown, top)
  if total <= shown then return nil end

  local y0 = 2
  local track = h - 4
  local size = math.max(16, (track * shown) // total)
  local room = track - size
  local at = ((top - 1) * room) // math.max(1, total - shown)

  return y0 + at, size, room, y0
end

--
-- The pill: 6 across, 5 in from the edge, round-ended, in a grey between
-- the list's ground and its dim words - `docs/apps.html`'s list. The column
-- it sits in is the kit's 16, so the hit test is the same in every look.
--
local function draw_scrollbar(g, w, h, total, shown, top)
  local y, size = thumb_of(h, total, shown, top)

  if not y then return false end

  g:fill_round(w - 5 - 6, y, 6, size, theme.mix(theme.sunken, theme.text_dim, 450), 3)
  return true
end

ui.SCROLL_W = SCROLL_W

-- Where the thumb is - its top and its size - for a view that has to say so
-- (a harness can press and cannot aim), or nil when there is no bar.
ui.scrollbar_thumb = thumb_of

--
-- **The pill, for a view of its own**: `ui.scrollbar(g, w, h, total, shown,
-- top)` draws it and says whether there was one to draw, and
-- `ui.scrollbar_mouse` below takes the same numbers, so the two agree - for
-- a list that scrolls by rows (Processes, Log View) and for a view that
-- scrolls by something else, the browser's page and Text Editor's in
-- pixels.
--
-- **One function, which had two names** until 5 October 2026: `ui.scrollbar`
-- and `ui.draw_scrollbar`, given out in two places for the same thing, so a
-- reader met both and could not tell they were one. `ui.scrollbar` is its
-- name, beside `ui.scrollbar_mouse`.
--
ui.scrollbar = draw_scrollbar

--
-- The whole interaction, in one place.
--
-- This used to be a hit test that answered a press, and each of the four
-- lists in this system carried its own twenty-five lines of drag on top of
-- it. All four had the same bug, because all four were the same code: the
-- drag ran inside `if x >= self.w - SCROLL_W - 2`, so it only continued
-- while the pointer stayed within the fourteen pixels of the bar. Slip two
-- pixels left - which you do, because you are looking at the list and not
-- at the bar - and the drag stopped without saying so, and the press fell
-- through to the rows underneath and changed the selection.
--
-- A drag that only works if you drag in a straight line is a drag that does
-- not work. So the widget hands its own state over and this decides
-- everything, including whether the event was the bar's at all: **while a
-- drag is live it always is**, wherever the pointer has got to.
--
-- Returns the new `top`, or nil when the event belongs to whatever is under
-- the bar rather than to the bar.
--
function ui.scrollbar_mouse(w_, action, x, y, w, h, total, shown, top)
  local drag = w_.bar_drag

  if action == "release" then
    w_.bar_drag = nil

    return drag and top or nil
  end

  if drag and action == "move" then
    local _, _, room = thumb_of(h, total, shown, drag.top)
    local span = total - shown

    if not room or room <= 0 then return top end

    --
    -- Rounded, and rounded symmetrically.
    --
    -- `//` floors, and floor is not symmetric about zero: dragging up by one
    -- pixel gave `(-1 * span) // room` = -1 and dragging down by one gave 0.
    -- So the list jumped the instant you moved up and resisted moving down,
    -- which is what "jerky" was.
    --
    local dy = y - drag.y
    local moved

    if dy >= 0 then
      moved = (dy * span + room // 2) // room
    else
      moved = -((-dy * span + room // 2) // room)
    end

    return math.min(math.max(1, drag.top + moved), math.max(1, span + 1))
  end

  if action ~= "press" then return nil end

  -- Not a press on the bar, and no drag to continue: not ours.
  if total <= shown or x < w - SCROLL_W - 2 then return nil end

  local ty, size = thumb_of(h, total, shown, top)

  if not ty then return nil end

  -- Above the thumb is a page back and below it a page forward, which is
  -- what a trough has always meant.
  if y < ty then
    return math.max(1, top - shown)
  elseif y >= ty + size then
    return math.min(total - shown + 1, top + shown)
  end

  -- On the thumb. Remember where it was grabbed, so the list moves by how
  -- far the pointer moved rather than jumping to it.
  w_.bar_drag = { y = y, top = top }

  return top
end

--------------------------------------------------------------------------
-- Keys, decoded.
--
-- The window manager forwards *bytes*, so an arrow arrives as an escape
-- sequence and a widget that wants to know "up" has to reassemble it. One
-- decoder does that for every reader - `win:run()` and any application with
-- a direct window that drives its own loop - and it lives in
-- `/Kosmos/Libraries/keys.lua`, which says what a key's number is made of and is tested
-- on the Mac (`tools/test_keys.lua`).
--
-- The names are here too, so a widget writes `ui.HOME` and `ui.CTRL`
-- without a second `use`. `ui.keyparts(c)` is the key and its modifiers;
-- an unmodified key is the number it always was, so a widget that knows
-- nothing of modifiers goes on working and simply does not answer Ctrl+Up.
--------------------------------------------------------------------------

local keys = use("/Kosmos/Libraries/keys.lua")

ui.UP, ui.DOWN, ui.RIGHT, ui.LEFT = keys.UP, keys.DOWN, keys.RIGHT, keys.LEFT
ui.HOME, ui.END, ui.PAGEUP, ui.PAGEDOWN = keys.HOME, keys.END,
                                          keys.PAGEUP, keys.PAGEDOWN
ui.INSERT, ui.DELETE, ui.F = keys.INSERT, keys.DELETE, keys.F
ui.SHIFT, ui.ALT, ui.CTRL, ui.SUPER = keys.SHIFT, keys.ALT, keys.CTRL, keys.SUPER
ui.keyparts, ui.keywith = keys.parts, keys.with
local SHIFT_RETURN = keys.with(keys.ENTER, keys.SHIFT)   -- `hal/keys.c`: ESC [ 13 ; 2 u
ui.key_decoder = keys.decoder

--------------------------------------------------------------------------
-- **Keycaps**: a chord drawn as the keys themselves (`docs/shortcuts.md`).
--
--   g:keycaps(x, y, "Super+Tab")        two raised keys
--   g:keycaps(x, y, "Ctrl+W,Q")         Ctrl W, then Q
--   ui.keycaps_width("Super+Shift+3")   how wide, without drawing
--
-- Shortcuts draws every row with it, and a menu, Preferences or a lesson
-- that names a key will want the same picture rather than a second one.
-- The chord is `keys.caps`'s, so it is spelled the one way however it was
-- written. A chord that is not one is drawn as its words, in the dim
-- colour, so a mistake in a list shows as text rather than vanishing.
--
-- `y` is the top of the caps, which stand `ui.keycaps_height()` tall: the
-- text's line and two points of key around it.
--------------------------------------------------------------------------
local CAP_PAD, CAP_GAP, CAP_R = 7, 4, 5

function ui.keycaps_height()
  return gfx.height() + 4
end

-- Each piece's place: a cap with its word and width, or the word "then".
local function keycaps_layout(chord)
  local steps = keys.caps(chord)

  if not steps then return nil, gfx.measure(tostring(chord)) end

  local h = ui.keycaps_height()
  local out, x = {}, 0

  for i, step in ipairs(steps) do
    if i > 1 then
      local w = gfx.measure("then")

      out[#out + 1] = { x = x, w = w, word = "then", between = true }
      x = x + w + CAP_GAP
    end

    for _, c in ipairs(step) do
      local w = math.max(h, gfx.measure(c) + 2 * CAP_PAD)

      out[#out + 1] = { x = x, w = w, word = c }
      x = x + w + CAP_GAP
    end
  end

  return out, x - CAP_GAP
end

function ui.keycaps_width(chord)
  local _, w = keycaps_layout(chord)

  return w
end

function gc:keycaps(x, y, chord)
  local parts, width = keycaps_layout(chord)
  local h = ui.keycaps_height()

  if not parts then
    self:text(x, y + 2, tostring(chord), "text_dim")
    return width
  end

  for _, p in ipairs(parts) do
    if p.between then
      self:text(x + p.x, y + 2, p.word, "text_dim")
    else
      -- The key's lower edge a point deeper than its sides: what makes a
      -- rectangle read as a key you press rather than a label.
      self:fill_round(x + p.x, y, p.w, h, "line", CAP_R)
      self:fill_round(x + p.x + 1, y + 1, p.w - 2, h - 3, "raised", CAP_R - 1)
      self:text(x + p.x + (p.w - gfx.measure(p.word)) // 2, y + 2, p.word,
                "text", "raised")
    end
  end

  return width
end

--------------------------------------------------------------------------
-- Trees.
--
-- A hierarchy you can open and close, which is the other half of what a file
-- manager is made of. `ui.md` 16.4's follow modes place it; everything below
-- is about what it draws and how it is walked.
--
-- **Children are asked for, not held.** A node carries a `children` function
-- that is called the first time it is opened and never again, so a tree of a
-- filesystem does not read the filesystem to be shown - it reads one
-- directory when you open one. A tree that loaded eagerly would walk every
-- disk on the machine to draw a pane four rows tall.
--
-- **One flat view, hit-tested by arithmetic**, for the same reason menus
-- are: `view:hit` returns the deepest child and a press grabs it, so a row
-- that were a view of its own would eat the drag. The visible rows are
-- flattened on each draw, which is a walk over what is open rather than
-- over what exists.
--------------------------------------------------------------------------

local TREE_INDENT = 14
local TREE_ARROW = 10

-- Every open node, in the order they are drawn.
local function tree_rows(nodes, depth, out)
  for _, n in ipairs(nodes) do
    out[#out + 1] = { node = n, depth = depth }

    --
    -- **A node that starts open fetches its children here.**
    --
    -- This read `n.open and n.kids`, and `children` was called only from the
    -- mouse handler - so a root created with `open = true` and a `children`
    -- callback drew its triangle, claimed to be open, and never had anything
    -- under it. Tracker's Drives group was exactly that: the callback was
    -- never called, so not even its "nothing plugged in" row appeared.
    --
    if n.open and not n.kids and n.children then
      n.kids = n.children(n) or {}
    end

    if n.open and n.kids then
      tree_rows(n.kids, depth + 1, out)
    end
  end

  return out
end

function ui.tree(spec)
  local v = ui.view(spec)

  v.w = v.w > 0 and v.w or 180
  v.h = v.h > 0 and v.h or (ROW * 8)
  v.focusable = true
  v.roots = v.roots or {}
  v.top = 1

  -- The wheel moves the view, three rows a notch; `draw` holds it inside.
  function v:wheel(n)
    self.top = self.top - n * ui.WHEEL_ROWS
    if self.top < 1 then self.top = 1 end
    return true
  end
  v.chosen = nil

  -- Copy is the chosen node's words (`docs/clipboard.md` C2); the rest is
  -- the window's.
  function v:edit(kind)
    if kind ~= "copy" or not self.chosen then return false end

    return wmproto.copy(ui.row_text(self, self.chosen)) and true or false
  end

  function v:can_edit(kind) return kind == "copy" and self.chosen ~= nil end

  --
  -- **Which row a height in the tree is**, and the node on it - or nil.
  --
  -- One formula for everything that asks: the tree's own clicks, and a
  -- caller's drop or right-click (Tracker's Places). It lived inline in
  -- `mouse` while that was the only asker; a copy in an application would be
  -- the same arithmetic against a row height it does not own, and would
  -- drift the first time the face changed.
  --
  function v:node_at(y)
    local r = self.rows and self.rows[self.top + (y - 2) // ROW]

    return r and r.node, r
  end

  function v:draw(g)
    g:sunken(0, 0, self.w, self.h, "sunken")

    if self.focused and self.keyed then
      g:frame(1, 1, self.w - 2, self.h - 2, "ring")
    end

    local rows = tree_rows(self.roots, 0, {})
    local shown = (self.h - 4) // ROW

    self.rows = rows
    self.shown = shown

    if self.top > #rows - shown + 1 then self.top = #rows - shown + 1 end
    if self.top < 1 then self.top = 1 end

    self.bar = draw_scrollbar(g, self.w, self.h, #rows, shown, self.top)

    local room = self.w - 4 - (self.bar and SCROLL_W + 2 or 0)

    for i = 0, shown - 1 do
      local r = rows[self.top + i]

      if not r then break end

      local y = 2 + i * ROW
      local x = 4 + r.depth * TREE_INDENT

      --
      -- **A heading is a label, not a place.** `drives.html` wants Places,
      -- System and Drives as groups over the rows rather than as rows you
      -- can stand in, so a heading never highlights and never reports a
      -- selection - see `mouse` below, which returns before `chosen` moves.
      --
      --
      -- **Two ways a row can be unselectable, and they look different.** A
      -- `heading` names a group; a `quiet` row is an ordinary row that has
      -- nothing to go to - "no drives plugged in". Making the second a
      -- heading drew it at heading weight and it read as a fourth group.
      --
      local head = r.node.heading and true or false
      local on = (not head) and (not r.node.quiet)
                 and (r.node == self.chosen)
      local bg = on and theme.accent or theme.sunken
      local fg = on and theme.text_on
                     or ((head or r.node.quiet) and theme.text_dim
                                                or theme.text)

      if on then g:fill(2, y, room, ROW, bg) end

      --
      -- The marker, and only on something that can be opened. Built from
      -- fills like the menu's: pointing right when shut and down when open,
      -- which is the one convention every tree in every system shares.
      --
      if r.node.children or r.node.kids then
        local ax, ay = x, y + (ROW - 5) // 2

        for k = 0, 4 do
          if r.node.open then
            -- Down: widest at the top.
            local run = 5 - k

            if run > 0 and k < 3 then
              g:fill(ax + k, ay + k, run, 1, fg)
            end
          else
            local run = 3 - math.abs(k - 2)

            if run > 0 then g:fill(ax + 1, ay + k, run, 1, fg) end
          end
        end
      end

      g:text(x + TREE_ARROW, y + centred(ROW), tostring(r.node.text or "?"),
             fg, bg)

      --
      -- **What a row is, beside what it is called**: `KOSMOS HOME` and then
      -- `kfs`, quieter and to the right (`drives.html`).
      --
      -- Measured with `gfx.measure` rather than `#text * gfx.font.w`, which
      -- is the whole reason that binding exists: the drawing face is
      -- proportional, and a right edge computed from a glyph count lands in
      -- the wrong place - the mistake that cost three wrong guesses on
      -- Music's footer (`testing.md` 18.85).
      --
      if r.node.note and not on then
        local note = tostring(r.node.note)
        local width = gfx.measure(note, "ui")
        local at = room - width - 2

        -- Only when it does not crowd the name. A note that overlapped
        -- would be worse than no note at all.
        if at > x + TREE_ARROW + gfx.measure(tostring(r.node.text or ""), "ui") + 6 then
          g:text(at, y + centred(ROW), note, theme.text_dim, bg)
        end
      end
    end
  end

  --
  -- **How long two presses may be apart and still be one gesture.**
  --
  -- Read from the machine rather than assumed: `sys.ticks` is CNTFRQ_EL0,
  -- 62.5 MHz under QEMU's TCG and 24 MHz when the same machine runs on this
  -- Mac's own cores under `hvf`. A constant here would be one interval in
  -- one case and a different one in the other - which is the mistake
  -- `tracker.lua` names where it reads the frequency for its own timer.
  --
  -- **A second, not half of one, and the difference was measured.** The
  -- counter is the generic timer and QEMU advances it against the host's
  -- clock, while the guest's execution lags behind under TCG - so two
  -- presses 0.12 seconds apart on this Mac arrived 46,187,937 ticks apart,
  -- which at 62.5 MHz is three quarters of a second as the machine counts
  -- it. Against half a second the gesture could not be made at all. A whole
  -- second is what a person manages on an emulated desktop and is still far
  -- below two clicks meant as two.
  --
  function v:mouse(action, x, y)
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h,
                                  #(self.rows or {}), self.shown or 1,
                                  self.top)

    if to then
      self.top = to

      return true
    end

    if action ~= "press" then return true end

    local _, r = self:node_at(y)

    if not r then return true end

    --
    -- The marker opens; anything else selects. Two targets in one row, and
    -- the marker is the narrow one, so it is tested first.
    --
    local ax = 4 + r.depth * TREE_INDENT

    if (r.node.children or r.node.kids) and x >= ax and x < ax + TREE_ARROW then
      if r.node.open then
        r.node.open = false
      else
        -- Asked once. A node that has been opened keeps its children, so
        -- closing and opening again does not read the directory twice.
        if not r.node.kids and r.node.children then
          r.node.kids = r.node.children(r.node) or {}
        end

        r.node.open = true
      end

      return true
    end

    -- A heading names a group, and a quiet row has nowhere to go.
    if r.node.heading or r.node.quiet then return true end

    --
    -- **Clicking a row again opens it**, anywhere in the row - Diego, 16
    -- September: "I want double click to open the folders like home and
    -- desktop, not only clicking on the little arrow on the left". The
    -- marker is ten pixels wide and it was the only way in.
    --
    -- **This kit had no notion of a double click, deliberately.**
    -- `tracker.lua` refused to add one: "adding it to serve a single caller
    -- would be a widget change made for an application, which is the wrong
    -- way round". That reasoning was right about its own case and does not
    -- hold here - a tree is not one caller, and every sidebar built on this
    -- widget gets the same fiddly target. So the gesture lives in the kit.
    --
    -- The first press still selects, which is what a single click has always
    -- meant; the second adds opening to it rather than replacing it.
    --
    local now = sys.ticks()

    if r.node == self.last_row and (now - (self.last_press or 0)) < ui_again()
       and (r.node.children or r.node.kids) then
      if r.node.open then
        r.node.open = false
      else
        if not r.node.kids and r.node.children then
          r.node.kids = r.node.children(r.node) or {}
        end

        r.node.open = true
      end
    end

    self.last_row, self.last_press = r.node, now

    self.chosen = r.node

    if self.on_select then self.on_select(self, r.node) end

    return true
  end

  return v
end

--------------------------------------------------------------------------
-- Views.
--
-- Follow modes rather than a constraint solver, `ui.md` 16.4. Each edge
-- either keeps its distance to the parent's matching edge or scales with
-- it. Four booleans and no solver, which covers what layouts actually do
-- and fails honestly at what they do not.
--------------------------------------------------------------------------

local view = {}
view.__index = view

function ui.view(spec)
  local v = setmetatable(spec or {}, view)

  v.x = v.x or 0
  v.y = v.y or 0
  v.w = v.w or 0
  v.h = v.h or 0
  v.children = v.children or {}

  --
  -- Which edges are pinned. Left and top by default, which is the behaviour
  -- of something that simply sits where it was put.
  --
  -- Written either way, because `ui.md` 16.4 has always documented the list
  -- form and this file has always read the set form:
  --
  --   follow = { "left", "right", "top" }     what the documentation says
  --   follow = { left = true, right = true }  what the code read
  --
  -- A list produced a table whose `.left` was nil, so every edge came out
  -- unpinned and the widget silently did not move. Nothing caught it because
  -- no application had ever used `follow` at all - there was nothing to
  -- resize until now, so the whole path was dead code that happened to
  -- compile.
  --
  v.follow = v.follow or { left = true, top = true }

  for i = 1, #v.follow do
    local edge = v.follow[i]

    if type(edge) == "string" then
      v.follow[edge] = true
    end
  end

  return v
end

--
-- **A child taken out**, which a closed tab is the first to need: gone from
-- the drawing, from the pointer and from Tab, as a hidden one is, and gone
-- for good. Returns whether it was there.
--
function view:remove(child)
  for i, c in ipairs(self.children) do
    if c == child then
      table.remove(self.children, i)
      child.parent = nil
      return true
    end
  end

  return false
end

function view:add(child)
  self.children[#self.children + 1] = child
  child.parent = self

  -- The distances that follow modes preserve, recorded the moment the child
  -- is placed. Recording them later would preserve whatever the last resize
  -- happened to leave.
  child._insets = {
    left   = child.x,
    top    = child.y,
    right  = self.w - (child.x + child.w),
    bottom = self.h - (child.y + child.h),
  }

  return child
end

--
-- Resizes the view and moves or stretches each child by its `follow`. A
-- child held only by its left or top edge keeps the place it has, which
-- may be one its application gave it after adding it.
--
function view:resize(w, h)
  self.w, self.h = w, h

  for _, c in ipairs(self.children) do
    local f, i = c.follow, c._insets or {}

    if f.left and f.right then
      c.x = i.left or c.x
      c.w = w - (i.left or 0) - (i.right or 0)
    elseif f.right then
      c.x = w - (i.right or 0) - c.w
    end

    if f.top and f.bottom then
      c.y = i.top or c.y
      c.h = h - (i.top or 0) - (i.bottom or 0)
    elseif f.bottom then
      c.y = h - (i.bottom or 0) - c.h
    end

    if c.w < 0 then c.w = 0 end
    if c.h < 0 then c.h = 0 end

    c:resize(c.w, c.h)
  end
end

function view:paint(g)
  --
  -- A view can be absent rather than empty.
  --
  -- There was no way to say so, and applications paid for it: Tracker's
  -- rename box sat permanently under the list because a box you never use is
  -- cheaper than a widget change made for one caller. It is not one caller -
  -- any panel that appears when asked for wants this - and it is three lines
  -- in the three places that walk the tree.
  --
  -- Hidden here, in `hit` and in `focusables`, which is the whole of it: not
  -- drawn, not clickable, not reachable by Tab. A widget that was invisible
  -- and still took the focus would be a window where Tab stops at nothing.
  --
  if self.hidden then return end

  -- A view whose size depends on what it is about to draw gets to say so
  -- first, because the clip below is its size and is applied before the
  -- drawing happens.
  if self.measure then self:measure() end

  local saved = g:push(self.x, self.y, self.w, self.h)

  if self.draw then self:draw(g) end

  for _, c in ipairs(self.children) do
    c:paint(g)
  end

  g:pop(saved)
end

-- A view is clickable when it says what to do about it.
--
-- `dispatch_mouse` grabs whatever the hit test lands on *if it has a
-- `mouse`*, so without this a plain view built with an `on_click` was never
-- grabbed and its handler never ran. A grid of colour swatches is exactly
-- that, and clicking one did nothing at all.
--
-- The coordinates are the view's own, so a swatch grid can work out which
-- swatch was hit without knowing where it sits on screen.
--
-- **A click for a view with several things to press** (step 2 of the same):
-- `target_at(x, y)` names what is under a point and what pressing it does -
-- `key, act` - and this holds the key on the press and runs `act` on the
-- release if the same key is under the pointer then. A view's `mouse`
-- returns what this returns:
--
--   function v:mouse(action, x, y)
--     return ui.click(self, action, x, y, function(px, py) ... return key, act end)
--   end
--
-- Anything the view does on the press itself - a menu opening, a drag
-- beginning - it does before asking this.
--
function ui.click(self, action, x, y, target_at)
  if action == "press" then
    local key, act = target_at(x, y)

    self.click_key, self.click_act = key, act
    return key ~= nil
  end

  if self.click_key == nil then return false end

  if action == "release" then
    local held, act = self.click_key, self.click_act

    self.click_key, self.click_act = nil, nil

    if target_at(x, y) == held then act() end
  end

  return true
end

--
-- **A click is a press and a release** (Diego, 9 October 2026: "mouse click
-- is working in mouse down not in a real click which is mouse down+mouse
-- up", "that is in all kosmos"): the press holds the view - the window
-- sends it everything until the button comes up - and the release acts, if
-- it came up over the view still. Let go anywhere else and nothing happens,
-- which is how a click is taken back on every desktop.
function view:mouse(action, x, y)
  if not self.on_click then return false end

  if action == "press" then
    self.clicking = true
  elseif action == "release" and self.clicking then
    self.clicking = nil

    if x >= 0 and y >= 0 and x < self.w and y < self.h then self.on_click(self, x, y) end
  end

  return true
end

--
-- **Where a view is in its window, and the window**, by walking `parent`
-- to the root, which points back at the window it is in. Nil for the
-- window while the view is in none.
--
function view:in_window()
  local x, y, at = self.x or 0, self.y or 0, self.parent
  local win = self.window

  while at do
    win = win or at.window
    x = x + (at.x or 0)
    y = y + (at.y or 0)
    at = at.parent
  end

  return x, y, win
end

--
-- The deepest view containing a point, and that point in its coordinates.
--
-- Backwards through the children, because they are drawn in order and a
-- later one is on top: the thing you can see is the thing you hit. A view
-- with no children returns itself, so a panel is hit where its label is not.
--
function view:hit(x, y)
  for i = #self.children, 1, -1 do
    local c = self.children[i]

    -- `passes`: words drawn for the view under them, which takes the
    -- pointer itself - `ui.cards`' labels, selected through the cards.
    if not c.hidden and not c.passes
       and x >= c.x and x < c.x + c.w and y >= c.y and y < c.y + c.h then
      return c:hit(x - c.x, y - c.y)
    end
  end

  return self, x, y
end

-- Depth first, in tree order, which is the order Tab moves in. With a sheet
-- open they are the sheet's alone.
function view:focusables(out)
  out = out or {}

  if self.hidden then return out end

  if self.focusable then out[#out + 1] = self end

  for i = #self.children, 1, -1 do
    local c = self.children[i]

    if c.modal and not c.hidden then
      for n = #out, 1, -1 do out[n] = nil end
      return c:focusables(out)
    end
  end

  for _, c in ipairs(self.children) do
    c:focusables(out)
  end

  return out
end

--------------------------------------------------------------------------
-- Widgets.
--
-- BeOS's vocabulary. Each one is a view with a draw handler and, if it
-- takes input, a `key` handler; there is no class hierarchy because Lua
-- does not need one - `ui.md` 16.9.
--------------------------------------------------------------------------

function ui.label(spec)
  local v = ui.view(spec)

  --
  -- **Words a person reads, in the face for reading** (`roadmap.md` 5zp).
  -- The mockups draw a window's text at 13.5 and its controls at 12.5, and
  -- the kit drew both in `ui` - so every label in the system was a control's
  -- size. A label is `text` unless it names a role; a `heading` still says
  -- so, and a label that wants to sit in a control's line can ask for `ui`.
  --
  v.role = v.role or "text"

  --
  -- **As tall as its face, unless told.** It was `GH` - the `ui` face's
  -- cell - and a view is clipped to its own height, so a label in a larger
  -- face would have lost the bottoms of its g's and y's without anything
  -- saying so. Measured again with the width, because a look can change the
  -- face after the label was made.
  --
  v.fixed_height = (spec.h or 0) > 0
  if not v.fixed_height then v.h = gfx.height(v.role) end

  --
  -- A label with no width given is as wide as its text - *currently*, not
  -- as it was when it was made.
  --
  -- Sizing it once at construction is the obvious thing and it is wrong in
  -- a way that is very quiet: a label created empty and filled in later gets
  -- a width of zero, and a view is clipped to its own width, so it never
  -- draws anything again. Two status lines in this system were blank for
  -- exactly that reason and neither looked like a bug - they looked like
  -- nothing had happened yet.
  --
  v.fixed_width = (spec.w or 0) > 0

  --
  -- **And in a face of its role**, when it names one: `role = "heading"`
  -- for the headings a window's groups have - "Look", "Wallpaper" - which
  -- is what the heading role is for, so an application stops choosing a
  -- size of its own for each.
  --
  function v:measure()
    if not self.fixed_width then
      self.w = gfx.measure(tostring(self.text or ""), self.role)
    end

    if not self.fixed_height then
      self.h = gfx.height(self.role)
    end
  end

  v:measure()

  function v:draw(g)
    -- Through a selection when it belongs to one (`ui.cards`).
    if self.sel then
      self.sel:put(g, 0, 0, tostring(self.text or ""), shade(self.color) or theme.text,
                   shade(self.bg), self.role, nil, { dx = self.x, dy = self.y })
    else
      g:text(0, 0, tostring(self.text or ""),
             shade(self.color) or theme.text, shade(self.bg), self.role)
    end

    -- `struck`: a line through the words - a key no longer believed.
    if self.struck then
      g:fill(0, gfx.height(self.role) // 2, gfx.measure(tostring(self.text or ""), self.role), 1,
             shade(self.color) or theme.text)
    end
  end

  return v
end

--
-- `disabled` greys a button's label and makes it answer nothing - for an
-- action that exists but is not offered yet, as the Drives app's Format...
-- is: shown, so a person can see it will be there, and not pressable.
--
--
-- The drawings' chevron: a "v" seven across and three down with arms two
-- pixels wide, which at this size is what a 1.8-unit stroke on a 16-unit
-- path comes to once it is anti-aliased. `cx` is its middle and `cy` its
-- top. A dropdown's, and a button's that opens a menu.
--
local function chevron(g, cx, cy)
  g:fill(cx - 3, cy,     2, 1, theme.text_dim)
  g:fill(cx + 2, cy,     2, 1, theme.text_dim)
  g:fill(cx - 2, cy + 1, 2, 1, theme.text_dim)
  g:fill(cx + 1, cy + 1, 2, 1, theme.text_dim)
  g:fill(cx - 1, cy + 2, 3, 1, theme.text_dim)
end

-- How wide and how tall a button with these words is.
function ui.button_size(text) return gfx.measure(tostring(text)) + 26, BUTTON end

--
-- A button drawn inside a view that draws its own rows. It looks as
-- `ui.button` does, and `o` takes its `go`, `stop`, `disabled` and
-- `pressed`. The view answers the presses. Returns its width and height.
--
local row_button

function gc:button(x, y, text, o)
  o = o or {}
  row_button = row_button or ui.button{}

  local b = row_button

  b.text, b.go, b.stop, b.disabled, b.pressed = text, o.go, o.stop, o.disabled, o.pressed
  b.w, b.h = ui.button_size(text)

  local saved = self:push(x, y, b.w, b.h)

  b:draw(self)
  self:pop(saved)
  return b.w, b.h
end

function ui.button(spec)
  local v = ui.view(spec)
  v.control = v.control or "button"     -- published by name (`window:controls`)
  --
  -- Sized from the theme's `button_pad` when a caller gives no size: 5 by
  -- 12 in every theme but Plex, which is the 10 and 24 this said before
  -- the numbers were the theme's (`roadmap.md` 5s).
  --
  --
  -- **The drawings' button** (`docs/apps.html`, `roadmap.md` 5zp): the
  -- dropdown's height, its words with 12 either side and a one-pixel rule,
  -- so a button and a dropdown in one header are one box with and without a
  -- chevron. It was the words plus 32 and 28 tall.
  --
  -- `go = true` is the verb that starts something - Start, Add a worker,
  -- Apply - filled with the accent, as the drawings fill it. One per
  -- window, at most: two filled buttons are two answers to "what does this
  -- window do".
  --
  --
  -- **With a picture and a chevron**, it is `docs/tracker2.html`'s place
  -- button: a line icon 11 in, the words 7 after it in `role` (the label
  -- face, there), and a chevron 7 after those and 11 from the edge - a
  -- button that says where you are and opens a menu of where else. `fit`
  -- sizes it again when its words change, since that is what it is for.
  --
  -- `centre` puts the icon and the words in the middle of a button given a
  -- width of its own.
  --
  -- `dot`, a colour, is a status light in the icon's place - Transfer's
  -- server menu, green while connected (`docs/transfer.html`).
  --
  local PAD, GAP, ICON, CHEV = 11, 7, 15, 11

  --
  -- `hint` is the key that does the same, after the words and quieter -
  -- the IDE's "Run  Ctrl Enter" (`docs/kosmos-ide.html`).
  --
  local function hint_w(self)
    return self.hint and (GAP + gfx.measure(tostring(self.hint), self.role)) or 0
  end

  function v:fit()
    if self.fixed_width then return end

    local words = gfx.measure(tostring(self.text or ""), self.role) + hint_w(self)

    if self.icon or self.dot or self.chevron then
      self.w = 1 + PAD + ((self.icon or self.dot) and ICON + GAP or 0) + words
               + (self.chevron and GAP + CHEV or 0) + PAD + 1
    else
      self.w = words + 26
    end
  end

  v.h = v.h > 0 and v.h or BUTTON
  v.fixed_width = v.w > 0
  v:fit()
  v.focusable = not v.disabled

  function v:draw(g)
    local face = self.pressed and theme.accent or theme.raised

    if self.go and not self.disabled then
      local fill = self.pressed and theme.lift(theme.accent, -24)
                   or theme.accent

      g:fill_round(0, 0, self.w, self.h, fill, CONTROL_R)

      if self.focused and self.keyed then
        g:frame_round(0, 0, self.w, self.h, theme.ring, CONTROL_R)
        g:frame_round(1, 1, self.w - 2, self.h - 2, theme.text_on,
                      CONTROL_R - 1)
      end

      local label = tostring(self.text or "")
      local lx = (self.w - gfx.measure(label) - hint_w(self)) // 2

      if self.icon then
        lx = 1 + PAD + ICON + GAP
        g:line_icon(1 + PAD, (self.h - ICON) // 2, self.icon, theme.text_on)
      end

      g:text(lx, centred(self.h), label, theme.text_on, fill)

      if self.hint then
        g:text(lx + gfx.measure(label) + GAP, centred(self.h), tostring(self.hint),
               theme.mix(theme.text_on, fill, 300), fill)
      end
      return
    end

    --
    -- Raised, and sunken while it is held - which is the oldest trick in
    -- the vocabulary and still the clearest: the button goes *in* under
    -- your finger. `ui.md` 16.8b.
    --
    if self.pressed then
      g:sunken(0, 0, self.w, self.h, face)
    else
      g:raised(0, 0, self.w, self.h, face)
    end

    -- A button that cannot be undone - Disconnect, Delete Host... - is
    -- edged and worded in the colour of it (`stop`), as the drawings have it.
    if self.stop and not self.pressed and not self.disabled then
      g:frame_round(0, 0, self.w, self.h, theme.mix(face, theme.bad, 350), CONTROL_R)
    end

    -- The focus ring goes inside the bevel rather than over it, so a
    -- focused button is still visibly a button.
    if self.focused and self.keyed then
      g:frame(1, 1, self.w - 2, self.h - 2, "ring")
    end

    local label = tostring(self.text or "")
    local tx = (self.w - gfx.measure(label, self.role)) // 2
    local ty = (self.h - gfx.height(self.role)) // 2
    local press = self.pressed and 1 or 0

    if self.icon or self.dot or self.chevron then
      local left = 1 + PAD

      if self.centre and self.icon then
        left = (self.w - ICON - GAP - gfx.measure(label, self.role)) // 2
      end

      tx = left + ((self.icon or self.dot) and ICON + GAP or 0)

      if self.dot then
        g:fill_round(left + 4 + press, (self.h - 8) // 2 + press, 8, 8, self.dot, 4)
      elseif self.icon then
        g:line_icon(left + press, (self.h - ICON) // 2 + press, self.icon,
                    theme.text_dim)
      end

      if self.chevron then
        chevron(g, self.w - 1 - PAD - CHEV // 2 - 1 + press,
                self.h // 2 - 1 + press)
      end
    end

    -- And the label moves with it, a pixel down and right, because a
    -- control that goes in takes its label with it.
    if self.hint and not (self.icon or self.dot or self.chevron) then
      tx = (self.w - gfx.measure(label, self.role) - hint_w(self)) // 2
    end

    g:text(tx + press, ty + press, label,
           self.disabled and theme.text_dim
           or (self.pressed and theme.text_on or self.stop and theme.bad or theme.text), face,
           self.role)

    if self.hint then
      g:text(tx + press + gfx.measure(label, self.role) + GAP, ty + press,
             tostring(self.hint), theme.text_dim, face, self.role)
    end
  end

  function v:key(c)
    if self.disabled then return false end

    if c == 10 or c == 13 or c == 32 then
      if self.on_click then self.on_click(self) end
      return true
    end
    return false
  end

  --
  -- Pressed on the way down, fired on the way up, and only if the pointer
  -- is still on the button.
  --
  -- That is not decoration. Every graphical system since the Macintosh has
  -- let you press a button, think better of it, slide off and release - and
  -- a button that fires on the press takes that away. It is the reason the
  -- window manager forwards movement while a button is held.
  --
  function v:mouse(action, x, y)
    local inside = x >= 0 and x < self.w and y >= 0 and y < self.h

    if self.disabled then return true end

    if action == "press" then
      self.pressed = true
    elseif action == "move" then
      self.pressed = inside
    elseif action == "release" then
      local fire = self.pressed and inside
      self.pressed = false

      if fire and self.on_click then self.on_click(self) end
    end

    return true
  end

  return v
end

--
-- One of several answers: a round mark and its words. `on` says whether it
-- is the one chosen, and `on_change(self)` is told when it is pressed. The
-- caller turns the others off.
--
function ui.radio(spec)
  local v = ui.view(spec)
  local MARK = 16

  v.control = v.control or "radio"
  v.name = v.name or v.text
  v.focusable = true
  v.h = v.h > 0 and v.h or 20
  v.w = v.w > 0 and v.w or MARK + 10 + gfx.measure(tostring(v.text or "")) + 2

  local function choose(self)
    self.on = true
    if self.on_change then self.on_change(self) end
  end

  function v:draw(g)
    local y = (self.h - MARK) // 2
    local ring = self.on and theme.accent or self.focused and self.keyed and theme.ring or theme.line

    g:fill_round(0, y, MARK, MARK, ring, MARK // 2)
    g:fill_round(1, y + 1, MARK - 2, MARK - 2, self.on and theme.accent or theme.sunken, MARK // 2 - 1)
    if self.on then g:fill_round(5, y + 5, 6, 6, theme.text_on, 3) end

    g:text(MARK + 10, centred(self.h), tostring(self.text or ""), theme.text)
  end

  function v:key(c)
    if c ~= 32 and c ~= 10 and c ~= 13 then return false end

    choose(self)
    return true
  end

  function v:mouse(action, x, y)
    if action == "release" and x >= 0 and x < self.w and y >= 0 and y < self.h then choose(self) end
    return true
  end

  return v
end

function ui.checkbox(spec)
  local v = ui.view(spec)
  v.control = v.control or "checkbox"     -- published by name (`window:controls`)
  v.h = v.h > 0 and v.h or ROW
  v.w = v.w > 0 and v.w
        or ((v.text or "") == "" and 18
            or (gfx.measure(tostring(v.text)) + 18 + 8))
  v.focusable = not v.disabled
  v.checked = v.checked or false

  --
  -- **In a flat look, the drawings' box**: 18 across with a radius of 4, a
  -- white well in a one-pixel rule, and ticked, the accent with a white
  -- check - the switch's colours, since a tick and a switch are the same
  -- state promised differently. The drawings have no checkbox of their own,
  -- so it takes its shape from the controls they do have: the dropdown's
  -- well and rule, the switch's accent.
  --
  local function draw_flat(self, g)
    local box = 18
    local by = (self.h - box) // 2

    if self.checked then
      g:fill_round(0, by, box, box, self.disabled and theme.track or theme.accent, 4)
      g:line_icon((box - 15) // 2, by + (box - 15) // 2, "check", 0xffffffff)
    else
      g:fill_round(0, by, box, box, theme.sunken, 4)
      g:frame_round(0, by, box, box, theme.line, 4)
    end

    if self.focused and self.keyed then
      g:frame_round(-2, by - 2, box + 4, box + 4, theme.ring, 7)
    end

    g:text(box + 8, centred(self.h), tostring(self.text or ""),
           self.disabled and theme.text_dim or theme.text)
  end

  -- A 16-pixel box, as fixed as the row it sits in, and the words beside it.
  function v:draw(g)
    if theme.flat then return draw_flat(self, g) end

    local box = 16
    local by = (self.h - box) // 2

    g:sunken(0, by, box, box, "sunken")

    if self.focused and self.keyed then
      g:frame(1, by + 1, box - 2, box - 2, "ring")
    end

    if self.checked then
      g:fill(3, by + 3, box - 6, box - 6, self.disabled and theme.line or theme.good)
    end

    g:text(box + 8, centred(self.h), tostring(self.text or ""),
           self.disabled and theme.text_dim or theme.text)
  end

  --
  -- **`disabled`, as a button's**: drawn, dim, and answering nothing - for
  -- a choice the window can show and cannot yet offer (Connect to Server's
  -- "Remember in this machine's keyring", until there is a keyring).
  --
  function v:key(c)
    if self.disabled then return false end

    if c == 32 or c == 10 or c == 13 then
      self.checked = not self.checked
      if self.on_change then self.on_change(self, self.checked) end
      return true
    end
    return false
  end

  function v:mouse(action, x, y)
    if self.disabled then return true end

    if action == "release" and x >= 0 and x < self.w
       and y >= 0 and y < self.h then
      self.checked = not self.checked
      if self.on_change then self.on_change(self, self.checked) end
    end

    return true
  end

  return v
end

--
-- A switch: a checkbox for a setting rather than for a choice in a dialog.
--
-- **The same state as `ui.checkbox` and a different promise about when it
-- takes effect.** A checkbox sits in a dialog and means "this is what I will
-- ask for"; a switch sits in a row of settings and means "this is how the
-- machine is *now*", so it paints its new state on the press and the thing
-- behind it follows. That is `instant-feedback` applied to a control rather
-- than to a window: never wait for a reply to draw what the hand just did.
--
-- Drawn as a track and a knob instead of a box and a tick, because a row of
-- settings is read by scanning down the right edge and a knob's *position*
-- is legible at a glance where a tick is not.
--
-- Arrived with Preferences (`roadmap.md` 5zh) and is in the kit rather than
-- in that application because Diego, seeing the mockup: "we might replicate
-- it all over the system".
--
--
-- **As `docs/preferences.html` draws it**: a pill 40 by 23, the accent when
-- on and `track` when off, and a round white knob 18 across that sits 3 in
-- from whichever end it is at, with a one-pixel shadow under it. It was a
-- rectangle with a square knob for its first two versions - a switch in
-- outline rather than a switch.
--
-- The knob is white in every look, including the dark ones, because that
-- is what makes it read as a thing on top of the rail rather than a hole in
-- it; every system that draws one draws it white.
--
local KNOB_WHITE  = 0xffffffff
local KNOB_SHADOW = 0x38000000

--
-- **The switch's picture, for a window that draws its rows by hand** - the
-- notification centre's Do Not Disturb, which is one view with spans
-- rather than a tree of controls. The same pill and knob as `ui.switch`,
-- from the same lines, so the two switches for one setting cannot drift
-- apart again (`docs/astra.md` 3.4). `x`, `y` are the pill's top left.
--
local SW_W, SW_H, SW_KNOB = 40, 23, 18

function ui.paint_switch(g, x, y, on, disabled, ringed)
  local W, H, KNOB = SW_W, SW_H, SW_KNOB
  local kx = x + (on and (W - KNOB - 3) or 3)
  local ky = y + (H - KNOB) // 2
  local rail = on and theme.accent or theme.track

  if disabled then rail = theme.mix(rail, theme.sunken, 500) end

  g:fill_round(x, y, W, H, rail, H // 2)

  if ringed then
    g:frame_round(x - 2, y - 2, W + 4, H + 4, theme.ring, H // 2 + 2)
  end

  -- The shadow is the same disc one pixel lower, drawn first: `0 1px 2px`
  -- in the drawing, which at this size is a one-pixel crescent.
  g:fill_round(kx, ky + 1, KNOB, KNOB, KNOB_SHADOW, KNOB // 2)
  g:fill_round(kx, ky, KNOB, KNOB,
               disabled and theme.mix(KNOB_WHITE, theme.sunken, 400)
               or KNOB_WHITE, KNOB // 2)
end

--
-- **An empty state** (`docs/hig.md` 10, `docs/astra.md` 3.12): a short
-- title and at most one button, centred in the content - "No mail
-- account" and Add Account... It is a picture, as `ui.paint_switch` is,
-- because an empty state sits inside a window's own view (its cards, its
-- list) rather than beside it. `x, y, w, h` is the part of the view it is
-- centred in; the button's box comes back, `{ x, y, w, h }` in the view,
-- for the view's own press to test, or nil with no button. `pressed` draws
-- it held.
--
-- It was each window's own words, placed its own way: "No sandboxes" at
-- the top left of the cards, "No notifications" under a heading, "No
-- automations" at another inset.
--
--
-- **A spinner**: something is being fetched and will come (Diego, 6
-- December 2026: "the weather app needs a 'fetching weather data' or
-- something that says its downloading"). A faint ring and a quarter of it
-- in the colour, turned by the clock - one turn a second - so it is drawn
-- where it is at the moment it is drawn, and turns as often as the window
-- paints; a window showing one paints on its own clock while it waits.
-- `gc:spinner(cx, cy, r, colour, ground)` draws one centred at `cx, cy`;
-- `ui.waiting` a spinner over a line of words, centred in a part of a view,
-- as `ui.empty` is; an icon button's `busy` and a sidebar row's `busy`
-- draw one in place of the icon and the note.
--
local spin_hz = nil
local EMPTY_GAP_WAIT = 14

function ui.spin_phase()
  spin_hz = spin_hz or (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  return (sys.ticks() % spin_hz) / spin_hz
end

function gc:spinner(cx, cy, r, color, ground)
  local ring, arc = {}, {}
  local start = ui.spin_phase() * 2 * math.pi
  local steps = 24

  for i = 0, steps do
    local a = 2 * math.pi * i / steps

    ring[#ring + 1] = cx + r * math.cos(a)
    ring[#ring + 1] = cy + r * math.sin(a)
  end

  for i = 0, 8 do
    local a = start + (math.pi / 2) * i / 8

    arc[#arc + 1] = cx + r * math.cos(a)
    arc[#arc + 1] = cy + r * math.sin(a)
  end

  local width = math.max(1.5, r / 4)

  -- The ring is the soft line, or - on a `ground` of its own, a chosen
  -- row's accent - the arc's colour taken two thirds of the way to it, so
  -- the ring shows on that ground too. (A path's colour has no alpha.)
  color = shade(color or theme.accent)

  local track = theme.line_soft

  if ground then
    ground = shade(ground)

    local function ch(c, at) return (c >> at) & 255 end
    local function to(at) return (ch(color, at) + 2 * ch(ground, at)) // 3 end

    track = 0xff000000 | (to(16) << 16) | (to(8) << 8) | to(0)
  end

  self:polyline(ring, width, track)
  self:polyline(arc, width, color)
end

-- A spinner over words, centred in `x0, y0, w, h`: "Getting the forecast
-- for Montevideo..." in the place of an empty state, while it comes.
function ui.waiting(g, x0, y0, w, h, words)
  local face = "heading"
  local r = 12
  local th = gfx.height(face)
  local total = 2 * r + EMPTY_GAP_WAIT + th
  local y = y0 + math.max(0, (h - total) // 2)

  words = tostring(words or "")
  g:spinner(x0 + w / 2, y + r, r, theme.accent)
  g:text(x0 + (w - gfx.measure(words, face)) // 2, y + 2 * r + EMPTY_GAP_WAIT, words,
         theme.text_dim, nil, face)
end

local EMPTY_BUTTON_H, EMPTY_GAP = 31, 14

function ui.empty(g, x0, y0, w, h, title, button, pressed)
  local face = "heading"
  local th = gfx.height(face)
  local bw = button and gfx.measure(button) + 2 * 13 or 0
  local total = th + (button and (EMPTY_GAP + EMPTY_BUTTON_H) or 0)
  local y = y0 + math.max(0, (h - total) // 2)
  local words = tostring(title or "")

  g:text(x0 + (w - gfx.measure(words, face)) // 2, y, words, theme.text_dim, nil, face)

  if not button then return nil end

  local box = { x = x0 + (w - bw) // 2, y = y + th + EMPTY_GAP, w = bw, h = EMPTY_BUTTON_H }
  local fill = pressed and theme.lift(theme.accent, -24) or theme.accent

  g:fill_round(box.x, box.y, box.w, box.h, fill, CONTROL_R)
  g:text(box.x + 13, box.y + (box.h - gfx.height()) // 2, button, theme.text_on, fill)
  return box
end

function ui.switch(spec)
  local v = ui.view(spec)
  v.control = v.control or "switch"     -- published by name (`window:controls`)
  local W, H = SW_W, SW_H

  --
  -- **As tall as the pill and its ring**, not a row: a switch sits in a
  -- card's row, centred by its own height, and a view seven pixels taller
  -- than what it draws made that row 55 where the drawings' is 48.
  --
  v.h = v.h > 0 and v.h or (H + 2)
  v.w = v.w > 0 and v.w or W
  v.focusable = not v.disabled
  v.on = v.on or false

  --
  -- **`disabled`**: the switch drawn where it will be, faded and answering
  -- nothing - a page that says honestly what is not built yet (the Servers
  -- window's File sharing, until the server side is). It never moves, so
  -- it is not "a control that moves and does nothing".
  --
  local function flip(self)
    if self.disabled then return end

    self.on = not self.on
    if self.on_change then self.on_change(self, self.on) end
  end

  function v:draw(g)
    ui.paint_switch(g, 0, (self.h - H) // 2, self.on, self.disabled,
                    self.focused and self.keyed)
  end

  --
  -- **Space flips a switch, and Return does not.** A window's first control
  -- has the keys from the moment it opens, so a Return meant for something
  -- else - the one a keyboard being paired sends after its digits - turned
  -- Bluetooth off from its own window (`testing.md` 18.1100). Return is the
  -- window's default button, as on the Mac and in GNOME.
  --
  function v:key(c)
    if self.disabled then return false end
    if c == 32 then flip(self) return true end
    return false
  end

  function v:mouse(action, x, y)
    if action == "release" and x >= 0 and x < self.w
       and y >= 0 and y < self.h then
      flip(self)
    end

    return true
  end

  return v
end

--
-- A dropdown: the value in force, and a menu of the others under it.
--
-- **It shows the value rather than the setting's name**, because the name is
-- already the label to its left and a control that repeats it says nothing.
-- So the width follows the longest choice and not the current one, or the
-- row would shift every time somebody changed it - which is the kind of
-- thing that is invisible in a screenshot and unbearable in use.
--
-- The menu is the window's own (`window:open_menu`), so it is the same menu
-- the menu bar and a right-click open: one implementation, one look, and a
-- choice marked the way `ui.menu_items` marks any other.
--
function ui.dropdown(spec)
  local v = ui.view(spec)
  v.control = v.control or "dropdown"     -- published by name (`window:controls`)

  v.focusable = true
  v.choices = v.choices or {}
  v.value = v.value

  --
  -- **Measured off `docs/preferences.html` at 1:1**, not estimated from its
  -- CSS: 31 tall, a one-pixel border in `line_soft`, a radius of 7, then 9
  -- of padding, the words, 7 of gap, an 11-pixel box for the chevron and 9
  -- more - so as wide as its words plus 38. The chevron's ink is a small
  -- stroked "v" whose middle sits 15 in from the right-hand edge.
  --
  -- It was the window's grey with a square border and a filled triangle,
  -- 24 tall - which is a dropdown in outline, the way the old switch was.
  --
  -- **As wide as its widest choice**, so the control does not change width
  -- as the value changes under a person's pointer.
  --
  local PAD, GAP, CHEV = 9, 7, 11

  --
  -- A choice may carry a picture before its words: `icon`, an application's
  -- icon by name, or `line`, a line icon in `ink` (`docs/backlog.html`'s
  -- About). The menu shows the same.
  --
  local ICON, ICON_GAP = 16, 8

  -- A choice is `{ value, words }`, with `more` when it opens something to
  -- fill in; one given as words alone is its own value. Looked at whenever the choices are used, since an application
  -- may set them again.
  local function pairs_of(self)
    if type(self.choices[1]) ~= "table" then
      local out = {}

      -- A list of its own: the words' is the application's.
      for i, c in ipairs(self.choices) do out[i] = { c, tostring(c) } end
      self.choices = out
    end

    return self.choices
  end

  local function any_icon(self)
    for _, c in ipairs(self.choices) do
      if c.icon or c.line then return true end
    end

    return false
  end

  function v:fit()
    local widest = 0

    for _, c in ipairs(pairs_of(self)) do
      local w = gfx.measure(tostring(c[2]))
      if w > widest then widest = w end
    end

    if any_icon(self) then widest = widest + ICON + ICON_GAP end

    if not self.fixed_width then
      self.w = 1 + PAD + widest + GAP + CHEV + PAD + 1
    end
  end

  v.fixed_width = (spec.w or 0) > 0
  v.h = v.h > 0 and v.h or 31
  v:fit()

  -- The words of the value shown. `shown`, not `name`: a name is what a
  -- control is published by (`window:controls`), and this took it.
  function v:shown()
    for _, c in ipairs(pairs_of(self)) do
      if c[1] == self.value then return tostring(c[2]) end
    end

    return tostring(self.value == nil and "" or self.value)
  end

  function v:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.sunken, 7)
    g:frame_round(0, 0, self.w, self.h,
                  self.focused and self.keyed and theme.ring or theme.line_soft, 7)

    local tx = 1 + PAD

    for _, c in ipairs(self.choices) do
      if c[1] == self.value and (c.icon or c.line) then
        if c.icon then
          g:icon(tx, (self.h - ICON) // 2, c.icon .. ".png", ICON)
        else
          g:line_icon(tx, (self.h - 15) // 2, c.line, c.ink or theme.text_dim)
        end
        tx = tx + ICON + ICON_GAP
      end
    end

    g:text(tx, centred(self.h), self:shown(), theme.text)

    --
    -- The chevron, as the button's (`chevron` above it).
    --
    chevron(g, self.w - 1 - PAD - CHEV // 2 - 1, self.h // 2 - 1)
  end

  --
  -- Where this sits in its window, and which window that is.
  --
  -- **Both by walking `parent`**, which `ui.view` has kept since the first
  -- container and which nothing had needed until a widget wanted to open
  -- something *outside* itself. A menu is drawn by the window, in the
  -- window's coordinates, so a control that opens one has to say where it is
  -- in those - and only the chain knows, because a view's own `x` is its
  -- offset inside whatever holds it.
  --
  -- The window is taken from the chain too, so an application places a
  -- dropdown exactly as it places a button and passes nothing extra. A
  -- `window` in the spec wins, for a caller that has one and no chain yet.
  --
  function v:where()
    local x, y, at = self.x, self.y, self.parent
    local win = self.window

    while at do
      if not win then win = at.window end

      x = x + (at.x or 0)
      y = y + (at.y or 0)
      at = at.parent
    end

    --
    -- **On the screen, not in the window.** `window:open_menu` places a
    -- window of its own and the window manager puts windows on the screen,
    -- which is why `origin_x` exists at all - `ui.menubar` adds it too
    -- (`window:move` keeps it current). A menu opened without it lands
    -- wherever the window happens not to be.
    --
    if win then
      x = x + (win.origin_x or 0)
      y = y + (win.origin_y or 0)
    end

    return x, y, win
  end

  function v:open()
    local items = {}

    for _, c in ipairs(pairs_of(self)) do
      local value, name = c[1], c[2]

      items[#items + 1] = {
        text = tostring(name) .. (c.more and "\u{2026}" or ""),
        icon = c.icon,
        line = c.line,
        mark = (value == self.value),
        on_choose = function()
          self.value = value
          if self.on_change then self.on_change(self, value) end
        end,
      }
    end

    local x, y, win = self:where()

    if win and win.open_menu then
      win:open_menu(x, y + self.h, items)
      return true
    end

    return false
  end

  -- Up and Down step the choice without the menu, as a combo box's do:
  -- a menu takes no keys, so this is the dropdown's only way from the
  -- keyboard alone. It stops at the ends, as the stepper does.
  function v:key(c)
    if c == 32 or c == 10 or c == 13 then return self:open() end

    if c == keys.UP or c == keys.DOWN then
      local at = 1

      for i, one in ipairs(pairs_of(self)) do
        if one[1] == self.value then at = i end
      end

      local to = self.choices[at + (c == keys.DOWN and 1 or -1)]

      if to and to[1] ~= self.value then
        self.value = to[1]
        if self.on_change then self.on_change(self, to[1]) end
      end

      return true
    end

    return false
  end

  function v:mouse(action, x, y)
    if action == "release" and x >= 0 and x < self.w
       and y >= 0 and y < self.h then
      self:open()
    end

    return true
  end

  return v
end

--
-- **A stepper**: the dropdown's box, a chevron at each end and the value in
-- the middle - a choice among many that follow one another, where a menu
-- of them would not fit on the screen. Preferences' time zone is 37
-- offsets, and a menu of 37 rows at 32 is taller than 1080.
--
-- A press on either end steps, as do the arrows - left and down back,
-- right and up on - and it stops at the ends rather than wrapping, because
-- UTC+14:00 is not next to UTC-12:00 in any sense a person means.
--
function ui.stepper(spec)
  local v = ui.view(spec)

  v.focusable = true
  v.choices = v.choices or {}

  local PAD, END = 9, 26

  function v:fit()
    local widest = 0

    for _, c in ipairs(self.choices) do
      widest = math.max(widest, gfx.measure(tostring(c[2])))
    end

    if not self.fixed_width then
      self.w = 1 + END + PAD + widest + PAD + END + 1
    end
  end

  v.fixed_width = (spec.w or 0) > 0
  v.h = v.h > 0 and v.h or 31
  v:fit()

  local function index(self)
    for i, c in ipairs(self.choices) do
      if c[1] == self.value then return i end
    end

    return 1
  end

  local function step(self, d)
    local i = math.max(1, math.min(#self.choices, index(self) + d))
    local c = self.choices[i]

    if c and c[1] ~= self.value then
      self.value = c[1]
      if self.on_change then self.on_change(self, c[1]) end
    end
  end

  function v:draw(g)
    local i = index(self)
    local name = self.choices[i] and tostring(self.choices[i][2]) or ""
    local dim = theme.mix(theme.sunken, theme.text_dim, 350)

    g:fill_round(0, 0, self.w, self.h, theme.sunken, 7)
    g:frame_round(0, 0, self.w, self.h,
                  self.focused and self.keyed and theme.ring or theme.line_soft,
                  7)

    -- The ends, and each dimmed where there is nowhere further to go.
    g:line_icon(1 + (END - 15) // 2, (self.h - 15) // 2, "back",
                (i > 1) and theme.text_dim or dim)
    g:line_icon(self.w - 1 - END + (END - 15) // 2, (self.h - 15) // 2,
                "forward", (i < #self.choices) and theme.text_dim or dim)

    g:text((self.w - gfx.measure(name)) // 2, centred(self.h), name,
           theme.text)
  end

  function v:key(c)
    if c == -3 or c == -1 then step(self, 1) return true end
    if c == -4 or c == -2 then step(self, -1) return true end

    return false
  end

  function v:mouse(action, x)
    if action == "press" then
      if x < self.w // 3 then step(self, -1)
      elseif x >= self.w - self.w // 3 then step(self, 1) end
    end

    return true
  end

  return v
end

--
-- Where the character after the one at `i` starts - `fieldedit`'s, which
-- the browser's address suggestions below walk with too.
--
-- The text's lines, caret and selection are `ui.editor`'s (`textbuf`); a
-- field's one line is edited by `fieldedit`, which lends it to a buffer
-- for each move, and which `pk.textfield` draws as well - so a field the
-- kit draws and one a direct window draws edit the same way (Diego, 6
-- December 2026, of Mail's Add Account sheet: "i cant select text ... to
-- copy and paste it in another place").
--
local textbuf = use("/Kosmos/Libraries/textbuf.lua")
local fieldedit = use("/Kosmos/Libraries/fieldedit.lua")
local char_after = fieldedit.char_after

function ui.field(spec)
  local v = ui.view(spec)
  v.control = v.control or "field"     -- published by name (`window:controls`)
  --
  -- **The inset is the theme's `field_pad`**, 3 by 4 in every theme but
  -- Plex - the 6 and the 4 this had written in (`roadmap.md` 5s) - and it
  -- is read where the words are drawn *and* where a click is turned into a
  -- column, which have to agree or a click lands a letter off.
  --
  v.h = v.h > 0 and v.h or FIELD
  v.w = v.w > 0 and v.w or 200
  v.focusable = true
  v.text = v.text or ""
  v.caret = #v.text + 1

  --
  -- **A selection is a range** (Diego, 9 November 2026: "why i cant select
  -- text with the mouse in text areas and text fields in kosmos?", and yes
  -- to building it). `anchor` is where it began and `caret` where it is,
  -- both byte places in `text`; nil, or equal to the caret, is none.
  -- Dragging, a double click for a word and a third for the line, Shift
  -- with the arrows, Home and End, and Ctrl for a word at a time - all of
  -- it `fieldedit`'s: `selection`, `selected`, `set_text`, `key`,
  -- `can_edit` and `edit` are its, and this is the drawing and the
  -- pointer. Shift and a click is not here: a press does not carry the
  -- keys held, which is the window manager's to add.
  --
  v.anchor = nil
  v.again = ui_again
  fieldedit.attach(v)

  function v:draw(g)
    -- A well: content lives in here, and the bevel says so. The focus
    -- ring goes inside it rather than over it, so a focused field is
    -- still visibly a field. A `bare` one stands in a box that draws both.
    if self.bare then
      g:fill(0, 0, self.w, self.h, "sunken")
    else
      g:sunken(0, 0, self.w, self.h, "sunken")
    end

    --
    -- The ring on the field's own edge, rounded as it is. It was a square
    -- frame a pixel inside, which in a flat look drew four corners across a
    -- rounded box.
    --
    if self.focused and not self.bare then
      if theme.flat then
        g:frame_round(0, 0, self.w, self.h, "ring", CONTROL_R)
      else
        g:frame(1, 1, self.w - 2, self.h - 2, "ring")
      end
    end

    -- The drawings' `.field`: a one-pixel rule and 9 of padding inside it -
    -- and with an `icon`, the icon there and the words 7 after it: Finder's
    -- search field, Tracker's since 24 September (`roadmap.md` 5zy).
    --
    -- **Measured in the face it is drawn in, not counted in cells**
    -- (`fieldedit`'s `measure`, `gfx.measure`): the caret sat a character
    -- or more past the end of an address in the browser while the room,
    -- the selection, the caret and the click were counted in the bitmap
    -- font's 8-pixel cells (Diego, 1 October: "the cursor is off by some
    -- characters").
    --
    local inset = self:text_inset()
    local room = self.w - inset - 10

    if self.icon then
      g:line_icon(9, (self.h - 15) // 2, self.icon, theme.text_dim)
    end

    --
    -- What the field is for, while there is nothing in it.
    --
    -- In `text_dim` and gone the moment anything is typed, so it can never
    -- be mistaken for content. A search box with no label beside it is a
    -- box, and a box does not say what it searches.
    --
    if self.hint and self.text == "" and not self.focused then
      self.drawn = ""
      g:text(inset, centred(self.h), tostring(self.hint), theme.text_dim,
             theme.sunken)
      return
    end

    --
    -- **`secret`: a password's field**, drawn as a bullet a character. What
    -- is typed is held as ever and only the drawing hides it, and copy and
    -- cut refuse - a password shown in the clipboard is a password shown
    -- (`servers.lua`'s VNC password is the first, Connect to Server's the
    -- second).
    --
    local at = self:geometry(room)

    self.drawn = at.shown

    local ty = centred(self.h)

    g:text(inset, ty, at.shown, theme.text, theme.sunken)

    -- The selection over it, in the caret's own colours, for the reason
    -- `ui.editor` uses them: a selection is a widened cursor, and every
    -- palette has already had to make those two readable against each
    -- other.
    if at.sel_x0 then
      g:fill(inset + at.sel_x0, ty, at.sel_x1 - at.sel_x0, gfx.height(), theme.ring)
      g:text(inset + at.sel_x0, ty, at.sel_text, theme.sunken, theme.ring)
    end

    if self.focused then
      g:fill(inset + at.caret_x, ty, 1, gfx.height(), theme.ring)
    end
  end

  --
  -- **What the field last drew of its text** - the bullets, for a `secret`
  -- one - so a window can say what is on the screen without the screen
  -- being read (Connect to Server prints it for the display harness, which
  -- holds a password's field to drawing none of it).
  --
  function v:shown()
    return self.drawn or self:masked(self.text)
  end

  -- Where the words start: after the icon, when there is one.
  function v:text_inset()
    return self.icon and (9 + 15 + 7) or 10
  end

  --
  -- **The press is the anchor, the drag is the caret**, as in `ui.editor`:
  -- the window holds the grab from press to release, so a `move` reaching
  -- the field means the button is down. A drag past either end walks the
  -- caret to the text's end there, and the drawing scrolls to keep the
  -- caret in view, which scrolls the selection with it.
  --
  function v:mouse(action, x, y)
    self:within()

    local at = self:place_at(x - self:text_inset())

    if action == "press" then
      self:press_at(at, false)
    elseif action == "move" then
      self:drag_to(at)
    end

    return true
  end

  return v
end

--
-- **Suggestions under a field** (`docs/webkit.md`, *A day's browsing,
-- finished*; drawn in `docs/webkit.html`, *Typing in the address field*):
-- rows in groups, each group after the first under a heading, one row
-- chosen - the first, to begin with, so Return does what the field alone
-- would have - Up and Down to move, Return or a press to take one, Escape
-- to put the list away.
--
-- **One piece for every list of the kind.** JetSki's address field is the
-- first; Mail's composer and the IDE's names each draw a list of their own
-- (`mailcompose.lua`'s `draw_suggestions`, `ide.lua`'s `suggest`) and are
-- to move onto this (`roadmap.md`). The caller places it, says what is in
-- it and hands it the keys before its field; it draws, and answers keys
-- and presses.
--
--   local s = ui.suggestions{ w = 600, on_choose = function(self, row) end }
--   s:set({ { rows = { { icon = "search", text = "saturn rings",
--                        dim = "search", right = "Return" } } },
--           { heading = "History", rows = { ... } } })
--   if s:key(c) then return true end      -- in the field's key, first
--
-- A row is `{ icon, text, dim, right }` and whatever else its caller wants
-- back when it is taken - an address, a name. `dim` follows the text,
-- greyed; `right` sits at the row's end.
--
function ui.suggestions(spec)
  local v = ui.view(spec)
  v.control = v.control or "suggestions"
  v.hidden = true
  v.groups, v.rows, v.at, v.on = {}, {}, {}, nil

  local PAD, ROW, HEADING, ICON = 6, 30, 24, 15

  -- What is in it: its rows laid out, the first chosen, and as tall as they
  -- are. Nothing to show is hidden.
  function v:set(groups)
    self.groups, self.rows, self.at = groups or {}, {}, {}

    local y, heads = PAD, {}

    for _, g in ipairs(self.groups) do
      local rows = g.rows or {}

      if #rows > 0 then
        if g.heading and #self.rows > 0 then
          heads[#heads + 1] = { y = y, text = tostring(g.heading) }
          y = y + HEADING
        end

        for _, r in ipairs(rows) do
          self.rows[#self.rows + 1] = r
          self.at[#self.rows] = y
          y = y + ROW
        end
      end
    end

    self.heads = heads
    self.h = y + PAD
    self.on = #self.rows > 0 and 1 or nil
    self.hidden = #self.rows == 0
  end

  -- Put away; true when it was showing.
  function v:close()
    if self.hidden then return false end
    self.hidden = true
    return true
  end

  -- Row `i` taken: the list put away, and its caller told.
  function v:choose(i)
    local r = self.rows[i]
    if not r then return false end
    self.hidden = true
    if self.on_choose then self.on_choose(self, r) end
    return true
  end

  -- Where row `i` is, in this view: for whoever drives the window from
  -- outside, as a suite does.
  function v:row_box(i)
    if not self.at[i] then return nil end
    return PAD, self.at[i], self.w - 2 * PAD, ROW
  end

  function v:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.line, theme.radius.window)
    g:fill_round(1, 1, self.w - 2, self.h - 2, theme.window, theme.radius.window - 1)

    for _, h in ipairs(self.heads or {}) do
      g:text(PAD + 10, h.y + (HEADING - gfx.height("label")) // 2 + 2,
             h.text, theme.text_dim, nil, "label")
    end

    local ty = (ROW - gfx.height()) // 2

    for i, r in ipairs(self.rows) do
      local y, on = self.at[i], (i == self.on)
      local ink = on and theme.text_on or theme.text
      local dim = on and theme.text_on or theme.text_dim
      local x, right = PAD + 10, self.w - PAD - 10

      if on then g:fill_round(PAD, y, self.w - 2 * PAD, ROW, theme.accent, 6) end
      if r.icon then g:line_icon(x, y + (ROW - ICON) // 2, r.icon, dim) end
      x = x + ICON + 10

      if r.right and r.right ~= "" then
        local rw = gfx.measure(r.right)
        g:text(right - rw, y + ty, r.right, dim)
        right = right - rw - 16
      end

      local text = ui.fitted(tostring(r.text or ""), right - x)
      g:text(x, y + ty, text, ink)
      x = x + gfx.measure(text) + 8

      if r.dim and r.dim ~= "" and right - x > 40 then
        g:text(x, y + ty, ui.fitted(r.dim, right - x), dim)
      end
    end
  end

  -- Up and Down round the rows, Return the chosen one, Escape away: true
  -- for a key that was the list's, so its field never sees it.
  function v:key(c)
    if self.hidden or not self.on then return false end

    if c == keys.UP or c == keys.DOWN then
      self.on = (self.on - 1 + (c == keys.DOWN and 1 or -1)) % #self.rows + 1
      return true
    end

    if c == 10 or c == 13 then return self:choose(self.on) end
    if c == 27 then return self:close() end

    return false
  end

  function v:mouse(action, _, y)
    if action ~= "press" then return true end

    for i = 1, #self.rows do
      if y >= self.at[i] and y < self.at[i] + ROW then
        self.on = i
        self:choose(i)
        break
      end
    end

    return true
  end

  return v
end

--
-- **A path as a row of targets**: `/ > home > Desktop`, each name going there
-- when pressed, and the last - where you already are - drawn full and going
-- nowhere. Tracker's, moved here on 18 September when the Open and Save
-- window became its second user.
--
-- `ui.md` 16.8d has the two rules, both measured rather than assumed: a
-- segment's target runs to the start of the next one, separator included,
-- because a press three pixels into ` > ` once did nothing and looked exactly
-- like a broken handler; and widths come from `gfx.measure`, because the
-- faces are proportional and counting characters misplaces every span after
-- the first.
--
--   ui.trail{ x =, y =, w =, text = "/Home", on_visit = function(path) end }
--
function ui.trail(spec)
  local v = ui.view(spec)
  local SEPARATOR = " > "

  v.h = v.h > 0 and v.h or gfx.height()
  v.text = v.text or "/"

  local function parts_of(path)
    local parts = { { text = "/", path = "/" } }
    local at = ""

    for name in tostring(path or "/"):gmatch("[^/]+") do
      at = at .. "/" .. name
      parts[#parts + 1] = { text = name, path = at }
    end

    return parts
  end

  function v:draw(g)
    local parts = parts_of(self.text)
    local x = 0

    self.spans = {}

    for i, part in ipairs(parts) do
      if i > 1 then
        g:text(x, 0, SEPARATOR, theme.text_dim)
        x = x + gfx.measure(SEPARATOR)
      end

      local width = gfx.measure(part.text)
      local last = (i == #parts)

      g:text(x, 0, part.text, last and theme.text or theme.text_dim)

      if not last then
        local reach = x + width + gfx.measure(SEPARATOR)

        self.spans[#self.spans + 1] = { from = x, to = reach, path = part.path }
      end

      x = x + width

      if x > self.w then break end
    end
  end

  function v:on_click(x, _)
    for _, span in ipairs(self.spans or {}) do
      if x >= span.from and x < span.to then
        if self.on_visit then self.on_visit(span.path) end
        return
      end
    end
  end

  return v
end

--------------------------------------------------------------------------
-- A sidebar: a window's navigation, as the mockups draw it.
--
--   ui.sidebar{ x, y, w, h,
--               items = { { id = "appearance", name = "Appearance",
--                           icon = "appearance" }, { gap = true }, ... },
--               selected = "appearance",
--               on_select = function(self, id) ... end }
--
-- **Measured off `docs/preferences.html` at 1:1** (`roadmap.md` 5zp): rows
-- on a 35-pixel pitch inset 8 from each side, a gap of 12 where the list
-- asks for one, a line icon 15 across at 10 from the row's edge and the
-- word 10 after it. The chosen row is a rounded fill in `line_soft` with a
-- radius of 7, its words still dark and its icon in the accent - a quiet
-- selection, because the accent-filled bar a file list uses shouts in a
-- list whose job is only to say where you are.
--
-- **The arrows choose.** This is navigation, and a page that waits for
-- Enter is a window whose categories cannot be browsed - the same bargain
-- `ui.list`'s `arrows_choose` makes, built in here because a sidebar that
-- did not would be a list.
--
-- The background is the window's own, drawn by whoever holds this: a
-- sidebar is a column of a window rather than a box inside one.
--
local SIDE_PITCH, SIDE_INSET, SIDE_GAP, SIDE_R = 35, 8, 12, theme.radius.control
local SIDE_ICON, SIDE_WORD = 10, 35

function ui.sidebar(spec)
  local v = ui.view(spec)

  v.control = v.control or "sidebar"   -- published by name (`window:controls`)
  v.focusable = true
  v.items = v.items or {}

  --
  -- **`pitch`, and a gap with a `rule`**, for Tracker's places
  -- (`docs/tracker2.html`): its rows are 33 apart where Preferences' are
  -- 35, and its groups are parted by a hairline 9 below the last row, 10
  -- in from either side, rather than by space alone - 19 in all.
  --
  -- `between` leaves that much of the pitch empty under each row.
  --
  local PITCH = v.pitch or SIDE_PITCH
  local RULE_GAP = 19

  --
  -- **A group's name, and a link beside it** (`docs/sharing.html`'s
  -- Network group: "NETWORK  Connect..."): `heading = true` is a row 24
  -- tall in the dim face, which names the rows under it and is not one -
  -- never chosen, by a press or an arrow - and its `action`, words at its
  -- right in the accent, calls `on_action(self, id)` when pressed. So does
  -- its `dot`, a state's, when it has one instead.
  --
  -- **`picture`**, an icon of the shipped set (its file, `book.png`)
  -- drawn in its own colours
  -- where `icon` is a line icon in the look's, and **`filled = true`** on
  -- the sidebar, the chosen row filled with the accent and its words white
  -- - both as `docs/shortcuts.html` draws its groups.
  --
  -- And what a row may carry at its right, each as the drawing has it: a
  -- `dot` - "live", "warn", "bad" or "none" - for a server's state, a `lock` for
  -- one not signed into, and a `note` in the dim face ("no shares"). A
  -- row may be `indent`ed under the one above it (a share under its
  -- server; by 24 pixels, or by the number given) and drawn in the `accent` (the drawing's "All of the network").
  --
  -- **For Chat's sidebar** (`docs/irc.html`, 3 December 2026): `light`, a
  -- state's dot - "live", "warn" or "none" - before the words, where an
  -- icon would be, for a network; `strong`, its name in the label face;
  -- `badge`, a count in a pill of the accent for what wants an answer (a
  -- mention, a private message) where a `note` is a count that does not;
  -- and a row
  -- that is a `link` - "Add Network...", words in the accent at the left
  -- in the small face, never chosen, calling `on_action(self, id)`.
  --
  --
  -- **For Remote Terminal's hosts** (`docs/sshclient.html`, 3 December
  -- 2026): `sub`, a second line under the name in the small monospace face
  -- ("diego@192.168.1.40"), which makes the row 46 tall - or, with the
  -- sidebar's `sub_role` (a step of the type scale, `"small"`), in the
  -- interface face, for words rather than an address (Weather's found
  -- places, `docs/weather.html`); and `tile`, a line
  -- icon in the accent on a rounded tile 26 across, where `icon` would be.
  --
  local HEAD = 24
  local TALL = 46
  local TILE = 26

  -- The drawing's 11.5 and 12: the type scale's small (`theme.scale`).
  local function small() return ui.type("small") end

  local function height(it)
    return (it.heading or it.link) and HEAD or it.sub and TALL or PITCH
  end

  -- Where each row is, worked out once from the list.
  local function rows(self)
    local out, y = {}, 0

    for _, it in ipairs(self.items) do
      if it.gap then
        y = y + (it.rule and RULE_GAP or SIDE_GAP)
      else
        out[#out + 1] = { item = it, y = y,
                          h = height(it) - ((it.heading or it.link) and 0 or v.between or 0) }
        y = y + height(it)
      end
    end

    return out
  end

  --
  -- **It scrolls when its rows are taller than it is** - the wheel, and the
  -- pill at its right edge for a machine with no wheel. Diego, on the M700,
  -- 1 December 2026: "scrolling on tracker sidebar does not work". It had no
  -- offset at all: the rows below its foot were clipped by the view and
  -- could not be reached by the pointer, the wheel or anything else, and a
  -- window short enough - or a sidebar long enough, with drives, pinned
  -- folders and a network under the places - lost them.
  --
  -- `scroll` is in pixels from the top of the rows, and every way into
  -- the rows goes through `offset`, which holds it inside: the height a
  -- resize gave, the rows a refresh left. So a window made taller pulls it
  -- back without being told, and nothing outside this widget ever sees a
  -- row in its own coordinates - `item_at` takes a height in the view,
  -- `row_of` and `action_at` answer one.
  --
  v.scroll = 0

  -- How tall the rows are, gaps and all.
  local function extent(self)
    local y = 0

    for _, it in ipairs(self.items) do
      if it.gap then
        y = y + (it.rule and RULE_GAP or SIDE_GAP)
      else
        y = y + height(it)
      end
    end

    return y
  end

  local function offset(self)
    local most = math.max(0, extent(self) - self.h)
    local s = math.max(0, math.min(most, self.scroll or 0))

    self.scroll = s
    return s
  end

  -- For a caller that says where things are: how far down, and of how much.
  function v:scrolled()
    return offset(self), extent(self)
  end

  -- Moved to `to`, held inside; whoever asked to know is told when it moved.
  local function scroll_to(self, to)
    local was = offset(self)

    self.scroll = to
    if offset(self) == was then return false end

    if self.on_scroll then self.on_scroll(self, self.scroll) end
    return true
  end

  -- The rows a choice can land on: not a heading, not a quiet one.
  local function choosable(list)
    local out = {}

    for _, r in ipairs(list) do
      if not r.item.heading and not r.item.link then out[#out + 1] = r end
    end

    return out
  end

  -- The item under a point, for a right-click or a drop; nil between rows.
  function v:item_at(y)
    y = y + offset(self)

    for _, r in ipairs(rows(self)) do
      if y >= r.y and y < r.y + r.h then return r.item, r.y end
    end

    return nil
  end

  -- Where an item's row is, by its id - for a caller that says where
  -- things are (Tracker tells the display harness where a new place went).
  function v:row_of(id)
    for _, r in ipairs(rows(self)) do
      if r.item.id == id then return r.y - offset(self), r.h end
    end

    return nil
  end

  -- A row's `button` is a line icon in a box at the right of the row, and
  -- calls `on_action(self, id)`: Eject beside a stick.
  local BUTTON_W, BUTTON_H = 24, 21

  -- Where a heading's `action` is, in the view: its left edge and width.
  local function action_span(self, it)
    if not it.action then return self.w - SIDE_INSET - 18, 8 end

    local words = tostring(it.action)
    local w = gfx.measure(words, small())

    return self.w - SIDE_INSET - 10 - w, w
  end

  -- And for the harness, as `row_of` is: the action's middle, by id.
  function v:action_at(id)
    for _, r in ipairs(rows(self)) do
      if r.item.id == id and (r.item.action or r.item.dot) then
        local x, w = action_span(self, r.item)

        return x + w // 2, r.y - offset(self) + r.h // 2
      end
    end

    return nil
  end

  local function index_of(self, list)
    for i, r in ipairs(list) do
      if r.item.id == self.selected then return i end
    end

    return nil
  end

  local function choose(self, id)
    if id == self.selected then return end

    self.selected = id
    if self.on_select then self.on_select(self, id) end
  end

  -- An arrow's choice brought into view, if the scroll had left it out.
  local function reveal(self, id)
    for _, r in ipairs(rows(self)) do
      if r.item.id == id then
        local s = offset(self)

        if r.y < s then
          scroll_to(self, r.y)
        elseif r.y + r.h > s + self.h then
          scroll_to(self, r.y + r.h - self.h)
        end

        return
      end
    end
  end

  -- The pill's numbers, as `ui.scrollbar` takes them: one-based, in pixels.
  local function bar_numbers(self)
    return extent(self), self.h, offset(self) + 1
  end

  local draw_rows                 -- below: the rows themselves

  function v:draw(g)
    local s = offset(self)
    local total, shown, top = bar_numbers(self)

    --
    -- The rows drawn in their own coordinates, `s` higher: the context's
    -- origin moved up and its clip kept to the view, so not one of the
    -- lines below has to know the sidebar scrolls.
    --
    local saved = g:push(0, -s, self.w, s + self.h)

    draw_rows(self, g, s)
    g:pop(saved)

    ui.scrollbar(g, self.w, self.h, total, shown, top)
  end

  local function dot_colour(state)
    if state == "live" then return theme.good end
    if state == "bad" then return theme.bad end
    if state == "warn" then return (ui.warning_colours()) end
    return theme.line
  end

  function draw_rows(self, g, s)
    local w = self.w - 2 * SIDE_INSET
    local y = 0

    -- The hairlines between groups, where a gap asks for one.
    for _, it in ipairs(self.items) do
      if it.gap then
        if it.rule then
          g:fill(SIDE_INSET + 10, y + 9, self.w - 2 * (SIDE_INSET + 10), 1,
                 theme.line_soft)
        end

        y = y + (it.rule and RULE_GAP or SIDE_GAP)
      else
        y = y + height(it)
      end
    end

    for _, r in ipairs(rows(self)) do
      local it = r.item
      local on = it.id == self.selected and not it.heading and not it.link

      if it.link then
        g:text(SIDE_INSET + 10, r.y + (r.h - gfx.height(small())) // 2,
               tostring(it.name or ""), theme.accent, nil, small())

        goto next
      end

      if it.heading then
        -- The group's name, dim and small, and its link at the right.
        g:text(SIDE_INSET + 10, r.y + (r.h - gfx.height(small())) // 2,
               tostring(it.name or ""), theme.text_dim, nil, small())

        if it.action then
          local ax = action_span(self, it)

          g:text(ax, r.y + (r.h - gfx.height(small())) // 2,
                 tostring(it.action), theme.accent, nil, small())
        elseif it.dot then
          g:fill_round(action_span(self, it), r.y + (r.h - 8) // 2, 8, 8, dot_colour(it.dot), 4)
        end

        goto next
      end

      if on then
        g:fill_round(SIDE_INSET, r.y, w, r.h,
                     self.filled and theme.accent or theme.line_soft, SIDE_R)
      end

      --
      -- **A ring only once the keyboard is in use.** The drawing has none:
      -- the fill already says which row is chosen, and a ring around it
      -- whenever the window has the focus - which is always, since this is
      -- the first thing in it - draws a box the mockup does not. After an
      -- arrow it is there, because that is when a person is looking for
      -- where the keys will go; a press with the pointer puts it away.
      --
      if self.focused and self.keyed and on then
        g:frame_round(SIDE_INSET, r.y, w, r.h, theme.ring, SIDE_R)
      end

      do
        local indent = tonumber(it.indent) or it.indent and 24 or 0
        local right = self.w - SIDE_INSET - 10

        local py = r.y + (r.h - 20) // 2

        --
        -- A `picture` is an icon drawn smaller than it was exported, and
        -- one of those is drawn whole wherever it lands (`gc:icon`), so a
        -- row half scrolled out would draw its picture over whatever is
        -- above or below the sidebar. Left out until it is all in view.
        --
        if it.tile then
          local ty = r.y + (r.h - TILE) // 2

          g:fill_round(SIDE_INSET + SIDE_ICON - 6 + indent, ty, TILE, TILE, ui.tile_colour(), 7)
          g:line_icon(SIDE_INSET + SIDE_ICON - 6 + indent + (TILE - 15) // 2, ty + (TILE - 15) // 2,
                      it.tile, theme.accent)
        elseif it.picture then
          if py >= s and py + 20 <= s + self.h then
            g:icon(SIDE_INSET + SIDE_ICON - 2 + indent, py, it.picture, 20)
          end
        elseif it.icon then
          -- On a `filled` sidebar the chosen row's ground is the accent, so
          -- its icon is drawn in the words' colour on it - in the accent
          -- it was not there at all (Weather's places, 6 December 2026).
          -- `ink`: the icon's own colour, Backlog's kinds (`docs/backlog.html`).
          g:line_icon(SIDE_INSET + SIDE_ICON + indent, r.y + (r.h - 15) // 2,
                      it.icon, (on and self.filled) and theme.text_on or it.ink
                      or (on or it.accent) and theme.accent or theme.text_dim)
        elseif it.light then
          local colour = (it.light == "live") and theme.good
                         or (it.light == "warn") and (ui.warning_colours()) or theme.line

          g:fill_round(SIDE_INSET + SIDE_ICON + indent + 4, r.y + (r.h - 7) // 2, 7, 7,
                       colour, 3)
        end

        local bright = on and self.filled

        if it.button then
          local by = r.y + (r.h - BUTTON_H) // 2

          g:fill_round(right - BUTTON_W, by, BUTTON_W, BUTTON_H, theme.raised, 5)
          g:frame_round(right - BUTTON_W, by, BUTTON_W, BUTTON_H, theme.line, 5)
          g:line_icon(right - BUTTON_W + (BUTTON_W - 15) // 2, by + (BUTTON_H - 15) // 2,
                      it.button, theme.text_dim)
          right = right - BUTTON_W - 6
        end

        -- What it says at its right: a lock, a badge, a spinner or a note,
        -- and a dot before any of them (Backlog's Waiting for Me).
        if it.lock then
          g:line_icon(right - 15, r.y + (r.h - 15) // 2, "secure",
                      theme.text_dim)
          right = right - 15 - 6
        elseif it.badge then
          local words = tostring(it.badge)
          local nw = gfx.measure(words, small())
          local bw = math.max(18, nw + 10)
          local by = r.y + (r.h - 18) // 2

          g:fill_round(right - bw, by, bw, 18, theme.accent, 18 // 2)
          g:text(right - bw + (bw - nw) // 2, by + (18 - gfx.height(small())) // 2,
                 words, theme.text_on, nil, small())
          right = right - bw - 6
        elseif it.busy then
          -- Still coming: a spinner where its note will be (`gc:spinner`).
          g:spinner(right - 7, r.y + r.h / 2, 6, bright and theme.text_on or theme.text_dim,
                    bright and theme.accent or nil)
          right = right - 14 - 6
        elseif it.note then
          local nw = gfx.measure(tostring(it.note), small())

          g:text(right - nw, r.y + (r.h - gfx.height(small())) // 2,
                 tostring(it.note), bright and theme.text_on or theme.text_dim,
                 nil, small())
          right = right - nw - 6
        end

        if it.dot then
          g:fill_round(right - 8, r.y + (r.h - 8) // 2, 8, 8, dot_colour(it.dot), 4)
          right = right - 8 - 6
        end

        -- The chosen one's words in `label`, the drawing's weight 500; a row
        -- with nowhere to go (`quiet`) dim, one in the `accent` so.
        local face = (on or it.strong) and "label" or "text"
        local x = SIDE_INSET + SIDE_WORD + indent + (it.tile and 10 or 0)
        local ny = r.y + (r.h - gfx.height(face)) // 2

        if it.sub then
          -- The small monospace face for an address (Remote Terminal's
          -- hosts), or the sidebar's `sub_role` - a step of the type scale,
          -- "small" for Weather's "Ile-de-France, France" - for words.
          local mono = self.sub_role and ui.type(self.sub_role) or ui.sized("mono", 14)
          local both = gfx.height(face) + 1 + gfx.height(mono)

          ny = r.y + (r.h - both) // 2
          g:text(x, ny + gfx.height(face) + 1, ui.fitted(tostring(it.sub), right - x, mono),
                 bright and theme.text_on or theme.text_dim, nil, mono)
        end

        g:text(x, ny,
               ui.fitted(it.name or "", right - x, face),
               bright and theme.text_on
               or it.accent and theme.accent
               or (it.quiet or it.dim) and theme.text_dim or theme.text,
               nil, face)
      end

      ::next::
    end
  end

  function v:key(c)
    local list = choosable(rows(self))
    local i = index_of(self, list) or 1

    if c == -1 and i > 1 then
      choose(self, list[i - 1].item.id)
      reveal(self, self.selected)
      return true
    end
    if c == -2 and i < #list then
      choose(self, list[i + 1].item.id)
      reveal(self, self.selected)
      return true
    end

    return c == -1 or c == -2
  end

  -- A heading's link at `x, y`: its id, or nil.
  local function link_at(self, x, y)
    for _, r in ipairs(rows(self)) do
      if y >= r.y and y < r.y + r.h and r.item.button
         and x >= self.w - SIDE_INSET - 10 - BUTTON_W and x < self.w - SIDE_INSET - 6 then
        return r.item.id
      end

      if y >= r.y and y < r.y + r.h and r.item.heading and (r.item.action or r.item.dot) then
        local ax, aw = action_span(self, r.item)

        if x >= ax - 4 and x < ax + aw + 4 then return r.item.id end
      end

      if y >= r.y and y < r.y + r.h and r.item.link then
        local aw = gfx.measure(tostring(r.item.name or ""), small())

        if x >= SIDE_INSET + 6 and x < SIDE_INSET + 14 + aw then return r.item.id end
      end
    end

    return nil
  end

  --
  -- **The wheel**: three rows a notch, as everywhere the kit scrolls. A
  -- sidebar whose rows fit says no, and the notch goes on to whatever is
  -- under it.
  --
  function v:wheel(n)
    if extent(self) <= self.h then return false end

    scroll_to(self, offset(self) - n * ui.WHEEL_ROWS * PITCH)
    return true
  end

  function v:mouse(action, x, y)
    -- The pill first: a drag on it is its own wherever the pointer goes.
    do
      local total, shown, top = bar_numbers(self)
      local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h,
                                    total, shown, top)

      if to ~= nil then
        scroll_to(self, to - 1)
        return true
      end
    end

    -- Everything below is in the rows' own coordinates.
    y = y + offset(self)

    -- A heading's link is a link: it acts on the release over it.
    if action == "release" and self.linking then
      local held = self.linking

      self.linking = nil
      if link_at(self, x, y) == held and self.on_action then self.on_action(self, held) end
      return true
    end

    if action ~= "press" then return true end

    for _, r in ipairs(rows(self)) do
      if y >= r.y and y < r.y + r.h
         and (r.item.heading or r.item.link or link_at(self, x, y)) then
        -- A heading is chosen by nobody; its link is pressed, and held. So
        -- is a row's button, which does not choose the row.
        self.linking = self.on_action and link_at(self, x, y) or nil

        break
      end

      if y >= r.y and y < r.y + r.h
         and x >= SIDE_INSET and x < self.w - SIDE_INSET
         and not r.item.quiet then
        --
        -- **A row pressed again goes there again** when it says so
        -- (`again`): a share whose folder was left for one inside it is
        -- still the chosen row, and a press on it should go back to it.
        --
        if r.item.id == self.selected and r.item.again and self.on_select then
          self.on_select(self, r.item.id)
        else
          choose(self, r.item.id)
        end

        break
      end
    end

    return true
  end

  return v
end

--------------------------------------------------------------------------
-- The drawings' layout, as widgets (`roadmap.md` 5zp, `docs/apps.html`).
--
-- Diego, 24 September 2026: "The spacing of elements in the ui is key to a
-- nice design. I see some labels in apps that have no margin or spacing and
-- too close to other elements. Make sure all widgets are spaced and have the
-- correct margin as the mockups."
--
-- **Those labels sat at pixels each application picked**, and there were
-- as many spacings as applications. So the header, the page and the cards of
-- rows are widgets here, carrying the drawings' numbers, and an application
-- says what goes in them rather than where. Every number below was measured
-- off `docs/preferences.html` or `docs/tracker2.html` rendered at one pixel
-- to one, beside a screendump.
--
ui.layout = {
  head      = 46,   -- a header, its rule the last pixel
  head_in   = 18,   -- the subject, in from the left
  head_edge = 10,   -- controls, in from either edge
  head_gap  = 4,    -- between two controls
  lights_in = 12,   -- a title bar's three, in from the right (6zj)
  page_top  = 22,   -- a page of cards: from the header to the first name
  page_side = 26,   --   and in from either side
  page_foot = 26,   --   and below the last card
  group     = 19,   -- a group's name: 12.5 at 1.55
  to_card   = 26,   -- from that name's top to its card
  between   = 20,   -- from a card to the next group's name
  card_r    = 10,   -- a card's corner
  row_pad   = 11,   -- a row: above and below what is in it
  row_in    = 14,   --   in from the card's edges, and between its parts
  row_min   = 48,   --   and never shorter
  line      = 21,   -- a row's name: 13.5 at 1.55
  note      = 17,   -- a note under it: 12 at 1.4
}

local L = ui.layout

--
-- **Segments**: two or three words in one box, one of them chosen - Text
-- Editor's `Text | Markdown` (`docs/texteditor.html`). The dropdown's box -
-- the sunken ground, the soft rule, the control's corner - divided by the
-- same rule, and the chosen one on a quiet fill in the text's colour, the
-- others dim.
--
--   ui.segments{ items = { "Text", "Markdown" }, on = 2,
--                on_change = function(self, i) end }
--
-- `on` is a field: set it and the next paint says so. A click on the one
-- already chosen changes nothing and says nothing.
--
-- `disabled` greys its words and makes it answer nothing.
--
-- `icons` puts a line icon before each word, as Backlog's kinds have them
-- (`docs/backlog.html`); `inks` colours the chosen one's icon.
--
--   ui.segments{ items = { "Bug", "Fix" }, icons = { "debug", "fix" },
--                inks = { 0xffd6453d, 0xffc77a14 } }
--
function ui.segments(spec)
  local v = ui.view(spec)
  v.control = v.control or "segments"     -- published by name (`window:controls`)
  local PAD, ICON, ICON_GAP = 11, 15, 6

  v.items = v.items or {}
  v.on = v.on or 1
  v.h = v.h > 0 and v.h or BUTTON
  v.focusable = true

  local function iconed(i) return v.icons and v.icons[i] end

  local function widths()
    local out = {}

    for i, word in ipairs(v.items) do
      out[i] = gfx.measure(tostring(word)) + 2 * PAD + (iconed(i) and ICON + ICON_GAP or 0)
    end

    return out
  end

  -- Where segment `i` is: its left edge and width, for whoever drives it.
  function v:segment(i)
    local x = 1

    for n, w in ipairs(widths()) do
      if n == i then return x, w end
      x = x + w
    end
  end

  function v:fit()
    local w = 0

    for _, one in ipairs(widths()) do w = w + one end

    self.w = w + 2
  end

  if v.w == 0 then v:fit() end

  local function choose(self, i)
    if self.disabled or i < 1 or i > #self.items or i == self.on then return end

    self.on = i

    if self.on_change then self.on_change(self, i) end
  end

  function v:draw(g)
    local ws = widths()
    local x = 1

    g:fill_round(0, 0, self.w, self.h, theme.sunken, CONTROL_R)

    for i, word in ipairs(self.items) do
      local w = ws[i]

      if i == self.on then
        g:fill_round(x, 1, w, self.h - 2,
                     theme.mix(theme.sunken, theme.text_dim, self.disabled and 60 or 180), CONTROL_R - 1)
      end

      if i > 1 then g:fill(x, 1, 1, self.h - 2, theme.line_soft) end

      local ink = self.disabled and theme.mix(theme.sunken, theme.text_dim, 550)
                  or (i == self.on) and theme.text or theme.text_dim
      local icon = iconed(i)
      local tx = x + (w - gfx.measure(tostring(word)) - (icon and ICON + ICON_GAP or 0)) // 2

      if icon then
        g:line_icon(tx, (self.h - ICON) // 2, icon,
                    (i == self.on and self.inks and self.inks[i]) or ink, ICON)
        tx = tx + ICON + ICON_GAP
      end

      g:text(tx, centred(self.h), tostring(word), ink)
      x = x + w
    end

    g:frame_round(0, 0, self.w, self.h,
                  (self.focused and self.keyed) and theme.ring or theme.line_soft,
                  CONTROL_R)
  end

  function v:key(c)
    if c == -3 then choose(self, self.on + 1) return true end
    if c == -4 then choose(self, self.on - 1) return true end

    return false
  end

  -- The segment under `x`.
  local function segment_at(x)
    local ws, at = widths(), 1

    for i, w in ipairs(ws) do
      if x < at + w or i == #ws then return i end
      at = at + w
    end

    return nil
  end

  -- Chosen on the release over the segment it was pressed on, as a button.
  function v:mouse(action, x, y)
    if action == "press" then
      self.holding = segment_at(x)
    elseif action == "release" and self.holding then
      local held = self.holding

      self.holding = nil

      if y and y >= 0 and y < self.h and x >= 0 and x < self.w and segment_at(x) == held then
        choose(self, held)
      end
    end

    return true
  end

  return v
end

--
-- **Picks**: a few choices as cards side by side, each its name above a
-- line saying what it is, the chosen one ringed in the accent - Chat's Add
-- Network (`docs/irc.html`: Libera.Chat, OFTC, a server found on this
-- network, Other), and the same in Xavier's, Disk Benchmark's and Mail's
-- drawings. They wrap onto another row when the width runs out; `fit`
-- says how tall that made them.
--
--   ui.picks{ x = 18, y = 60, w = 430, on = 1,
--             items = { { text = "Libera.Chat", note = "irc.libera.chat" }, ... },
--             on_change = function(self, i) end }
--
-- `on` is a field, as a segment's is; nought is none chosen.
--
-- Items with an `icon` are tiles instead: one row, all of one width, each
-- its icon over its name - Mail's Add Account. `v:middle(i)` is the middle
-- of one.
--
function ui.picks(spec)
  local v = ui.view(spec)
  v.control = v.control or "picks"        -- published by name (`window:controls`)

  local GAP, TALL, LEAST, PAD = 8, 50, 128, 12

  v.items = v.items or {}

  local tiles = v.items[1] ~= nil and v.items[1].icon ~= nil

  if tiles then TALL = 60 end
  v.on = v.on or 0
  v.focusable = true

  local function spans(self)
    local out, x, y = {}, 0, 0

    if tiles then
      local w = (self.w - (#self.items - 1) * GAP) // #self.items

      for i = 1, #self.items do out[i] = { x = (i - 1) * (w + GAP), y = 0, w = w } end

      return out, TALL
    end

    for i, it in ipairs(self.items) do
      local w = math.max(LEAST, math.max(gfx.measure(tostring(it.text or ""), "label"),
                                         gfx.measure(tostring(it.note or ""), "ui")) + 2 * PAD + 2)

      if x > 0 and x + w > self.w then x, y = 0, y + TALL + GAP end

      out[i] = { x = x, y = y, w = w }
      x = x + w + GAP
    end

    return out, (#self.items > 0) and (y + TALL) or 0
  end

  function v:fit()
    local _, h = spans(self)

    self.h = h + 3
  end

  v:fit()

  function v:middle(i)
    local sp = spans(self)[i]

    return sp.x + sp.w // 2, sp.y + TALL // 2
  end

  local function choose(self, i)
    if i < 1 or i > #self.items or i == self.on then return end

    self.on = i
    if self.on_change then self.on_change(self, i) end
  end

  function v:draw(g)
    local list = spans(self)

    for i, sp in ipairs(list) do
      local it, on = self.items[i], i == self.on
      local x, y = sp.x + 1, sp.y + 1

      g:fill_round(x, y, sp.w - 2, TALL, theme.window, theme.radius.card - 1)

      if on then
        g:frame_round(x - 1, y - 1, sp.w, TALL + 2, theme.mix(theme.window, theme.accent, 90), theme.radius.card)
      end

      g:frame_round(x, y, sp.w - 2, TALL,
                    on and theme.accent
                    or ((self.focused and self.keyed and i == math.max(1, self.on)) and theme.ring
                        or theme.line_soft), theme.radius.card - 1)

      if tiles then
        local words = ui.fitted(tostring(it.text or ""), sp.w - 8, "ui")

        g:line_icon(x + (sp.w - 2 - 19) // 2, y + 11, it.icon, on and theme.accent or theme.text_dim, 19)
        g:text(x + (sp.w - 2 - gfx.measure(words, "ui")) // 2, y + 36, words, theme.text, nil, "ui")
      else
        local lh = gfx.height("label")
        local top = y + (TALL - lh - 2 - gfx.height("ui")) // 2

        g:text(x + PAD, top, ui.fitted(tostring(it.text or ""), sp.w - 2 * PAD, "label"),
               theme.text, nil, "label")
        g:text(x + PAD, top + lh + 2, ui.fitted(tostring(it.note or ""), sp.w - 2 * PAD, "ui"),
               theme.text_dim, nil, "ui")
      end
    end
  end

  function v:key(c)
    if c == -3 then choose(self, math.max(1, self.on) + (self.on == 0 and 0 or 1)) return true end
    if c == -4 then choose(self, self.on - 1) return true end

    return false
  end

  function v:mouse(action, x, y)
    return ui.click(self, action, x, y, function(px, py)
      for i, sp in ipairs(spans(self)) do
        if px >= sp.x and px < sp.x + sp.w and py >= sp.y and py < sp.y + TALL + 2 then
          return i, function() choose(self, i) end
        end
      end
    end)
  end

  return v
end

--
-- **A tool**: a line icon at 15 with its word under it, in a row of them -
-- Kosmos Write's tools (`pixelkit.lua`'s `pk.tool`, at the same measures),
-- for a window built of the kit's widgets: the IDE's (`docs/ide-layout.html`,
-- 7 October). 48 high and as wide as its word wants, at least 52. `on`
-- raises it and puts the icon in the accent, as a tool whose panel is open;
-- `go` puts the icon in the accent alone, as Run.
--
ui.TOOL_H = 48

function ui.tool(spec)
  local v = ui.view(spec)
  local function small()
    return ui.sized("ui", math.max(9, (theme.fonts.ui and theme.fonts.ui.px or 13) - 2))
  end

  function v:fit()
    self.w = math.max(52, gfx.measure(tostring(self.text or ""), small()) + 16)
    self.h = ui.TOOL_H
  end

  v:fit()
  v.focusable = not v.disabled

  function v:draw(g)
    local face = small()

    if (self.on or self.pressed) and not self.disabled then
      g:fill_round(0, 0, self.w, self.h, theme.raised or theme.line_soft, theme.radius.card)
    end

    if self.focused and self.keyed then
      g:frame_round(0, 0, self.w, self.h, theme.ring, theme.radius.card)
    end

    local ink = self.disabled and theme.line
                or ((self.on or self.go) and theme.accent or theme.text)

    g:line_icon((self.w - 15) // 2, 8, self.icon or "more", ink)

    local word = tostring(self.text or "")

    g:text((self.w - gfx.measure(word, face)) // 2, 8 + 15 + 6, word,
           self.disabled and theme.line or theme.text_dim, nil, face)
  end

  function v:key(c)
    if self.disabled then return false end

    if c == 10 or c == 13 or c == 32 then
      if self.on_click then self.on_click(self) end
      return true
    end

    return false
  end

  function v:mouse(action, x, y)
    local inside = x >= 0 and x < self.w and y >= 0 and y < self.h

    if self.disabled then return true end

    if action == "press" then
      self.pressed = true
    elseif action == "move" then
      self.pressed = inside
    elseif action == "release" then
      local fire = self.pressed and inside

      self.pressed = false
      if fire and self.on_click then self.on_click(self) end
    end

    return true
  end

  return v
end

--
-- **An icon button**: 26 square, no border, a line icon at 15 in the dim
-- colour - `tracker2.html`'s `.ico`. Pressed, a quiet fill under it.
--
function ui.iconbutton(spec)
  local v = ui.view(spec)

  -- Published as a button by its icon's name, or the name given it; and a
  -- `menu` - a list, or a function called when asked, as a menubar's - is
  -- what it opens, published as `menu/<name>/<item>` (`window:controls`).
  v.control = v.control or "button"

  v.w = v.w > 0 and v.w or 26
  v.h = v.h > 0 and v.h or 26
  v.focusable = not v.disabled

  --
  -- `glyph`: the icon's size, 15 unless said - quick settings' buttons are
  -- 34 square with a 19 in them. `ground`: a quiet fill always under it,
  -- rounded as a control is, the pressed one a shade darker
  -- (`docs/quicksettings.html`'s `.top button`).
  --
  function v:draw(g)
    local glyph = self.glyph or 15
    local r = self.ground and theme.radius.control or 6

    if self.ground then
      g:fill_round(0, 0, self.w, self.h,
                   self.pressed and not self.disabled and theme.lift(self.ground, -14)
                   or self.ground, r)
    elseif self.pressed and not self.disabled then
      g:fill_round(0, 0, self.w, self.h, theme.line_soft, r)
    end

    if self.focused and self.keyed then
      g:frame_round(0, 0, self.w, self.h, theme.ring, r)
    end

    -- `disabled`, as a button's: shown, so a person can see it will be
    -- there, and fainter, and answering nothing - the IDE's Debug.
    -- `ink`: its own colour, for a header drawn dark whatever the look.
    -- `busy`: what it does is under way - Refresh while it fetches - and a
    -- spinner turns where its icon was (`gc:spinner`).
    if self.busy then
      g:spinner(self.w / 2, self.h / 2, glyph / 2 - 1, self.ink or theme.text_dim)
      return
    end

    g:line_icon((self.w - glyph) // 2, (self.h - glyph) // 2, self.icon or "more",
                self.disabled and theme.line
                or (self.pressed and theme.text or self.ink or theme.text_dim), glyph)
  end

  function v:key(c)
    if self.disabled then return false end

    if c == 10 or c == 13 or c == 32 then
      if self.on_click then self.on_click(self) end
      return true
    end

    return false
  end

  function v:mouse(action, x, y)
    local inside = x >= 0 and x < self.w and y >= 0 and y < self.h

    if action == "press" then
      self.pressed = true
    elseif action == "move" then
      self.pressed = inside
    elseif action == "release" then
      local fire = self.pressed and inside

      self.pressed = false
      if fire and self.on_click then self.on_click(self) end
    end

    return true
  end

  return v
end

--
-- **The three dots** (`hig.md` 4): the icon button last in a header,
-- opening the application's menu under it. `items` is a function, called
-- each time it opens, so a tick or a dimmed row says the state of that
-- moment; it is published as `menu/more/<item>` (`window:controls`).
--
function ui.dots(items)
  local b = ui.iconbutton{ icon = "more", name = "more" }

  -- Published with the kit's Edit rows in it, as it opens (`with_edit_items`).
  b.menu = function()
    local _, _, win = b:in_window()

    return win and win:with_edit_items(items()) or items()
  end

  -- Its window by walking up (`view:in_window`): in a header it is the
  -- header's child, and only a window's own children are handed `window`.
  -- Clicked, it did nothing in the twelve windows of 0.12.233, whose suite
  -- pressed its rows by name and never the dots (`testing.md` 18.1140).
  b.on_click = function(self)
    local _, _, win = self:in_window()

    if win then win:open_app_menu(self, items()) end
  end

  return b
end

--
-- **The footer every menu without Help or Settings has** (`hig.md` 4.2):
-- Shortcuts, at the right, opening the Shortcuts window.
--
function ui.shortcuts_foot()
  return { foot = "right", text = "Shortcuts", line = "keyboard",
           on_choose = function()
             fs.send("/Running/wm", { type = "launch", program = "shortcuts", wait = false })
           end }
end

--------------------------------------------------------------------------
-- Tabs.
--
--   ui.tabs{ x =, y =, w =, items = { { text = "a.lua", close = true,
--                                       changed = true }, ... },
--            on = 1, on_choose = function(self, i, item) end,
--            on_close = function(self, i, item) end }
--
-- A strip of names, one of them chosen: the IDE's files, its Project and
-- Outline, its Output and Problems (`docs/kosmos-ide.html`). Arrived with
-- the IDE (`roadmap.md` 6n, step 2), the first window with three of them.
--
-- As the drawing has it: 32 tall with a rule along the bottom, each tab its
-- words with a rule after it, the chosen one on the panel's colour with the
-- accent two pixels deep along its foot. A tab may carry a dot for a file
-- not saved (`changed`), a count in the error colour (`count`), and a
-- cross that closes it (`close`) - pressed on the cross, it asks
-- `on_close`; anywhere else, `on_choose`.
--
-- **The items are the caller's table, read at every draw**, so a tab's dot
-- appearing is a field set, not a message sent: the IDE marks a file
-- changed and the next repaint shows it.
--------------------------------------------------------------------------

local TAB_H = 32
local HEADER_TAB_TOP = 8         -- a tab in a header row hangs this far down
local TAB_PAD = 12
local TAB_DOT = 7

function ui.tabs(spec)
  spec.follow = spec.follow or { "left", "right", "top" }

  local v = ui.view(spec)
  v.control = v.control or "tabs"     -- published by name (`window:controls`)

  v.h = v.h > 0 and v.h or TAB_H
  v.items = v.items or {}
  v.on = v.on or 1

  -- Each tab's extent, worked out by the last draw and read by the mouse.
  local placed = {}

  --
  -- **For Remote Terminal's sessions** (`docs/sshclient.html`, 3 December
  -- 2026): `light` on an item, "live" or "off", a dot of its state before its
  -- words; `plus = true` on the strip, a "+" after the last tab that calls
  -- `on_plus(self)`; and the strip's own colours, for one drawn on a
  -- terminal's dark ground - `ground`, `on_ground` (the chosen tab, no
  -- accent under it when it is given), `ink`, `ink_on` and `rule`.
  --
  local PLUS_W = 38

  --
  -- **In the header row** (`in_header`; `hig.md` 3.6, decision 3): a
  -- window's documents as tabs in place of its subject, Chrome's way, so
  -- they cost no row. The strip has no ground of its own - the header's
  -- shows through - and hangs from the header's top margin to its foot,
  -- the chosen tab open to the content below; the header gives it the
  -- room between the left controls and the right ones (`fill`). The band
  -- after the last tab still moves the window (`moves_window`).
  --
  if v.in_header then
    v.fill, v.hang = true, true
    v.h = L.head - HEADER_TAB_TOP

    function v:moves_window(x)
      local p = placed[#placed]
      local last = self.plus_x and (self.plus_x + PLUS_W) or (p and p.x + p.w) or 0

      return x >= last
    end
  end

  local function width(item)
    local w = TAB_PAD + gfx.measure(tostring(item.text or ""), "ui") + TAB_PAD

    if item.light then w = w + TAB_DOT + 8 end

    if item.changed then w = w + TAB_DOT + 6 end
    if item.count then w = w + gfx.measure(tostring(item.count), "ui") + 18 end
    if item.close then w = w + 14 end

    return w
  end

  function v:draw(g)
    local ground = self.ground or (self.flat and theme.raised) or shade("window")
    local ty = (self.h - 1 - gfx.height("ui")) // 2
    local rule = self.rule or theme.line_soft
    local ink, ink_on = self.ink or theme.text_dim, self.ink_on or theme.text

    if not self.in_header then g:fill(0, 0, self.w, self.h, ground) end
    g:fill(0, self.h - 1, self.w, 1, rule)

    placed = {}

    local x = 0

    for i, item in ipairs(self.items) do
      local w = width(item)
      local on = (i == self.on)

      -- `flat`, a sheet's own tabs: no fills and no walls, only the accent
      -- under the chosen one.
      if on and self.flat then
        g:fill(x, self.h - 2, w, 2, theme.accent)
      elseif on and self.in_header then
        g:fill_round(x, 0, w, self.h, self.on_ground or theme.sunken, 7)
        g:fill(x, self.h - 7, w, 7, self.on_ground or theme.sunken)
        if not self.on_ground then g:fill(x, self.h - 3, w, 2, theme.accent) end
      elseif on then
        g:fill(x, 0, w, self.h - 1, self.on_ground or theme.sunken)
        if not self.on_ground then g:fill(x, self.h - 3, w, 2, theme.accent) end
      end

      local tx = x + TAB_PAD
      local fg = on and ink_on or ink

      if item.light then
        g:fill_round(tx, (self.h - 1 - TAB_DOT) // 2, TAB_DOT, TAB_DOT,
                     item.light == "live" and theme.good or theme.track, TAB_DOT // 2)
        tx = tx + TAB_DOT + 8
      end

      g:text(tx, ty, tostring(item.text or ""), fg, nil, "ui")
      tx = tx + gfx.measure(tostring(item.text or ""), "ui")

      if item.changed then
        g:fill_round(tx + 6, (self.h - 1 - TAB_DOT) // 2, TAB_DOT, TAB_DOT,
                     theme.text_dim, 3)
        tx = tx + 6 + TAB_DOT
      end

      if item.count then
        local n = tostring(item.count)
        local cw = gfx.measure(n, "ui") + 12
        local colours = ui.code_colours()

        g:fill_round(tx + 6, (self.h - 1 - 18) // 2, cw, 18,
                     colours.error_ground, 18 // 2)
        g:text(tx + 12, ty, n, colours.error, nil, "ui")
        tx = tx + 6 + cw
      end

      local cross

      if item.close then
        cross = tx + 4
        local cy = (self.h - 1) // 2

        -- A small cross, two diagonals of fills: faint, as the drawing's.
        for d = -3, 3 do
          g:fill(cross + 4 + d, cy + d, 1, 1, ink)
          g:fill(cross + 4 + d, cy - d, 1, 1, ink)
        end
      end

      if not self.flat then g:fill(x + w - 1, 0, 1, self.h - 1, rule) end
      placed[i] = { x = x, w = w, cross = cross }
      x = x + w
    end

    -- The "+", a tab of its own after the last: a cross of two strokes.
    self.plus_x = nil

    if self.plus then
      local cx, cy = x + PLUS_W // 2, (self.h - 1) // 2

      g:fill(cx - 5, cy, 11, 1, ink)
      g:fill(cx, cy - 5, 1, 11, ink)
      g:fill(x + PLUS_W - 1, 0, 1, self.h - 1, rule)
      self.plus_x = x
    end
  end

  function v:mouse(action, x, y)
    -- A tab's cross closes on the release over the same cross.
    if action == "release" and self.closing then
      local i = self.closing
      local p = placed[i]

      self.closing = nil

      if p and p.cross and x >= p.cross - 2 and x < p.cross + 12 and y >= 0 and y < self.h then
        if self.on_close then self.on_close(self, i, self.items[i]) end
      end

      return true
    end

    if action ~= "press" then return true end

    if self.plus_x and x >= self.plus_x and x < self.plus_x + PLUS_W then
      if self.on_plus then self.on_plus(self) end
      return true
    end

    for i, p in ipairs(placed) do
      if x >= p.x and x < p.x + p.w then
        local item = self.items[i]

        if p.cross and x >= p.cross - 2 and x < p.cross + 12 then
          self.closing = i
        else
          -- Choosing a tab is on the press, as in every browser.
          self.on = i
          if self.on_choose then self.on_choose(self, i, item) end
        end

        return true
      end
    end

    return true
  end

  -- Where each tab is, for whoever drives a window from outside.
  function v:places()
    local out = {}

    for i, p in ipairs(placed) do
      out[i] = { x = self.x + p.x + p.w // 2, y = self.y + self.h // 2,
                 cross = p.cross and (self.x + p.cross + 4) or nil }
    end

    return out
  end

  return v
end

--
-- **A sheet**: a panel over the window, the window dimmed behind it, which
-- takes every press until it is put away (`docs/shortcuts.html`'s "Add a
-- shortcut").
--
--   local s = ui.sheet{ title = "Add a shortcut", w = 400, h = 300,
--                       on_close = function() ... end }
--   s:put(ui.button{ x = 16, y = 240, text = "Cancel" })   -- the panel's own
--   win:add(s)  ...  s:close()
--
-- The panel's place is the middle of the window, worked out when it is
-- drawn, so a window resized under it keeps it there. A press on the dim
-- part does nothing - a sheet is put away by what is on it - and Escape is
-- the window's to give it, as `on_key` gives any key (`close`).
--
-- Mail draws one of its own: it is a window that draws its own pixels
-- (`pixelkit`), where a view cannot go, so this is the sheet of every window
-- built of views.
--
-- **Rows and a foot, as the drawings have them** (`docs/irc.html`'s Add
-- Network, `docs/sshclient.html`'s New Host; 3 December 2026): `sub`, a dim
-- line under the title; `s:top(y)`, where the rows begin; `s:row(label,
-- control, note)`, a row with a rule above it - its label at the left in
-- the label face, a dim `note` under it, and the control (or a list of
-- them, laid right to left) against the right; and `s:foot(buttons)`, the
-- band at the bottom with its rule and its buttons at the right, each
-- `{ words, on_click, go }`, which also says how tall the panel is.
--
--   local s = ui.sheet{ title = "Add Network", sub = "Choose one...", w = 470 }
--   s:top(52)
--   local name = s:row("Name", ui.field{ w = 200, name = "Name" })
--   s:row("Nickname", ui.field{ w = 200 }, "Tried next if it is taken: dan_")
--   s:foot{ { "Connect", connect, true }, { "Cancel", cancel } }
--
function ui.sheet(spec)
  spec.follow = spec.follow or { "left", "right", "top", "bottom" }

  local v = ui.view{ x = 0, y = 0, w = 1, h = 1, follow = spec.follow }
  local panel = ui.view{ x = 0, y = 0, w = spec.w or 400, h = spec.h or 260 }

  v.title, v.sub, v.on_close, v.panel = spec.title, spec.sub, spec.on_close, panel
  -- The only view with the keyboard (`view:focusables`), unless it leaves it
  -- with the window under it: Quick Look, whose arrows move through the folder.
  v.modal = not spec.leaves_keys
  v:add(panel)

  -- Escape is Cancel on a sheet, so its fields leave the key to the window.
  function v:put(child)
    child.on_sheet = true
    return panel:add(child)
  end

  local SIDE, LEAST, FOOT = 18, 44, 56
  local INSET = 14                -- a row inside a group, from the card's edge
  local rules, foot_y = {}, nil   -- each { y =, x =, w =, page = }
  local cards, boxes = {}, {}     -- a group's card; a sunken box: { x, y, w, h, page }
  -- Where the title and the dim line under it end, at the faces in use.
  local function head_end()
    return 16 + gfx.height("label") + (v.sub and 4 + gfx.height("ui") or 0) + 10
  end

  local next_y = math.max(52, head_end())
  local group = nil               -- the group rows are going into: { y =, first = }
  local page, page_top, shown = nil, nil, 1
  local page_end = {}

  v.icon, v.warn = spec.icon, spec.warn

  -- Rows begin at `y`, and never over the title or its dim line.
  function v:top(y) next_y = math.max(y, head_end()) end

  -- A child of the panel, on the page being built (`v:tabs`).
  local function add(child)
    child.sheet_page, child.on_sheet = page, true
    if page and page ~= shown then child.hidden = true end
    return panel:add(child)
  end

  local function on_page(it) return it.page == nil or it.page == shown end

  local function end_group()
    if not group then return end

    cards[#cards + 1] = { x = SIDE, y = group.y, w = panel.w - 2 * SIDE, h = next_y - group.y,
                          page = page }
    group = nil
  end

  --
  -- **Groups, as the drawings have them** (`docs/sshclient.html`'s host
  -- settings): `s:group(label)` begins a card - its `label` above it in the
  -- label face, or none - and the rows after it go inside, inset from its
  -- edge, with a rule between them and none above the first. The card ends
  -- at the next group, a page, or the foot.
  --
  function v:group(label)
    end_group()

    if label then
      next_y = next_y + 12
      add(ui.label{ x = SIDE + 3, y = next_y, w = panel.w - 2 * SIDE, h = gfx.height("label"),
                    text = label, role = "label" })
      next_y = next_y + gfx.height("label") + 7
    else
      next_y = next_y + 8
    end

    group = { y = next_y, first = true }
  end

  -- The card closed, for what follows it to stand under it.
  function v:group_end()
    end_group()
    next_y = next_y + 12
  end

  function v:row(label, control, note)
    local list = (type(control) == "table" and control[1]) and control or { control }
    local tall = 0
    local inset = group and INSET or 0

    for _, c in ipairs(list) do tall = math.max(tall, c.h) end

    local h = math.max(LEAST, tall + 18, note and (gfx.height("label") + gfx.height("ui") + 18) or 0)
    local x = panel.w - SIDE - inset

    if group then
      if not group.first then
        rules[#rules + 1] = { y = next_y, x = SIDE + 1, w = panel.w - 2 * SIDE - 2, page = page }
      end
      group.first = false
    else
      rules[#rules + 1] = { y = next_y, x = 1, w = panel.w - 2, page = page }
    end

    for i = #list, 1, -1 do
      local c = list[i]

      x = x - c.w
      c.x, c.y = x, next_y + (h - c.h) // 2
      add(c)
      x = x - 8
    end

    local lh = gfx.height("label")
    local words_h = note and (lh + 2 + gfx.height("ui")) or lh
    local ly = next_y + (h - words_h) // 2
    local lx = SIDE + inset

    v.labels = v.labels or {}
    v.labels[label] = add(ui.label{ x = lx, y = ly, w = x - lx, h = lh, text = label,
                                    role = "label" })

    if note then
      v.notes = v.notes or {}

      local n = ui.label{ x = lx, y = ly + lh + 2, w = x - lx, h = gfx.height("ui"),
                          text = note, role = "ui", color = "text_dim" }

      add(n)
      v.notes[label] = n
    end

    next_y = next_y + h
    return control
  end

  -- **Running words**, dim and wrapped to the panel: what a sheet explains.
  function v:text(words, colour)
    local y = next_y + 4

    for _, line in ipairs(ui.wrapped(words, panel.w - 2 * SIDE, "ui")) do
      add(ui.label{ x = SIDE, y = y, w = panel.w - 2 * SIDE, h = gfx.height("ui"), text = line,
                    color = colour or "text_dim", role = "ui" })
      y = y + gfx.height("ui") + 3
    end

    next_y = y + 10
  end

  --
  -- **A sunken box with a small label over a long value** - a server key's
  -- fingerprint - the value in the monospace face and broken wherever it has
  -- to be; `struck` draws it dim and crossed out, a key no longer believed.
  --
  function v:box(label, value, struck)
    local mono = ui.sized("mono", 15)
    local room = panel.w - 2 * SIDE - 24
    local lines, line = {}, ""

    for ch in tostring(value or ""):gmatch(utf8.charpattern) do
      if line ~= "" and gfx.measure(line .. ch, mono) > room then
        lines[#lines + 1] = line
        line = ""
      end
      line = line .. ch
    end
    if line ~= "" then lines[#lines + 1] = line end

    local small = ui.type("small")
    local y = next_y + 9

    add(ui.label{ x = SIDE + 12, y = y, w = room, h = gfx.height(small), text = label,
                  color = "text_dim", role = small })
    y = y + gfx.height(small) + 2

    for _, l in ipairs(lines) do
      local it = add(ui.label{ x = SIDE + 12, y = y, w = room, h = gfx.height(mono), text = l,
                               role = mono, color = struck and "text_dim" or "text" })

      if struck then it.struck = true end
      y = y + gfx.height(mono) + 1
    end

    boxes[#boxes + 1] = { x = SIDE, y = next_y, w = panel.w - 2 * SIDE, h = y + 8 - next_y,
                          page = page, struck = struck }
    next_y = y + 8 + 12
  end

  -- **A control on a line of its own**, the panel's width: a password, a box
  -- to tick. Its height and 12 under it.
  function v:line(control)
    control.x, control.y = SIDE, next_y
    if control.stretch ~= false and control.control == "field" then
      control.w = panel.w - 2 * SIDE
    end
    add(control)
    next_y = next_y + control.h + 12
    return control
  end

  --
  -- **Tabs inside the sheet** (the drawing's "Connection | Terminal"): a
  -- flat strip, and a page for each, every page starting where the strip
  -- ends. What is put after `s:page(n)` belongs to that page and is shown
  -- only with it; the foot sits under the tallest.
  --
  function v:tabs(items, name)
    local list = {}

    for _, words in ipairs(items) do list[#list + 1] = { text = words } end

    local strip = ui.tabs{ x = SIDE, y = next_y, w = panel.w - 2 * SIDE, items = list,
                           on = 1, flat = true, name = name, follow = {} }

    strip.on_choose = function(_, i) v:show_page(i) end
    strip.on_change = strip.on_choose
    panel:add(strip)
    v.strip = strip
    next_y = next_y + strip.h + 4
    page_top, page = next_y, 1
  end

  function v:page(n)
    end_group()
    page_end[page or 1] = math.max(page_end[page or 1] or 0, next_y)
    page, next_y = n, page_end[n] or page_top or next_y
  end

  function v:show_page(n)
    shown = n
    if v.strip then v.strip.on = n end

    for _, c in ipairs(panel.children or {}) do
      if c.sheet_page then c.hidden = c.sheet_page ~= n end
    end

    if v.window then v.window.dirty = true end
  end

  function v:foot(buttons)
    end_group()
    if page then page_end[page] = math.max(page_end[page] or 0, next_y) end

    local most = next_y

    for _, y in pairs(page_end) do most = math.max(most, y) end
    if #cards > 0 then most = most + 14 end

    page = nil
    v.buttons = {}                -- by its words, for one to be greyed
    foot_y = most
    panel.h = foot_y + FOOT

    local x = panel.w - SIDE

    --
    -- A button marked `left` - Delete Host... - goes against the left edge,
    -- the rest from the right; `stop` draws one in the colour of a thing
    -- that cannot be undone.
    --
    for _, b in ipairs(buttons) do
      local button = ui.button{ x = 0, y = 0, text = b[1], go = b[3], stop = b.stop }

      button:fit()
      if b.left then
        button.x = SIDE
      else
        x = x - button.w
        button.x = x
        x = x - 8
      end
      button.y = foot_y + (FOOT - button.h) // 2
      button.on_click = b[2]
      panel:add(button)
      v.buttons[b[1]] = button
    end
  end

  -- What went wrong, said beside the foot's buttons and wrapped; "" clears it.
  function v:trouble(text)
    v.error_text = text ~= "" and text or nil
    if text ~= "" then print("ui: the sheet says: " .. text) end
    if v.window then v.window.dirty = true end
  end

  local function draw_trouble(g)
    local small, left, right = ui.type("small"), SIDE, panel.w - SIDE

    for _, b in pairs(v.buttons or {}) do
      if b.x == SIDE then left = b.x + b.w + 8 else right = math.min(right, b.x) end
    end

    local lines = ui.wrapped(v.error_text, right - left - 8, small)
    local lh = gfx.height(small) + 1
    local y = panel.h - FOOT // 2 - #lines * lh // 2

    for _, line in ipairs(lines) do
      g:text(left, y, line, theme.bad, nil, small)
      y = y + lh
    end
  end

  -- Fills the window it is in, and centres the panel, every time it draws.
  local function place(self)
    local win = self.window

    if win then
      self.w, self.h = win.w, win.h
    end

    panel.x = (self.w - panel.w) // 2
    -- `tall` is the height it is placed by, for a sheet whose height changes
    -- as a choice in it does and whose top stays where it is.
    panel.y = math.max(L.head, (self.h - (spec.tall or panel.h)) * 2 // 5)
  end

  function v:draw(g)
    place(self)

    g:wash(0, 0, self.w, self.h, 0x73050810)
  end

  -- Placed the moment it is added (`window:add`): Quick Look's panel was
  -- painted empty, its contents laid out while it still sat at 0,0, until
  -- something else made the window paint again (11 October 2026).
  function v:on_added()
    place(self)
  end

  function panel:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.line, theme.radius.window)
    g:fill_round(1, 1, self.w - 2, self.h - 2, theme.raised, theme.radius.window - 1)

    if v.title then
      local tx = 18
      local ink = v.warn and theme.bad or theme.text

      if v.icon then
        local title_h = gfx.height("label")

        g:line_icon(18, 16 + (title_h - 19) // 2, v.icon,
                    v.warn and theme.bad or theme.accent, 19)
        tx = 18 + 19 + 10
      end

      g:text(tx, 16, tostring(v.title), ink, nil, "label")
    end

    if v.sub then
      g:text(18, 16 + gfx.height("label") + 4, tostring(v.sub), theme.text_dim, nil, "ui")
    end

    for _, c in ipairs(cards) do
      if on_page(c) then g:frame_round(c.x, c.y, c.w, c.h, theme.line_soft, theme.radius.card) end
    end

    for _, b in ipairs(boxes) do
      if on_page(b) then g:fill_round(b.x, b.y, b.w, b.h, theme.window, theme.radius.card) end
    end

    for _, r in ipairs(rules) do
      if on_page(r) then g:fill(r.x, r.y, r.w, 1, theme.line_soft) end
    end

    if foot_y then
      g:fill_round(1, foot_y, self.w - 2, self.h - foot_y - 1, theme.window, theme.radius.window - 1)
      g:fill(1, foot_y, self.w - 2, 12, theme.window)
      g:fill(1, foot_y, self.w - 2, 1, theme.line_soft)
    end

    if v.error_text then draw_trouble(g) end
  end

  function panel:mouse() return true end
  function v:mouse() return true end

  -- The window is still moved by its title bar, which the sheet lies over.
  function v:moves_window(_, y) return y < L.head end

  function v:close()
    local win = self.window

    if win then win:remove(self) end
    if self.on_close then self.on_close(self) end
  end

  return v
end

--
-- **A header**: 46 with its rule, the subject in the title's face 18 in,
-- what the window is looking at beside it in the dim `ui` face, and the
-- controls - `left` before the subject, `after` following it, `right`
-- against the far edge - 10 in from the edges and 4 apart, each centred in
-- the band.
--
-- `after` is the IDE's button bar (`docs/kosmos-ide.html`): the verbs right
-- after what the window is looking at. `sub_room` is how much of the band
-- those words may have, so the bar stays where it is as they change - a
-- longer path is cut rather than pushing every button along.
--
--   ui.header{ x = 0, y = 0, w = W, title = "Processes",
--              sub = "21 processes . 28 threads",
--              right = { ui.button{ text = "End" }, ui.iconbutton{} } }
--
-- `title` and `sub` are fields; set them and the next paint says them.
-- Placed from its own width every time it is drawn, so a window that is
-- resized keeps its controls in the corner without a `follow` of their own.
--
--
-- **Between two groups of tools in a header** (`hig.md` 3.2): a one-pixel
-- rule with room either side, which with the gap round it is the drawings'
-- 12. Put in `right` between the groups; it goes when a group beside it
-- folds away.
--
function ui.tool_gap()
  local v = ui.view{ w = 5, h = 20 }

  v.tool_gap = true

  function v:draw(g)
    g:fill(2, 0, 1, self.h, theme.line_soft)
  end

  return v
end

function ui.header(spec)
  --
  -- **The default `follow` goes in before the view is made**, because
  -- `ui.view` fills in its own and turns the list into flags as it builds -
  -- so a default set afterwards was never read, and a header stayed the
  -- width it opened at when its window was tiled narrower, with its last
  -- button off the edge.
  --
  spec.follow = spec.follow or { "left", "right", "top" }

  local v = ui.view(spec)

  v.h = L.head
  v.left = v.left or {}
  v.after = v.after or {}
  v.right = v.right or {}

  for _, c in ipairs(v.left) do v:add(c) end
  for _, c in ipairs(v.after) do v:add(c) end
  for _, c in ipairs(v.right) do v:add(c) end

  local function centre(c) return (L.head - 1 - c.h) // 2 end

  --
  -- `edge` is `{ left, right }` where a drawing's header has insets of its
  -- own - Tracker's pane is 6 and 8 (`docs/tracker2.html`) - and a control's
  -- `space` is room before it beyond the gap, for the drawing's place
  -- button, which stands 6 clear of the arrows.
  --
  local edge_l = v.edge and v.edge[1] or L.head_edge
  local edge_r = v.edge and v.edge[2] or L.head_edge

  --
  -- **A header that is its window's title bar** (`title_bar`, `roadmap.md`
  -- 6zj): in a look with no title bars, its empty band is what moves the
  -- window (`moves_window`) and its right end holds the three - which the
  -- window manager draws, told where by `window:place_lights`. In a look
  -- with them, it is a header like any other.
  --
  if v.title_bar then v.moves_window = true end

  function v:measure()
    local x = edge_l
    local _, _, win = self:in_window()

    -- A hidden control takes no room on either side: Tracker's place
    -- button and its search field share one slot, one of them hidden.
    for _, c in ipairs(self.left) do
      if not c.hidden then
        x = x + (c.space or 0)
        c.x, c.y = x, centre(c)
        x = x + c.w + L.head_gap
      end
    end

    self.title_x = (#self.left > 0) and (x + L.head_edge - L.head_gap)
                   or L.head_in

    local r = self.w - edge_r

    --
    -- The three at the right end, 12 in from it and 10 after the last
    -- control, as `docs/nochrome.html` draws them; the controls move left
    -- to make the room.
    --
    if self.title_bar and win and win.headed and win.lights then
      local lx = self.w - L.lights_in - win.lights.w

      win:place_lights(self, lx, (L.head - 1 - win.lights.h) // 2)
      r = lx - L.head_edge
    end

    --
    -- **Tools that fold into the dots** (`hig.md` 3.3): when the subject
    -- and the tools do not both fit, the controls with the highest `fold`
    -- are left out together, then the next, until they do. Every one of them is in the
    -- dots' menu already, so nothing becomes unreachable; and they come back
    -- as the window widens, because this runs at every paint.
    --
    local function shown(c) return not c.hidden and not c.folded end

    local function visible()
      local out = {}

      for _, c in ipairs(self.right) do
        if shown(c) then
          -- A group's gap with nothing on one side of it is no gap.
          if not (c.tool_gap and (#out == 0 or out[#out].tool_gap)) then
            out[#out + 1] = c
          end
        end
      end

      while #out > 0 and out[#out].tool_gap do out[#out] = nil end

      return out
    end

    local function width(list)
      local n = 0

      for _, c in ipairs(list) do n = n + c.w + L.head_gap end

      return n
    end

    for _, c in ipairs(self.right) do
      c.folded = nil
      if c.least then c.w = c.least end
    end

    local title = tostring(self.title or "")
    local need_left = self.title_x + (title ~= "" and gfx.measure(title, "title") + 8 or 0)
                      + 40

    while width(visible()) > r - need_left do
      local worst = nil

      for _, c in ipairs(self.right) do
        if c.fold and shown(c) and (not worst or c.fold > worst.fold) then worst = c end
      end

      if not worst then break end

      local group = worst.fold

      for _, c in ipairs(self.right) do
        if c.fold == group then c.folded = true end
      end
    end

    -- A control with `least` and `most` widens into the room that is left.
    for _, c in ipairs(self.right) do
      if c.least and shown(c) then
        c.w = math.max(c.least, math.min(c.most, c.least + r - need_left - width(visible())))
      end
    end

    for _, c in ipairs(self.right) do
      if not shown(c) then c.x = -1000 end
    end

    local list = visible()

    for _, c in ipairs(self.right) do
      if c.tool_gap then c.x = -1000 end
    end

    for i = #list, 1, -1 do
      local c = list[i]

      r = r - c.w
      c.x, c.y = r, centre(c)
      r = r - L.head_gap
    end

    self.room = r - L.head_edge

    local right_room = self.room

    --
    -- After the subject and its words, or after the room kept for them: the
    -- words are cut to fit before the bar, never the bar to fit the words.
    --
    if #self.after > 0 then
      local title = tostring(self.title or "")
      local x = self.title_x

      if title ~= "" then
        x = x + gfx.measure(title, "title") + 8
      end

      local sub = tostring(self.sub or "")
      local words = self.sub_room or (sub ~= "" and gfx.measure(sub) or 0)

      self.room = x + words
      x = x + words + L.head_edge

      for _, c in ipairs(self.after) do
        if not c.hidden then
          x = x + (c.space or 0)
          if c.fill then c.w = math.max(0, right_room - x) end
          c.x, c.y = x, c.hang and (L.head - c.h) or centre(c)
          x = x + c.w + L.head_gap
        end
      end
    end
  end

  --
  -- `ground`, `ink` and `rule`: a header's own colours, for a window drawn
  -- dark whatever the look - Remote Terminal's sessions, on the terminal's
  -- ground (`docs/sshclient.html`).
  --
  function v:draw(g)
    g:fill(0, 0, self.w, L.head - 1, self.ground or theme.sunken)
    g:fill(0, L.head - 1, self.w, 1, self.rule or theme.line_soft)

    local x = self.title_x or L.head_in
    local title = tostring(self.title or "")

    if title ~= "" then
      g:text(x, (L.head - 1 - gfx.height("title")) // 2, title, self.ink or theme.text,
             nil, "title")
      x = x + gfx.measure(title, "title") + 8
    end

    local sub = tostring(self.sub or "")

    if sub ~= "" then
      --
      -- Cut to what is left before the controls, with an ellipsis, rather
      -- than run under them - a sentence that disappears behind a button is
      -- the "too close to other elements" this widget exists to end.
      --
      -- Whole or not at all (docs/uireview.md): a subtitle cut to "Since
      -- the machine star..." says less than none.
      local room = (self.room or self.w) - x

      if gfx.measure(sub) <= room then
        g:text(x, (L.head - 1 - gfx.height()) // 2, sub, theme.text_dim)
      end
    end
  end

  return v
end

--
-- **A slider**: the drawings' level - a rail 4 high in `track`, the part up
-- to the value in the accent, and a white knob 16 across with a faint edge.
-- `value` is `min` to `max` (0 and 100 unless said) in steps of `grain` (1);
-- the arrows step by `step`, or a twentieth, a press or a drag puts the knob
-- where the pointer is. A double click returns it to its `rest`, and where
-- `min` is below 0 the accent runs from there. `rail` is colours the rail runs through instead
-- of the accent. `on_done` is called when a press or a drag ends.
--
function ui.slider(spec)
  local v = ui.view(spec)
  v.control = v.control or "slider"     -- published by name (`window:controls`)

  v.w = v.w > 0 and v.w or 160
  v.h = v.h > 0 and v.h or 20
  v.min = v.min or 0
  v.max = v.max or 100
  v.value = v.value or v.rest or v.min
  v.focusable = true

  local KNOB = 16
  local grain = v.grain or 1

  local function span(self) return self.w - KNOB end

  local function place(self, value)
    return KNOB // 2 + math.floor(span(self) * (value - self.min) / (self.max - self.min))
  end

  local function set(self, value)
    value = math.max(self.min, math.min(self.max, value // grain * grain))
    value = math.tointeger(value) or value

    if value == self.value then return end

    self.value = value
    if self.on_change then self.on_change(self, value) end
  end

  function v:draw(g)
    local y = self.h // 2 - 2
    local at, from = place(self, self.value), place(self, self.min < 0 and self.rest or self.min)

    g:fill_round(KNOB // 2, y, span(self), 4, theme.track, 2)

    if self.rail then
      local parts, n = 48, #self.rail - 1

      for i = 0, parts - 1 do
        local k = i * n // parts
        local x = KNOB // 2 + span(self) * i // parts

        g:fill(x, y, KNOB // 2 + span(self) * (i + 1) // parts - x, 4,
               theme.mix(self.rail[k + 1], self.rail[k + 2], i * n * 1000 // parts - k * 1000))
      end
    else
      g:fill_round(math.min(at, from), y, math.abs(at - from), 4, theme.accent, 2)
    end

    local ky = (self.h - KNOB) // 2

    g:fill_round(at - KNOB // 2, ky + 1, KNOB, KNOB, 0x30000000, KNOB // 2)
    g:fill_round(at - KNOB // 2, ky, KNOB, KNOB, 0xffffffff, KNOB // 2)
    g:frame_round(at - KNOB // 2, ky, KNOB, KNOB,
                  self.focused and self.keyed and theme.ring or theme.line_soft,
                  KNOB // 2)
  end

  function v:key(c)
    local step = self.step or math.max(grain, (self.max - self.min) // 20)

    -- Half a grain more, so a value that is not exact is not rounded down.
    if c == -3 or c == -1 then set(self, self.value + step + grain / 2) return true end
    if c == -4 or c == -2 then set(self, self.value - step + grain / 2) return true end

    return false
  end

  function v:mouse(action, x)
    if action == "press" then
      local now = sys.ticks()

      self.again = self.rest and self.pressed_at and now - self.pressed_at < ui_again()
      self.pressed_at = not self.again and now or nil
    end

    if action == "release" then
      if self.on_done then self.on_done(self) end
    elseif self.again then
      set(self, self.rest + grain / 2)
    elseif action == "press" or action == "move" then
      set(self, self.min + (x - KNOB // 2) * (self.max - self.min) / math.max(1, span(self)))
    end

    return true
  end

  return v
end

--
-- **A tile** (`docs/quicksettings.md`, `docs/quicksettings.html`'s
-- `.tile`): a card 64 high, rounded as a card is, with a line icon, a name,
-- and one line under the name saying what it is now; on, it takes the
-- accent ground and the accent's words, off the quiet ground. It is a
-- switch with more to say than a switch: Wi-Fi on and which network.
--
--   ui.tile{ icon = "wifi", name = "Wi-Fi", state = "Home", on = true,
--            more = true, on_press = function(self) ... end,
--            on_more = function(self) ... end }
--
-- `more` puts a › at its right end, a way into the window behind it, and
-- a press there is `on_more` while a press anywhere else is `on_press`.
-- `once`: an action rather than a state (Screenshot) - never drawn on.
-- The tile does not turn itself on: `on_press` says what the press did,
-- by setting `on` and `state`, so a tile whose server refuses stays as it
-- was. Space presses it and Return goes in by the ›, as a keyboard does on
-- every other control (`hig.md` 14).
--
-- The kit's because Preferences' Sound, Network and Bluetooth pages want
-- the same tile, and Linux, Sandboxes and Packages each draw a card with a
-- picture, a name and a state line of their own.
--
local TILE_H, TILE_MORE = 64, 26

function ui.tile(spec)
  local v = ui.view(spec)
  v.control = v.control or "tile"       -- published by name (`window:controls`)

  v.w = v.w > 0 and v.w or 175
  v.h = v.h > 0 and v.h or TILE_H
  v.focusable = not v.disabled
  v.on = v.on or false

  local function on_more_part(self, x)
    return self.more and x >= self.w - 6 - TILE_MORE
  end

  function v:draw(g)
    local lit = self.on and not self.once
    local ground = lit and theme.accent or ui.quiet_ground()
    local ink = lit and theme.text_on or theme.text
    local dim = lit and theme.mix(theme.text_on, theme.accent, 220) or theme.text_dim

    if self.pressed then ground = theme.lift(ground, -14) end

    g:fill_round(0, 0, self.w, self.h, ground, theme.radius.card)

    if self.focused and self.keyed then
      g:frame_round(0, 0, self.w, self.h, theme.ring, theme.radius.card)
    end

    g:line_icon(12, (self.h - 19) // 2, self.icon or "app", ink, 19)

    local tx = 12 + 19 + 11
    local room = self.w - tx - (self.more and (TILE_MORE + 10) or 10)
    local nh, sh = gfx.height("title"), gfx.height(ui.type("small"))
    local ty = (self.h - nh - sh) // 2

    g:text(tx, ty, ui.fitted(self.name or "", room, "title"), ink, nil, "title")
    g:text(tx, ty + nh, ui.fitted(self.state or "", room, ui.type("small")), dim, nil,
           ui.type("small"))

    if self.more then
      local mx = self.w - 6 - TILE_MORE

      if self.pressed_more then
        g:fill_round(mx, (self.h - 46) // 2, TILE_MORE, 46,
                     lit and 0x28ffffff or 0x14000000, theme.radius.control)
      end

      g:line_icon(mx + (TILE_MORE - 15) // 2, (self.h - 15) // 2, "forward", ink, 15)
    end
  end

  function v:key(c)
    if self.disabled then return false end

    if c == 32 then
      if self.on_press then self.on_press(self) end
      return true
    end

    if (c == 10 or c == 13) and self.more then
      if self.on_more then self.on_more(self) end
      return true
    end

    return false
  end

  function v:mouse(action, x, y)
    if self.disabled then return true end

    local inside = x >= 0 and x < self.w and y >= 0 and y < self.h

    if action == "press" then
      self.held_more = on_more_part(self, x)
      self.pressed = not self.held_more
      self.pressed_more = self.held_more
    elseif action == "move" then
      local here = inside and (on_more_part(self, x) == self.held_more)

      self.pressed = here and not self.held_more
      self.pressed_more = here and self.held_more
    elseif action == "release" then
      local fire = inside and (on_more_part(self, x) == self.held_more)
      local more = self.held_more

      self.pressed, self.pressed_more, self.held_more = false, false, nil

      if fire then
        if more then
          if self.on_more then self.on_more(self) end
        elseif self.on_press then
          self.on_press(self)
        end
      end
    end

    return true
  end

  return v
end

--
-- **Words cut to fit `room`**, ending in `...` when they were cut - never in
-- the middle of a UTF-8 character, because a FAT long name arrives as UTF-8
-- and half a character draws as rubbish. `role` is the face they are drawn
-- in, a role's name or a face `ui.sized` gave: a window that draws its own
-- pixels with `s:text` in a face measures in it here, and fits. From
-- `panel.lua`, where it began, for Info's paths as well.
--
-- `keep_end` cuts at the start instead, `...` first: the end of a path is
-- the file's own name, which is the part somebody is reading the column for.
--
-- **The one way words are cut to a width** (`roadmap.md`, *One kit, one
-- door*). It was written again by hand in eight places - the browser's
-- tabs and status line, Cafesa3D's script, the Deskbar's buttons, the
-- launcher pad, Processes, the IDE, Kosmos Write, the pixel kit - and most
-- of those cut a byte at a time, which is inside a character as often as
-- not.
--
-- Cut by `fits`'s halving where the words are UTF-8, so a long address
-- costs a handful of measurements rather than one per character; words
-- that are not UTF-8, which a browser hands over on purpose, a character
-- at a time from the end, where `utf8.offset` says each starts. This used
-- to take a byte and then the whole character before it as well when that
-- one was more than a byte, so a name could lose a letter it had room for.
--
function ui.fitted(text, room, role, keep_end)
  text = tostring(text or "")

  if text == "" or gfx.measure(text, role) <= room then return text end

  local budget = room - gfx.measure("...", role)

  if keep_end then
    local from = 1

    while from <= #text and gfx.measure(text:sub(from), role) > budget do
      from = char_after(text, from)
    end

    -- A stub of a word and an ellipsis reads as broken: below three
    -- characters kept, nothing is drawn and the caller's tooltip or row
    -- says it (docs/uireview.md, rule 6).
    if utf8.len(text, from) and utf8.len(text, from) < 3 then return "" end

    return "..." .. text:sub(from)
  end

  local bytes = fits(text, role, budget)

  if not bytes then
    bytes = #text

    while bytes > 0 and gfx.measure(text:sub(1, bytes), role) > budget do
      bytes = utf8.offset(text, 0, bytes) - 1
    end
  end

  -- Not "three ...": a cut that lands after a word ends at the word.
  local kept = (text:sub(1, bytes):gsub("%s+$", ""))

  -- Never "CPU pa..." with one letter, or a bare "...": below three
  -- characters kept the words are left out (docs/uireview.md, rule 6).
  if (utf8.len(kept) or #kept) < 3 then return "" end

  return kept .. "..."
end

--
-- **Words in lines no wider than `room`**, broken where they have spaces -
-- a note under a card, a notification's body, the help beside a
-- suggestion. A word wider than a line on its own is a line of its own,
-- `ui.fitted` to it rather than running on past the edge. With `most`, at
-- most that many lines, the last cut with `...` when there was more.
--
-- One function for what Notifications, the IDE, Cafesa3D and `ui.cards`
-- each wrote for themselves, the same loop four times - and About counted
-- characters for it - where Cafesa3D's left a blank line when its first word
-- was the wide one.
--
-- A list of strings; none when there are no words.
--
function ui.wrapped(text, room, role, most)
  local lines, line = {}, ""

  for word in tostring(text or ""):gmatch("%S+") do
    local try = (line == "") and word or (line .. " " .. word)

    if line == "" or gfx.measure(try, role) <= room then
      line = try
    else
      lines[#lines + 1] = line
      line = word
    end
  end

  if line ~= "" then lines[#lines + 1] = line end

  if most and #lines > most then
    local more = lines[most] .. " " .. lines[most + 1]

    for i = #lines, most, -1 do lines[i] = nil end

    lines[most] = ui.fitted(more, room, role)
  end

  for i, l in ipairs(lines) do
    if gfx.measure(l, role) > room then lines[i] = ui.fitted(l, room, role) end
  end

  return lines
end

--------------------------------------------------------------------------
-- **Meters** (`docs/netmonitor.md` N2): a minute of a rate as a graph, and
-- a device's card. Diego, 12 October 2026: "can we make those cpu, disk,
-- network meters part of the uikit so another app can make use of it?" -
-- Monitor's graph and its processor card, moved here, so Monitor, Network
-- Monitor and Disk Monitor draw with one copy and anything else can.
--------------------------------------------------------------------------

ui.history = {}

--
-- **The Series Kit behind it** (`docs/sysmonitor.md` S1). A history is
-- still the list its caller keeps and reads - a sample a table, the oldest
-- let go past `columns` - so every monitor that reads its own list for a
-- peak goes on doing so. What changed is the drawing: each list is
-- mirrored into a ring in C (`/Kosmos/Kits/series`), and a graph is one
-- drawing command whose columns the kit fills, where it was a `g:fill`
-- from Lua a column. The ring follows the list while only `push` changes
-- it; a list changed any other way, or made afresh for each draw, is read
-- into its ring again when it is drawn.
--
local series_kit = nil
local shown
local rings = setmetatable({}, { __mode = "k" })

--
-- **A history that keeps the long views** (`docs/sysmonitor.md` S7). A list
-- told its clock - the counter's rate and the pace it is pushed at - has a
-- ring with the kit's two coarser steps as well, a column every ten seconds
-- and every minute, sixty of each: ten minutes and an hour. `stacked` keeps
-- the stack's highest in them (`SERIES_STEP_STACKED`), for a graph whose
-- series sit on one another. A list not told stays the minute it was.
--
local clocks = setmetatable({}, { __mode = "k" })

function ui.history.timed(list, hz, pace_ticks, stacked)
  clocks[list] = { hz = hz, pace = pace_ticks, stacked = stacked and true or false }
  rings[list] = nil
  return list
end

-- Whether a list's ring still holds what the list does.
local function in_step(r, list)
  local n = #list

  return r.count == n and r.first == list[1] and r.last == list[n]
end

-- The ring `list` is drawn from, brought up to what the list holds.
local function ring_of(list, columns)
  local r = rings[list]
  local n = #list

  if r and in_step(r, list) then return r.ring end

  local wide = 2

  for i = 1, n do
    if #list[i] > wide then wide = #list[i] end
  end

  local c = clocks[list]

  if not r or r.ring:series() < wide or r.ring:capacity() < math.max(n, columns) then
    series_kit = series_kit or use("/Kosmos/Kits/series")
    local keep = math.max(n, columns, 60)

    r = { ring = series_kit.new{ series = wide, columns = keep,
                                 hz = c and c.hz, pace = c and c.pace,
                                 ten = keep, sixty = keep, stacked = c and c.stacked } }
    rings[list] = r
  else
    r.ring:clear()
  end

  -- A timed list read into its ring afresh: each sample at its pace back
  -- from now, which is where it was taken, so the coarser steps begin
  -- again from what the list still holds rather than from nothing.
  local now = c and sys.ticks() or 0

  for i = 1, n do r.ring:push(list[i], c and now - (n - i) * c.pace or nil) end

  r.count, r.first, r.last = n, list[1], list[n]
  return r.ring
end

--
-- **A sample added to a history**, the oldest let go of past `columns`
-- (sixty, a minute at a second's pace). A sample is a list of numbers, one
-- a series; a nil in it is a gap.
--
function ui.history.push(list, sample, columns, now)
  local r = rings[list]
  local was = r and in_step(r, list)

  list[#list + 1] = sample

  while #list > (columns or 60) do table.remove(list, 1) end

  -- A timed list has a ring from its first sample, so the long views begin
  -- when it does, not when it is first drawn.
  if not r and clocks[list] then
    ring_of(list, columns or 60)
  elseif was and #sample <= r.ring:series() and #list <= r.ring:capacity() then
    r.ring:push(sample, clocks[list] and (now or sys.ticks()) or nil)
    r.count, r.first, r.last = #list, list[1], sample
  elseif r then
    r.count = -1
  end

  return list
end

--
-- **The largest value in a history**, for a mirrored graph's scale: the
-- busiest moment either way, so the graph is fitted to what it shows.
--
function ui.history.most(list, span)
  local most = 0

  -- Over ten minutes or an hour, the busiest of the step's columns - each
  -- column's highest, so a scale fits the ticks as well as the bars.
  if span and span > 0 and clocks[list] and #list > 0 then
    local ring = ring_of(list, 60)
    local written = ring:written(span)

    return ring:most(span, written, math.min(written, 60))
  end

  for _, s in ipairs(list) do
    for _, v in ipairs(s) do
      if v > most then most = v end
    end
  end

  return most
end

--
-- **Each series' busiest**, over the minute or over the span shown: a
-- table of one number a series, for words like "peak 4 MB/s reading". Over
-- ten minutes or an hour, each column's highest, so the words agree with
-- the ticks.
--
function ui.history.peaks(list, span)
  local out = {}

  if span and span > 0 and clocks[list] and #list > 0 then
    local ring = ring_of(list, 60)
    local upto = ring:written(span)

    for i = upto - math.min(upto, 60), upto - 1 do
      local _, highs = ring:column(span, i)

      for k, v in pairs(highs or {}) do
        if v > (out[k] or 0) then out[k] = v end
      end
    end

    return out
  end

  for _, sample in ipairs(list) do
    for k, v in pairs(sample) do
      if type(v) == "number" and v > (out[k] or 0) then out[k] = v end
    end
  end

  return out
end

--
-- **A history drawn**, the newest sample at the right edge and each a
-- column - a sixtieth of the width for sixty - with a pixel of ground
-- between two when there is room for one.
--
-- `spec`:
--   colours  one a series
--   mode     "stacked": percentages, the first series at the floor and each
--            next on top of it - Monitor's kernel and user time;
--            "mirrored": two series about a centre line, the first above
--            it and the second below - in and out - on one scale;
--            "line": each series a line, to `most` (100 unsaid)
--            "area": the series added up, one line filled to the floor;
--            "two-way": two filled lines, up and down from the middle;
--            "histogram": a bar for each `per` samples, as high as the
--            busiest of them, the newest in full colour
--   most     a mirrored graph's scale; its busiest value when not given
--   least    a histogram's floor (0); a two-way graph's scale at the least,
--            its busiest and a bit more when it is over that
--   per      a histogram's samples to a bar (1)
--   on       a filled graph's ground: what it stands on (`theme.raised`)
--   columns  how many samples fill the width (60)
--   ground   the graph's own colour behind the columns
--   radius   its corners (8)
--   span     0, the pace (unsaid); 1, ten minutes; 2, an hour - from a
--            timed list's coarser steps, `columns` of them, each its mean
--            with its highest marked (S7)
--   names, say   for the hover's readout (`ui.history.at`): a name a
--            series, and a function from a value to its words
--   tell     or, in their place, a function from a column's values, one a
--            series, to the words for all of them
--
-- Returns the scale a mirrored graph was drawn to, for its caller to say.
--
-- The ground and the centre line are a rectangle each, as before; the
-- columns are the kit's, drawn where `g:fill` would have put them - inside
-- the clip in force, and at the window's scale by their two edges
-- (`series_core.c`, `emit`), which `tools/test_series.c` holds to this
-- function as it was in Lua, pixel for pixel.
--
--
-- **What lies under the pointer** (S7, the hover). Every graph drawn since
-- `ui.history.forget` - which a window calls as it begins a repaint - is
-- remembered with the ring and the columns it showed; `at` finds the one
-- under `x`, `y` and the column there, and gives its time on the counter,
-- each series' mean and highest, the step, and the graph's own `names` and
-- `say`. Nil off every graph, and on a column not yet written or a gap.
--
shown = {}

function ui.history.forget() shown = {} end

--
-- A histogram's bars: how many, and `bar`'s columns (0 the oldest) as the
-- first of them and the one after the last.
--
local function bar_columns(d, bar)
  local bars = d.columns // d.per
  local from = ((d.upto - 1) // d.per - (bars - 1 - bar)) * d.per

  return bars, math.max(from, d.upto - d.count, 0), math.min(from + d.per, d.upto)
end

-- The column under `x` in a filled graph, or nil where there is none.
local function filled_column(d, x)
  if d.per then
    local bars = d.columns // d.per
    local _, from, to = bar_columns(d, (x - d.x) * bars // d.w)
    local _, index = d.ring:busiest(d.step, from, to)

    return index
  end

  local slot = ((x - d.x) * (d.columns - 1) * 2 + d.w) // (2 * d.w)

  return slot >= d.columns - d.count and d.upto - d.columns + slot or nil
end

--
-- Each bar of a histogram as a number, the oldest first and 0 where nothing
-- was heard: what `ui.history.draw` draws in "histogram", for a test. And
-- how many samples were ever pushed, which says where a bar begins.
--
function ui.history.bars(list, columns, per)
  if #list == 0 then return {} end

  local ring = ring_of(list, columns)
  local d = { columns = columns, per = per, upto = ring:written(0), count = #list }
  local out = {}

  for bar = 0, columns // per - 1 do
    local _, from, to = bar_columns(d, bar)

    out[#out + 1] = ring:busiest(0, from, to) or 0
  end

  return out, d.upto
end

function ui.history.at(x, y)
  for i = #shown, 1, -1 do
    local d = shown[i]

    local inset = d.filled and 0 or 2

    if x >= d.x + inset and x < d.x + d.w - inset and y >= d.y and y < d.y + d.h then
      local index

      if d.filled then
        index = filled_column(d, x)
      else
        local slot = (x - d.x - 2) * d.columns // (d.w - 4)

        index = slot >= d.columns - d.count and d.upto - d.columns + slot or nil
      end

      if not index then return nil end

      local means, highs, at = d.ring:column(d.step, index)

      if not means then return nil end

      return { at = at, means = means, highs = highs, step = d.step,
               names = d.names, say = d.say, graph = d }
    end
  end

  return nil
end

--
-- **A column in words**, for the hover: "14:02:31 · kernel 3%, user 21%"
-- at the pace; over ten minutes or an hour the column's span and each
-- series' mean, with the busiest moment after it - the stack's, for a
-- stacked graph, as the tick marks it. `time_of(counter, seconds)` gives
-- the time of day `seconds` after that counter; the graph's `names` and
-- `say` give each series' name and words.
--
function ui.history.words(hit, time_of)
  local d = hit.graph
  local say = d.say or function(v)
    return ("%d" .. (d.stacked and "%%" or "")):format(math.floor(v + 0.5))
  end
  local parts = {}
  local n = d.ring:series()

  -- A graph that says a column its own way (`tell`) is asked for the lot.
  if d.tell then parts[1] = d.tell(hit.means) end

  for k = 1, d.tell and 0 or n do
    local v = hit.means[k]

    if v then
      local name = d.names and d.names[k]

      parts[#parts + 1] = (name and (name .. " ") or "") .. say(v)
    end
  end

  local when = time_of(hit.at)

  if hit.step > 0 then
    local width = hit.step == 1 and 10 or 60

    when = ("%s to %s"):format(when, time_of(hit.at, width))

    local busiest

    if d.stacked then
      for k = n, 1, -1 do
        if hit.highs[k] then busiest = say(hit.highs[k]) break end
      end
    else
      local each = {}

      for k = 1, n do
        if hit.highs[k] and hit.highs[k] > (hit.means[k] or 0) then
          each[#each + 1] = (d.names and d.names[k] and (d.names[k] .. " ") or "") .. say(hit.highs[k])
        end
      end

      busiest = #each > 0 and table.concat(each, ", ") or nil
    end

    local line = when .. " · " .. table.concat(parts, ", ")

    return busiest and (line .. " · busiest " .. busiest) or line
  end

  return when .. " · " .. table.concat(parts, ", ")
end

-- How strong the colour under a filled line, and of an older bar, is.
local FILLED = { area = 200, ["two-way"] = 220, histogram = 620 }

-- A graph's command, in the drawing context's own coordinates and inside
-- its clip; or drawn at once into a surface.
local function put_series(g, o)
  if g.ops then
    o.x, o.y = (g.ox or 0) + o.x, (g.oy or 0) + o.y
    o.cx, o.cy, o.cw, o.ch = g.cx, g.cy, g.cw, g.ch
    g.ops[#g.ops + 1] = o
  else
    o.ring:draw(g, o.x, o.y, o.w, o.h, o)
  end
end

--
-- The three filled graphs, over whatever they stand on: no ground, no inset
-- and no middle line, which are the caller's. Returns the scale.
--
local function draw_filled(g, x, y, w, h, list, spec)
  local columns = spec.columns or 60
  local two_way = spec.mode == "two-way"
  local most = spec.most or two_way and math.max(spec.least or 1, ui.history.most(list, spec.span)) * 1.15 or 100

  if #list == 0 or most <= 0 then return most end

  local ring = ring_of(list, columns)
  local span = (spec.span or 0) > 0 and clocks[list] and spec.span or 0
  local upto = ring:written(span)
  local count = math.min(span > 0 and upto or #list, columns)
  local ground = shade(spec.on or theme.raised)
  local colours = spec.colours or two_way and { theme.io_in, theme.io_out } or { theme.accent }
  local lines, fills = {}, {}

  for k, c in ipairs(colours) do
    lines[k] = shade(c)
    fills[k] = theme.mix(ground, lines[k], FILLED[spec.mode])
  end

  shown[#shown + 1] = { x = (g.ox or 0) + x, y = (g.oy or 0) + y, w = w, h = h, ring = ring,
                        step = span, columns = columns, count = count, upto = upto,
                        per = spec.mode == "histogram" and (spec.per or 1) or nil, filled = true,
                        names = spec.names, say = spec.say, tell = spec.tell }

  put_series(g, { op = "series", ring = ring, x = x, y = y, w = w, h = h, mode = spec.mode,
                  columns = columns, most = most, count = count, upto = upto, step = span,
                  per = spec.per or 1, least = two_way and 0 or spec.least, colours = lines, fills = fills, ground = ground })
  return most
end

function ui.history.draw(g, x, y, w, h, list, spec)
  local columns = spec.columns or 60
  local colours = spec.colours or { theme.io_in, theme.io_out }
  local mirrored = spec.mode == "mirrored"
  local line = spec.mode == "line"
  local most = mirrored and (spec.most or ui.history.most(list)) or line and spec.most or 100

  if FILLED[spec.mode] then return draw_filled(g, x, y, w, h, list, spec) end

  g:fill_round(x, y, w, h, spec.ground or theme.sunken, spec.radius or 8)

  local inner = h - 4
  local centre = y + 2 + inner // 2

  if mirrored then g:fill(x + 2, centre, w - 4, 1, theme.line_soft) end
  if #list == 0 then return most end

  local ring = ring_of(list, columns)
  local shades = {}
  local span = (spec.span or 0) > 0 and clocks[list] and spec.span or 0
  local upto = ring:written(span)
  local count = span > 0 and math.min(upto, columns) or #list

  -- Where it landed, for the hover (`ui.history.at`), in the window's own
  -- coordinates - a quiet graph too, whose columns are noughts to say.
  shown[#shown + 1] = { x = (g.ox or 0) + x, y = (g.oy or 0) + y, w = w, h = h,
                        ring = ring, step = span, columns = columns, count = count,
                        upto = upto, names = spec.names, say = spec.say,
                        stacked = not mirrored and not line }

  -- The long views' scale is their own: the minute's busiest says nothing
  -- of an hour's. A scale the caller gave is the caller's.
  if span > 0 and mirrored and not spec.most then
    most = ring:most(span, upto, count)
  end

  if most <= 0 then return most end

  for k = 1, ring:series() do shades[k] = shade(colours[k]) or 0xff000000 end

  local o = { op = "series", ring = ring, x = x, y = y, w = w, h = h,
              mode = mirrored and "mirrored" or line and "line" or "stacked",
              columns = columns, most = most, count = count, upto = upto,
              step = span, peaks = span > 0, colours = shades }

  put_series(g, o)
  return most
end

--
-- **A minute as bars**, `h` high at any size: a core in a grid, a program
-- in a row of a list. A pale ground, a line along the foot, and `spec.bars`
-- of them (30), each as high as the busiest of its samples.
--
-- `spec` is `ui.history.draw`'s; `columns`, `least`, `most` and `tell` are
-- the ones that matter here.
--
function ui.histogram(g, x, y, w, h, list, spec)
  local on = shade(spec.on or theme.raised)
  local ground = theme.mix(on, theme.track, 450)

  g:fill_round(x, y, w, h, ground, 3)
  g:fill(x, y + h - 4, w, 3, ground)
  g:fill(x, y + h - 1, w, 1, theme.line_soft)

  return ui.history.draw(g, x, y, w, h - 1, list, {
    mode = "histogram", on = ground, columns = spec.columns, per = spec.columns // (spec.bars or 30),
    least = spec.least, most = spec.most, tell = spec.tell })
end

--------------------------------------------------------------------------
-- **A spectrum** (`docs/player.md` P10a, agreed 24 November 2026: "bars,
-- 31 bands, and yes to the big view"): a sound's bands as bars that rise at
-- once and fall 24 dB a second, each band's peak held a second as a cap
-- above it, and the left and right levels as two lines under them - from
-- `stream:spectrum`, which reads what the audio server measured into the
-- stream's ring. Here rather than in Music because anything that plays a
-- sound may want to show it.
--
--   local sp = ui.spectrum.new()
--   ui.spectrum.feed(sp, stream)           -- on the window's clock
--   ui.spectrum.draw(g, x, y, w, h, sp, { levels = true, legend = false })
--   ui.spectrum.moving(sp)                 -- anything still to fall
--
-- `feed` takes anything with a `spectrum(t)` method, a stream or a play
-- queue. The scale is -60 to 0 dB, so a quiet passage still moves; green
-- to 0.7 of it, yellow to 0.9, red above, as the system's meters are.
--
-- Lua and not C, against what the mockup's table first said: it is 31
-- numbers and 35 rectangles a frame, and `CLAUDE.md` asks for a profile
-- before anything moves into C; what the bars stand on - the bands - is C,
-- in the server, and the one loop over samples there is.
--------------------------------------------------------------------------

ui.spectrum = {}

local SPECTRUM_FLOOR = -60
local SPECTRUM_FALL = 24          -- dB a second
local SPECTRUM_HOLD = 1.0         -- seconds a peak is held

function ui.spectrum.new()
  local sp = { reading = {}, bars = {}, caps = {}, held = {}, seen = 0,
               fresh = 0, level = { -96, -96 }, peak = { -96, -96 }, last = nil }

  for k = 1, 31 do
    sp.bars[k], sp.caps[k], sp.held[k] = SPECTRUM_FLOOR, SPECTRUM_FLOOR, 0
  end

  return sp
end

function ui.spectrum.feed(sp, source)
  local hz = sp.hz or (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  sp.hz = hz

  local now = sys.ticks()
  local dt = sp.last and math.min(0.1, (now - sp.last) / hz) or 0
  local r = sp.reading
  local n = source and source:spectrum(r) or 0

  sp.last = now

  -- A spectrum not new for a tenth of a second is a sound that stopped:
  -- the bars fall to the floor rather than standing on its last period.
  if n ~= 0 and n ~= sp.seen then
    sp.seen, sp.fresh = n, now
  end

  local live = sp.seen ~= 0 and now - sp.fresh < hz // 10

  for k = 1, 31 do
    local v = live and math.max(SPECTRUM_FLOOR, math.min(0, r[k] or SPECTRUM_FLOOR))
              or SPECTRUM_FLOOR
    local b = sp.bars[k]

    b = v > b and v or math.max(v, b - SPECTRUM_FALL * dt)
    sp.bars[k] = b

    if b >= sp.caps[k] then
      sp.caps[k], sp.held[k] = b, SPECTRUM_HOLD
    else
      sp.held[k] = sp.held[k] - dt

      if sp.held[k] < 0 then
        sp.caps[k] = math.max(b, sp.caps[k] - SPECTRUM_FALL * 1.25 * dt)
      end
    end
  end

  local said = { live and r.rms_l or -96, live and r.rms_r or -96 }
  local peaks = { live and r.peak_l or -96, live and r.peak_r or -96 }

  for c = 1, 2 do
    local l, p = sp.level[c], sp.peak[c]

    sp.level[c] = said[c] > l and said[c] or math.max(said[c], l - SPECTRUM_FALL * dt)
    sp.peak[c] = peaks[c] > p and peaks[c] or math.max(peaks[c], p - SPECTRUM_FALL * dt)
  end

  return live
end

-- Whether anything is above the floor, so a window knows to keep painting.
function ui.spectrum.moving(sp)
  for k = 1, 31 do
    if sp.bars[k] > SPECTRUM_FLOOR or sp.caps[k] > SPECTRUM_FLOOR then return true end
  end

  return sp.level[1] > SPECTRUM_FLOOR or sp.level[2] > SPECTRUM_FLOOR
end

local SPECTRUM_GREEN, SPECTRUM_YELLOW, SPECTRUM_RED = 0xff34c759, 0xffffcc33, 0xffff453a

local function spectrum_frac(v)
  return math.max(0, math.min(1, (v - SPECTRUM_FLOOR) / -SPECTRUM_FLOOR))
end

-- A bar `f` of `h` tall from `bottom`: green, then yellow, then red.
local function spectrum_bar(g, x, bottom, w, h, f)
  local stops = { { 0.7, SPECTRUM_GREEN }, { 0.9, SPECTRUM_YELLOW }, { 1.0, SPECTRUM_RED } }
  local from = 0

  for _, s in ipairs(stops) do
    local to = math.min(f, s[1])

    if to > from then
      local y0, y1 = bottom - math.floor(to * h + 0.5), bottom - math.floor(from * h + 0.5)

      if y1 > y0 then g:fill(x, y0, w, y1 - y0, s[2]) end
    end

    from = s[1]
    if f <= from then break end
  end
end

-- The legend's frequencies, at the bands they name.
local SPECTRUM_LEGEND = { { 2, "31" }, { 5, "63" }, { 8, "125" }, { 11, "250" },
                          { 14, "500" }, { 17, "1k" }, { 20, "2k" }, { 23, "4k" },
                          { 26, "8k" }, { 29, "16k" } }

function ui.spectrum.draw(g, x, y, w, h, sp, spec)
  spec = spec or {}

  local foot = spec.levels and 30 or 0
  local legend = spec.legend and gfx.height("ui") + 6 or 0
  local top, gh = y + 2, h - foot - legend - 2
  local gap = spec.gap or (w >= 600 and 6 or 3)
  local bw = math.max(1, (w - gap * 30) // 31)
  local x0 = x + (w - (bw * 31 + gap * 30)) // 2
  local bottom = top + gh
  local cap = gh >= 120 and 3 or 2

  for k = 1, 31 do
    local bx = x0 + (k - 1) * (bw + gap)
    local f = spectrum_frac(sp.bars[k])

    g:fill(bx, top, bw, gh, theme.track)
    spectrum_bar(g, bx, bottom, bw, gh, f)

    if sp.caps[k] > SPECTRUM_FLOOR then
      local cy = bottom - math.floor(spectrum_frac(sp.caps[k]) * gh + 0.5)

      g:fill(bx, math.max(top, math.min(bottom - cap, cy - cap)), bw, cap, theme.text)
    end
  end

  if legend > 0 then
    for _, l in ipairs(SPECTRUM_LEGEND) do
      local cx = x0 + (l[1] - 1) * (bw + gap) + bw // 2

      g:text(cx - gfx.measure(l[2], "ui") // 2, bottom + 5, l[2], theme.text_dim, nil, "ui")
    end
  end

  if foot > 0 then
    local ly = y + h - foot + 4
    local lx = x0 + 12
    local lw = x0 + bw * 31 + gap * 30 - lx

    for c = 1, 2 do
      local yy = ly + 4 + (c - 1) * 14
      local p = sp.peak[c]

      g:text(x0, yy + 2 - gfx.height("ui") // 2, c == 1 and "L" or "R", theme.text_dim, nil, "ui")
      g:fill(lx, yy, lw, 4, theme.track)
      g:fill(lx, yy, math.floor(lw * spectrum_frac(sp.level[c]) + 0.5), 4, SPECTRUM_GREEN)

      if p > SPECTRUM_FLOOR then
        g:fill(lx + math.floor(lw * spectrum_frac(p) + 0.5) - 1, yy - 1, 2, 6,
               p > -1 and SPECTRUM_RED or theme.text)
      end
    end
  end
end

--------------------------------------------------------------------------
-- **Who ran** (`docs/sysmonitor.md` S6): a lane a processor over the last
-- `#lane.bands` ticks - two seconds - a colour a band, from what each core
-- records at every tick (`sys.sched_lane`). Moved here from the Scheduler,
-- which drew it first (`docs/scheduler.md` G2), so the Scheduler and System
-- Monitor's CPU page draw who ran with one copy, and their band colours
-- with it.
--
--   local inks = ui.lanes.inks(sys.scheduler().band_names)
--   local h = ui.lanes.height(cores, { lane_h = 12, gap = 6 })
--   ui.lanes.draw(g, x, y, w, lanes, { cores = cores, inks = inks })
--
-- `lanes` is a list a core of `sys.sched_lane`'s readings, nil for a core
-- not read yet, whose lane is drawn empty.
--------------------------------------------------------------------------

ui.lanes = {}

ui.lanes.IDLE = 255                    -- a tick a core was idle: no colour
ui.lanes.TRACK = 0xff15181d            -- a lane's ground, dark in every look
ui.lanes.GAME = 0xfff0b43c             -- game mode's band, named before it has a number

--
-- **The bands' colours, by the kernel's numbers for them** (`band_names`,
-- `sys.scheduler()`), so nothing here keeps a numbering of its own: a sign,
-- the same in every look. `by` is a colour a band number, `band` a colour a
-- band's name, and `legend` the bands a lane shows, in the ladder's order.
--
function ui.lanes.inks(band_names)
  local number = {}

  for n, name in pairs(band_names or {}) do number[name] = n end

  local colour = { input = 0xffe85d75, audio = 0xffb07cf0, display = 0xff4f8cf0,
                   game = ui.lanes.GAME, normal = 0xff4bb07a, low = 0xff3a7a5a, idle = 0xff2f5c47 }
  local out = { by = {}, band = colour, number = number, legend = {} }

  for name, c in pairs(colour) do
    if number[name] then out.by[number[name]] = c end
  end

  for _, name in ipairs({ "input", "audio", "display", "game", "normal", "low" }) do
    out.legend[#out.legend + 1] = { name, colour[name] }
  end

  return out
end

-- The legend's entries placed in `w`: each `{ x, row, name, colour }`,
-- Idle last with no colour, a row begun again where the next would not
-- fit - a word is never cut (`hig.md` 11, rule 6). And how many rows.
local function legend_places(inks, face, w)
  local out, gx, row = {}, 0, 0
  local entries = {}

  for _, b in ipairs(inks and inks.legend or {}) do entries[#entries + 1] = b end
  entries[#entries + 1] = { "Idle", false }

  for _, b in ipairs(entries) do
    local ew = 13 + gfx.measure(b[1], face)

    if gx > 0 and w and gx + ew > w then gx, row = 0, row + 1 end
    out[#out + 1] = { gx, row, b[1], b[2] }
    gx = gx + ew + 12
  end

  return out, row + 1
end

-- How tall `cores` lanes and their legend are: a lane `lane_h` high and
-- `gap` under each, then the legend's rows - as many as `w` needs for
-- `inks`, given both, and one otherwise.
function ui.lanes.height(cores, spec)
  spec = spec or {}

  local face = spec.face or "label"
  local lane_h = spec.lane_h or math.max(12, gfx.height(face) - 4)
  local gap = spec.gap or 6
  local rows = 1

  if spec.w and spec.inks then
    local _, n = legend_places(spec.inks, face, spec.w)

    rows = n
  end

  return cores * (lane_h + gap) + (spec.legend == false and 0 or rows * (6 + gfx.height(face)))
end

--
-- **The lanes drawn**, `cores` of them from `y` down, "Core N" at the left
-- of each and its lane beside it, the oldest tick at the left: a column of
-- pixels a stretch of ticks, and a run of one colour one fill. Under them
-- the legend, and "empty = idle". A band with no colour of its own is
-- drawn as `normal`'s.
--
-- `spec`: `cores`, `inks` (`ui.lanes.inks`), `face` ("label"), `lane_h`,
-- `gap` (6), `legend` (false for none), `background` (the text's),
-- `ground` (an empty lane's), and `label_w`, which leaves that much for the
-- core's number alone in place of "Core N".
--
function ui.lanes.draw(g, x, y, w, lanes, spec)
  local face = spec.face or "label"
  local fh = gfx.height(face)
  local lane_h = spec.lane_h or math.max(12, fh - 4)
  local gap = spec.gap or 6
  local inks = spec.inks
  local cores = spec.cores or #lanes
  local bg = spec.background
  local normal = inks.band.normal

  local label_w = spec.label_w or gfx.measure("Core " .. cores, face) + 10
  local lx, lw = x + label_w, w - label_w
  local ly = y

  for c = 1, cores do
    local lane = lanes[c]

    g:text(x, ly + (lane_h - fh) // 2, (spec.label_w and "" or "Core ") .. c,
           theme.text_dim, bg, face)
    g:fill_round(lx, ly, lw, lane_h, spec.ground or ui.lanes.TRACK, 3)

    if lane then
      local N = #lane.bands
      local start = lane.ticks - N
      local run_ink, run_x = nil, lx

      for px = 0, lw do
        local ink = nil

        if px < lw then
          local t = start + (px * N) // lw

          if t >= 0 then
            local band = lane.bands:byte(t % N + 1)

            ink = band ~= ui.lanes.IDLE and (inks.by[band] or normal) or nil
          end
        end

        if ink ~= run_ink or px == lw then
          if run_ink then g:fill(run_x, ly, lx + px - run_x, lane_h, run_ink) end
          run_ink, run_x = ink, lx + px
        end
      end
    end

    ly = ly + lane_h + gap
  end

  if spec.legend == false then return end

  ly = ly + 6

  for _, p in ipairs((legend_places(inks, face, w))) do
    local gx, gy = x + p[1], ly + p[2] * (6 + fh)

    if p[4] then
      g:fill_round(gx, gy + (fh - 9) // 2, 9, 9, p[4], 2)
    else
      g:fill_round(gx, gy + (fh - 9) // 2, 9, 9, spec.ground or theme.sunken, 2)
      g:frame_round(gx, gy + (fh - 9) // 2, 9, 9, theme.line, 2)
    end

    g:text(gx + 13, gy, p[3], theme.text_dim, bg, face)
  end
end

--
-- **A processor's chip, its maker's mark on its lid** (Diego, 13 October
-- 2026, with BeOS's CPU Monitor beside it - a PowerPC chip with its logo
-- on it: "can we try adding the processor brand logo inside the chip of
-- our cpu monitor?", and of `docs/monitor.html`'s three drawings, "B for
-- the chip"). A `size` square at `x`, `y`: the die on its pins, a lid, the
-- maker's mark across it in the look's bold face as large as the lid
-- holds, and `part` small under it - "i7-6700".
--
-- **The marks are drawn, not pictures**, so they are sharp at every scale
-- and in every look: Intel's word with its square over the i, AMD's
-- capitals, Arm's lower case. A maker with no mark here - QEMU's, one not
-- known - has its name set plainly, so a chip is never blank. Monitor's is
-- the first; About and neofetch can draw the same chip.
--
local CHIP_MARKS = {
  intel = { word = "\u{131}ntel", dot = 0xff9fd4ff },    -- a dotless i, and Intel's square above it
  amd   = { word = "AMD" },
  arm   = { word = "arm" },
}

function ui.processor_chip(g, x, y, size, maker, part)
  local pin = 0xff6b768a
  local pins = math.max(3, size // 9)
  local span = size - 14

  for i = 0, pins - 1 do
    local at = 7 + (span * i) // (pins - 1) - 1
    g:fill(x + at, y - 3, 2, 3, pin)
    g:fill(x + at, y + size, 2, 3, pin)
    g:fill(x - 3, y + at, 3, 2, pin)
    g:fill(x + size, y + at, 3, 2, pin)
  end

  g:fill_round(x, y, size, size, 0xff323a4a, 6)
  g:frame_round(x, y, size, size, 0xff4a5468, 6)

  local inset = size // 9
  local lid = size - 2 * inset

  g:fill_round(x + inset, y + inset, lid, lid, 0xff6f7a8e, 4)
  g:fill_round(x + inset, y + inset, lid, lid // 2, 0xff7d889c, 4)    -- the light on its upper half
  g:frame_round(x + inset, y + inset, lid, lid, 0xff8e98aa, 4)

  local key = tostring(maker or ""):match("^(%S+)")
  local mark = CHIP_MARKS[(key or ""):lower()]
  local word = mark and mark.word or (key or "")
  local small = part and part ~= "" and ui.sized("label", math.max(8, size // 7), "semibold") or nil
  local below = small and gfx.height(small) or 0

  -- The largest bold face the lid holds the word in, with room for the part.
  local face, px = nil, math.max(10, size // 3)

  while px >= 8 do
    face = ui.sized("ui", px, "bold")
    if gfx.measure(word, face) <= lid - 8 and gfx.height(face) + below <= lid - 6 then break end
    px = px - 1
  end

  local wh = gfx.height(face)
  local top = y + inset + (lid - wh - below) // 2
  local wx = x + inset + (lid - gfx.measure(word, face)) // 2

  g:text(wx, top, word, 0xffffffff, nil, face)

  -- Intel's square, over the dotless i, the width of its stem.
  if mark and mark.dot then
    local iw = gfx.measure("\u{131}", face)
    local side = math.max(2, px // 5)

    g:fill(wx + (iw - side) // 2, top + wh // 5 - side // 2, side, side, mark.dot)
  end

  if small then
    g:text(x + inset + (lid - gfx.measure(part, small)) // 2, top + wh, part, 0xffe6eaf2, nil, small)
  end
end

--
-- **A device drawn as what it is**, in a `size` square at `x`, `y`: This
-- Machine's cards (`docs/machine.md`; Diego, 18 October 2026: "I want the
-- cards to use icons based on the hardware type", "We already have that for
-- cpu monitor gpu monitor network monitor etc"). One door for every kind,
-- so the monitors, This Machine and the Deskbar's devices indicator draw a
-- port or a stick the same way:
--
--   cpu       the processor's chip, its maker's mark on it (`maker`)
--   gpu       the same chip, "GPU" on it
--   memory    a module, its chips and its gold edge
--   ssd       a drive                 stick     a USB stick
--   port      an Ethernet socket      speaker   a speaker and its wave
--   usb       a USB socket            mouse     a mouse
--   keyboard  a keyboard              plug      a plug
--
-- and the machine itself, with no tile behind it - This Machine's header
-- and Preferences' System page (`docs/prefsystem.md`), which choose one by
-- `hardware.kind`:
--
--   screen    a screen on its stand   laptop    a laptop, open
--   desktop   an upright case         tower     a tall case, its bays
--   small     a small box on the desk
--
-- and anything else - a device with no driver, a kind with no picture - a
-- dim chip with `label` on it, the short word its card gives it ("ME",
-- "SMB"). Drawn at any size; the proportions are the drawing's at 44.
--
local PICTURE_TILE, PICTURE_EDGE = 0xff313848, 0xff4a5468

function ui.device_picture(g, x, y, size, kind, label, maker)
  local s = size

  local function at(n) return n * s // 44 end

  local function tile()
    g:fill_round(x, y, s, s, PICTURE_TILE, at(9))
    g:frame_round(x, y, s, s, PICTURE_EDGE, at(9))
  end

  if kind == "screen" then
    -- This Machine's screen on its stand, moved here from its header.
    g:fill_round(x, y + s // 10, s, s * 6 // 10, 0xff3c4556, 6)
    g:fill_round(x + 4, y + s // 10 + 4, s - 8, s * 6 // 10 - 8, 0xff1f3554, 3)
    g:fill(x + s * 4 // 10, y + s * 7 // 10, s * 2 // 10, s // 8, 0xff6b768a)
    g:fill_round(x + s * 3 // 10, y + s * 8 // 10, s * 4 // 10, s // 12, 0xff8e98aa, 2)
    return
  end

  if kind == "laptop" then
    -- The lid, its screen and a hill on it; then the base, a row at a
    -- time, narrower towards the front, with its notch and TrackPoint.
    g:fill_round(x + at(7), y + at(5), at(30), at(21), 0xff2b2f36, at(2))
    g:fill_round(x + at(9), y + at(7), at(26), at(17), 0xff2a55c9, 1)

    -- A hill on the screen, widening a row at a time.
    local rows = math.max(1, at(9))

    for i = 0, rows - 1 do
      local half = (i + 1) * at(10) // rows
      g:fill(x + at(20) - half, y + at(15) + i, 2 * half, 1, 0xff5679cc)
    end

    local deep = math.max(2, at(4))

    for i = 0, deep - 1 do
      local inset = at(2) * i // deep
      g:fill(x + at(2) + inset, y + at(26) + i, s - at(4) - 2 * inset, 1, 0xff3a3f48)
    end

    g:fill_round(x + at(19), y + at(26), at(6), math.max(1, at(1)), 0xff22262c, 1)
    g:fill_round(x + at(32), y + at(27), math.max(2, at(1)), math.max(2, at(1)), 0xffd8323c, at(1))
    return
  end

  if kind == "desktop" or kind == "tower" then
    -- An upright case: narrower for a desktop, wider and with drive bays
    -- for a tower, a power button at the top and a light at the foot.
    local wide = kind == "tower" and at(22) or at(16)
    local left = x + (s - wide) // 2
    local top, tall = y + at(2), at(37)

    g:fill_round(left, top, wide, tall, 0xff3a3f48, at(3))
    g:fill_round(left + at(2), top + at(2), wide - at(4), tall - at(4), 0xff2b2f36, at(2))
    g:frame_round(left + wide // 2 - at(2), top + at(4), at(4), at(4), 0xff8e98aa, at(2))

    if kind == "tower" then
      for i = 0, 1 do
        g:fill_round(left + at(4), top + at(11) + i * at(5), wide - at(8), at(3), 0xff4a5160, 1)
      end
    end

    for i = 0, 2 do
      g:fill(left + at(5), top + at(22) + i * at(3), wide - at(10), math.max(1, at(1)), 0xff5b6677)
    end

    g:fill_round(left + wide // 2 - 1, top + tall - at(5), math.max(2, at(1)), math.max(2, at(1)),
                 0xff7fbf7f, at(1))
    g:fill_round(left - at(2), top + tall, wide + at(4), math.max(2, at(2)), 0xff8e98aa, at(1))
    return
  end

  if kind == "small" then
    -- A small box on the desk: low and wide, its button and its light.
    g:fill_round(x + at(6), y + at(15), at(32), at(14), 0xff3a3f48, at(3))
    g:fill_round(x + at(8), y + at(17), at(28), at(10), 0xff2b2f36, at(2))
    g:frame_round(x + at(10), y + at(20), at(4), at(4), 0xff8e98aa, at(2))
    g:fill(x + at(17), y + at(21), at(12), math.max(1, at(1)), 0xff5b6677)
    g:fill(x + at(17), y + at(23), at(12), math.max(1, at(1)), 0xff5b6677)
    g:fill_round(x + at(32), y + at(21), math.max(2, at(1)), math.max(2, at(1)), 0xff7fbf7f, at(1))
    g:fill_round(x + at(9), y + at(29), at(26), math.max(2, at(1)), 0xff8e98aa, at(1))
    return
  end

  if kind == "cpu" or kind == "gpu" then
    -- The monitors' chip, its pins inside the square.
    ui.processor_chip(g, x + 4, y + 4, s - 8, kind == "gpu" and (maker or "") or maker,
                      kind == "gpu" and "GPU" or nil)
    return
  end

  tile()

  if kind == "memory" then
    g:fill_round(x + at(5), y + at(13), s - at(10), at(18), 0xff2f8a5a, 2)

    for i = 0, 3 do
      g:fill(x + at(9) + i * at(7), y + at(16), at(5), at(9), 0xff1b2029)
    end

    for px = x + at(7), x + s - at(7) - 2, 3 do g:fill(px, y + at(31), 2, at(3), 0xffd4a72c) end
  elseif kind == "ssd" then
    g:fill_round(x + at(3), y + at(8), s - at(6), s - at(16), 0xff2b3a4d, 3)
    g:frame_round(x + at(3), y + at(8), s - at(6), s - at(16), 0xff5b6d88, 3)

    for px = x + at(9), x + s - at(16) - at(4), at(7) do
      g:fill(px, y + at(15), at(4), s - at(30), 0xff8fa3c2)
    end
  elseif kind == "stick" then
    g:fill_round(x + at(17), y + at(3), s - at(34), at(12), 0xff9aa3b2, 2)
    g:fill(x + at(17), y + at(3) + 2, s - at(34), at(3), 0xff6b7486)
    g:fill_round(x + at(14), y + at(13), s - at(28), s - at(16), 0xffc9ced6, 4)
  elseif kind == "port" then
    -- Network Monitor's socket and its eight pins.
    g:fill_round(x + at(10), y + at(10), at(24), at(18), 0xff16181d, 3)
    g:fill(x + at(16), y + at(28), at(12), at(6), 0xff16181d)

    for i = 0, 7 do g:fill(x + at(13) + i * at(18) // 8, y + at(12), math.max(1, at(1)), at(5), 0xffd4a72c) end
  elseif kind == "speaker" then
    g:fill(x + at(9), y + at(15), at(8), at(14), 0xffe9ecf1)

    -- The cone, a row at a time: wider as it goes right.
    for i = 0, at(12) - 1 do
      local half = at(4) + (i * at(9)) // math.max(1, at(12))
      g:fill(x + at(15) + i, y + s // 2 - half, 1, 2 * half, 0xffe9ecf1)
    end

    g:frame_round(x + at(22), y + at(12), at(14), at(20), 0xff9aa3b2, at(10))
    g:fill(x + at(22), y + at(11), at(7), at(22), PICTURE_TILE)
  elseif kind == "bluetooth" then
    g:line_icon(x + (s - 23) // 2, y + (s - 23) // 2, "bluetooth", 0xff7fb0ff, 23)
  elseif kind == "usb" then
    g:fill_round(x + at(9), y + at(14), at(26), at(16), 0xff9aa3b2, 2)
    g:fill(x + at(11), y + at(16), at(22), at(12), 0xff16181d)
    g:fill(x + at(13), y + at(18), at(18), at(5), 0xff4f7fd6)
  elseif kind == "mouse" then
    g:fill_round(x + at(13), y + at(6), at(18), at(30), 0xffd5d9e0, at(9))
    g:fill(x + at(21), y + at(8), math.max(2, at(2)), at(9), 0xff7d8597)
  elseif kind == "keyboard" then
    g:fill_round(x + at(4), y + at(13), s - at(8), at(18), 0xffd5d9e0, 3)

    for px = x + at(7), x + s - at(7) - at(3), at(5) do
      g:fill(px, y + at(16), at(3), at(9), 0xff7d8597)
    end

    g:fill(x + at(12), y + at(27), s - at(24), math.max(2, at(2)), 0xff7d8597)
  elseif kind == "plug" then
    g:fill(x + at(18), y + at(3), math.max(2, at(2)), at(5), 0xffd4c95a)
    g:fill(x + at(24), y + at(3), math.max(2, at(2)), at(5), 0xffd4c95a)
    g:fill_round(x + at(15), y + at(8), at(14), at(16), 0xffd4c95a, 3)
    g:fill(x + at(21), y + at(24), math.max(2, at(2)), at(14), 0xffd4c95a)
  else
    -- A dim chip, its short word on it.
    g:fill_round(x + at(8), y + at(8), s - at(16), s - at(16), 0xff262b34, 4)
    g:frame_round(x + at(8), y + at(8), s - at(16), s - at(16), 0xff59606e, 4)

    local word = tostring(label or "")

    if word ~= "" then
      local face = ui.sized("label", math.max(8, at(10)), "bold")

      word = ui.fitted(word, s - at(18), face)
      g:text(x + (s - gfx.measure(word, face)) // 2, y + (s - gfx.height(face)) // 2,
             word, 0xff8b93a3, nil, face)
    end
  end
end

--
-- **A state: a coloured dot and a word** - "Running", "No driver",
-- "Connected". The one way a window shows a state (docs/uireview.md, rule
-- 1): pills were drawn by hand in a dozen apps and read as badges. A pill
-- is for something you can click; a state is this.
--
--   ui.status(g, x, y, { tone = "ok", text = "Running" }, bg)
--
-- `tone` is "ok" (green), "bad" (red), "warn" (amber) or "off" (a hollow
-- grey dot); `y` is the top of a line in the `ui` face. Returns the width
-- drawn, so a caller can place what follows.
--
local STATUS_WARN = 0xffd29922

function ui.status(g, x, y, spec, bg)
  local face = spec.face or "ui"
  local fh = gfx.height(face)
  local d = 8
  local dy = y + (fh - d) // 2
  local tone = spec.tone or "ok"

  if tone == "off" then
    g:frame_round(x, dy, d, d, theme.text_dim, d // 2)
  else
    local c = (tone == "bad" and theme.bad) or (tone == "warn" and STATUS_WARN)
              or theme.good
    g:fill_round(x, dy, d, d, c, d // 2)
  end

  local text = tostring(spec.text or "")
  g:text(x + d + 6, y, text, spec.colour or theme.text_dim, bg, face)
  return d + 6 + gfx.measure(text, face)
end

--
-- **A group's heading** on a monitor's page: its name at the left in the
-- heading face, and a value dim at the right - or in `colour` - both
-- centred in a band `h` high and `w` wide. GPU, LLM, Network and Disk
-- Monitor each had this, body for body (`cleanup.md` finding 47).
--
function ui.group_heading(g, x, y, w, h, left, right, colour)
  g:text(x + 3, y + (h - gfx.height("heading")) // 2, left, theme.text, theme.window, "heading")

  if right then
    g:text(x + w - gfx.measure(right), y + (h - gfx.height()) // 2, right,
           colour or theme.text_dim, theme.window, "ui")
  end
end

--------------------------------------------------------------------------
-- **The pieces of a page of readings**: a card, its grid of four columns,
-- figures, levels, and a row that opens where it is. Each draws in the
-- caller's view at `x`, `y`, and returns its height.
--------------------------------------------------------------------------

local GRID_IN, GRID_GAP = 15, 20      -- a card's edge and padding; between columns

-- A card's ground and its edge.
function ui.card_ground(g, x, y, w, h)
  g:fill_round(x, y, w, h, theme.raised, ui.layout.card_r)
  g:frame_round(x, y, w, h, theme.line_soft, ui.layout.card_r)
end

-- Where column `i` of `of` (4) starts in a card `w` wide, and how wide it
-- is with the next ones up to `last`.
function ui.grid_column(w, i, last, of)
  of = of or 4

  local each = (w - 2 * GRID_IN - GRID_GAP * (of - 1)) / of
  local from = math.floor(GRID_IN + (i - 1) * (each + GRID_GAP) + 0.5)

  return from, math.floor(GRID_IN + ((last or i) - 1) * (each + GRID_GAP) + each + 0.5) - from
end

-- Words centred in a line `h` high. `right` puts their end at `x`.
local function line_text(g, x, y, h, text, colour, face, right)
  g:text(right and x - gfx.measure(text, face) or x, y + (h - gfx.height(face)) // 2, text,
         colour, theme.raised, face)
end

local FIGURE_H, FIGURE_NAME_H = 30, 19

--
-- Up to four large values, one a column, each with its name under it.
-- `list` holds `{ value, name, colour }`: `colour` draws a small square
-- before the name, for a graph of two colours.
--
function ui.figures(g, x, y, w, list)
  local big, small = ui.type("display"), ui.type("small")

  for i, f in ipairs(list) do
    local cx, cw = ui.grid_column(w, i)
    local tx = x + cx

    line_text(g, tx, y, FIGURE_H, ui.fitted(f[1], cw + GRID_GAP - 4, big), theme.text, big)

    if f[3] then
      g:fill_round(tx, y + FIGURE_H + (FIGURE_NAME_H - 9) // 2, 9, 9, f[3], 3)
      tx = tx + 9 + 6
    end

    line_text(g, tx, y + FIGURE_H, FIGURE_NAME_H, f[2], theme.text_dim, small)
  end

  return FIGURE_H + FIGURE_NAME_H
end

ui.levels = {}

local LEVEL_LINE, LEVEL_UNDER, LEVEL_BETWEEN, LEVEL_NOTE = 18, 5, 13, 22

-- How tall `n` levels are, and one of them, with `draw`'s `spec`.
function ui.levels.height(n, spec)
  local one = LEVEL_LINE + LEVEL_UNDER + (spec.tall or 6) + (spec.notes and LEVEL_NOTE or 0)
  local rows = (n + (spec.of or 4) - 1) // (spec.of or 4)

  return math.max(0, rows * (one + LEVEL_BETWEEN) - LEVEL_BETWEEN), one
end

-- A bar `w` wide and 6 high, filled to `share` of 1; amber with `warn`.
function ui.levels.bar(g, x, y, w, share, warn)
  g:fill_round(x, y, w, 6, theme.track, 3)

  if (share or 0) > 0 then
    g:fill_round(x, y, math.max(6, math.floor(w * math.min(1, share) + 0.5)), 6,
                 warn and ui.warning_colours() or theme.accent, 3)
  end
end

--
-- Levels in a grid: a name, its value at the right, and under them a bar
-- or the last minute as a histogram. Each cell is `{ name, value }` with
--
--   share, warn   the bar: 0 to 1, and whether it is trouble
--   history       or its samples, drawn by `ui.histogram`
--   tell          the pointer's words over the histogram
--   note          a small line under it
--
-- `spec`: `of`, how many across (4, or 8 in small type); `tall`, the bar's
-- or the histogram's height (6); `notes`, room kept for the notes; and
-- `columns`, `bars`, `least`, `most` for `ui.histogram`.
--
function ui.levels.draw(g, x, y, w, cells, spec)
  local of, tall = spec.of or 4, spec.tall or 6
  local small = ui.type("small")
  local face = of > 4 and small or ui.type("body")
  local all, one = ui.levels.height(#cells, spec)

  for i, c in ipairs(cells) do
    local cx, cw = ui.grid_column(w, (i - 1) % of + 1, nil, of)
    local cy = y + (i - 1) // of * (one + LEVEL_BETWEEN)
    local value = tostring(c.value or "-")
    local room = cw - gfx.measure(value, face) - 6

    cx = x + cx
    line_text(g, cx, cy, LEVEL_LINE, ui.fitted(c.name, room, face), theme.text, face)
    line_text(g, cx + cw, cy, LEVEL_LINE, value, theme.text_dim, face, true)

    cy = cy + LEVEL_LINE + LEVEL_UNDER

    if c.history then
      ui.histogram(g, cx, cy, cw, tall, c.history,
                   { columns = spec.columns, bars = spec.bars, least = spec.least, most = spec.most,
                     tell = c.tell })
    else
      ui.levels.bar(g, cx, cy, cw, c.share, c.warn)
    end

    if c.note then
      line_text(g, cx, cy + tall + 3, FIGURE_NAME_H, ui.fitted(c.note, cw, small), theme.text_dim, small)
    end
  end

  return all
end

-- An arrow in a square of 15: "down", "up" or "go".
function ui.arrow(g, x, y, way, colour)
  local xy = way == "go" and { x + 5.6, y + 3.75, x + 9.4, y + 7.5, x + 5.6, y + 11.25 }
             or way == "up" and { x + 3.75, y + 9.4, x + 7.5, y + 5.6, x + 11.25, y + 9.4 }
             or { x + 3.75, y + 5.6, x + 7.5, y + 9.4, x + 11.25, y + 5.6 }

  g:polyline(xy, 1.25, colour or theme.text_dim)
end

--
-- **A row of a card that opens where it is**, or goes somewhere else. The
-- caller keeps what is open, answers the click (`ui.click`), and draws what
-- opens under the row.
--
--   name, note   its words, and the dim ones at its right while closed
--   open         drawn open: the arrow up, the name in the heavier face
--   goes         the arrow points right: it opens another page
--   h            its height (40)
--   hot          the pointer is over it
--   first, last  at the card's top or its foot, for the corners and the rule
--
-- The card is `ui.card_ground`, a pixel taller than its rows at each end.
--
function ui.fold(g, x, y, w, spec)
  local h = spec.h or 40
  local face = spec.open and ui.type("heading") or ui.type("body")

  if spec.hot then
    local ground = theme.mix(theme.raised, theme.line_soft, 450)
    local r = (spec.first or spec.last) and ui.layout.card_r - 1 or 0

    g:fill_round(x + 1, y, w - 2, h, ground, r)
    if r > 0 and not spec.first then g:fill(x + 1, y, w - 2, r, ground) end
    if r > 0 and not spec.last then g:fill(x + 1, y + h - r, w - 2, r, ground) end
  end

  if not spec.first then g:fill(x + 1, y, w - 2, 1, theme.line_soft) end

  local cx, cw = ui.grid_column(w, 1, 2)

  if spec.name then line_text(g, x + cx, y, h, ui.fitted(spec.name, cw, face), theme.text, face) end

  if spec.note and not spec.open then
    local nx, nw = ui.grid_column(w, 3, 4)
    local body = ui.type("body")

    line_text(g, x + nx + nw - 26, y, h, ui.fitted(spec.note, nw - 26, body), theme.text_dim, body, true)
  end

  ui.arrow(g, x + w - 14 - 15, y + h // 2 - 7, spec.goes and "go" or spec.open and "up" or "down")
  return h
end

--
-- **A device's card**: its picture at the left, its maker small above its
-- model large and a line of facts under them, and at the right what it is
-- doing now - a list of lines, each `{ text, colour, face }`, the first the
-- largest - as Monitor's processor card has it. Network Monitor's card is
-- the network's, with its two rates; Disk Monitor's a drive's.
--
-- `spec`:
--   picture   function(g, x, y) drawing a `size` square, or nil
--   size      the picture's side (56)
--   maker, model, facts
--   now       the lines at the right
--   rates     or, in their place, columns side by side, each `{ value,
--             caption, colour }` - the value large in its colour and the
--             caption small under it: Network Monitor's in and out
--   model_face  the model's face (the type scale's `display`)
--
function ui.meter_card(g, x, y, w, h, spec)
  local size = spec.size or 56
  local big = spec.model_face or ui.type("display")
  local pad, gap = spec.inline and 14 or 20, spec.inline and 12 or 20

  g:fill_round(x, y, w, h, theme.raised, ui.layout.card_r)
  g:frame_round(x, y, w, h, theme.line_soft, ui.layout.card_r)

  local tx = x + pad

  if spec.picture then
    spec.picture(g, x + pad, y + (h - size) // 2)
    tx = x + pad + size + gap
  end

  local right = x + w - ui.layout.row_in
  local lines = spec.now or {}
  local widest, tall = 0, 0

  for _, l in ipairs(lines) do
    widest = math.max(widest, gfx.measure(l[1], l[3] or "ui"))
    tall = tall + gfx.height(l[3] or "ui")
  end

  -- The rates, right to left, each as wide as its wider line and a gap of
  -- 24 between two.
  if spec.rates then
    local at = right

    for i = #spec.rates, 1, -1 do
      local r = spec.rates[i]
      local cw = math.max(gfx.measure(r[1], big), gfx.measure(r[2] or "", "ui"))
      local ry = y + (h - gfx.height(big) - gfx.height("ui")) // 2

      g:text(at - gfx.measure(r[1], big), ry, r[1], r[3] or theme.text, theme.raised, big)
      g:text(at - gfx.measure(r[2] or "", "ui"), ry + gfx.height(big), r[2] or "",
             theme.text_dim, theme.raised, "ui")
      at = at - cw - 24
    end

    widest = right - at - 24
  end

  local room = right - (widest > 0 and widest + 16 or 0) - tx
  local th, uh, lh = gfx.height(big), gfx.height("ui"), gfx.height("label")
  local top = y + (h - (lh + th + uh + 4)) // 2

  --
  -- **Condensed** (`spec.inline`, Monitor's card, `docs/monitor.html`, 13
  -- October: "25% less tall and more condensed"): the maker small beside
  -- the model on one line rather than above it, the facts under them, and
  -- `spec.line` under those - a subtitle of words, each `{ text, colour }`,
  -- a middle dot between them, cut where the room ends.
  --
  if spec.inline then
    local parts = spec.line or {}
    local mx = tx

    top = y + (h - (th + uh + (#parts > 0 and uh or 0))) // 2

    if (spec.maker or "") ~= "" then
      local maker = spec.maker

      g:text(tx, top + th - lh - 1, maker, theme.text_dim, theme.raised, "label")
      mx = tx + gfx.measure(maker, "label") + 6
    end

    g:text(mx, top, ui.fitted(spec.model or "", math.max(0, room - (mx - tx)), big), theme.text, theme.raised, big)
    g:text(tx, top + th, ui.fitted(spec.facts or "", room, "ui"), theme.text_dim, theme.raised, "ui")

    local lx, dot = tx, " \u{b7} "

    for i, part in ipairs(parts) do
      local word = (i > 1 and dot or "") .. part[1]

      if lx + gfx.measure(word, "ui") > tx + room then break end

      if i > 1 then
        g:text(lx, top + th + uh, dot, theme.text_dim, theme.raised, "ui")
        lx = lx + gfx.measure(dot, "ui")
      end

      g:text(lx, top + th + uh, part[1], part[2] or theme.text_dim, theme.raised, "ui")
      lx = lx + gfx.measure(part[1], "ui")
    end
  elseif (spec.maker or "") ~= "" then
    g:text(tx, top, ui.fitted(spec.maker, room, "label"), theme.text_dim, theme.raised, "label")
  end

  if not spec.inline then
    g:text(tx, top + lh, ui.fitted(spec.model or "", room, big), theme.text, theme.raised, big)
    g:text(tx, top + lh + th + 4, ui.fitted(spec.facts or "", room, "ui"), theme.text_dim, theme.raised, "ui")
  end

  local ly = y + (h - tall) // 2

  for _, l in ipairs(lines) do
    local face = l[3] or "ui"

    g:text(right - gfx.measure(l[1], face), ly, l[1], l[2] or theme.text, theme.raised, face)
    ly = ly + gfx.height(face)
  end
end

--
-- **A page of cards**: groups of rows, each a name above a rounded card,
-- every row the drawings' 11 + what is in it + 11 and 48 at the least, its
-- name on the left and its control against the right.
--
--   ui.cards{ x = 0, y = L.head, w = W, h = H - L.head,
--             groups = {
--               { name = "Output", rows = {
--                   { label = "Master", control = ui.slider{ value = 70 } },
--                   { label = "Mute", control = ui.switch{} },
--                   { label = "Rate", note = "what the card runs at",
--                     value = "44100 Hz" } } } },
--             foot = "Test tone plays a second of A." }
--
-- A row may also have an `icon`, an application's picture, and a `lead`,
-- dim words in a column before its name. A group may have a `note` under
-- its card, `actions`, buttons under it at the right, and a `banner`,
-- `{ icon, ink, title, note, control }`, in place of a card.
--
-- `scrolls = true` lets a page be taller than its view.
--
-- A row's `control` is placed; with `fill = true` it takes the width left
-- after the row's name. `value` is words on the right in the dim `ui` face.
-- `width` caps the column, centred, as Preferences' 470 does.
--
-- Call `set(groups, foot)` to show other rows: a page is rebuilt, not
-- edited, because the rows are what the application knows.
--
function ui.cards(spec)
  -- Before the view is made, for the reason `ui.header` gives.
  spec.follow = spec.follow or { "left", "right", "top", "bottom" }

  local v = ui.view(spec)
  v.cards = {}

  --
  -- **The words on the cards select by a drag** and copy (`docs/clipboard.md`
  -- C3): a row's name, its note and its value - an address, a key, a
  -- version - are labels drawn through one selection, and pass the pointer
  -- to the cards under them. The controls answer for themselves as before.
  --
  -- Focusable only once pressed on, so a window's first focus and its Tab
  -- order stay on its controls until a person has chosen the words.
  --
  local sel = ui.selection()

  v.selection = sel

  local function selectable(label)
    label.sel, label.passes = sel, true
    return label
  end

  local base_hit = v.hit

  function v:hit(x, y)
    local target, lx, ly = base_hit(self, x, y)

    if target == self then self.focusable = true end

    return target, lx, ly
  end

  -- Begun in `paint` rather than `draw`: an application may draw the
  -- cards' ground its own way (This Machine does), and the words are
  -- drawn after it either way, as children.
  local base_paint = v.paint

  function v:paint(g)
    sel:begin()
    return base_paint(self, g)
  end

  function v:mouse(action, x, y) return sel:pointer(action, x, y) end
  function v:edit(kind) return sel:edit(kind) end
  function v:can_edit(kind) return sel:can_edit(kind) end

  function v:column()
    local room = self.w - 2 * L.page_side
    local width = self.width and math.min(self.width, room) or room

    return L.page_side + (room - width) // 2, width
  end

  --
  -- A page taller than its view, with `scrolls`: the wheel and a bar at the
  -- right move its rows. `scroll` is how far down it is, in pixels. `below`
  -- returns the height of what the window keeps under the cards, and
  -- `on_place` is told when the rows have moved, to move that too.
  --
  v.scroll = v.scroll or 0

  local bar = ui.view{ x = 0, y = 0, w = ui.SCROLL_W + 4, h = 1, hidden = true }

  local function whole(self) return (self.page_h or 0) + (self.below and self:below() or 0) + L.page_foot end
  local function most(self) return self.scrolls and math.max(0, whole(self) - self.h) or 0 end

  -- Where each row is with the page at its top.
  local function remember(self)
    for _, c in ipairs(self.children) do c.base_y = c.y end
    for _, k in ipairs(self.cards) do k.base_y, k.base_rules = k.y, { table.unpack(k.rules) } end

    if self.scrolls then self:add(bar) end
    self:place()
  end

  function v:place()
    if not self.scrolls then return end

    self.scroll = math.max(0, math.min(most(self), self.scroll))

    for _, c in ipairs(self.children) do
      if c.base_y and c ~= bar then c.y = c.base_y - self.scroll end
    end

    for _, k in ipairs(self.cards) do
      k.y = k.base_y - self.scroll
      for i, at in ipairs(k.base_rules) do k.rules[i] = at - self.scroll end
    end

    bar.hidden = most(self) == 0
    bar.x, bar.y, bar.h = self.w - bar.w, 0, self.h
    if self.on_place then self:on_place() end
  end

  local function scroll_to(self, to)
    to = math.max(0, math.min(most(self), to))
    if to == self.scroll then return false end

    self.scroll = to
    self:place()
    return true
  end

  function v:wheel(n)
    return self.scrolls and scroll_to(self, self.scroll - n * ui.WHEEL_ROWS * 16) or false
  end

  function bar:draw(g) ui.scrollbar(g, self.w, self.h, whole(v), v.h, v.scroll + 1) end

  function bar:mouse(action, x, y)
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, whole(v), v.h, v.scroll + 1)

    if to == nil then return false end

    scroll_to(v, to - 1)
    return true
  end

  -- An application's picture before a row's name.
  local ICON_W = 26

  local function picture(x, y, name)
    local p = ui.view{ x = x, y = y, w = ICON_W, h = ICON_W }

    p.passes = true
    function p:draw(g) g:icon(0, 0, name .. ".png", ICON_W) end
    return p
  end

  -- One group's rows in their card. Returns where the card ends.
  local function put_card(self, group, cx, width, y)
    local card = { y = y, rules = {} }
    local rows = group.rows or {}
    local pad = group.compact and 8 or L.row_pad
    local least = group.compact and 40 or L.row_min

    y = y + 1

    for i, row in ipairs(rows) do
      local c = row.control
      local right = cx + width - 1 - L.row_in
      local left = cx + 1 + L.row_in

      if c then c.row_words = c.row_words or row.label end
      if row.icon then left = left + ICON_W + 12 end
      if row.lead then left = left + (group.lead_w or 48) end

      local name_w = row.label and gfx.measure(row.label, "label") or 0
      local ch = c and c.h or (row.value and gfx.height() or 0)

      -- What the row's words have beside its control, known before
      -- either is placed: a note wraps to it, and the row is as tall
      -- as its lines - a note cut off mid-word says nothing.
      local beside = row.value and gfx.measure(tostring(row.value)) or 0
      if c and c.fill then
        beside = right - (left + (name_w > 0 and (row.name_w or name_w)
                                  + L.row_in or 0))
      elseif c then
        beside = c.w + (row.value and beside + L.row_in or 0)
      end
      local room = right - (beside > 0 and beside + L.row_in or 0) - left
      local notes = row.note and ui.wrapped(row.note, room, "ui") or {}
      local words = (row.label and row.label ~= "" and L.line or 0)
                    + #notes * L.note
      local h = math.max(least - ((i < #rows) and 1 or 0),
                         2 * pad + math.max(words, ch))
      local taken = 0

      -- A row's control is called what the row is called - `switch/Wi-Fi`
      -- - when it has no words of its own (`window:controls`).
      if c and row.label and row.label ~= "" and c.label == nil and c.name == nil then
        c.label = row.label
      end

      if c then
        if c.fill then
          local from = left + (name_w > 0 and (row.name_w or name_w)
                               + L.row_in or 0)
          c.x, c.w = from, right - from
        else
          c.x = right - c.w
        end

        c.y = y + (h - c.h) // 2
        self:add(c)
        taken = (c.fill and (right - c.x) or c.w) + (row.value and L.row_in or 0)
      end

      if row.value then
        local vw = gfx.measure(tostring(row.value))
        local vh = gfx.height()

        taken = taken + vw
        self:add(selectable(ui.label{ x = right - taken, y = y + (h - vh) // 2,
                                 w = vw + 2, text = tostring(row.value),
                                 color = theme.text_dim, role = "ui" }))
      end

      room = right - (taken > 0 and taken + L.row_in or 0) - left
      local top = y + (h - words) // 2

      if row.icon then self:add(picture(cx + 1 + L.row_in, y + (h - ICON_W) // 2, row.icon)) end

      if row.lead then
        self:add(selectable(ui.label{ x = left - (group.lead_w or 48), y = y + (h - gfx.height()) // 2,
                                      w = group.lead_w or 48, text = row.lead,
                                      color = theme.text_dim, role = "ui" }))
      end

      if row.label and row.label ~= "" then
        self:add(selectable(ui.label{ x = left,
                                 y = top + (L.line - gfx.height("label")) // 2,
                                 w = c and c.fill and (row.name_w or name_w)
                                     or room,
                                 text = row.label, role = "label" }))
      end

      for n, line in ipairs(notes) do
        self:add(selectable(ui.label{ x = left,
                                 y = top + L.line + (n - 1) * L.note
                                     + (L.note - gfx.height()) // 2,
                                 w = room, text = line,
                                 color = theme.text_dim, role = "ui" }))
      end

      y = y + h

      if i < #rows then
        card.rules[#card.rules + 1] = y
        y = y + 1
      end
    end

    y = y + 1
    card.h = y - card.y
    self.cards[#self.cards + 1] = card

    return y
  end

  -- Dim words under a card. Returns where they end.
  local function put_note(self, words, cx, width, y)
    for _, line in ipairs(ui.wrapped(words, width - 3, "ui")) do
      self:add(ui.label{ x = cx + 3, y = y, w = width - 3, text = line,
                         color = theme.text_dim, role = "ui" })
      y = y + gfx.height() + 3
    end

    return y
  end

  -- Buttons under a card, against its right edge.
  local function put_actions(self, buttons, cx, width, y)
    local x, tall = cx + width, 0

    for i = #buttons, 1, -1 do
      local b = buttons[i]

      x = x - b.w
      b.x, b.y = x, y
      x, tall = x - 8, math.max(tall, b.h)
      self:add(b)
    end

    return y + tall
  end

  -- What the page is about, before its cards. Returns where it ends.
  local function put_banner(self, b, cx, width, y)
    local TILE, c = 44, b.control
    local left = cx + TILE + 14
    local room = width - TILE - 14 - (c and c.w + 14 or 0)
    local notes = ui.wrapped(b.note or "", room, "ui")
    local th = gfx.height("title")
    local words = th + 2 + #notes * L.note
    local h = math.max(TILE, words)
    local tile = ui.view{ x = cx, y = y + (h - TILE) // 2, w = TILE, h = TILE }

    function tile:draw(g)
      local ink = theme[b.ink or "accent"]

      g:fill_round(0, 0, self.w, self.h, theme.mix(theme.window, ink, 130), theme.radius.card)
      g:line_icon((self.w - 23) // 2, (self.h - 23) // 2, b.icon, ink, 23)
    end

    self:add(tile)

    local top = y + (h - words) // 2

    self:add(ui.label{ x = left, y = top, w = room, text = b.title, role = "title" })

    for i, line in ipairs(notes) do
      self:add(ui.label{ x = left, y = top + th + 2 + (i - 1) * L.note, w = room, text = line,
                         color = theme.text_dim, role = "ui" })
    end

    if c then
      c.x, c.y = cx + width - c.w, y + (h - c.h) // 2
      self:add(c)
    end

    return y + h
  end

  function v:set(groups, foot)
    for i = #self.children, 1, -1 do self.children[i] = nil end

    self.groups, self.foot = groups or self.groups or {}, foot or self.foot
    self.cards = {}

    local cx, width = self:column()
    local y = L.page_top

    for gi, group in ipairs(self.groups) do
      if gi > 1 then y = y + L.between end

      if group.name and group.name ~= "" then
        self:add(selectable(ui.label{ x = cx + 3,
                                 y = y + (L.group - gfx.height("heading")) // 2,
                                 w = width - 3, text = group.name,
                                 role = "heading" }))
        y = y + L.to_card
      end

      if group.banner then y = put_banner(self, group.banner, cx, width, y) end

      if group.rows or not (group.banner or group.actions) then
        y = put_card(self, group, cx, width, y)
      end

      if group.note then y = put_note(self, group.note, cx, width, y + 10) end
      if group.actions then y = put_actions(self, group.actions, cx, width, y + 14) end
    end

    -- Where the last card ends, for a window that puts something of its own
    -- under the cards - a list, a log - at the drawings' spacing.
    self.content_h = y

    --
    -- The page's note, wrapped at word boundaries to the column: a label is
    -- clipped at its width, and a sentence that stops mid-word with no sign
    -- it did is the kind of thing this widget exists to prevent.
    --
    if self.foot and self.foot ~= "" then y = put_note(self, self.foot, cx, width, y + 10) end

    self.page_h = y
    remember(self)
    self.built_w = self.w
  end

  --
  -- Built again when the width changes, because the column and every
  -- control against its right edge move with it.
  --
  function v:measure()
    if self.built_w ~= self.w and self.groups then self:set() end
    self:place()
  end

  function v:draw(g)
    local cx, width = self:column()

    g:fill(0, 0, self.w, self.h, "window")

    for _, c in ipairs(self.cards) do
      g:fill_round(cx, c.y, width, c.h, theme.sunken, L.card_r)
      g:frame_round(cx, c.y, width, c.h, theme.line_soft, L.card_r)

      for _, at in ipairs(c.rules) do
        g:fill(cx + 1, at, width - 2, 1, theme.line_soft)
      end
    end
  end

  if v.groups then v:set(v.groups, v.foot) end

  return v
end

--------------------------------------------------------------------------
-- **Several chosen** (`docs/mailrework.md` R3, decision 3): which rows of a
-- list are chosen, and how a press, Shift, Control and the arrows change
-- that - written once, for `ui.list` with `many`, and for a window that
-- draws its own rows and wants the same rules (Mail's list until it is a
-- `ui.list`, Tracker's later).
--
--   local c = ui.list_choice(function(item) return item.path end)
--   c:press(items, n, mods)    a press on row `n`: alone, Control adds or
--                              takes it away, Shift reaches it from the
--                              anchor; true when the chosen set changed
--   c:move(items, by, mods)    the arrows: the cursor moved, alone or, with
--                              Shift, the set stretched to it
--   c:all(items)  c:only(items, n)  c:clear()
--   c:has(item)  c:count()  c:list(items)   the set, in the list's order
--   c:keep(items)              what is no longer in `items` let go
--   c.cursor                   the row the keyboard is on, an index
--
-- **Kept by key, never by row**, as Tracker's marks are: a list sorted or
-- refreshed under the person keeps what they chose. The key is the item's
-- text when no `key_of` is given, as `checks` is.
--
-- Modifiers are `ui.SHIFT` and `ui.CTRL`, as a key's are.
--------------------------------------------------------------------------

function ui.list_choice(key_of)
  key_of = key_of or tostring

  local c = { set = {}, n = 0, anchor = nil, cursor = nil }

  local function index_of(items, key)
    if key == nil then return nil end

    for i, it in ipairs(items) do
      if key_of(it) == key then return i end
    end

    return nil
  end

  local function recount(self)
    local n = 0

    for _ in pairs(self.set) do n = n + 1 end
    self.n = n
  end

  function c:has(item) return item ~= nil and self.set[key_of(item)] == true end
  function c:count() return self.n end

  function c:clear()
    self.set, self.n, self.anchor, self.cursor, self.cursor_key = {}, 0, nil, nil, nil
  end

  function c:only(items, n)
    local item = items[n]

    if not item then return false end

    local was = self.n == 1 and self.set[key_of(item)]

    self.set, self.n = { [key_of(item)] = true }, 1
    self.anchor, self.cursor, self.cursor_key = key_of(item), n, key_of(item)

    return not was
  end

  function c:toggle(items, n)
    local item = items[n]

    if not item then return false end

    local key = key_of(item)

    self.set[key] = (not self.set[key]) or nil
    self.n = self.n + (self.set[key] and 1 or -1)
    self.anchor, self.cursor, self.cursor_key = key, n, key
    return true
  end

  -- From the anchor to `n`, and nothing else: Shift-press twice in a row
  -- moves the far end, as every desktop's list does.
  function c:extend(items, n)
    if not items[n] then return false end

    local from = index_of(items, self.anchor) or n

    self.set = {}

    for i = math.min(from, n), math.max(from, n) do self.set[key_of(items[i])] = true end

    if not self.anchor then self.anchor = key_of(items[n]) end

    self.cursor, self.cursor_key = n, key_of(items[n])
    recount(self)
    return true
  end

  function c:all(items)
    self.set = {}

    for _, it in ipairs(items) do self.set[key_of(it)] = true end

    recount(self)

    if not self.cursor and items[1] then
      self.cursor, self.anchor, self.cursor_key = 1, key_of(items[1]), key_of(items[1])
    end

    return true
  end

  function c:press(items, n, mods)
    mods = mods or 0

    if mods & ui.CTRL ~= 0 then return self:toggle(items, n) end
    if mods & ui.SHIFT ~= 0 then return self:extend(items, n) end

    return self:only(items, n)
  end

  -- From the item the cursor is on, which other items arriving or leaving
  -- may have moved.
  function c:move(items, by, mods)
    local at = items[self.cursor or 0]

    if self.cursor_key and not (at and key_of(at) == self.cursor_key) then
      self.cursor = index_of(items, self.cursor_key) or self.cursor
    end

    local n = math.max(1, math.min(#items, (self.cursor or 0) + by))

    if not items[n] then return false end

    if (mods or 0) & ui.SHIFT ~= 0 then return self:extend(items, n) end

    return self:only(items, n)
  end

  function c:list(items)
    local out = {}

    for _, it in ipairs(items) do
      if self.set[key_of(it)] then out[#out + 1] = it end
    end

    return out
  end

  --
  -- The cursor stays on the item it was on, found again by key, when that
  -- item is still there. It went to the first chosen row, so a refresh
  -- between two Shift-Downs put it back on the anchor and the second
  -- reached two again (`testing.md` 18.1153) - every refresh `maild`
  -- sends after a message is marked seen.
  --
  function c:keep(items)
    local here = {}
    local was_key = self.cursor_key

    for _, it in ipairs(items) do here[key_of(it)] = true end

    for key in pairs(self.set) do
      if not here[key] then self.set[key] = nil end
    end

    if self.anchor and not here[self.anchor] then self.anchor = nil end

    recount(self)
    self.cursor = was_key and here[was_key] and index_of(items, was_key) or nil

    if not self.cursor then
      for i, it in ipairs(items) do
        if self.set[key_of(it)] then self.cursor = self.cursor or i end
      end
    end

    self.cursor_key = self.cursor and key_of(items[self.cursor]) or nil
  end

  return c
end

--------------------------------------------------------------------------

function ui.list(spec)
  local v = ui.view(spec)
  --
  -- **How tall a row is, asked rather than remembered.**
  --
  -- Every one of these was `GH`, which is `gfx.font.h` as it stood when
  -- this file loaded - and in an application that is *before* the desktop
  -- has said what its faces are, because the faces arrive in the reply to
  -- the window this kit is about to open. So a list drew rows 16 pixels
  -- apart and put 23-pixel text in them, and the rows above and below the
  -- selected one were cut into. Diego photographed it in the Appearance
  -- panel's font list on 20 September: "each row should be able to show the
  -- contents without any overlapping on the other rows below or above".
  --
  -- Exactly `gfx.height()` and no padding: under the 8x16 bitmap it is 16,
  -- which is what `GH` was, so nothing that was measured against that face
  -- moves - and under a proportional face it is however tall that face is,
  -- which is the whole of the fix.
  --
  --
  -- **And then fixed, the way that fix should have gone** (`roadmap.md`
  -- 5x). A row that is as tall as its face grows when the face does, and
  -- the list's neighbours do not - so on 22 September a theme that padded
  -- rows, and faces at 16, moved and broke windows that place their widgets
  -- at fixed positions. A row is `theme.metrics.row` in every look - 24
  -- then, 32 since the drawings' sizes (0.10.149) - and the words are
  -- centred in it by the face in force, which is what
  -- keeps Diego's 20 September photograph from coming back - the rows no
  -- longer overlap because the faces the looks carry fit them
  -- (`tools/test_theme.lua`).
  --
  --
  -- **A row of its owner's height** (`row_h`), for a row its owner draws
  -- (`draw_row`, below): Mail's three lines - who, the subject, the start of
  -- the text - in one row. Absent, the look's row, as above.
  --
  local function row_h() return v.row_h or ROW end

  v.h = v.h > 0 and v.h or (row_h() * 6)

  -- The same number, for a caller that places something by rows.
  function v:row_height() return row_h() end
  v.w = v.w > 0 and v.w or 200
  v.focusable = true
  v.items = v.items or {}
  v.selected = v.selected or 1
  v.top = 1

  --
  -- An optional checkbox down the left.
  --
  -- `checks` is a set keyed by the item's own text, so the caller reads the
  -- answer straight out of it without walking anything, and the set survives
  -- the list being rebuilt in a different order. Absent, and this is the
  -- plain list it has always been - which is the point of it being a field
  -- on the list rather than a widget of its own. A preferences window that
  -- wants "these, of those" should not need a second kind of list, and the
  -- three that already exist should not pay for one.
  --
  v.checks = v.checks or nil

  --
  -- **Several chosen** (`many`, `docs/mailrework.md` R3): a press chooses
  -- one row, Control-press adds or takes one away, Shift-press reaches from
  -- the last one pressed, Shift with the arrows stretches, Control-A
  -- chooses every row. `selected` stays the row the keyboard is on, so
  -- `on_select` and `on_open` are as they were; the set is
  -- `v:chosen_items()`, in the list's order, and `on_chosen(v, items)` is
  -- told each time it changes. Kept by `key_of(item)` - the item's text
  -- without one - so a list refreshed under the person keeps their choice
  -- (`ui.list_choice`, above). Without `many`, the chosen set is the
  -- selected row alone, and nothing else changes.
  --
  -- **Dragging the chosen rows**: `drag(v, items)` returns the kind, the
  -- payload and the label a drag carries (`ui.drag`); a press on a chosen
  -- row that moves four pixels starts it with every chosen row. **A drop
  -- onto a row**: `on_drop_row(v, kind, payload, item, n)`, true when it
  -- was taken - Mail's mailboxes, when a message is dropped on one.
  --
  -- **The right button**: `on_context(v, x, y, item, n)`, given in the spec,
  -- is called with the row under the pointer, which is chosen first when it
  -- was not - so the menu acts on what the person sees chosen.
  --
  v.choice = ui.list_choice(v.key_of)

  local function chosen_changed(self)
    if self.on_chosen then self.on_chosen(self, self:chosen_items()) end
  end

  function v:chosen_items()
    if not self.many then
      local item = self.items[self.selected]

      return item ~= nil and { item } or {}
    end

    return self.choice:list(self.items)
  end

  function v:chosen_count() return #self:chosen_items() end

  function v:is_chosen(n)
    if not self.many then return n == self.selected end

    return self.choice:has(self.items[n])
  end

  -- Chosen from outside: `{ item, ... }`, or nil for none. The first of
  -- them becomes the row the keyboard is on.
  function v:choose(items)
    local key = self.key_of or tostring
    local want, first = {}, nil

    for _, it in ipairs(items or {}) do want[key(it)] = true end

    self.choice:clear()

    for i, it in ipairs(self.items) do
      if want[key(it)] then
        first = first or i
        if self.many then self.choice:toggle(self.items, i) end
      end
    end

    if first then
      self.selected = first
      self.choice.cursor, self.choice.anchor = first, key(self.items[first])
      self.choice.cursor_key = self.choice.anchor
    end

    chosen_changed(self)
  end

  function v:choose_all()
    if not self.many then return false end

    self.choice:all(self.items)
    chosen_changed(self)
    return true
  end

  -- Control-A arrives as the desktop's Select All (`wm/keys.lua`), handed
  -- to whatever has the keyboard: every row, in a list that takes several.
  --
  -- **Copy is the chosen rows' words** (`docs/clipboard.md` C2), a line a
  -- row, a table's columns separated by tabs (`ui.row_text`). A list whose
  -- rows are more than words - files - is handed them by `rows_copied` and
  -- copies what it likes. Cut and Paste are the window's (`on_edit`): only
  -- the application knows what a row pasted into its list would mean.
  function v:edit(kind)
    if kind == "selectall" then return self:choose_all() end

    if kind == "copy" then
      local chosen = self:chosen_items()

      if #chosen == 0 then return false end

      local lines = {}

      for i, it in ipairs(chosen) do lines[i] = ui.row_text(self, it) end

      local text = table.concat(lines, "\n")

      if self.rows_copied then return self.rows_copied(self, chosen, text) and true or false end

      return wmproto.copy(text) and true or false
    end

    return false
  end

  function v:can_edit(kind)
    if kind == "copy" then return #self:chosen_items() > 0 end
    if kind == "selectall" then return self.many and #(self.items or {}) > 0 end
    return false
  end

  -- The row at `y`, in the list's own coordinates; nil between rows and
  -- past the last.
  function v:row_at(y)
    local row = (y - 2) // row_h()
    local n = self.top + row

    if row < 0 or row >= (self.rows or ((self.h - 4) // row_h())) or not self.items[n] then
      return nil
    end

    return n
  end

  if v.on_context then
    local theirs = v.on_context

    v.on_context = function(self, x, y)
      local n = self:row_at(y)

      if n and not self:is_chosen(n) then
        self.selected = n
        if self.many then self.choice:only(self.items, n) end
        chosen_changed(self)
      end

      return theirs(self, x, y, n and self.items[n], n)
    end
  end

  if v.on_drop_row then
    function v:drop(kind, payload, _, y)
      local n = self:row_at(y)

      if not n then return false end

      return self.on_drop_row(self, kind, payload, self.items[n], n) and true or false
    end
  end

  -- Published by name (`window:controls`) when it has one: `read` says the
  -- chosen rows by their text, `|` between them, and `write` chooses the
  -- rows so named - so a script, and a test, reads and sets the chosen set
  -- as a person sees it.
  v.control = v.control or "list"

  function v:draw(g)
    local flat = theme.flat

    --
    -- **In a flat look, the drawings' list** (`docs/apps.html`): a card
    -- with the cards' corner and rule, the chosen row a rounded fill in
    -- `line_soft` with the words left as they are - the sidebar's chosen
    -- row, since both say "this one" - and the ring round the card when
    -- the keyboard is in it.
    --
    --
    -- `bare` is a list inside something that is already a card -
    -- Preferences' Startup row - which draws no second card round itself.
    --
    if flat and self.bare then
      g:fill(0, 0, self.w, self.h, theme.sunken)

      if self.focused and self.keyed then
        g:frame_round(0, 0, self.w, self.h, theme.ring, 7)
      end
    elseif flat then
      g:fill_round(0, 0, self.w, self.h, theme.sunken, theme.radius.card)
      g:frame_round(0, 0, self.w, self.h,
                    self.focused and self.keyed and theme.ring
                    or theme.line_soft, theme.radius.card)
    else
      -- A well: content lives in here, and the bevel says so. The focus
      -- ring goes inside it rather than over it, so a focused field is
      -- still visibly a field.
      g:sunken(0, 0, self.w, self.h, "sunken")

      if self.focused and self.keyed then
        g:frame(1, 1, self.w - 2, self.h - 2, "ring")
      end
    end

    -- `none`, the words a list with nothing in it shows.
    if self.none and #self.items == 0 then
      g:text(10, 2 + (row_h() - gfx.height()) // 2, self.none, theme.text_dim)
    end

    local rows = (self.h - 4) // row_h()

    --
    -- Follow the selection when it *moves*, and not on every pass.
    --
    -- This used to run unconditionally, which made the scrollbar useless the
    -- moment anything was selected: pick the last wallpaper in a list, drag
    -- the bar up, and the next repaint sees `selected` below the window and
    -- pulls `top` straight back down. Scrolled to the end and stuck there.
    --
    -- The two are different intentions. Moving the selection with the
    -- keyboard should bring the view along - that is what this is for.
    -- Moving the view with the bar is a decision about the *view*, and it
    -- should hold until the selection moves again.
    --
    if self.selected ~= self.followed then
      if self.selected < self.top then self.top = self.selected end
      if self.selected > self.top + rows - 1 then
        self.top = self.selected - rows + 1
      end

      self.followed = self.selected
    end

    -- And never past the end: the keyboard can only move the selection, but
    -- the bar and the wheel move `top` directly.
    if self.top > #self.items - rows + 1 then
      self.top = #self.items - rows + 1
    end

    if self.top < 1 then self.top = 1 end

    self.rows = rows
    self.bar = draw_scrollbar(g, self.w, self.h, #self.items, rows, self.top)

    -- The rows stop where the bar starts, or the last column of every long
    -- item would be drawn underneath it.
    local room = self.w - 4 - (self.bar and SCROLL_W + 2 or 0)

    for i = 0, rows - 1 do
      local n = self.top + i
      local item = self.items[n]

      if item then
        local y = 2 + i * row_h()
        local on = self:is_chosen(n)
        local bg = on and (flat and theme.line_soft or theme.accent)
                   or theme.sunken

        if on and flat then
          g:fill_round(4, y, room - 4, row_h(), bg, 6)
        elseif on then
          g:fill(2, y, room, row_h(), bg)
        end

        -- The row's words centred in it; the selection above fills the
        -- whole row, as a row is one thing.
        local tx = flat and 12 or 8

        if self.checks and flat then
          --
          -- The kit's checkbox as a flat look draws it: 18 across with a
          -- radius of 4, a white well in a rule, and ticked the accent with
          -- a white check.
          --
          local box = 18
          local by = y + (ROW - box) // 2
          local on_ = self.checks[tostring(item)]

          if on_ then
            g:fill_round(12, by, box, box, theme.accent, 4)
            g:line_icon(12 + (box - 15) // 2, by + (box - 15) // 2, "check",
                        0xffffffff)
          else
            g:fill_round(12, by, box, box, theme.sunken, 4)
            g:frame_round(12, by, box, box, theme.line, 4)
          end

          tx = 12 + box + 12
        elseif self.checks then
          local box = 16
          local by = y + (ROW - box) // 2

          g:sunken(4, by, box, box, "sunken")

          if self.checks[tostring(item)] then
            g:fill(6, by + 2, box - 4, box - 4, theme.good)
          end

          tx = 4 + box + 6
        end

        --
        -- **A row its owner draws whole** (`draw_row`): the list has filled
        -- it as chosen or not, and the owner draws everything in it, in a
        -- row `row_h` tall - `draw_row(v, g, item, x, y, w, h, on, n)`.
        --
        if self.draw_row then
          self:draw_row(g, item, tx, y, room - tx, row_h(), on, n)
          goto drawn
        end

        y = y + centred(ROW)

        --
        -- **A row a caller draws**, when it has fields rather than a name:
        -- the Open and Save window's Name, Size and Kind. Everything else a
        -- list does - which row, scrolling, the selection - stays here.
        --
        if self.draw_item then
          self:draw_item(g, item, tx, y, room - tx, on)
        else
          g:text(tx, y, tostring(item),
                 (on and not flat) and theme.text_on or theme.text, bg)
        end
      end

      ::drawn::
    end
  end

  -- Three rows a notch, and the selection stays where it was: the wheel
  -- moves the view, as the bar does, and `draw` holds it inside the list.
  function v:wheel(n)
    self.top = self.top - n * ui.WHEEL_ROWS
    if self.top < 1 then self.top = 1 end
    return true
  end

  function v:key(c)
    --
    --
    -- **`arrows_choose` - moving the selection chooses it.** Off by
    -- default, because a list of files is a list you arrow through to reach
    -- the one you want, and opening each on the way past would be
    -- unbearable. On for a list that *is* navigation, where the arrows are
    -- how you look at things: Preferences' sidebar, where a page that waits
    -- for Enter is a window whose categories cannot be browsed at all.
    --
    -- Opt-in rather than the default, so `ui.list`'s every other caller -
    -- Tracker, the Open panel, the launcher editor - behaves exactly as it
    -- did.
    --
    -- **Not `follow`, which this was called for one build.** A view already
    -- has a `follow`: the list of edges it keeps its distance to when its
    -- parent is resized. Setting it to `true` made `#self.follow` a length
    -- of a boolean, and Preferences died on its first arrow key. A name the
    -- kit already uses for something else is not a name.
    --
    local function moved(self_)
      if self_.arrows_choose and self_.on_select then
        self_.on_select(self_, self_.items[self_.selected], self_.selected)
      end

      return true
    end

    --
    -- **Several chosen**: an arrow chooses the row it reaches alone, and
    -- Shift with it stretches the set from the anchor. Control-A is the
    -- desktop's Select All (`v:edit`); byte 1, from a window manager that
    -- left it a key, is taken the same.
    --
    if self.many then
      local k, mods = ui.keyparts(c)

      if c == 1 then return self:choose_all() end

      if (k == ui.UP or k == ui.DOWN) and (mods & ~ui.SHIFT) == 0 then
        if not self.choice.cursor then self.choice.cursor = self.selected end

        self.choice:move(self.items, k == ui.UP and -1 or 1, mods)
        self.selected = self.choice.cursor or self.selected
        chosen_changed(self)
        return moved(self)
      end
    end

    -- Arrows arrive already decoded, as negative codes. See `dispatch`.
    if c == -1 then
      self.selected = math.max(1, self.selected - 1)
      return moved(self)
    end

    if c == -2 then
      self.selected = math.min(#self.items, self.selected + 1)
      return moved(self)
    end

    -- Space, because a checklist you can reach with the arrows and cannot
    -- tick with the keyboard is a checklist you have to use the mouse for.
    if c == 32 and self.checks then
      local key = tostring(self.items[self.selected])

      if key then
        self.checks[key] = (not self.checks[key]) or nil

        if self.on_toggle then self.on_toggle(self, key, self.checks[key]) end
      end

      return true
    end

    if c == 10 or c == 13 then
      if self.on_select then
        self.on_select(self, self.items[self.selected], self.selected)
      end

      if self.on_open then
        self.on_open(self, self.items[self.selected], self.selected)
      end

      return true
    end

    return false
  end

  --
  -- Press picks the row, release on that same row chooses it.
  --
  -- Two steps rather than one so that pressing on the wrong row and sliding
  -- to the right one before letting go does what you meant, which is the
  -- same bargain the button makes.
  --
  function v:mouse(action, x, y, mods)
    local rows = self.rows or ((self.h - 4) // row_h())

    --
    -- The bar first, because it sits over the right-hand end of every row
    -- and a click there is not a click on an item.
    --
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h,
                                  #self.items, rows, self.top)

    if to then
      self.top = to

      return true
    end

    --
    -- **A drag of the chosen rows**, once the pointer has gone four pixels
    -- from where a chosen row was pressed. After it starts, the desktop has
    -- the pointer until the drop, and the release here means nothing.
    --
    local held = self.held

    if held and action == "move" and not held.dragging
       and (math.abs(x - held.x) >= 4 or math.abs(y - held.y) >= 4) then
      held.dragging = true

      local kind, payload, label = self.drag(self, self:chosen_items())

      if kind and self.window then ui.drag(self.window, kind, payload, label) end

      return true
    end

    if held and held.dragging then
      if action == "release" then self.held = nil end
      return true
    end

    local row = (y - 2) // row_h()
    local n = self.top + row

    if row < 0 or n > #self.items then return true end

    --
    -- The box is its own target. Pressing it toggles and does not select,
    -- because a checklist is read down the boxes and a selection moving
    -- under your eye while you tick things is noise.
    --
    -- The flat look's box is 12 in and 18 across (`draw` above).
    local box_end = theme.flat and (12 + 18 + 4) or (4 + 16 + 2)

    -- A box ticks on the release over the box it was pressed on.
    if self.checks and action == "press" and x < box_end then
      self.ticking = n
      return true
    end

    if self.ticking then
      if action == "release" then
        local held = self.ticking

        self.ticking = nil

        if n == held and x >= 0 and x < box_end then
          local key = tostring(self.items[n])

          self.checks[key] = (not self.checks[key]) or nil

          if self.on_toggle then self.on_toggle(self, key, self.checks[key]) end
        end
      end

      return true
    end

    --
    -- **Several chosen**: the press decides, by its modifiers. A plain
    -- press on a row already among several chosen waits for the release -
    -- it may be the start of a drag of all of them - and only then chooses
    -- that row alone.
    --
    if self.many and action == "press" then
      mods = mods or 0
      self.held = self.drag and { x = x, y = y, n = n } or nil

      if mods == 0 and self:is_chosen(n) and self.choice:count() > 1 then
        if self.held then self.held.alone = true else self.choice:only(self.items, n) end
      elseif self.choice:press(self.items, n, mods) then
        chosen_changed(self)
      end

      self.selected = n

      -- Control and Shift change the set and open nothing.
      if mods ~= 0 then self.opened_row = nil end

      return true
    end

    if self.many and action == "move" then return true end

    if self.many and action == "release" and self.held then
      local was = self.held

      self.held = nil

      if was.alone and self.choice:only(self.items, was.n) then chosen_changed(self) end
    end

    if not self.many and self.drag and action == "press" then
      self.held = { x = x, y = y, n = n }
    end

    if action == "release" then self.held = nil end

    if action == "press" or (action == "move" and not self.drag) then
      self.selected = n
    elseif action == "release" and n == self.selected then
      if self.on_select then
        self.on_select(self, self.items[n], n)
      end

      --
      -- **A second click on the same row opens it** - `on_open`, as Enter
      -- does - the rule the tree has (`ui.md` 16.8c) and Tracker's list
      -- has always had. A list with no `on_open` behaves exactly as before.
      --
      if self.on_open then
        local now = sys.ticks()

        if n == self.opened_row and (now - (self.opened_at or 0)) < ui_again() then
          self.opened_row = nil
          self.on_open(self, self.items[n], n)
        else
          self.opened_row, self.opened_at = n, now
        end
      end
    end

    return true
  end

  return v
end

--------------------------------------------------------------------------
-- **Columns** (`docs/tracker-list.html`): a list's headings and its
-- cells, written once. Tracker drew its own, as Processes and Mail draw
-- theirs - three copies of one idea, each with the long-name-under-the-
-- next-column bug the drawing began from. Diego, on the M700, 10 October
-- 2026: "for big files the name overlaps the size", "the columns are not
-- resizable".
--
--   local cols = ui.columns{
--     columns = { { key = "name", title = "Name", w = 330, always = true },
--                 { key = "size", title = "Size", w = 80, align = "right" },
--                 { key = "file", title = "file", fill = true, min = 120 },
--                 { key = "added", title = "Added", w = 150, hidden = true } },
--     widest = function(col) return pixels end,   -- for a double-click's fit
--     on_change = function(cols) end,             -- widths or columns changed
--   }
--
-- **What it does**: lays the shown columns out from a list's left edge;
-- draws the headings and each cell cut with an ellipsis at its own edge,
-- numbers to the right; takes a press on a heading's edge and drags it,
-- with a guide down the list and the width beside it, every column to its
-- right moving and none changing size; fits a column to its widest entry
-- on a double-click there; offers the headings' menu - each column shown or
-- hidden, Name always - and says the whole arrangement as a line of text a
-- caller keeps where it likes (`cols:text()`, `cols:set_text()`).
--
-- **What it leaves to the list**: the rows, the selection, sorting, and
-- where the arrangement is kept. Name never goes narrower than 120 and the
-- rest than 60, nor any column than its heading with the sort's arrow; a
-- column that `fill`s takes what the others leave of the list (Processes'
-- file) and its edge is not dragged. Wider than the list, it scrolls a
-- column at a time with the first held in place, so nothing is ever drawn
-- cut by the list's edge rather than by an ellipsis.
--
-- `squeeze = true` makes the columns narrower than asked, down to their
-- `min` and their headings, before the list has to scroll: each gives in
-- proportion to what it can. `plain = true` draws no line between headings.
--------------------------------------------------------------------------

function ui.columns(spec)
  local c = { all = {}, first = 1, drag = nil, last_edge = nil,
              widest = spec.widest, on_change = spec.on_change, role = spec.role,
              squeeze = spec.squeeze, plain = spec.plain }
  local PAD, SLOP, ARROW = 8, 4, 15
  local NO_OPTIONS = {}

  for i, d in ipairs(spec.columns or {}) do
    local min = d.min or (i == 1 and 120 or 60)

    c.all[i] = { key = d.key, title = d.title, align = d.align or "left", fill = d.fill,
                 min = min, w = math.max(min, d.w or 100), always = d.always or i == 1,
                 asked = math.max(min, d.w or 100), shown = not d.hidden, start_w = math.max(min, d.w or 100),
                 start_shown = not d.hidden }
  end

  local function changed()
    if c.on_change then c.on_change(c) end
  end

  -- A width chosen for a column: `asked` keeps it while `w` is squeezed.
  local function set_width(col, w) col.w, col.asked = w, w end

  local function chosen_width(col) return c.squeeze and col.asked or col.w end

  -- Columns made narrower by `over` pixels in all, or as far as they go.
  local function squeezed(out, over)
    local slack = 0

    for _, col in ipairs(out) do slack = slack + col.w - col.least end

    for _, col in ipairs(out) do
      if slack > 0 and over > 0 then
        local give = col.w - col.least
        local cut = math.min(give, math.ceil(over * give / slack))

        col.w, over, slack = col.w - cut, over - cut, slack - give
      end
    end
  end

  -- The columns shown, in order, each with its `x` from the list's left.
  -- The first is always there; after it, those scrolled past are not. A
  -- column that fills takes what the rest leave of `room`, when it is said.
  function c:shown(left, room)
    local out, x, n = {}, left or 0, 0
    local fixed, filling = 0, nil

    self.left = left or 0
    room = room or self.room
    self.room = room

    for _, col in ipairs(self.all) do
      if col.shown then
        n = n + 1

        -- Never narrower than its heading with the sort's arrow beside it,
        -- in whatever face the look draws headings in. Squeezed, only the
        -- heading sorted by keeps room for the arrow.
        local arrow = (not self.squeeze or self.sorted == col.key) and ARROW or 0
        local least = gfx.measure(col.title, self.role) + arrow + 2 + PAD

        col.w = math.max(self.squeeze and col.asked or col.w, least)
        col.least = math.max(col.min, least)

        if n == 1 or n > self.first then
          out[#out + 1] = col

          if col.fill then filling = col else fixed = fixed + col.w end
        else
          col.x = nil
        end
      end
    end

    if self.squeeze and room then
      squeezed(out, fixed + (filling and filling.w or 0) - room)
      fixed = 0

      for _, col in ipairs(out) do fixed = fixed + (col.fill and 0 or col.w) end
    end

    if filling then filling.w = math.max(self.squeeze and filling.least or filling.min, (room or fixed + filling.min) - fixed) end

    for _, col in ipairs(out) do
      col.x = x
      x = x + col.w
    end

    return out, x - (left or 0)
  end

  function c:get(key)
    for _, col in ipairs(self.all) do
      if col.key == key then return col end
    end
  end

  -- How far past the first column the list is scrolled, kept to what
  -- leaves the last column in `room`; true when it moved.
  function c:scroll(by, room)
    local count = 0

    for _, col in ipairs(self.all) do
      if col.shown then count = count + 1 end
    end

    local was = self.first

    self.first = math.max(1, math.min(self.first + by, count))

    -- No further than shows the last column whole.
    while self.first > 1 do
      local _, total = self:shown(0)

      if total >= room then break end

      self.first = self.first - 1
    end

    return self.first ~= was
  end

  -- Whether the columns are wider than `room`, so the list can scroll.
  function c:overflows(room)
    local total = 0

    for _, col in ipairs(self.all) do
      if col.shown then total = total + col.w end
    end

    return total > room or self.first > 1
  end

  --
  -- **A cell**: `text` in column `key` of a row at `y`, cut with an
  -- ellipsis at the column's edge - or at `o.right`, the list's, if that
  -- comes first - and against the column's right edge for numbers.
  -- `o.indent` leaves room at its left, for an icon; `o.keep_end` cuts from
  -- the front, for a path, whose end is its own name; `o.role` is the face.
  -- Its `x`, or nil when the column is not shown.
  --
  function c:cell(g, key, y, text, fg, bg, o)
    local col = self:get(key)

    o = o or NO_OPTIONS

    if not col or not col.x then return nil end

    local right, role, indent = o.right, o.role, o.indent
    local x = col.x + (indent or 0)
    local room = col.x + col.w - PAD - x

    -- Past the list's edge: the first column cut there, any other left
    -- out whole - the arrows say there is more - rather than a stub.
    if right and col.x + col.w > right then
      if col ~= self.all[1] then return nil end

      room = right - x - PAD
    end

    if room < 8 then return col.x end

    text = ui.fitted(text, room, role, o.keep_end)

    if col.align == "right" then
      g:text(col.x + col.w - PAD - gfx.measure(text, role), y, text, fg, bg, role)
    else
      g:text(x, y, text, fg, bg, role)
    end

    return col.x
  end

  --
  -- **The headings**, in a band `h` tall at `y`: each title cut to its
  -- column, the sort's mark on the one sorted by, and a hairline at each
  -- edge so there is something to see where a drag begins.
  --
  function c:headings(g, left, y, h, right, ground, sort_by, reversed)
    self.sorted = sort_by

    local shown = self:shown(left, right - left)

    self.right = right
    local ty = y + (h - gfx.height(self.plain and self.role or nil)) // 2

    --
    -- The column sorted by has its heading in the text's colour and an
    -- arrow saying which way - an order you cannot see is an order you
    -- cannot trust (Processes said it first). The arrow goes on the side
    -- the words start from, so a column of numbers keeps its heading over
    -- its last digit.
    --
    for i, col in ipairs(shown) do
      if col.x >= right or (i > 1 and col.x + col.w > right) then break end

      local on = sort_by == col.key
      local room = math.min(col.w, right - col.x) - PAD - (on and ARROW + 2 or 0)

      if room > 8 then
        local title = ui.fitted(col.title, room, self.role)
        local tw = gfx.measure(title, self.role)
        local tx = (col.align == "right") and (col.x + col.w - PAD - tw) or col.x

        g:text(tx, ty, title, on and theme.text or theme.text_dim, ground, self.role)

        if on then
          local ax = (col.align == "right") and (tx - ARROW - 1) or (tx + tw + 1)

          g:line_icon(ax, y + (h - ARROW) // 2, reversed and "descending" or "ascending",
                      theme.text_dim)
        end
      end

      local edge = col.x + col.w - PAD // 2

      if edge < right and not col.fill and not self.plain then g:fill(edge, y + 5, 1, h - 10, theme.line_soft) end
    end

    self:arrows(g, y, h, right, ground)
  end

  --
  -- **Sideways, a column at a time**: "‹ ›" at the headings' right end
  -- when the columns are wider than the list or it has scrolled - each
  -- dim when there is nothing that way - and pressed by `arrows_press`.
  --
  function c:arrows(g, y, h, right, ground)
    local shown = self:shown(self.left or 0)
    local last = shown[#shown]
    local more = last and last.x + last.w > right

    self.arrows_at = nil

    if not more and self.first == 1 then return end

    local back, on = "\u{2039}", "\u{203a}"
    local bw, ow = gfx.measure(back) + 10, gfx.measure(on) + 10
    local x0 = right - bw - ow
    local ty = y + (h - gfx.height()) // 2

    ground = ground or theme.sunken

    g:fill(x0 - 4, y + 1, right - x0 + 4, h - 2, ground)
    g:fill(x0 - 4, y + 5, 1, h - 10, theme.line_soft)
    g:text(x0 + 5, ty, back, self.first > 1 and theme.text or theme.line_soft, ground)
    g:text(x0 + bw + 5, ty, on, more and theme.text or theme.line_soft, ground)
    self.arrows_at = { x0 = x0 - 4, mid = x0 + bw, x1 = right, room = right - (self.left or 0),
                       more = more }
  end

  -- A press at `x` on the arrows: true when it was there, scrolled or not.
  function c:arrows_press(x)
    local a = self.arrows_at

    if not a or x < a.x0 or x >= a.x1 then return false end

    if x < a.mid then
      self:scroll(-1, a.room)
    elseif a.more then
      self.first = self.first + 1
    end

    return true
  end

  -- The column whose right edge is under `x`, within a few pixels: not
  -- one that fills, whose width is what the others leave.
  function c:edge_at(x)
    for _, col in ipairs(self.all) do
      if col.x and not col.fill and math.abs(x - (col.x + col.w - PAD // 2)) <= SLOP then
        return col
      end
    end
  end

  -- The column under `x`.
  function c:at(x)
    for _, col in ipairs(self.all) do
      if col.x and x >= col.x - PAD // 2 and x < col.x + col.w - PAD // 2 then return col end
    end
  end

  --
  -- **A press in the headings**: "edge" when it began a drag, or fitted a
  -- column on the second press of a double-click there; the column pressed
  -- on otherwise, for sorting; nil for nothing.
  --
  function c:press(x)
    local col = self:edge_at(x)

    if col then
      local now = sys.ticks()
      local again = self.last_edge and self.last_edge.key == col.key
                    and now - self.last_edge.at <= ui.double_click_ticks()

      if again and self.widest then
        self.last_edge = nil
        set_width(col, math.max(col.min, math.floor(self.widest(col) + PAD + 0.5)))
        changed()
        return "edge", col
      end

      self.last_edge = { key = col.key, at = now }
      self.drag = { col = col, from = x, w = col.w, was = chosen_width(col) }
      return "edge", col
    end

    return "column", self:at(x)
  end

  -- The pointer moved with an edge held: true while it is.
  function c:move(x)
    if not self.drag then return false end

    local d = self.drag

    set_width(d.col, math.max(d.col.min, d.w + (x - d.from)))
    return true
  end

  function c:release()
    if not self.drag then return false end

    local moved = chosen_width(self.drag.col) ~= self.drag.was

    self.drag = nil

    if moved then changed() end

    return true
  end

  --
  -- **While an edge is dragged**: a guide down the list from `top` to
  -- `bottom`, and the column's name and width beside it at the top.
  --
  function c:guide(g, top, bottom)
    if not self.drag or not self.drag.col.x then return end

    local col = self.drag.col
    local x = col.x + col.w - PAD // 2
    local said = ("%s %d"):format(col.title, col.w)
    local w = gfx.measure(said, "label") + 12
    local lh = gfx.height("label") + 6

    g:fill(x, top, 1, bottom - top, theme.accent)
    g:fill_round(x + 6, top + 4, w, lh, theme.accent, 4)
    g:text(x + 12, top + 7, said, theme.text_on, theme.accent, "label")
  end

  -- Every shown column fitted to its widest entry.
  function c:fit_all()
    if not self.widest then return end

    for _, col in ipairs(self.all) do
      if col.shown then set_width(col, math.max(col.min, math.floor(self.widest(col) + PAD + 0.5))) end
    end

    changed()
  end

  function c:reset()
    for _, col in ipairs(self.all) do
      set_width(col, col.start_w)
      col.shown = col.start_shown
    end

    self.first = 1
    changed()
  end

  --
  -- **The headings' menu**: each column, ticked when shown - the first
  -- always, so greyed - then Fit every column and Reset columns, and
  -- whatever the list adds after (`extra`: where the widths are kept,
  -- in Tracker).
  --
  function c:menu(extra)
    local items = {}

    for _, col in ipairs(self.all) do
      items[#items + 1] = { text = col.title, mark = col.shown, disabled = col.always or nil,
                            on_choose = function()
                              col.shown = not col.shown
                              self.first = 1
                              changed()
                            end }
    end

    items[#items + 1] = { separator = true }

    for _, it in ipairs(extra or {}) do items[#items + 1] = it end

    if extra and #extra > 0 then items[#items + 1] = { separator = true } end

    items[#items + 1] = { text = "Fit Columns", disabled = (not self.widest) or nil,
                          on_choose = function() self:fit_all() end }
    items[#items + 1] = { text = "Reset Columns", on_choose = function() self:reset() end }
    return items
  end

  --
  -- **The arrangement as a line**: each column's key and width in order, a
  -- hidden one marked with a minus - "name 330 size 80 -added 150". What a
  -- caller keeps; read back by `set_text`, which ignores a column it does
  -- not know and leaves one the line does not mention as it was.
  --
  function c:text()
    local out = {}

    for _, col in ipairs(self.all) do
      out[#out + 1] = ("%s%s %d"):format(col.shown and "" or "-", col.key, chosen_width(col))
    end

    return table.concat(out, " ")
  end

  function c:set_text(line)
    local order, seen = {}, {}

    for hidden, key, w in tostring(line or ""):gmatch("(%-?)([%w_]+) (%d+)") do
      local col = self:get(key)

      if col and not seen[key] then
        seen[key] = true
        set_width(col, math.max(col.min, math.tointeger(tonumber(w)) or col.w))
        col.shown = col.always or hidden ~= "-"
        order[#order + 1] = col
      end
    end

    -- In the order the line says, then any it did not mention - and the
    -- first, which is always shown, first whatever the line said.
    for _, col in ipairs(self.all) do
      if not seen[col.key] then order[#order + 1] = col end
    end

    for i, col in ipairs(order) do
      if col == self.all[1] and i > 1 then
        table.remove(order, i)
        table.insert(order, 1, col)
        break
      end
    end

    self.all = order
    self.first = 1
  end

  return c
end

--------------------------------------------------------------------------
-- **A carousel** (`docs/wallpapers.html`): a row of cards that scrolls
-- sideways, one of them chosen - Preferences' wallpapers first, and the
-- Shortcuts app's sections and Music's albums on a narrow window after.
-- Diego, 10 October 2026: "we can do like a carrousel of cards of
-- thumbnails of the images in /home/wallpapers".
--
--   ui.carousel{ w =, window = win, chosen = value, on_choose = fn(card),
--                cards = { { value =, name =, note =, picture = path },
--                          { value = "", name = "None", colour = 0xff3a6ea5 },
--                          { add = true, name = "Choose a picture..." } } }
--
-- **Each card a picture and a name under it**: the picture a thumbnail made
-- once at the card's size in this process (`thumb:WxH:` and its name, the
-- kit's `picture`), **one a pass** through the window's `soon` - a decode
-- at a time, the cards in view first, and the card's own ground until its
-- picture is there; a colour instead, for a card that is one; or, `add`,
-- an outline and a plus; or, `draw = fn(g, x, y, w, h)`, whatever its
-- owner draws there. The chosen card is ringed in the accent and ticked.
--
-- **Left and right choose the card beside the chosen one**, scrolled into
-- view, as a click on it would - the first thing a person does with looks
-- and wallpapers is try them.
--
-- **It scrolls** by the wheel, by dragging, and by an arrow at either end
-- when there is more that way, and opens scrolled to the card chosen. A
-- click - a press and a release on the same card, not moved - chooses.
--
-- **`wrap = true` makes it a grid**: as many columns as cards of `card_w`
-- fit in `w`, the cards widened to fill the row, and the view as tall as
-- its rows, so the page scrolls rather than the row. Its height is set at
-- `set_cards`; a page that adds a card builds itself again.
--------------------------------------------------------------------------

function ui.carousel(spec)
  local CW, CH = spec.card_w or 150, spec.card_h or 94
  local GAP, RING, ARROW_R = 12, 5, 14
  local name_h = gfx.height("label") + 2
  local note_h = gfx.height("label") + 2
  local wrap, cols = spec.wrap, 1

  if wrap then
    cols = math.max(1, (spec.w - 2 * RING + GAP) // (CW + GAP))
    CH = CH * ((spec.w - 2 * RING - (cols - 1) * GAP) // cols) // CW
    CW = (spec.w - 2 * RING - (cols - 1) * GAP) // cols
  end

  local ROW = CH + 6 + name_h + note_h + GAP

  -- Its height for `n` cards.
  local function height(n)
    local rows = wrap and math.max(1, (n + cols - 1) // cols) or 1

    return RING + rows * ROW - GAP + RING
  end

  -- Its height before it is a view: `ui.view` makes the spec the view, and
  -- gives one with no height a default that would then stand.
  spec.h = spec.h or height(#(spec.cards or {}))

  local v = ui.view(spec)

  v.focusable = true
  v.cards = spec.cards or {}
  v.chosen = spec.chosen
  v.scroll = 0
  v.ready = {}              -- a thumbnail's name: true once the wm has it, false if it never will

  local function thumb_of(card)
    return card.picture and ("thumb:%dx%d:%s"):format(CW, CH, card.picture) or nil
  end

  local function card_x(i)
    if wrap then return RING + (i - 1) % cols * (CW + GAP) end

    return RING + (i - 1) * (CW + GAP) - v.scroll
  end

  local function card_y(i) return RING + (wrap and (i - 1) // cols * ROW or 0) end

  local function most()
    if wrap then return 0 end

    return math.max(0, RING * 2 + #v.cards * (CW + GAP) - GAP - v.w)
  end

  -- Scrolled so the chosen card is in view.
  function v:show_chosen()
    for i, card in ipairs(self.cards) do
      if card.value ~= nil and card.value == self.chosen then
        local x = card_x(i) + self.scroll

        if x < self.scroll or x + CW > self.scroll + self.w then
          self.scroll = math.max(0, math.min(most(), x - (self.w - CW) // 2))
        end
      end
    end
  end

  --
  -- **The next thumbnail**, on the window's next pass: the first card in
  -- view without one, then the rest, each asked once.
  --
  local asking = false

  local function want(self)
    if asking or not spec.window then return end

    local first, later

    for i, card in ipairs(self.cards) do
      local t = thumb_of(card)

      if t and self.ready[t] == nil then
        local x = card_x(i)

        if x + CW > 0 and x < self.w then first = first or t else later = later or t end
      end
    end

    local t = first or later

    if not t then return end

    asking = true
    spec.window:soon(function()
      asking = false

      self.ready[t] = ui.picture(t) and true or false
      want(self)
    end)
  end

  function v:set_cards(cards, chosen)
    self.cards = cards
    self.chosen = chosen
    if wrap then self.h = height(#cards) end
    self:show_chosen()
  end

  -- The picture, cut to what of it is inside the view and the clip.
  local function picture(self, g, asset, x, y)
    local ax, ay = g.ox + x, g.oy + y
    local x0 = math.max(ax, g.cx, g.ox)
    local x1 = math.min(ax + CW, g.cx + g.cw, g.ox + self.w)
    local y0 = math.max(ay, g.cy)
    local y1 = math.min(ay + CH, g.cy + g.ch)

    if x1 <= x0 or y1 <= y0 then return end

    g.ops[#g.ops + 1] = { op = "image", asset = asset, sx = x0 - ax, sy = y0 - ay,
                          w = x1 - x0, h = y1 - y0, x = x0, y = y0 }
  end

  local function draw_cards(self, g)
    self.scroll = math.max(0, math.min(self.scroll, most()))

    for i, card in ipairs(self.cards) do
      local x, y = card_x(i), card_y(i)

      if x + CW + RING > 0 and x - RING < self.w then
        local on = card.value ~= nil and card.value == self.chosen

        if on then
          for k = 0, 2 do
            g:frame_round(x - RING + k, y - RING + k, CW + 2 * (RING - k), CH + 2 * (RING - k),
                          theme.accent, 8 + RING - k)
          end
        end

        if card.add then
          g:fill_round(x, y, CW, CH, theme.sunken, theme.radius.card)
          g:frame_round(x, y, CW, CH, theme.line, theme.radius.card)
          g:frame_round(x + 1, y + 1, CW - 2, CH - 2, theme.line, 7)
          g:text(x + (CW - gfx.measure("+", "title")) // 2, y + (CH - gfx.height("title")) // 2,
                 "+", theme.text_dim, nil, "title")
        elseif card.draw then
          -- A card its owner draws - Preferences' looks, each a little
          -- desktop in its own colours - inside the card's rectangle.
          card.draw(g, x, y, CW, CH)
          g:frame_round(x, y, CW, CH, theme.line_soft, theme.radius.card)
        elseif card.picture then
          local t = thumb_of(card)

          if self.ready[t] then
            picture(self, g, t, x, y)
          else
            g:fill_round(x, y, CW, CH, theme.track, theme.radius.card)
          end

          g:frame_round(x, y, CW, CH, theme.line_soft, theme.radius.card)
        else
          g:fill_round(x, y, CW, CH, card.colour or theme.desktop, theme.radius.card)
          g:frame_round(x, y, CW, CH, theme.line_soft, theme.radius.card)
        end

        if on then
          g:fill_round(x + CW - 26, y + CH - 26, 20, 20, theme.accent, 20 // 2)
          g:line_icon(x + CW - 16 - 7, y + CH - 16 - 7, "check", theme.text_on)
        end

        local ny = y + CH + 6

        g:text(x, ny, ui.fitted(card.name or "", CW, "label"), theme.text, nil, "label")

        if card.note then
          g:text(x, ny + name_h, ui.fitted(card.note, CW, "label"), theme.text_dim, nil, "label")
        end
      end
    end

    -- An arrow at either end with more that way: round, over the cards.
    local ay = RING + CH // 2

    self.arrows = {}

    if self.scroll > 0 then
      g:fill_round(2, ay - ARROW_R, 2 * ARROW_R, 2 * ARROW_R, theme.window, ARROW_R)
      g:frame_round(2, ay - ARROW_R, 2 * ARROW_R, 2 * ARROW_R, theme.line, ARROW_R)
      g:text(ARROW_R + 2 - gfx.measure("\u{2039}") // 2, ay - gfx.height() // 2, "\u{2039}", theme.text)
      self.arrows.back = true
    end

    if self.scroll < most() then
      local cx = self.w - ARROW_R - 3

      g:fill_round(cx - ARROW_R, ay - ARROW_R, 2 * ARROW_R, 2 * ARROW_R, theme.window, ARROW_R)
      g:frame_round(cx - ARROW_R, ay - ARROW_R, 2 * ARROW_R, 2 * ARROW_R, theme.line, ARROW_R)
      g:text(cx - gfx.measure("\u{203a}") // 2, ay - gfx.height() // 2, "\u{203a}", theme.text)
      self.arrows.on = true
    end

    want(self)
  end

  -- Inside its own rectangle: a card at either end is cut by the row, not
  -- drawn past it.
  function v:draw(g)
    local saved = g:push(0, 0, self.w, self.h)

    draw_cards(self, g)
    g:pop(saved)
  end

  -- The card under `x`, `y`, or "back" or "on" for an arrow.
  function v:card_at(x, y)
    local ay = RING + CH // 2

    if self.arrows and self.arrows.back and (x - ARROW_R - 2) ^ 2 + (y - ay) ^ 2 <= ARROW_R ^ 2 then
      return "back"
    end

    if self.arrows and self.arrows.on and (x - (self.w - ARROW_R - 3)) ^ 2 + (y - ay) ^ 2 <= ARROW_R ^ 2 then
      return "on"
    end

    for i, card in ipairs(self.cards) do
      local cx = card_x(i)

      local cy = card_y(i)

      if x >= cx and x < cx + CW and y >= cy and y < cy + CH + 6 + name_h then return card, i end
    end
  end

  -- Where card `i`'s middle is, in the view: for a harness.
  function v:card_middle(i)
    return card_x(i) + CW // 2, card_y(i) + CH // 2
  end

  function v:wheel(n)
    if wrap then return false end

    self.scroll = math.max(0, math.min(most(), self.scroll - n * (CW + GAP)))
    return true
  end

  function v:key(c)
    if c ~= -4 and c ~= -3 then return false end

    local at

    for i, card in ipairs(self.cards) do
      if card.value ~= nil and card.value == self.chosen then at = i end
    end

    local step = c == -4 and -1 or 1
    local i = (at or (step > 0 and 0 or #self.cards + 1)) + step

    while self.cards[i] and self.cards[i].add do i = i + step end

    local card = self.cards[i]

    if not card then return true end

    self.chosen = card.value
    self:show_chosen()

    if spec.on_choose then spec.on_choose(self, card) end

    return true
  end

  function v:mouse(action, x, y)
    if action == "press" then
      self.held = { x = x, scroll = self.scroll, on = self:card_at(x, y), moved = false }
      return true
    end

    local held = self.held

    if not held then return false end

    if action == "move" then
      if math.abs(x - held.x) > 6 then held.moved = true end

      if held.moved then self.scroll = math.max(0, math.min(most(), held.scroll - (x - held.x))) end

      return true
    end

    if action == "release" then
      self.held = nil

      if held.moved then return true end

      local now = self:card_at(x, y)

      if now ~= held.on then return true end

      if now == "back" then
        self.scroll = math.max(0, self.scroll - (CW + GAP) * 2)
      elseif now == "on" then
        self.scroll = math.min(most(), self.scroll + (CW + GAP) * 2)
      elseif now then
        if not now.add then self.chosen = now.value end
        if spec.on_choose then spec.on_choose(self, now) end
      end

      return true
    end

    return false
  end

  return v
end

--------------------------------------------------------------------------
-- **A selection over lines of text** (`docs/clipboard.md` C3).
--
--   local sel = ui.selection()            -- over lines it is handed
--   local sel = ui.selection(buf)         -- over a `textbuf`: the editor
--
--   sel:set(lines, joins)    the lines shown; joins[n] goes between n and n+1
--   sel:press(line, col)     a press: the anchor, or a word on a second press
--   sel:drag(line, col)      the pointer moved with the button down
--   sel:range()              y1, x1, y2, x2 in reading order, or nil
--   sel:text()               what is selected, or nil
--   sel:edit(kind)           Select All and Copy, for a view's `edit`
--   sel:paint(g, n, x, y, text, h, face [, draw, size])
--                            line n's highlight, over its text: measured in
--                            `face`, drawn in `draw` at `size` when the text
--                            was (a window with a text size of its own)
--
-- The editor had the only selection in the kit, and every text that could
-- only be read had none: About, the Log Viewer, Preview, a notification. The
-- positions were always `textbuf`'s - an anchor where the press was, the
-- caret where the pointer is, in lines and bytes - so this is that, lifted
-- out with the press and the drag the editor did, and a text that is only
-- read is a `textbuf` nobody types into.
--
-- **Lines are what is on screen**, wrapped. `joins` says what a wrapped
-- line's end was in the words it came from - a space where a paragraph was
-- broken to fit - so a copied paragraph is one line again. A line with no
-- join ends with a newline, which is what a log's line is.
--
-- **A held selection survives new lines**: `set` keeps the anchor and the
-- caret where they were, held inside what is there now. A view whose lines
-- move under it - the Log Viewer following - stops following while
-- something is selected, or the words under the highlight would change.
--------------------------------------------------------------------------

function ui.selection(buf)
  local s = { buf = buf or textbuf.new(""), joins = {} }

  function s:set(lines, joins)
    local b = self.buf

    b.lines = (#lines > 0) and lines or { "" }
    self.joins = joins or {}

    if b.anchor then b.anchor = { b:clamp(b.anchor[1], b.anchor[2]) } end
    b.cy, b.cx = b:clamp(b.cy or 1, b.cx or 1)
  end

  -- The press is the anchor; the drag is the caret. A second press soon
  -- after on the same place selects the word there, and the drag after it
  -- leaves the word as it is - the editor's rule, and a field's.
  function s:press(line, col)
    local b, now = self.buf, sys.ticks()
    local place = line * 65536 + col

    if self.pressed_at and now - self.pressed_at < ui_again() and place == self.pressed_place then
      self.pressed_at, self.words = nil, true
      b:word_at(b:clamp(line, col))
    else
      self.pressed_at, self.pressed_place, self.words = now, place, false
      b:place(line, col, false)
      b.anchor = { b.cy, b.cx }
    end
  end

  function s:drag(line, col)
    if self.words then return end

    local b = self.buf

    b.cy, b.cx = b:clamp(line, col)
    b.want = nil
  end

  function s:range() return self.buf:selection() end
  function s:clear() self.buf.anchor = nil end
  function s:all() self.buf:select_all() end

  -- The words selected, wrapped lines joined as `joins` says.
  function s:text()
    if self.sync then self:sync() end

    local y1, x1, y2, x2 = self.buf:selection()

    if not y1 then return nil end

    local lines, out, wholes = self.buf.lines, {}, self.wholes or {}

    for n = y1, y2 do
      local line = lines[n] or ""
      local from = (n == y1) and x1 or 1
      local to = (n == y2) and (x2 - 1) or #line

      -- A shortened piece copies what it stands for, however much of it
      -- was selected (`put`'s `whole`).
      out[#out + 1] = wholes[n] or line:sub(from, to)
      if n < y2 then out[#out + 1] = self.joins[n] or "\n" end
    end

    return table.concat(out)
  end

  function s:edit(kind)
    if kind == "selectall" then
      if self.sync then self:sync() end
      self:all()
      return true
    end

    if kind == "copy" then
      local text = self:text()

      return (text and text ~= "" and wmproto.copy(text)) and true or false
    end

    return false
  end

  function s:can_edit(kind)
    if kind == "selectall" then return true end
    return kind == "copy" and self.buf:selection() ~= nil
  end

  --
  -- **Line n's highlight, drawn over the text already there.** The text is
  -- drawn as it always was; this fills the selected part in the caret's
  -- ground and draws those characters again in the caret's ink - the
  -- editor's *a selection is a widened cursor*, so no look needs a colour
  -- of its own for it. A selection running on past the line's end shows a
  -- space's width beyond it, so an empty line in the middle is seen to be
  -- in it.
  --
  function s:paint(g, n, x, y, text, h, face, draw, size)
    local y1, x1, y2, x2 = self.buf:selection()

    if not y1 or n < y1 or n > y2 then return end

    text = text or ""

    local from = (n == y1) and x1 or 1
    local to = (n == y2) and (x2 - 1) or #text
    local on = (n < y2)

    if from > #text + 1 then from = #text + 1 end
    if to > #text then to = #text end

    local left = x + gfx.measure(text:sub(1, from - 1), face)
    local piece = (to >= from) and text:sub(from, to) or ""
    local w = gfx.measure(piece, face) + (on and gfx.measure(" ", face) or 0)

    if w <= 0 then return end

    g:fill(left, y, w, h, theme.ring)
    if piece ~= "" then
      g:text(left, y, piece, theme.sunken, theme.ring, draw or face, size)
    end
  end

  --
  -- **A view that draws its own words** - a card of label and value rows,
  -- a notification, a report - selects through what it drew: `begin` at the
  -- top of its `draw`, each piece through `put` rather than `g:text`, and
  -- `hit` for where the pointer is. The pieces are the lines, in the order
  -- drawn, which is the order they are read in.
  --
  --   sel:begin()
  --   sel:put(g, x, y, text, fg, bg, face, size, { whole =, goes_on =,
  --                                                 join =, hidden =,
  --                                                 dx =, dy = })
  --   local line, col = sel:hit(x, y)
  --   page:draw(sel:through(g))      -- or every `g:text` of a drawing at once
  --
  -- `whole` is the words a shortened piece stands for (`ui.fitted`'s
  -- "...") - a path, a name - and is what a selection touching it copies.
  -- `goes_on` is a wrapped line whose words go on in the next piece, and
  -- `join` says outright what comes between it and the next - "\n\n" at a
  -- paragraph's end. `hidden` counts a piece scrolled out of sight.
  -- Two pieces on one row - a label and its value - join with a tab.
  --
  function s:begin()
    self.pieces = {}
  end

  function s:put(g, x, y, text, fg, bg, face, size, opts)
    text = tostring(text or "")

    local p = self.pieces or {}
    local n = #p + 1

    self.pieces = p
    local whole = opts and opts.whole ~= nil and tostring(opts.whole) or nil
    local dx, dy = opts and opts.dx or 0, opts and opts.dy or 0

    -- Where it is in the view that hits are asked in: a child label draws
    -- at its own 0,0, and says where it sits with `dx` and `dy`.
    p[n] = { x = x + dx, y = y + dy, h = gfx.height(face), text = text, face = face,
             whole = (whole ~= text) and whole or nil,
             goes_on = opts and opts.goes_on, join = opts and opts.join }

    -- `hidden`: a piece scrolled out of sight, counted and not drawn, so
    -- the pieces of a long view are numbered the same wherever it is
    -- scrolled to.
    local after = x

    if not (opts and opts.hidden) then
      after = g:text(x, y, text, fg, bg, face, size)
      self:paint(g, n, x, y, text, p[n].h, face, face, size)
    end
    self.drawn = true

    return after
  end

  --
  -- **A view's drawing, every word of it selectable, without touching its
  -- code**: `page:draw(sel:through(g))` hands the drawing a surface that is
  -- `g` in every way but `text`, which goes through `put`. System
  -- Monitor's pages draw their numbers in eight files with `g:text`, and
  -- this is all it took. `begin` is called here, so it starts a frame.
  -- The proxy is made once and its methods are kept, so a frame allocates
  -- nothing for it.
  --
  function s:through(g)
    self:begin()
    self.target = g

    if not self.proxy then
      local me = self

      self.proxy = setmetatable({
        text = function(_, x, y, text, fg, bg, face, size)
          return me:put(me.target, x, y, text, fg, bg, face, size)
        end,
      }, { __index = function(t, k)
        -- A field of the drawing context - `ox`, `oy`, the clip, `ops`,
        -- which `ui.history.draw` reads - is read from the target each
        -- time, since it changes as children are entered. Only a method is
        -- wrapped, and kept. Wrapping fields too turned `g.ox` into a
        -- function, and every page with a graph died on its first paint.
        local v = me.target[k]

        if type(v) ~= "function" then return v end

        local f = function(_, ...)
          local target = me.target

          return target[k](target, ...)
        end

        rawset(t, k, f)
        return f
      end })
    end

    return self.proxy
  end

  -- The lines are what was drawn, made into lines when something asks -
  -- a press, a copy - rather than once a piece, so a view never has to
  -- say it has finished drawing.
  function s:sync()
    if not self.drawn then return end

    local p = self.pieces or {}
    local lines, joins, wholes = {}, {}, {}

    for i, q in ipairs(p) do
      lines[i] = q.text
      wholes[i] = q.whole

      local after = p[i + 1]

      if q.join then joins[i] = q.join
      elseif q.goes_on then joins[i] = " "
      elseif after and after.y < q.y + q.h and after.y + after.h > q.y then
        joins[i] = "\t"                -- on the same row: a label and its value
      end
    end

    self.drawn = false
    self:set(lines, joins)
    self.wholes = wholes
  end

  -- Which piece and which byte of it a place in the view is: the piece
  -- under it, or on its row the nearest; between rows the one above.
  function s:hit(x, y)
    self:sync()

    local p = self.pieces or {}

    if #p == 0 then return 1, 1 end

    local best, near

    for i, q in ipairs(p) do
      if y >= q.y and y < q.y + q.h then
        local d = (x < q.x) and (q.x - x)
                  or math.max(0, x - (q.x + gfx.measure(q.text, q.face)))

        if not near or d < near then best, near = i, d end
      end
    end

    if not best then
      -- Above every piece: the first; otherwise the last that starts above.
      best = 1

      for i, q in ipairs(p) do
        if q.y <= y then best = i end
      end

      if y < p[1].y then return 1, 1 end

      local q = p[best]

      return best, #q.text + 1
    end

    local q = p[best]

    return best, ui.column_at(q.text, x - q.x, q.face)
  end

  -- A press, a drag: for a view's `mouse`.
  function s:pointer(action, x, y)
    if action ~= "press" and action ~= "move" then return false end

    local line, col = self:hit(x, y)

    if action == "press" then self:press(line, col) else self:drag(line, col) end

    return true
  end

  return s
end

--
-- **Which byte of `text` a pixel is at**, `x` from where the text starts:
-- the boundary nearest the pointer, so a press on a character's right half
-- lands after it. Measured, because a proportional face has no cell; and
-- stepped by characters, so a column never falls inside one.
--
function ui.column_at(text, x, face)
  text = text or ""
  if x <= 0 then return 1 end

  local before, col = 0, 1

  -- By pattern rather than `utf8.codes`, which raises on a stray byte, and
  -- a log can hold any byte at all.
  for p, ch in text:gmatch("()(" .. utf8.charpattern .. ")") do
    local after = gfx.measure(text:sub(1, p + #ch - 1), face)

    if x < (before + after) / 2 then return p end

    before, col = after, p + #ch
  end

  return col
end

--
-- Editable text, over several lines.
--
--   ui.editor{ x =, y =, w =, h =, text = "..." }
--   ui.editor{ ..., code = "lua" }       the IDE's: coloured, marked, Tab kept
--   ui.editor{ ..., code = "c" }         the same, for C
--
-- **The view over a `/Kosmos/Libraries/textbuf.lua`**, which holds the lines, the caret,
-- the selection and the undo, and is tested on the Mac. This file draws it
-- and turns keys and the pointer into its calls. It was an array of lines
-- and a cursor with every edit written out where its key was handled - "no
-- undo, no selection, no syntax colouring: each is worth having" - and the
-- IDE (`roadmap.md` 6n, step 1) is where each became worth it.
--
-- **Two looks, one editor.** Plain, which the Editor app and the Machine
-- report use and the display harness checks the colours of: a block caret
-- on the character, a selection in the caret's colours, `%4d ` numbers.
-- And `code`, as `docs/kosmos-ide.html` draws it: Lua coloured by
-- `/Kosmos/Libraries/lualex.lua`, a gutter with a column for marks and the numbers
-- right-aligned and faint, the current line on a band, a line with
-- something wrong tinted and marked with its dot or triangle and the words
-- underlined, and a thin caret in the accent. Editing is the same in both:
-- undo and redo, selecting with Shift and by words, Home, End and the page
-- keys, Delete, Enter keeping the indent in code.
--
-- The full-screen `edit` came first and is still there; this is the same
-- idea as a view, so it can sit in a window beside anything else. What it
-- gains by being a widget is that the window manager owns its pixels, so
-- an editor that hangs is a window you can still move.
--

local lualex = use("/Kosmos/Libraries/lualex.lua")
-- And C's, for a project's `.c` and `.h` (`code = "c"`), in the same kinds.
local clex = use("/Kosmos/Libraries/clex.lua")

--
-- **The code look's colours: the drawing's two palettes, light and dark,
-- chosen by the ground they sit on.** A look may name its own - `code_keyword`
-- and the rest - and then those are used; none does yet, and a palette of
-- eighteen colours in every look to get what the drawing already decided
-- would be eighteen chances for a look to be unreadable.
--
local CODE_LIGHT = {
  keyword = 0xff7a3fb8, number = 0xffb3541e, string = 0xff2f7a32,
  comment = 0xff8b919a, call = 0xff1f5fbf, library = 0xff0f7d86,
  band = 0xfff4f6fb, selection = 0xffd3defa,
  number_dim = 0xffb3b7be, number_here = 0xff74787f,
  error = 0xffc0392b, error_ground = 0xfffde8e6,
  warning = 0xffb7791f, warning_ground = 0xfffdf3dc,
  found = 0xfffff0b3,
}

local CODE_DARK = {
  keyword = 0xffc792ea, number = 0xfff0a36b, string = 0xff9ccc7b,
  comment = 0xff6f7885, call = 0xff82aaff, library = 0xff5fd3d9,
  band = 0xff22262d, selection = 0xff2e4570,
  number_dim = 0xff5a616d, number_here = 0xff8d95a3,
  error = 0xffff7b72, error_ground = 0xff3a2224,
  warning = 0xffe0b060, warning_ground = 0xff36301f,
  found = 0xff4a4220,
}

local function code_colours()
  local ground = theme.sunken or 0xffffffff
  local r = (ground >> 16) & 0xff
  local g = (ground >> 8) & 0xff
  local b = ground & 0xff
  local base = (r * 299 + g * 587 + b * 114) // 1000 > 128 and CODE_LIGHT
               or CODE_DARK

  if not theme.code_keyword then return base end

  local own = {}

  for k, v in pairs(base) do own[k] = theme["code_" .. k] or v end

  return own
end

ui.code_colours = code_colours

-- The ground of an icon's tile (`docs/sshclient.html`'s `#e4e8f2`): the
-- accent, faint, over the sunken colour, worked out from the look.
function ui.tile_colour()
  return theme.mix(theme.sunken or 0xffffffff, theme.accent or 0xff2d5faf, 120)
end

--
-- **The quiet ground** a tile or a button sits on inside a panel - a shade
-- off the window's own, towards its soft line: `docs/quicksettings.html`'s
-- `--quiet`, #ebe8e4 on a window of #f6f5f4 with lines of #dedad5, which
-- is 460 thousandths of the way, and the same in Night to within a unit.
--
function ui.quiet_ground()
  return theme.mix(theme.window, theme.line_soft, 460)
end

--
-- **The amber that says something is wrong but not over**, and the ground
-- it sits on: the code look's warning, chosen by the ground as the rest of
-- its palette is - one door for it, which the sidebar's dot for a server
-- not answering and Tracker's gone-away banner both ask (`docs/sharing.html`).
--
function ui.warning_colours()
  local c = code_colours()

  return c.warning, c.warning_ground
end

function ui.editor(spec)
  local v = ui.view(spec)
  local buf = textbuf.new(spec.text)
  local sel = ui.selection(buf)

  v.buf = buf
  v.focusable = true
  v.read_only = spec.read_only or false
  v.code = spec.code
  v.top = 1

  -- The face it draws in: `spec.face`, a function asked each time it is
  -- needed - a sized face is given back when the desktop's faces change,
  -- so one kept would name a slot that is gone (`/Kosmos/Libraries/textsize.lua`) - or
  -- the desktop's `mono`. It is how the IDE makes its text larger.
  v.face = spec.face

  -- The same table the buffer holds, so `#editor.lines` is the line count
  -- as it always was; `set` replaces it and says so again.
  v.lines = buf.lines
  v.dirty = false

  -- Published by name when it has one (`window:controls`).
  if v.name then v.control = v.control or "text" end

  -- A code editor indents with Tab, and Control with Tab still leaves it
  -- (`dispatch`).
  v.takes_tab = (v.code ~= nil)

  --
  -- Marks, a line each: `{ kind = "error" | "warning", from =, to = }`, the
  -- bytes of the line to underline. The checker (step 4) sets them; the
  -- editor only draws them.
  --
  v.marks = {}

  -- Colouring, a line at a time: the state each line starts in, its spans,
  -- and how far down both are known. An edit forgets from its first line.
  local starts, spans, known = { [1] = false }, {}, 0

  --
  -- Four digits and a space, unless the caller says not to.
  --
  -- Numbers are what an editor showing a *file* wants - a compiler names a
  -- line and you go to it. A pane showing a report is the other case: the
  -- numbers are noise, and they push the text right by five columns for
  -- nothing. `gutter = false` is for that, and `machine` is the first
  -- caller of it.
  --
  local GUTTER = (spec.gutter == false) and 0 or 5

  --
  -- **How far in the text starts**, 2 inside a well by default. `plain`
  -- is the drawings' page of text (`docs/apps.html`'s Editor): no well and
  -- no ring, just the text on the sunken colour from edge to edge, with
  -- `inset` of room around it - a window whose whole body is the document
  -- has no use for a box drawn around the document.
  --
  local IN_X = spec.inset and spec.inset[1] or 2
  local IN_Y = spec.inset and spec.inset[2] or 2

  -- What the buffer did, told to the view: how changed it is, and which
  -- lines the colouring has to see again.
  local function after_edit(self)
    self.dirty = buf.dirty
    self.lines = buf.lines

    -- A number that rises with every change to the text, so whoever checks
    -- it can tell a pause from a change without keeping a copy.
    if buf.changed_from ~= math.huge then self.version = (self.version or 0) + 1 end

    if buf.changed_from <= known then known = buf.changed_from - 1 end

    buf.changed_from = math.huge
  end

  function v:content()
    return buf:content()
  end

  -- The other direction, so an editor can be given a different file without
  -- being rebuilt - back to its top, with nothing to undo into the last one.
  function v:set(body)
    buf:set(body)
    self.top = 1
    self.marks = {}
    self.colours = nil
    known = 0
    after_edit(self)
  end

  -- The text as it is on disk now: undoing back to here is unchanged again.
  function v:saved()
    buf:saved()
    self.dirty = false
  end

  function v:selected() return buf:selected() end

  function v:delete_selected()
    if self.read_only then return false end

    local done = buf:delete_selected()

    after_edit(self)
    return done
  end

  function v:insert(text)
    if self.read_only then return false end

    buf:insert(text)
    after_edit(self)
    return true
  end

  --
  -- Text on the end, past `read_only` and not undoable: what a program
  -- printed, arriving in the IDE's Output panel. The caret follows when it
  -- was already on the last line, so a panel somebody scrolled up to read is
  -- not pulled away from what they were reading.
  --
  function v:append(text, colour)
    local following = (buf.cy == #buf.lines)
    local from = #buf.lines

    buf:append(text)

    if colour then
      self.colours = self.colours or {}

      for n = from, #buf.lines do
        if n < #buf.lines or buf.lines[n] ~= "" then self.colours[n] = colour end
      end
    end

    if following then
      buf.cy = #buf.lines
      buf.cx = #buf.lines[buf.cy] + 1
      self.followed = nil
    end

    after_edit(self)
  end

  function v:undo()
    if self.read_only then return false end

    local done = buf:undo()

    after_edit(self)
    return done
  end

  function v:redo()
    if self.read_only then return false end

    local done = buf:redo()

    after_edit(self)
    return done
  end

  -- Put the caret on a line - a click in the Output panel, a mark's line.
  function v:go_to(line, x)
    buf:place(line, x or 1)
    self.followed = nil
  end

  --
  -- **What a Find bar is looking for**, marked wherever it is on the lines
  -- in view, behind the text; nil or "" for nothing. And a match chosen:
  -- selected, and the view taken to it.
  --
  function v:show_found(text, case)
    self.found = (text and text ~= "") and { text = text, case = case } or nil
  end

  function v:select_range(y, x1, x2)
    buf:select(y, x1, y, x2)
    self.followed = nil
  end

  function v:mark(line, kind, from, to)
    self.marks[line] = { kind = kind, from = from, to = to }
  end

  function v:clear_marks()
    self.marks = {}
  end

  --
  -- Select-all, copy, cut and paste, arriving from the window manager's
  -- prefix by way of `window:dispatch_edit`.
  --
  -- **A read-only pane answers copy and select-all and refuses the other
  -- two**, which is the useful half and exactly the half that makes sense:
  -- a report of what the machine is should be something you can take away,
  -- and nothing you can edit. Refusing by returning false rather than by
  -- pretending means the window falls back to its own `on_edit` and can do
  -- something else with the keystroke if it wants to.
  --
  function v:can_edit(kind)
    if kind == "copy" or kind == "cut" then
      return buf:selected() ~= nil and (kind == "copy" or not self.read_only)
    end

    if kind == "paste" then return not self.read_only end

    return true
  end

  function v:edit(kind)
    if kind == "selectall" then
      buf:select_all()
      return true
    end

    if kind == "copy" or kind == "cut" then
      local text = buf:selected()

      if not text then return false end

      -- The whole selection, whatever its size: the clipboard is a region
      -- (`docs/clipboard.md` C1). The highlight moved back to what fitted
      -- when it held 1900 bytes.
      if not wmproto.copy(text) then return false end

      if kind == "cut" then return self:delete_selected() end

      return true
    end

    if kind == "paste" then
      if self.read_only then return false end

      local text = wmproto.paste()

      if not text or text == "" then return false end

      return self:insert(text)
    end

    return false
  end

  --
  -- The monospace cell, read fresh each time rather than captured.
  --
  -- This widget numbers its lines in a gutter, puts a caret *on* a
  -- character and clips to a column count. All three are arithmetic on a
  -- cell that is the same width for every glyph, so in a proportional face
  -- none of it lands. An editor is monospace by construction, not by
  -- preference. Read per repaint because the font is a setting and a window
  -- open while it changes has to follow it.
  --
  local function face()
    return (v.face and v.face()) or "mono"
  end

  local F = "mono"              -- the face this draw is in, asked at its start

  local function cell()
    local f = face()

    return math.max(1, gfx.measure("0", f)), gfx.height(f)
  end

  local function rows(self)
    local _, ch = cell()

    return math.max(1, (self.h - 2 * IN_Y) // ch)
  end

  --
  -- The gutter, in cells: the plain look's `%4d `, and the code look's
  -- column for a mark, then the numbers as wide as the last one needs, and
  -- two cells of room before the text.
  --
  local function gutter_cells(self)
    if not self.code then return GUTTER end

    return 2 + math.max(3, #tostring(#buf.lines)) + 2
  end

  -- Where the caret is drawn, in the view's own pixels, and a line's
  -- height: for whatever opens beside it - the IDE's suggestions.
  function v:caret_at()
    local GW, GH = cell()

    return IN_X + (gutter_cells(self) + buf:column() - 1) * GW,
           IN_Y + (buf.cy - self.top) * GH, GH
  end

  --
  -- **The cursor is followed when it moves, not on every paint** - or a
  -- wheel that scrolled the page would be pulled back to the cursor by the
  -- next one, which is the same bug `ui.list` had with its bar. A key typed
  -- follows it again (`key` clears `followed`).
  --
  local function scroll_into_view(self)
    local n = rows(self)

    if buf.cy ~= self.followed then
      if buf.cy < self.top then self.top = buf.cy end
      if buf.cy > self.top + n - 1 then self.top = buf.cy - n + 1 end

      self.followed = buf.cy
    end

    local most = math.max(1, #buf.lines - n + 1)

    if self.top > most then self.top = most end
    if self.top < 1 then self.top = 1 end
  end

  function v:wheel(n)
    self.top = self.top - n * ui.WHEEL_ROWS
    if self.top < 1 then self.top = 1 end
    self.followed = buf.cy
    return true
  end

  -- The spans of line `n`, lexing down to it from the last line known.
  local function spans_of(n)
    while known < n do
      local i = known + 1
      local got, after = ((v.code == "c") and clex or lualex)
                           .line(buf.lines[i] or "", starts[i] or nil)

      spans[i] = got
      starts[i + 1] = after or false
      known = i
    end

    return spans[n]
  end

  -- A line in its colours, up to byte `cut`. `col` answers a byte's column.
  local function draw_code_line(g, line, n, x0, y, cut, col, colours)
    local GW = cell()
    local at = 1

    local function run(from, to, colour)
      if to > cut then to = cut end
      if to < from then return end

      g:text(x0 + (col(from) - 1) * GW, y, line:sub(from, to), colour, nil, F)
    end

    for _, s in ipairs(spans_of(n)) do
      if s[1] > at then run(at, s[1] - 1, theme.text) end

      run(s[1], s[2], colours[s[3]] or theme.text)
      at = s[2] + 1
    end

    if at <= #line then run(at, #line, theme.text) end
  end

  -- A wave under columns `from` to `to` of a row: two pixels up, two down.
  local function squiggle(g, x0, y, from, to, colour)
    local GW, GH = cell()
    local x1 = x0 + (from - 1) * GW
    local x2 = x0 + to * GW
    local base = y + GH - 3

    for x = x1, x2 - 2, 2 do
      g:fill(x, base + ((x - x1) // 2) % 2, 2, 1, colour)
    end
  end

  function v:draw(g)
    F = face()

    local GW, GH = cell()
    local code = self.code
    local colours = code and code_colours()

    scroll_into_view(self)

    -- A well: content lives in here, and the bevel says so. The focus
    -- ring goes inside it rather than over it, so a focused field is
    -- still visibly a field.
    if self.plain or code then
      g:fill(0, 0, self.w, self.h, theme.sunken)
    else
      g:sunken(0, 0, self.w, self.h, "sunken")

      if self.focused then
        g:frame(1, 1, self.w - 2, self.h - 2, "ring")
      end
    end

    local gutter = gutter_cells(self)
    -- **The kit's scrollbar**, when there is more than fits: where the
    -- view is in the file, and dragged it goes there (Diego, 27 September:
    -- "the ide is missing a scrollbar to see where we are on the file").
    -- The text keeps clear of it.
    local barred = #buf.lines > rows(self)
    local columns = (self.w - 2 * IN_X - (barred and SCROLL_W + 2 or 0)) // GW - gutter
    local x0 = IN_X + gutter * GW
    local sy1, sx1, sy2, sx2 = buf:selection()

    for row = 0, rows(self) - 1 do
      local n = self.top + row
      local line = buf.lines[n]

      if not line then break end

      local y = IN_Y + row * GH
      -- The last byte in view, and which column a byte of the line is in.
      local cut = textbuf.byte_at(line, columns + 1) - 1

      local function col(x) return textbuf.column_of(line, x) end

      -- A mark's columns, one at least.
      local function mark_columns(mark)
        local from = col(mark.from)

        return from, math.min(math.max(from, col((mark.to or #line) + 1) - 1), columns)
      end

      if code then
        --
        -- The drawing's line: its band - the current one, or tinted for a
        -- mark - then the mark, the number, the selection, the text.
        --
        local mark = self.marks[n]
        local here = (n == buf.cy)
        local band = mark and (mark.kind == "error" and colours.error_ground
                               or colours.warning_ground)
                     or (here and self.focused and colours.band) or nil

        if band then g:fill(0, y, self.w, GH, band) end

        if mark then
          local mc = (mark.kind == "error") and colours.error or colours.warning
          local cx, cy = IN_X + GW, y + GH // 2

          if mark.kind == "error" then
            g:fill_round(cx - 3, cy - 3, 7, 7, mc, 3)
          else
            g:triangle(cx, cy - 4, cx + 4, cy + 3, cx - 4, cy + 3, mc)
          end
        end

        local number = tostring(n)

        g:text(x0 - 2 * GW - #number * GW, y, number,
               here and colours.number_here or colours.number_dim, nil, F)

        -- What Find is looking for, behind the text and under the selection.
        if self.found then
          local needle = self.found.case and self.found.text or self.found.text:lower()
          local hay = self.found.case and line or line:lower()
          local s = 1

          while true do
            local a = hay:find(needle, s, true)

            if not a or a > cut then break end

            local to = math.min(a + #needle - 1, cut)

            g:fill(x0 + (col(a) - 1) * GW, y, (col(to + 1) - col(a)) * GW, GH, colours.found)
            s = a + #needle
          end
        end

        if sy1 and n >= sy1 and n <= sy2 then
          local from = (n == sy1) and col(sx1) or 1
          local to = (n == sy2) and (col(sx2) - 1) or col(#line + 1)

          if from <= columns then
            to = math.min(to, columns)
            g:fill(x0 + (from - 1) * GW, y, math.max(1, to - from + 1) * GW, GH,
                   colours.selection)
          end
        end

        draw_code_line(g, line, n, x0, y, cut, col, colours)

        if mark and mark.from then
          local from, to = mark_columns(mark)

          squiggle(g, x0, y, from, to,
                   (mark.kind == "error") and colours.error or colours.warning)
        end
      else
        if GUTTER > 0 then
          g:text(IN_X, y, ("%4d "):format(n), theme.line, theme.sunken, F)
        end

        local vis = line:sub(1, cut)
        local from, to, eol
        local mark = self.marks[n]

        if sy1 and n >= sy1 and n <= sy2 then
          from = (n == sy1) and sx1 or 1
          to = (n == sy2) and (sx2 - 1) or #line
          eol = n < sy2
        end

        if not from then
          -- A line may have a colour of its own - the Output panel's run
          -- and end lines - and every other is the text's.
          g:text(x0, y, vis, self.colours and self.colours[n] or theme.text,
                 theme.sunken, F)
        else
          --
          -- Three pieces, and the middle one is the caret's own colours.
          --
          -- **A selection is a widened cursor**, so it is drawn as one: the
          -- same `ring` ground and `sunken` text the block caret below
          -- uses. That is not a shortcut - it is the reason no new theme
          -- token appears here. Every palette has already had to make those
          -- two readable against each other, because a caret sits on a
          -- character in all of them.
          --
          if from > cut then from = cut + 1 end
          if to > cut then to = cut end

          local after = x0 + (col(to + 1) - 1) * GW

          g:text(x0, y, vis:sub(1, from - 1), theme.text, theme.sunken,
                 F)

          if to >= from then
            g:text(x0 + (col(from) - 1) * GW, y, vis:sub(from, to), theme.sunken,
                   theme.ring, F)
          end

          g:text(after, y, vis:sub(to + 1), theme.text, theme.sunken,
                 F)

          -- The line break, so a run through several lines reads as one
          -- shape rather than as a ragged stack.
          if eol and col(to + 1) <= columns then
            g:fill(after, y, GW, GH, theme.ring)
          end
        end

        if mark and mark.from then
          local from, to = mark_columns(mark)

          squiggle(g, x0, y, from, to, theme.bad)
        end
      end
    end

    -- The caret: the code look's thin one in the accent, between two
    -- characters; the plain look's block *on* the character, which is what
    -- makes the column obvious in indented text.
    if self.focused and (code or not sy1) and buf.cy >= self.top
       and buf.cy <= self.top + rows(self) - 1 then
      local px = x0 + (math.min(buf:column(), columns + 1) - 1) * GW
      local py = IN_Y + (buf.cy - self.top) * GH

      if code then
        g:fill(px - 1, py, 2, GH, theme.accent)
      else
        local line = buf.lines[buf.cy]
        local under = line:sub(buf.cx, textbuf.byte_at(line, buf:column() + 1) - 1)

        g:fill(px, py, GW, GH, theme.ring)

        if under ~= "" then
          g:text(px, py, under, theme.sunken, theme.ring, F)
        end
      end
    end

    self.bar = draw_scrollbar(g, self.w, self.h, #buf.lines, rows(self), self.top)
  end

  local SHIFT, CTRL = keys.SHIFT, keys.CTRL

  function v:key(c)
    -- A key brings the cursor back into view, wherever the wheel left it.
    self.followed = nil

    local k, mods = keys.parts(c)
    local shift = (mods & SHIFT) ~= 0
    local ctrl = (mods & CTRL) ~= 0
    local extra = mods & ~(SHIFT | CTRL)

    if extra ~= 0 then return false end           -- Alt: nothing here

    --
    -- Moving, which a read-only editor does too: it scrolls, it has a caret
    -- you can put on a character, and Shift selects what you can copy.
    --
    if k == keys.UP or k == keys.DOWN then
      if ctrl then
        -- The view by a line, the caret where it is.
        self.top = math.max(1, self.top + ((k == keys.UP) and -1 or 1))
        self.followed = buf.cy
      elseif k == keys.UP then
        buf:up(shift)
      else
        buf:down(shift)
      end
      return true
    end

    if k == keys.LEFT then
      if ctrl then buf:word_left(shift) else buf:left(shift) end
      return true
    end

    if k == keys.RIGHT then
      if ctrl then buf:word_right(shift) else buf:right(shift) end
      return true
    end

    if k == keys.HOME then
      if ctrl then buf:text_start(shift) else buf:home(shift) end
      return true
    end

    if k == keys.END then
      if ctrl then buf:text_end(shift) else buf:line_end(shift) end
      return true
    end

    if k == keys.PAGEUP or k == keys.PAGEDOWN then
      local n = rows(self) - 1

      if k == keys.PAGEUP then n = -n end

      self.top = math.max(1, self.top + n)
      buf:vertical(n, shift)
      self.followed = buf.cy
      return true
    end

    if c == 5 then buf:line_end(false) return true end        -- ^E

    --
    -- **A read-only editor is still an editor**, and that is the point: what
    -- it will not do is change under a keystroke meant to navigate it -
    -- which for a pane reporting what the machine *is* would be a lie the
    -- moment somebody leaned on the keyboard. The keys that would change it
    -- are swallowed, so the window keeps them.
    --
    local editing = (c == 10 or c == 13 or c == 8 or c == 127 or c == 26
                     or c == 25 or k == keys.DELETE or c >= 32
                     or (k == 9 and self.code))

    if self.read_only then return editing end

    local done = true

    if c == 26 then                                           -- ^Z
      buf:undo()
    elseif c == 25 then                                       -- ^Y
      buf:redo()
    elseif c == 10 or c == 13 then                            -- Enter
      buf:newline(self.code ~= nil)
    elseif c == 8 or c == 127 then                            -- Backspace
      buf:backspace()
    elseif k == keys.DELETE and mods == 0 then
      buf:delete_forward()
    elseif k == 9 and self.code then                          -- Tab
      if shift then buf:outdent() else buf:tab() end
    elseif k == 47 and ctrl and self.code then                -- Ctrl+/
      buf:toggle_comment(self.code == "c" and "//" or "--")
    elseif keys.printable(c) then
      buf:insert(keys.text(c), "type")
    else
      done = false
    end

    after_edit(self)
    return done
  end

  --
  -- Clicking puts the cursor where the click was, clamped to the end of
  -- that line - which is what every editor does and what nobody notices
  -- until it does not.
  --
  function v:mouse(action, x, y)
    -- The scrollbar first: a press on it, and a drag begun on it wherever
    -- the pointer has got to since (`ui.scrollbar_mouse`). Where the view
    -- goes, the cursor is not pulled back to.
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, #buf.lines,
                                  rows(self), self.top)

    if to then
      self.top, self.followed = to, buf.cy
      return true
    end

    -- The same cell the drawing used, or a click lands on a different
    -- character from the one under the pointer. That disagreement is the
    -- whole reason `cell()` is a function rather than two captured numbers.
    local GW, GH = cell()

    if action == "press" or action == "move" then
      local row = (y - IN_Y) // GH
      local col = math.max(0, (x - IN_X) // GW - gutter_cells(self))
      local at = textbuf.byte_at(buf.lines[self.top + row] or "", col + 1)

      --
      -- The press is the anchor; the drag is the cursor.
      --
      -- The window holds the grab from press to release - see
      -- `dispatch_mouse` - so a `move` reaching this widget at all *means*
      -- the button is down, and there is nothing to remember. A press that
      -- goes nowhere leaves anchor and cursor equal, which `selection`
      -- reports as no selection, so a plain click deselects for free.
      --
      -- And a second press soon after, on the same place, selects the
      -- word there (`textbuf:word_at`, a field's double click too); the
      -- drag after it leaves the word as it is.
      -- (`ui.selection`, which every text that can be read now shares.)
      if action == "press" then
        sel:press(self.top + row, at)
      else
        sel:drag(self.top + row, at)
      end

      self.followed = buf.cy
    end

    return true
  end

  return v
end

--
-- A picture.
--
--   ui.image{ x =, y =, w =, h =, asset = "test-pattern.png" }
--   ui.image{ x =, y =, w =, h =, asset = "/Home/holiday.png" }
--
-- The picture is *named*, not carried. A decoded image is megabytes and a
-- message is two kilobytes, so the window manager loads it and this asks
-- how big it is - which is the same division as everything else here: the
-- compositor owns pixels, an application says what it wants drawn.
--
-- **A leading slash means a file rather than something compiled into the
-- image**, and that is the whole of the difference from this side. The
-- widget did not change to gain it and neither did the message: where the
-- compositor looks for a name was never the application's business, which
-- is exactly why it could be extended without touching a call site.
--
-- Bigger than its box is normal - a photograph is - so it pans rather than
-- scaling. **The primitive that would change that exists** since 15
-- September: `s:stretch`, nearest neighbour, in C where the per-pixel loop
-- belongs. Drawing through it here is a change to this widget - and to what
-- the `image` op carries - rather than a gap in the system.
--
function ui.image(spec)
  local v = ui.view(spec)

  v.focusable = true
  v.ox = 0
  v.oy = 0

  local iw, ih = 0, 0

  --
  -- Which picture this shows, changed after the fact.
  --
  -- The size has to be asked for rather than known, because the picture
  -- lives in the compositor - so a widget that could only be given one at
  -- construction meant an application that could only ever show one, which
  -- is what Photo was. Panning is reset with it: the corner of the last
  -- picture is not a place in this one.
  --
  function v:set(asset)
    self.asset = asset
    self.ox, self.oy = 0, 0

    local size = asset and fs.send("/Running/wm", { type = "image_size",
                                               asset = asset })

    iw, ih = size and size.w or 0, size and size.h or 0
    self.image_w, self.image_h = iw, ih

    return iw > 0
  end

  v:set(v.asset)

  local function clamp(self)
    local most_x = iw - self.w
    local most_y = ih - self.h

    if most_x < 0 then most_x = 0 end
    if most_y < 0 then most_y = 0 end

    if self.ox > most_x then self.ox = most_x end
    if self.oy > most_y then self.oy = most_y end
    if self.ox < 0 then self.ox = 0 end
    if self.oy < 0 then self.oy = 0 end
  end

  --
  -- `ground` is a colour to fill behind the picture instead of the sunken
  -- well, and `centre` puts a picture smaller than the widget in its middle
  -- rather than its top-left corner: `docs/apps.html`'s Photo, a picture on
  -- a dark canvas, which is how every viewer shows one.
  --
  function v:draw(g)
    if self.ground then
      g:fill(0, 0, self.w, self.h, self.ground)
    else
      g:sunken(0, 0, self.w, self.h, "sunken")
    end

    if self.image_w == 0 then
      g:text(6, 6, "Image not found", theme.text_dim)
      return
    end

    --
    -- Straight to the window manager as one command, with the source
    -- rectangle in it: a picture is one blit however big it is, and
    -- chopping it into pieces here would put every piece through a message.
    --
    -- Clipped by hand rather than by the graphics context, because the
    -- context clips *commands* and this one carries its own source
    -- rectangle - so the thing to clip is where it reads from.
    --
    local ax, ay = g.ox, g.oy
    local x0 = (ax > g.cx) and ax or g.cx
    local y0 = (ay > g.cy) and ay or g.cy
    local x1 = math.min(ax + self.w, g.cx + g.cw)
    local y1 = math.min(ay + self.h, g.cy + g.ch)

    if x1 <= x0 or y1 <= y0 then return end

    --
    -- **`fit` draws the whole picture at the widget's size**, through the
    -- compositor's scaler, instead of showing as much of it as fits. A
    -- cover is five hundred pixels and Music's design draws it at 78 and at
    -- 44; panning is right for a photograph and wrong for a sleeve.
    --
    -- The clip is the same rectangle either way, and what changes is what
    -- the source rectangle means: the whole picture, drawn into whatever
    -- part of the widget is still on screen. Scaling it by the clipped
    -- fraction would be the same mistake `stretch` refuses to make in C -
    -- an edge cut by a border is not a whole pixel of the source.
    --
    --
    -- **`contain` shrinks a picture larger than the widget until the whole
    -- of it fits, keeping its shape**, and centres it - a photograph viewer's
    -- first view of a picture, which is the whole picture. Smaller ones are
    -- left at their own size for `centre` below: enlarging a small picture
    -- only shows its pixels.
    --
    local cw, ch = self.image_w, self.image_h

    if self.contain and cw > 0 and ch > 0 and (cw > self.w or ch > self.h) then
      local dw, dh

      if cw * self.h > ch * self.w then
        dw, dh = self.w, math.max(1, ch * self.w // cw)
      else
        dw, dh = math.max(1, cw * self.h // ch), self.h
      end

      g.ops[#g.ops + 1] = {
        op = "image", asset = self.asset,
        sx = 0, sy = 0, w = cw, h = ch,
        x = ax + (self.w - dw) // 2, y = ay + (self.h - dh) // 2,
        dw = dw, dh = dh, alpha = self.alpha,
      }

      return
    end

    if self.fit and iw > 0 and ih > 0 then
      g.ops[#g.ops + 1] = {
        op = "image", asset = self.asset,
        sx = 0, sy = 0, w = iw, h = ih,
        x = ax, y = ay, dw = self.w, dh = self.h,
        alpha = self.alpha,
      }

      return
    end

    --
    -- Where the picture's own top-left corner is on the screen, and then
    -- the part of it that is inside the clip: the source rectangle is that
    -- part, measured from the corner. Panned, the corner is up and to the
    -- left of the widget; centred, it is inside it.
    --
    local iw_, ih_ = self.image_w, self.image_h
    local px, py = ax - self.ox, ay - self.oy

    if self.centre then
      if iw_ < self.w then px = ax + (self.w - iw_) // 2 end
      if ih_ < self.h then py = ay + (self.h - ih_) // 2 end
    end

    local vx0, vy0 = math.max(x0, px), math.max(y0, py)
    local vx1, vy1 = math.min(x1, px + iw_), math.min(y1, py + ih_)

    if vx1 <= vx0 or vy1 <= vy0 then return end

    g.ops[#g.ops + 1] = {
      op = "image", asset = self.asset,
      sx = vx0 - px, sy = vy0 - py,
      w = vx1 - vx0, h = vy1 - vy0,
      x = vx0, y = vy0,
    }
  end

  function v:mouse(action, x, y)
    if action == "press" then
      self.from_x, self.from_y = x, y
      self.was_x, self.was_y = self.ox, self.oy
    elseif action == "move" and self.from_x then
      self.ox = self.was_x - (x - self.from_x)
      self.oy = self.was_y - (y - self.from_y)
      clamp(self)
    end

    return true
  end

  function v:key(c)
    local step = 32

    if c == -1 then self.oy = self.oy - step; clamp(self); return true end
    if c == -2 then self.oy = self.oy + step; clamp(self); return true end
    if c == -3 then self.ox = self.ox + step; clamp(self); return true end
    if c == -4 then self.ox = self.ox - step; clamp(self); return true end

    return false
  end

  return v
end

--
-- A block of text that wraps, in a few styles.
--
--   ui.text{ x =, y =, w =, h =, blocks = {
--     { style = "title", text = "Kosmos" },
--     { style = "body",  text = "a long paragraph ..." },
--   } }
--
-- Styles rather than a markup language, and a short list of them rather
-- than a general one: this exists because two applications wanted a
-- paragraph that fits its box, and the moment it grows a parser it stops
-- being a widget and becomes a document viewer. That is a different thing
-- and it can be built on this.
--
-- Wrapping is on words, and a word longer than the line is broken rather
-- than allowed to run off the edge - which the clip would hide, so the
-- symptom would be text silently missing rather than text that looks
-- wrong.
--
function ui.text(spec)
  local v = ui.view(spec)
  local sel = ui.selection()

  v.selection = sel
  v.blocks = v.blocks or {}
  v.scroll = 0

  -- The wheel, three of the face's lines a notch; `draw` holds it inside.
  function v:wheel(n)
    self.scroll = self.scroll - n * ui.WHEEL_ROWS * gfx.height("text")
    if self.scroll < 0 then self.scroll = 0 end
    return true
  end
  v.content = 0
  v.focusable = true

  local STYLES = {
    title  = { colour = theme.text,     gap = 6, under = true },
    head   = { colour = theme.text,     gap = 6 },
    body   = { colour = theme.text_dim, gap = 2 },
    accent = { colour = theme.good,     gap = 2 },
  }

  -- One string into as many lines as it takes.
  local function wrap(text, columns)
    local lines = {}
    local line = ""

    for word in tostring(text):gmatch("%S+") do
      while #word > columns do
        if line ~= "" then lines[#lines + 1] = line; line = "" end
        lines[#lines + 1] = word:sub(1, columns)
        word = word:sub(columns + 1)
      end

      if line == "" then
        line = word
      elseif #line + 1 + #word <= columns then
        line = line .. " " .. word
      else
        lines[#lines + 1] = line
        line = word
      end
    end

    if line ~= "" then lines[#lines + 1] = line end
    if #lines == 0 then lines[1] = "" end

    return lines
  end

  --
  -- Where the scroll is allowed to be, given how tall the text turned out.
  --
  -- `content` is measured *by drawing*, so it describes the last pass -
  -- which is why this is called at the top of the next one rather than
  -- pretending to know the height in advance. It is scroll-independent:
  -- `draw` records `y + self.scroll`, which is the total height and not
  -- what happened to be on screen.
  --
  local function clamp(self)
    local most = (self.content or 0) - self.h + 8

    if most < 0 then most = 0 end
    if self.scroll > most then self.scroll = most end
    if self.scroll < 0 then self.scroll = 0 end
  end

  function v:draw(g)
    --
    -- **Clamped here, and not only when a key or the pointer moved it.**
    --
    -- Scrolling used to be clamped by the two handlers that scroll, which
    -- is every path but the one that mattered: a program setting `scroll`
    -- directly. `logview` did - it asked for a position past the end on
    -- every refresh so the newest line would stay in view, with a comment
    -- saying the widget "clamps an over-large scroll to the real bottom on
    -- the way past". Nothing did. The view scrolled a billion pixels down,
    -- every line fell outside it, and that window drew nothing at all on
    -- every machine it had run on - while its own status line truthfully
    -- counted the eighty-eight lines it was not showing.
    --
    -- So the widget clamps here - **against the height the previous draw
    -- measured**, which is all `content` is. A caller asking for the bottom
    -- this way therefore lands one draw behind whatever it has just added,
    -- and on the first draw, before anything has been measured, at the top.
    -- Log View did exactly that: it opened at the top of the log and stayed
    -- there until the log changed. It follows the log itself now, and a
    -- widget that wanted to stick to the bottom would have to measure before
    -- it clamps rather than after.
    --
    clamp(self)

    local columns = (self.w - 8) // GW

    if columns < 1 then return end

    local y = 4 - self.scroll

    -- Every line as drawn, where it is, and how it joins the next - what
    -- the selection is over (`ui.selection`). A paragraph's wrapped lines
    -- join with a space, so a copied paragraph is one line again.
    local lines, joins, tops = {}, {}, {}

    for _, b in ipairs(self.blocks) do
      local style = STYLES[b.style or "body"] or STYLES.body
      local wrapped = wrap(b.text, columns)

      for i, line in ipairs(wrapped) do
        local n = #lines + 1

        lines[n], tops[n] = line, y + self.scroll
        if i < #wrapped then joins[n] = " " end

        -- Only what is inside. The clip would hide the rest anyway; not
        -- emitting it keeps a long document from becoming a long message.
        if y > -GH and y < self.h then
          g:text(4, y, line, style.colour)
          sel:paint(g, n, 4, y, line, GH)
        end

        y = y + GH
      end

      if style.under then
        if y > -2 and y < self.h then
          g:fill(4, y - 2, self.w - 8, 1, theme.line)
        end
        y = y + 4
      end

      y = y + style.gap
    end

    -- How tall the whole thing is, discovered by drawing it. Kept so that
    -- scrolling can stop at the bottom rather than running off into
    -- nothing, which is what an unclamped scroll does and what makes a
    -- document look like it has been lost.
    self.content = y + self.scroll
    self.tops = tops
    sel:set(lines, joins)
  end

  --
  -- Scrolling. Arrows a line, page keys a screen, and dragging inside it
  -- moves with the pointer - which is what a document does everywhere and
  -- is three lines here because the pointer already grabs.
  --

  function v:key(c)
    if c == -1 then self.scroll = self.scroll - GH; clamp(self); return true end
    if c == -2 then self.scroll = self.scroll + GH; clamp(self); return true end

    -- Space and backspace, which is how every document reader has paged
    -- since before there were mice.
    if c == 32 then
      self.scroll = self.scroll + self.h - GH
      clamp(self)
      return true
    end

    if c == 8 or c == 127 then
      self.scroll = self.scroll - self.h + GH
      clamp(self)
      return true
    end

    return false
  end

  --
  -- **The pointer selects** (`docs/clipboard.md` C3), as it does in every
  -- text: a press, a drag, a double click for a word. It used to drag the
  -- text up and down, which the wheel, the arrows and the page keys all
  -- still do; a drag past the top or the bottom scrolls a line on the way.
  --
  -- Which line a height is: the last that starts at or above it, so the
  -- gap under a heading belongs to the heading.
  local function at(self, x, y)
    local tops, lines = self.tops or {}, sel.buf.lines
    local want, n = y + self.scroll, 1

    while tops[n + 1] and tops[n + 1] <= want do n = n + 1 end

    if not tops[1] then return 1, 1 end
    if want < tops[1] then return 1, 1 end

    return n, ui.column_at(lines[n], x - 4)
  end

  function v:mouse(action, x, y)
    if action ~= "press" and action ~= "move" then return true end

    if action == "move" then
      if y < 0 then self.scroll = self.scroll - GH; clamp(self) end
      if y > self.h then self.scroll = self.scroll + GH; clamp(self) end
    end

    local line, col = at(self, x, y)

    if action == "press" then sel:press(line, col) else sel:drag(line, col) end

    return true
  end

  -- Select All and Copy; the window answers the rest (`window:edit_refusal`).
  function v:edit(kind) return sel:edit(kind) end
  function v:can_edit(kind) return sel:can_edit(kind) end

  return v
end

--------------------------------------------------------------------------
-- Replicants.
--
-- `ui.md` 16.8, and the most BeOS thing here. In BeOS you could drag a view
-- out of one application and drop it into another and it kept working - a
-- clock, a CPU meter, a mini player. It was implemented with `BArchivable`
-- and by loading a binary add-on into the destination process, which was
-- fragile and an enormous attack surface: the thing you dropped was native
-- code with the full run of its host.
--
-- Here a view is Lua source plus a state table plus a list of what it needs,
-- and all three are ordinary values that cross a boundary the way any value
-- does:
--
--   { source = "...the view's code...",
--     state  = { format = "24h" },
--     needs  = { "/Devices/cpu" } }
--
-- The host loads the source into an environment built from `needs` and
-- nothing else. A replicant that asked for /Devices/cpu cannot read your files -
-- not because it is checked when it tries, but because there is no name in
-- its world that reaches them.
--
-- **The honest limit.** A replicant runs *inside* its host's process, so
-- this is a restriction in the language and not one the kernel enforces:
-- the address space is the host's, and Lua is what stands between them. It
-- is strictly more than BeOS offered - which was nothing - and strictly less
-- than a separate process would be. Something that needs the stronger
-- guarantee should be an application in a window, which is a different
-- thing wanting a different mechanism.
--------------------------------------------------------------------------

--
-- A namespace with exactly the paths `needs` asked for.
--
-- Prefix matching, so "/Devices/cpu" grants that node and anything under it and
-- nothing beside it: "/Devices/cpuboard" does not match, because the test is on
-- a path component and not on a string.
--
function ui.restricted(needs)
  local allowed = {}

  for _, path in ipairs(needs or {}) do
    allowed[#allowed + 1] = path
  end

  -- Whatever the case of either, as the namespace behind it finds a name
  -- (`roadmap.md` 6s): given `/Devices/clock`, `/Dev/Clock` is the same path.
  local function permitted(path)
    local p = tostring(path):lower()

    for _, prefix in ipairs(allowed) do
      local want = prefix:lower()

      if p == want or p:sub(1, #want + 1) == want .. "/" then
        return true
      end
    end
    return false
  end

  local function guard(fn)
    return function(path, ...)
      if not permitted(path) then
        -- The same sentence the namespace itself gives, and for the same
        -- reason: nothing was denied, there is simply no such path here.
        return nil, "no such path: " .. tostring(path)
      end
      return fn(path, ...)
    end
  end

  return {
    read    = guard(fs.read),
    list    = guard(fs.list),
    getattr = guard(fs.getattr),
    query   = guard(fs.query),
  }
end

--
-- A view built from one of those descriptions.
--
-- The source must return a factory: a function taking the state table and
-- returning something with a `draw(self, gc)`. Optionally a `tick(self)`,
-- called once a pass, which is how a clock is a clock.
--
function ui.replicant(spec)
  local v = ui.view{ x = spec.x or 0, y = spec.y or 0,
                     w = spec.w or 160, h = spec.h or 40 }

  --
  -- What a replicant may see. Deliberately small and deliberately explicit:
  -- adding to this list is granting something to every replicant that will
  -- ever run, so it is a list and not a metatable onto _G.
  --
  -- **`measure` and `height` were granted on 20 September**, deliberately
  -- and for a reason rather than for convenience: a replicant that can only
  -- see `gfx.font` can only lay text out by counting cells, which is wrong
  -- for every face that is not the bitmap - the clock centred itself with
  -- `#text * gfx.font.w` and drifted the moment the desktop took IBM Plex.
  -- Changing that line to measure broke every replicant at once, because
  -- the function was not in here, and the display suite caught it.
  --
  -- Both are pure: they read the faces this process has already loaded and
  -- tell you how wide or tall a string would be. Nothing is drawn, nothing
  -- is changed, and a replicant already draws through the host's `gc` with
  -- the host's faces - so this grants an *answer* about what is about to
  -- happen anyway.
  --
  local env = {
    gfx = { font = gfx.font, measure = gfx.measure, height = gfx.height },
    fs = ui.restricted(spec.needs),
    ticks = sys.ticks,
    theme = theme,

    math = math, string = string, table = table,
    tostring = tostring, tonumber = tonumber,
    ipairs = ipairs, pairs = pairs, select = select,
    type = type, error = error, pcall = pcall,
  }

  local chunk, err = load(spec.source, "=replicant", "t", env)

  if not chunk then
    return nil, "replicant: " .. tostring(err)
  end

  local ok, factory = pcall(chunk)

  if not ok or type(factory) ~= "function" then
    return nil, "replicant: the source did not return a factory"
  end

  local made
  ok, made = pcall(factory, spec.state or {})

  if not ok or type(made) ~= "table" or type(made.draw) ~= "function" then
    return nil, "replicant: the factory did not produce a view"
  end

  v.instance = made

  function v:draw(g)
    -- Its failure is its own. A replicant that raises stops drawing and
    -- leaves everything around it alone, which is the property that makes
    -- dropping a stranger's view into your window a reasonable thing to do.
    local drew, why = pcall(made.draw, made, g, self.w, self.h)

    if not drew then
      g:fill(0, 0, self.w, self.h, theme.sunken)
      g:text(2, 2, "replicant: " .. tostring(why):sub(1, 40), theme.bad)
    end
  end

  function v:tick()
    if made.tick then pcall(made.tick, made) end
  end

  return v
end

--------------------------------------------------------------------------
-- A window: the root view, the conversation with the window manager, and
-- the properties it publishes.
--
-- The publishing is the part worth explaining. `roadmap.md` M7 asks that an
-- application be manipulable from the shell "without its author having done
-- anything", and this is where that is paid for: a window registers itself
-- with /Running and answers reads and writes for its own properties. An
-- application that calls `ui.window` is scriptable; one that does not, is
-- not. Nobody writes scripting code either way.
--
-- In BeOS this was the same bargain and it worked for the same reason - an
-- application was scriptable because its author used BApplication, not
-- because they supported scripting. The difference here is that the
-- properties are a namespace rather than a message hierarchy, so the shell
-- needs no special verb: `cat /Running/gallery/title` is the ordinary read.
--------------------------------------------------------------------------

local window = {}
window.__index = window

--
-- The three faces the desktop is using, applied in this process.
--
-- A window that draws its own pixels rasterizes its own glyphs, so it needs
-- to be told which faces to use - twice: once when it opens, and again
-- whenever somebody changes them. Both paths call this.
--
-- A face that will not load leaves the previous one in place rather than
-- raising: a font is a preference, and an application that dies because
-- somebody picked an odd one is worse than an application with the old
-- font.
local sized_faces = {}
local sized_order = {}                  -- their keys, in the order first asked
local loaded_fonts = {}                 -- what `gfx` was last given, by role

local apply_fonts

--
-- **A new look, applied**: the palette mutated in place, the desktop's
-- colour, and the faces. The kit's own loop does it for a window it runs,
-- and `direct_event` for one that runs its own - which until 8 October did
-- not, so an application with its own loop asked whether the look was dark
-- and was answered from the look it had opened with (Maps, Diego: "maps
-- needs to follow the users theme preferences").
--
local function apply_look(ev)
  if ev.palette then theme.apply(ev.palette) end
  if ev.desktop then theme.override { desktop = ev.desktop } end

  apply_fonts(ev.fonts)
end

function apply_fonts(fonts)
  if type(fonts) ~= "table" then return end

  -- **The same fonts again are not a change.** Every window that opens is
  -- told the desktop's faces, and a process with two windows - Cafesa3D and
  -- its Render window - was told the same ones twice, and threw away every
  -- face it had asked for by size in between: the numbers it held drew in
  -- the bitmap font from then on.
  --
  -- Held against what `gfx` was actually given in this process, not against
  -- `theme.fonts`, which starts as the shipped defaults - the very faces
  -- the desktop sends first, so comparing with it loaded nothing at all.
  local changed = false

  for _, role in ipairs(theme.roles) do
    local want, have = fonts[role], loaded_fonts[role]

    if type(want) == "table" and want.font
       and not (have and have.font == want.font and have.px == (tonumber(want.px) or 16)) then
      changed = true
    end
  end

  if not changed then return end

  -- **Four roles, which this loop said three of.** The compositor applies
  -- `title` as well, so an application that asked for it measured against a
  -- face it had never loaded - the 8x16 bitmap - while the compositor drew
  -- the desktop's title face. Found on 15 September, writing the size below.
  for _, role in ipairs(theme.roles) do
    local want = fonts[role]

    if type(want) == "table" and want.font then
      gfx.use_font(want.font, tonumber(want.px) or 16, role)
      theme.fonts[role] = { font = want.font, px = tonumber(want.px) or 16 }
      loaded_fonts[role] = theme.fonts[role]
    end
  end

  -- The faces asked for by size were cut from the old fonts - and their
  -- slots are given back with them, since this cache is the only thing in
  -- a process holding one (`gfx.release_faces`). Clearing it alone left the
  -- slots taken, and a process told of new faces a few times ran out.
  --
  -- **And cut again from the new ones, in the order they were first
  -- asked for.** An application keeps the number `ui.sized` gave it, and
  -- the pool fills from its lowest free slot, so asking again in the same
  -- order puts each size back on the number its holder has.
  gfx.release_faces()

  for number in pairs(sized_back) do sized_back[number] = nil end

  for _, key in ipairs(sized_order) do
    local role, variant, px = key:match("^([^:@]+):?([%a]*)@(%d+)$")
    local want = theme.fonts[role]

    variant = (variant ~= "") and variant or nil
    sized_faces[key] = want and gfx.face(want.font .. (variant and ("-" .. variant) or ""),
                                         tonumber(px)) or false

    if sized_faces[key] then
      sized_back[sized_faces[key]] = { role = role, px = tonumber(px), variant = variant }
    end
  end
end

--
-- **A view drawn into a surface**, for a window whose pixels its program
-- draws: the same commands a kit window paints into its own region, made
-- the same way and run by `/Kosmos/Libraries/paint.lua` - so a widget looks
-- the same in either kind of window. Cafesa3D's
-- Script panel is the first to want it, for the IDE's editor (`roadmap.md`
-- 6n, step 6). `x`, `y` is where the view's own corner lands in the surface,
-- and nothing is drawn outside the view.
--
do
  local painter = nil
  local pictures = {}
  local DECODE = { png = "png", jpg = "jpeg", jpeg = "jpeg" }

  -- A file on the disk, a photograph Photo shows: `pictures.lua`'s, read
  -- into pages and decoded there, the last four kept (`pictures.kept`).
  local files_kept = nil

  --
  -- **A surface this process lent the painter, by a name** (Quick Look's
  -- PDF pages, `docs/quicklook.html`): something drawn here in C - a page
  -- the PDF Kit rendered - drawn into a kit window by the same `image`
  -- command a picture is, with no copy. A window paints itself in its own
  -- process (`docs/astra-display.md` D2c), so the surface never leaves it.
  -- Lent with `ui.lend_picture(name, s)`, given back with `nil`.
  --
  local lent = {}

  function ui.lend_picture(name, surface)
    lent[name] = surface
  end

  --
  -- **A thumbnail** (`docs/wallpapers.html`): `thumb:WxH:` and a picture's
  -- name - a file or one the image carries - decoded once, the middle of it
  -- with the thumbnail's shape shrunk to W by H, and the picture given back
  -- at once. **Made here, in the window's own process**, as everything it
  -- draws is (`docs/astra-display.md` D2): a decode in Preferences, never
  -- one that stops the desktop composing. Twenty wallpapers in the row are
  -- twenty surfaces of 56 KB at 150 by 94, not twenty the size of a screen.
  -- The last 64 kept, the oldest freed; what each cost said once.
  --
  local thumbs, thumbs_made = {}, {}
  local counter_hz = nil

  local function thumbnail(name, w, h, of)
    local got = thumbs[name]

    if got ~= nil then return got or nil end

    thumbs[name] = false

    if w < 1 or h < 1 or w > 512 or h > 512 then return nil end

    counter_hz = counter_hz or (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

    local began = sys.ticks()
    local full = use("/Kosmos/Libraries/pictures.lua").from(of)

    if not full then return nil end

    local pw, ph = full:size()
    local cw, ch = pw, ph

    if pw * h > ph * w then cw = ph * w // h else ch = pw * h // w end

    local made = gfx.surface{ w = w, h = h }

    made:fill(0, 0, w, h, 0xff000000)
    made:stretch(full, (pw - cw) // 2, (ph - ch) // 2, cw, ch, 0, 0, w, h, nil, true)
    full:free()

    thumbs[name] = made
    thumbs_made[#thumbs_made + 1] = name

    while #thumbs_made > 64 do
      local old = table.remove(thumbs_made, 1)

      if thumbs[old] then thumbs[old]:free() end

      thumbs[old] = nil
    end

    print(("ui: thumbnail %dx%d of %s, from %dx%d, in %d ms"):format(
          w, h, of, pw, ph, (sys.ticks() - began) * 1000 // counter_hz))
    return made
  end

  -- A picture carried in the image, decoded once: a line icon, an icon -
  -- or, named by a path, a file; or a thumbnail of either.
  local function picture(name)
    if lent[name] then return lent[name] end

    local tw, th, of = tostring(name):match("^thumb:(%d+)x(%d+):(.+)$")

    if tw then return thumbnail(name, tonumber(tw), tonumber(th), of) end

    if tostring(name):sub(1, 1) == "/" then
      files_kept = files_kept or use("/Kosmos/Libraries/pictures.lua").kept(4)
      return files_kept:get(name)
    end

    local got = pictures[name]

    if got ~= nil then return got or nil end

    got = false

    local kind = DECODE[tostring(name):lower():match("%.(%a+)$") or ""]
    local bytes = kind and sys.asset(name)

    if bytes then
      local ok, made = pcall(gfx[kind], bytes)

      if ok and made then got = made end
    end

    pictures[name] = got
    return got or nil
  end

  -- The same, for a widget that wants a picture made before it is drawn -
  -- the carousel's thumbnails, one a pass, outside a paint.
  ui.picture = picture

  -- Drops what is held for a file and its thumbnails, after the file changed.
  function ui.forget_picture(path)
    if files_kept then files_kept:forget(path) end

    for name, s in pairs(thumbs) do
      if name:sub(-#path - 1) == ":" .. path then
        thumbs[name] = nil
        if s then s:free() end
      end
    end
  end

  --
  -- **A frame's commands, drawn here** (`docs/astra-display.md` D2): what a
  -- window that draws itself does with the list it would have sent - the
  -- same `paint.lua`, with this process's pictures and faces.
  --
  --
  -- At a scale (D2c), each command made the screen's pixels by `paint.scale`
  -- - the window manager's `scale.px` sum - and its text drawn in its role's
  -- face at the scale: the faces this process lays out in stay at points.
  --
  local scaled = {}

  function ui.paint_ops(surface, ops, pct)
    local paint = use("/Kosmos/Libraries/paint.lua")

    if not pct or pct == 100 then
      painter = painter or paint.new(picture, ui.sized)
      paint.run(surface, ops, painter)
      return
    end

    if not scaled[pct] then
      scaled[pct] = paint.new(picture, function(role, px, variant)
        local want = theme.fonts[role or "ui"]
        local at = px or (want and want.px) or 16

        return ui.sized(role, math.floor(at * pct / 100 + 0.5), variant)
      end, true)
    end

    for _, o in ipairs(ops) do paint.scale(o, pct, picture) end

    paint.run(surface, ops, scaled[pct])
  end

  function ui.paint_view(view, surface, x, y)
    painter = painter or use("/Kosmos/Libraries/paint.lua").new(picture, ui.sized)

    local g = new_gc()

    g.ox, g.oy = (x or 0) - view.x, (y or 0) - view.y
    g.cx, g.cy, g.cw, g.ch = x or 0, y or 0, view.w, view.h

    view:paint(g)
    use("/Kosmos/Libraries/paint.lua").run(surface, g.ops, painter)
  end
end

--
-- **A role's font at a size of its own.**
--
-- `gfx.face` keeps a pool of sixty-four beyond the six roles and answers
-- `nil, "no room for another face"` rather than throwing one out - so a size
-- that cannot be served falls back to the role itself, which draws at the
-- desktop's size rather than in the bitmap font. Remembered per role and
-- size, and forgotten when the fonts change.
--
-- **And a weight or a slant of it**: `variant` is `bold`, `italic` or
-- `bolditalic`, the role's font with that ending - `ibmplexsans-bold` -
-- for Text Editor's Markdown (`roadmap.md` 6zs). A look whose font has no
-- such file draws the role's own, which is plain rather than wrong.
--
function ui.sized(role, px, variant)
  role = role or "ui"

  local want = theme.fonts[role]

  if not want then return role end

  px = px or want.px

  if not variant and px == want.px then return role end

  local key = role .. (variant and (":" .. variant) or "") .. "@" .. px
  local got = sized_faces[key]

  if got == nil then
    got = gfx.face(want.font .. (variant and ("-" .. variant) or ""), px) or false
    sized_faces[key] = got
    sized_order[#sized_order + 1] = key

    if got then sized_back[got] = { role = role, px = px, variant = variant } end
  end

  if not got and variant then return ui.sized(role, px) end

  return got or role
end

--
-- **A step of the type scale** (`theme.scale`, `hig.md` 11a): `caption`,
-- `small`, `page` or `display`, its role's face at its size; `body` and
-- `title` are the roles themselves. A name that is none of these is taken
-- as a role, so `ui.type("text")` is the text role.
--
function ui.type(name, variant)
  local step = theme.scale[name]

  if step then return ui.sized(step.role, step.px, variant) end
  if name == "body" then return ui.sized("text", nil, variant) end

  return ui.sized(name, nil, variant)
end

--
-- **Two surfaces' worth of memory, shared**: what a window that draws its
-- own pixels draws into - one shown while the other is drawn - mapped here
-- and handed to the window manager as a capability. The region, and the
-- capability, which the window keeps so it can let the region go: when it
-- closes, and when it is resized and a region of the new size replaces it
-- (`roadmap.md` 6zz e). Made by `regions.lua`, as every region is.
--
local regions = use("/Kosmos/Libraries/regions.lua")

local function direct_region(w, h)
  local bytes = gfx.bytes(w, h)
  local made = regions.make(bytes * 2)

  if not made then return nil, nil end

  return { [1] = gfx.wrap{ at = made.at, w = w, h = h },
           [2] = gfx.wrap{ at = made.at + bytes, w = w, h = h },
           draw_into = 2, w = w, h = h }, made.cap
end

--
-- **The desktop's scale, asked**: what a window that draws itself makes its
-- region at (D2c) - when it opens, and again when it is told a new size,
-- which is what a change of scale tells it.
--
local function scale_now()
  local r = fs.send("/Running/wm", { type = "scale" })

  return (r and r.ok and math.tointeger(r.pct)) or 100
end

local function at_scale(v, pct) return math.floor(v * pct / 100 + 0.5) end


function ui.window(spec)
  spec = spec or {}

  --
  -- **One chrome: a window's header is its title bar** (`roadmap.md`, agreed
  -- 7 October; Diego: "we need to get rid of the old window chrome as we are
  -- staying with the new one only", "that does away with the extra
  -- titlebar"). An ordinary window that draws no header of its own is given
  -- one here - the title, the three lights, dragged by it - above what it
  -- draws: an outer frame holds the header and, below it, `root`, which is
  -- where the application lays itself out exactly as before, its size the
  -- size it asked for. A window that has a header of its own (`header =
  -- true`), and the kinds that wear none - a strip, a popup, a tip, a
  -- banner, the backdrop, a full screen - are as they were.
  --
  local auto_head = not (spec.header or spec.direct or spec.backdrop
                         or spec.fullscreen or spec.strip or spec.popup
                         or spec.tip or spec.banner)

  --
  -- **And a window that draws its own pixels** (step 2): the band is drawn
  -- by this kit into the top of its surface - its title, and its menus'
  -- titles where it has a menu bar - and the application is handed the
  -- surface below it (`window:surface`, a view), its commits moved down
  -- past it (`window:commit`) and the pointer moved up for it
  -- (`window:band_events`, which `wmproto.poll` runs) - so no application
  -- that draws its own pixels changes for it, and none can draw over it.
  --
  local band = spec.direct and not (spec.header or spec.backdrop or spec.fullscreen
                                    or spec.strip or spec.popup or spec.tip
                                    or spec.banner) or false
  local head_h = (auto_head or band) and L.head or 0

  --
  -- `direct = true` asks for a window whose pixels this process draws
  -- itself, into memory both it and the compositor can see.
  --
  -- `gfx.md` 19.4. Every window has such a region now; what `direct` adds
  -- is that the application draws into it with its own hand rather than
  -- the kit painting widgets there - a video frame, a rendered scene, where
  -- the whole surface changes every frame.
  --
  -- Two buffers in one region: this process draws into the one the
  -- compositor is not showing, and `commit` swaps them. No locks, because
  -- neither side ever touches the buffer the other is using.
  --
  local shared_cap = nil
  local region = nil

  --
  -- **An ordinary window that draws itself** (`docs/astra-display.md` D2,
  -- decided 9 October: "every window draws itself"): its frame's commands
  -- run here, into a region of its own, and committed - rather than sent
  -- for the window manager to carry out. `draws_itself` tells the window
  -- manager so; at a scale the region is made in the screen's pixels and
  -- the commands drawn scaled (D2c), so it is shown as it is, never
  -- stretched.
  --
  -- **Every window the kit draws** since D2d - one with the kit's header or
  -- one of its own, a popup, a tip, a banner, a strip, the backdrop, a full
  -- screen; a direct window draws itself already, by the application's own
  -- hand. The window manager tells one it sizes to the screen its new size
  -- as it tells any (`swap_surface`). There is no other way since D2e: the
  -- drawing commands it would have sent are gone.
  local draws_itself = not spec.direct
  local pct = 100

  if spec.direct then
    region, shared_cap = direct_region(spec.w or 400, (spec.h or 240) + head_h)
  elseif draws_itself then
    pct = scale_now()
    region, shared_cap = direct_region(at_scale(spec.w or 400, pct),
                                       at_scale((spec.h or 240) + head_h, pct))

    if not region then return nil, "no memory for this window's pictures" end
  end

  local reply, err = fs.send("/Running/wm", {
    type = "open",
    title = spec.title or "window",
    w = spec.w or 400, h = (spec.h or 240) + head_h,
    x = spec.x, y = spec.y,

    -- The file this process runs, as its runner kept it: what the Deskbar
    -- reads the window's picture from (`-- kosmos: icon`).
    program = sys.program,

    -- The window everything else sits on: undecorated, screen-sized, at the
    -- bottom of the stack and never raised. The desktop is one of these.
    backdrop = spec.backdrop or nil,

    --
    -- **Full screen**: undecorated too, at the origin, and in front of
    -- everything including the Deskbar. The application makes its buffers
    -- the size of the screen and asks for this; the window manager does not
    -- resize it into place, because a window that draws its own pixels
    -- cannot be resized at all (`wm.lua`, on `fullscreen`).
    --
    fullscreen = spec.fullscreen or nil,

    --
    -- **Maximised**: where the window manager's maximise would put it, and
    -- left there even over other windows, which is what maximised means.
    -- A window that draws its own pixels asks `workarea` for the size first
    -- and opens at it, since it cannot be resized into place afterwards.
    --
    maximised = spec.maximised or nil,

    -- A window that draws its own pixels and can make a new region at
    -- another size, and says so: it gets a grip (`take_size`, 6zz e).
    resizable = (spec.direct and spec.resizable) or draws_itself or nil,
    draws_itself = draws_itself or nil,

    -- **May be glass** (Liquid Glass LG4): a window the kit draws on the
    -- palette's ground - not one that asked for a colour of its own, and
    -- not a strip, a tip or a banner, which paint their own glass. Under a
    -- glass look its ground is the tint and the window manager frosts it;
    -- under any other it is the window it always was.
    glassable = (draws_itself and spec.background == nil and not spec.strip
                 and not spec.tip and not spec.banner) or nil,

    -- And its opposite: a strip across the top, undecorated and pinned,
    -- which takes room away from the screen rather than sitting over it.
    strip = spec.strip or nil,

    -- A mark on the window's Deskbar button, over its application's
    -- picture: a line icon's name - `private`, JetSki's private window's
    -- mask (`docs/private.md` P2) - for a window that is not like the
    -- application's others.
    badge = type(spec.badge) == "string" and spec.badge or nil,

    -- A strip at the foot of the screen that floats above the edge and is
    -- centred rather than across it - the dock (`roadmap.md`, a dock at the
    -- bottom) - and a strip blended over what is behind it, as the desktop
    -- is: the dock's pill, and the strip at the top over the wallpaper.
    floating = (spec.strip and spec.floating) or nil,
    blend = (spec.strip and spec.blend) or nil,

    -- **A panel that comes and goes** - the dock's launcher, and its quick
    -- settings: no title bar and no frame, rounded and shadowed as the look
    -- has windows, put exactly where it asked, and closed by a press
    -- anywhere outside it, which goes nowhere else. It takes the keys, as a
    -- menu does not.
    popup = spec.popup or nil,

    -- **A tip**: shown and nothing else - no press, no focus, blended - a
    -- name over a dock's icon.
    tip = spec.tip or nil,

    -- **A banner**: a tip that takes a press - a notification, in front of
    -- everything and never taking the keys from whoever is typing.
    banner = spec.banner or nil,

    --
    -- In the middle of the screen, and asked for rather than computed here.
    --
    -- An application does not know how big the screen is when it opens - it
    -- has no framebuffer and no business having one - so "centre me" is the
    -- only form this request can take. The window manager is the process
    -- that knows both numbers, and it is also the one that knows a strip
    -- along the top has taken a piece of the screen away.
    --
    -- It also turns off the cascade. A window that asked for the middle
    -- means the middle: stepping it down and across to avoid whatever is
    -- already there would put it somewhere it did not ask for, which for
    -- the launcher pad is the entire bug - it appeared in a different place
    -- every time because it was being placed *around* the windows already
    -- open.
    --
    centre = spec.centre or nil,

    -- Whether something dragged from another window may be let go over
    -- this one. It decides whether the desktop outlines this window while
    -- a drag is overhead - see `wm.lua` - so saying yes and then ignoring
    -- the drop is a promise the window does not keep.
    drops = spec.drops or nil,

    --
    -- **A header that can be the title bar** (`roadmap.md` 6zj): this
    -- window has one, marked `title_bar`, which can hold the three and be
    -- taken hold of. Whether it is, the look decides and the reply says
    -- (`headed`): Plex's windows have no bar above them, Classic's keep the
    -- tab.
    --
    header = (spec.header or auto_head or band) or nil,

    --
    -- **A menu bar, for a window that draws its own pixels and has no
    -- band** - one with a header of its own, or full screen. With a band
    -- the kit draws the menus' titles there itself; without one the window
    -- manager draws the strip above the window and says when a title is
    -- pressed, and the menu itself is this kit's, opened by
    -- `direct_event`. Only the titles go: the items stay here, where their
    -- `on_choose` can run.
    --
    menubar = (spec.direct and spec.menubar and not band) and (function()
      local titles = {}

      for i, m in ipairs(spec.menubar) do titles[i] = tostring(m.title) end

      return titles
    end)() or nil,

    -- Always, and it is the kit saying "I understand `button`" rather than
    -- the application asking for anything.
    --
    -- The window manager will not send a right press to a window that has
    -- not said this, because a program that has never heard of one reads it
    -- as a left press and acts on it - `handlers.open` in `wm.lua` has the
    -- argument. Every window built here goes through `dispatch_mouse`,
    -- which reads `button` and drops a right press no view claimed, so it
    -- is safe here in a way it is not for a hand-written event loop. An
    -- application that wants one writes `on_context` and nothing else.
    context = true,
  }, shared_cap)

  if not reply then
    -- The region asked for with it, given back: a window that did not open
    -- has no pixels to keep.
    if shared_cap then sys.release(shared_cap) end

    return nil, err
  end

  -- Whatever the desktop looks like right now, before the first paint. The
  -- palette is mutated in place as always, so every widget this window is
  -- about to build reads the right colours from the start.
  if reply.palette then theme.apply(reply.palette) end
  if reply.desktop then theme.override { desktop = reply.desktop } end
  apply_fonts(reply.fonts)
  set_double_click(reply.double_click_ms)

  -- Not taken - the scale changed as it opened - and nothing else to draw
  -- with: the window closed, and said.
  if draws_itself and not reply.draws_itself then
    fs.send("/Running/wm", { type = "close", window = reply.window })
    if shared_cap then sys.release(shared_cap) end
    return nil, "the window manager did not take this window's pictures"
  end

  local w = setmetatable({
    handle = reply.window,
    -- Under the kit's header for a kit window; for a direct one, whose
    -- events are moved up past the band before anything here sees them,
    -- the content's own top.
    root = ui.view{ x = 0, y = band and 0 or head_h, w = reply.w, h = reply.h - head_h,
                    follow = { "left", "right", "top", "bottom" } },
    head_h = head_h,
    band = band and { version = 1, drawn = {}, spans = {} } or nil,

    -- Menus this window has open, innermost last. See `push_menu`.
    menus = {},

    -- A direct window's menu bar - titles and items - for `direct_event`.
    direct_menus = spec.direct and spec.menubar or nil,

    -- Where this window's content begins on the screen. The window manager
    -- says so in the reply because it clamps what it was asked for, and
    -- anything that places a menu needs it.
    origin_x = reply.x or 0,
    origin_y = reply.y or 0,

    --
    -- And how big it actually is, for the same reason and it was missing.
    --
    -- The size in the reply is the size the compositor granted, which is
    -- not always the size that was asked for - it clamps to the screen and
    -- to a floor. `root` was built from it and nothing else was, so an
    -- application that laid out from its own numbers drew short and left
    -- whatever it did not reach showing. The bar across the top asked for
    -- 26 rows, was granted 32, painted 26, and the six nobody painted read
    -- as a border under it.
    --
    w = reply.w,
    h = reply.h - head_h,
    -- Nil unless the application asked for a particular colour, so that
    -- `paint` can fall back to the palette *at the moment it draws*.
    -- Resolving it here instead captured the colour once, at creation, and
    -- a window then kept its original background through a theme change
    -- while every widget inside it followed - which looks like the theme
    -- half worked, and is the one thing that was wrong when it did.
    background = spec.background,
    glassable = (draws_itself and spec.background == nil and not spec.strip
                 and not spec.tip and not spec.banner) or nil,
    -- A popup's ground is glass where a window's would not be (A4b).
    popup = spec.popup or nil,

    -- Whether its header is its title bar, and the room the three take in
    -- it (`window:place_lights`).
    headed = reply.headed == true,
    lights = type(reply.lights) == "table" and reply.lights or nil,

    focus = 1,
    running = true,
    title = spec.title or "window",
    x = spec.x or 0,
    y = spec.y or 0,
    properties = {},
    dirty = false,
    region = region,
    shared_cap = region and shared_cap or nil,
    draws_itself = draws_itself or nil,
    pct = draws_itself and pct or nil,
    ticking = {},
    tick_every = spec.tick_every or 0,
  }, window)

  --
  -- **The root view points back at its window**, so a control can find the
  -- window it is in by walking `parent` - which is how `ui.dropdown` opens a
  -- menu without every application having to hand it one.
  --
  -- The chain stops at `root`, because `win:add` places children under it
  -- and `root.parent` is nothing. Nothing needed to cross that gap until a
  -- widget wanted to draw outside itself; a menu belongs to the window and
  -- is drawn in the window's coordinates, so a control that opens one has to
  -- reach it.
  --
  w.root.window = w

  -- A window whose band this kit draws is one `wmproto.poll` hands its
  -- events through `band_events` for.
  if band then wmproto.banded[w.handle] = w end

  -- **And whatever asks it something, answered in every poll.** `run`
  -- serves its endpoint each pass; a window that draws itself runs its own
  -- loop around `wmproto.poll` and never did, so a request to it - its
  -- controls, its title - waited for good (`automations.md` A2: Mail did).
  -- `poll` answers for it now, whichever loop it is.
  wmproto.served[w.handle] = w

  -- The frame the window draws, hits and resizes: the header and `root`
  -- under it, or `root` itself when the kit adds no header.
  if auto_head then
    w.frame = ui.view{ x = 0, y = 0, w = reply.w, h = reply.h }
    w.frame.window = w
    w.auto_header = ui.header{ x = 0, y = 0, w = reply.w,
                               title = spec.title or "window", title_bar = true }
    w.frame:add(w.auto_header)
    w.frame:add(w.root)
  else
    w.frame = w.root
  end

  --
  -- What every window exposes, before the application adds anything.
  --
  -- A getter and a setter, so a property is a live view of the thing and
  -- not a copy that drifts. Writing `title` really renames the window,
  -- because the setter is what renaming is.
  --
  w:publish("title",
            function() return w.title end,
            function(v) w:retitle(v) end)

  w:publish("x", function() return w.x end,
                 function(v) w:move(tonumber(v) or w.x, w.y) end)
  w:publish("y", function() return w.y end,
                 function(v) w:move(w.x, tonumber(v) or w.y) end)
  w:publish("width",  function() return w.root.w end)
  w:publish("height", function() return w.root.h end)

  -- Whatever the application declared, the same way, with no ceremony:
  -- ui.window{ ..., properties = { brush = { get = ..., set = ... } } }
  for name, p in pairs(spec.properties or {}) do
    w:publish(name, p.get, p.set)
  end

  w:take_name(spec.title or "app")

  --
  -- **Buffers at the size granted, not the size asked** (`testing.md`
  -- 18.355). A window that draws its own pixels made them at what it asked
  -- for, and the window manager may give it less - the screen less a
  -- border - or more, the floor of 32. Drawn at the asked size into a window
  -- shown at the granted one, Groove came out in diagonal bands on the
  -- M700; so before the first frame there are buffers the granted size,
  -- handed over as a resize hands them (`take_size`), and `surface()` is
  -- the size to lay out from.
  --
  if region and (w.w ~= (spec.w or 400) or w.h ~= (spec.h or 240)) then
    -- The buffers the window's whole height: the band's and what is under.
    w:take_size(w.w, w.h + (band and head_h or 0))
  elseif band then
    w:prime_band()
  end

  return w
end

--
-- The buffer to draw into, for a window opened with `direct = true`.
--
-- Never the one being shown. Asking for it again after a `commit` gives the
-- other one, which is the whole of the double buffering as far as an
-- application is concerned.
--
function window:surface()
  if not self.region then return nil end

  local slot = self.region.draw_into
  local whole = self.region[slot]

  if ui.hearing[self] and not self.band then self.hear_on = whole end
  if not self.band then return whole end

  -- The band, drawn into this buffer when it is not there yet or has
  -- changed since - and the surface under it, kept for each buffer so a
  -- frame asks for no new userdata.
  if self.band.drawn[slot] ~= self.band.version then self:draw_band(whole, slot) end

  self.region.views = self.region.views or {}

  local below = self.region.views[slot]

  if not below then
    below = whole:view(0, self.head_h, self.w, self.h)
    self.region.views[slot] = below
  end

  if ui.hearing[self] then self.hear_on = below end
  return below
end

--
-- **The band**: the header's colour and its rule, the title in the title
-- face, and a direct window's menus' titles after it, as `pk.header` draws
-- a header - the three are the window manager's, where every header has
-- them (`OUT.lights_at`). Each title's span kept for `band_events`.
--
local BAND_MENU_GAP = 18

-- Both buffers given the band and their views under it, at once: when the
-- window opens and when it is made another size, so no frame after that
-- asks for anything new - the C Window Kit's frame path makes no garbage,
-- and a check of it says so (W2).
function window:prime_band()
  if not (self.band and self.region) then return end

  self.region.views = {}

  for slot = 1, 2 do
    local whole = self.region[slot]

    if whole then
      self:draw_band(whole, slot)
      self.region.views[slot] = whole:view(0, self.head_h, self.w, self.h)
    end
  end
end

function window:draw_band(s, slot)
  local w = self.w
  local hh = self.head_h

  s:fill(0, 0, w, hh - 1, theme.sunken)
  s:fill(0, hh - 1, w, 1, theme.line_soft)

  local x = L.head_in
  local title = tostring(self.title or "")

  if title ~= "" then
    s:text(x, (hh - 1 - gfx.height("title")) // 2, title, theme.text, nil, "title")
    x = x + gfx.measure(title, "title") + 2 * BAND_MENU_GAP
  end

  self.band.spans = {}

  for i, m in ipairs(self.direct_menus or {}) do
    local words = tostring(m.title)
    local mw = gfx.measure(words)

    s:text(x, (hh - 1 - gfx.height()) // 2, words, theme.text_dim, nil, "ui")
    self.band.spans[#self.band.spans + 1] = { i = i, x = x - 8, w = mw + 16 }
    x = x + mw + BAND_MENU_GAP
  end

  self.band.drawn[slot] = self.band.version

  -- Where its menus' titles are, said once a version, for whoever presses
  -- them from outside - the harnesses, as the window manager's strip said.
  if #self.band.spans > 0 and self.band.told ~= self.band.version then
    self.band.told = self.band.version

    local said = {}

    for _, sp in ipairs(self.band.spans) do
      said[#said + 1] = ("%s %d,%d"):format(tostring(self.direct_menus[sp.i].title),
                                            sp.x + sp.w // 2, (hh - 1) // 2)
    end

    print(("ui: %s's menus in its header: %s"):format(tostring(self.title),
                                                      table.concat(said, ", ")))
  end

  -- Said to whoever commits next, in this buffer: the band with it. An
  -- integer in a field, which the C Window Kit reads as it reads
  -- `draw_into`.
  self.region.band_fresh = 1
end

--
-- **What a direct window with a band is sent**, before it sees it, from
-- `wmproto.poll`: the pointer moved up past the band; a press on the band
-- taken hold of - the window moved, or maximised on a second - or a menu's
-- title opening its menu; a resize said at the size under the band; a new
-- look, the band drawn again.
--
function window:band_events(events)
  local hh = self.head_h
  local kept = 1

  for i = 1, #events do
    local ev = events[i]
    local drop = false

    if ev.type == "mouse" and not ev.menu and ev.y then
      if ev.y < hh then
        drop = true

        if ev.action == "press" and (ev.button or "left") == "left" then
          local hit = nil

          for _, sp in ipairs(self.band.spans) do
            if ev.x >= sp.x and ev.x < sp.x + sp.w then hit = sp end
          end

          if hit then
            -- As the window manager's menu bar said it, so `direct_event`
            -- opens it as it always has: under the title, on the screen.
            events[i] = { type = "menubar", index = hit.i,
                          title = tostring(self.direct_menus[hit.i].title),
                          x = self.origin_x + hit.x, y = self.origin_y + hh,
                          at = sys.ticks() }
            ev = events[i]
            drop = false
          else
            self:take_hold(ev.x, ev.y)
          end
        end
      else
        ev.y = ev.y - hh
      end
    elseif ev.type == "wheel" and ev.y then
      ev.y = ev.y - hh
    elseif ev.type == "resize" and ev.h then
      ev.h = ev.h - hh
    elseif ev.type == "theme" then
      self.band.version = self.band.version + 1
    end

    if not drop then
      events[kept] = ev
      kept = kept + 1
    end
  end

  for i = #events, kept, -1 do events[i] = nil end
end

--
-- **What a window that draws its own pixels drew**, for a script that asks
-- what it can press: its words and icons, kept as they are drawn, from the
-- first question until a few seconds after the last. The rest of the time
-- `surface:text` is the kit's own and nothing is kept.
--
ui.hearing = {}

function ui.hear(s, kind, label, x, y, w, h)
  for win in pairs(ui.hearing) do
    if win.hear_on == s and #win.hear_now < 600
       and x + w > 0 and y + h > 0 and x < win.w and y < win.h then
      win.hear_now[#win.hear_now + 1] = { kind = kind, label = label, x = x, y = y, w = w, h = h }
    end
  end
end

function window:listen()
  local cpu = fs.read("/Devices/cpu")

  self.hear_until = sys.ticks() + 5 * (cpu and cpu.counter_hz or 62500000)
  if ui.hearing[self] then return end

  self.hear_now, self.heard = {}, nil
  ui.hearing[self] = true

  if not ui.surface_text then
    local methods = getmetatable(self.region[1]).__index
    local text = methods.text

    ui.surface_text = text
    methods.text = function(s, x, y, words, color, bg, face, ...)
      if words and words ~= "" then
        ui.hear(s, "words", words, x, y, gfx.measure(words, face), gfx.height(face))
      end
      return text(s, x, y, words, color, bg, face, ...)
    end
  end
end

function window:stop_listening()
  ui.hearing[self] = nil
  self.hear_on, self.hear_now, self.heard = nil, nil, nil

  if ui.surface_text and not next(ui.hearing) then
    getmetatable(self.region[1]).__index.text = ui.surface_text
    ui.surface_text = nil
  end
end

-- A frame is whole: what it drew replaces what was there before, or joins
-- it when the frame was a part of the window.
function window:heard_frame(whole)
  if sys.ticks() > self.hear_until then return self:stop_listening() end

  if whole or not self.heard then
    self.heard = self.hear_now
  else
    local at = {}

    for i, n in ipairs(self.heard) do at[n.x .. "," .. n.y] = i end

    for _, n in ipairs(self.hear_now) do
      self.heard[at[n.x .. "," .. n.y] or #self.heard + 1] = n
    end
  end

  self.hear_now = {}
end

--
-- This frame is finished; show it.
--
-- The damage rectangle is not optional in spirit - without one the
-- compositor has to blit the whole surface, which is the cost this whole
-- arrangement exists to avoid. Omitting it means "all of it" and is there
-- for the first frame, not for every frame.
--
function window:commit(damage)
  if not self.region then return false end
  if ui.hearing[self] then 
    self:heard_frame(not damage or (damage.w >= self.w and damage.h >= self.h))
  end

  damage = damage or { x = 0, y = 0, w = self.frame.w, h = self.frame.h }

  -- Under the band: moved down past it, and the band with it from the top
  -- when it was just drawn into this buffer.
  if self.band then
    local y = damage.y + self.head_h

    if self.region.band_fresh == 1 then
      self.region.band_fresh = 0
      damage = { x = 0, y = 0, w = self.w, h = y + damage.h }
    else
      damage = { x = damage.x, y = y, w = damage.w, h = damage.h }
    end
  end

  local reply = fs.send("/Running/wm", {
    type = "commit", window = self.handle,
    x = damage.x, y = damage.y, w = damage.w, h = damage.h,
  })

  if not reply then
    self.running = false
    return false
  end

  self.region.draw_into = reply.draw_into or
                          ((self.region.draw_into == 1) and 2 or 1)

  return true
end

--
-- **An inset** (`webkit.md` *Fast* 1c): a second picture the window manager
-- lays over this window's, at `x`, `y` in the window's content and `w` by
-- `h` - pixels some engine draws into a region of its own, two buffers the
-- second after the first, so that nothing copies them into the window. A
-- browser's page is the first. `buffer` is the one shown, 1 or 2; `cap` the
-- region, which the window manager is given its own capability to and the
-- caller may let go of after. With no `cap`, the window has no inset.
--
function window:inset(cap, x, y, w, h, buffer)
  if not self.region then return false, "this window does not draw its own pixels" end

  local reply, why = fs.send("/Running/wm", {
    type = "inset", window = self.handle,
    x = x, y = (y or 0) + (self.band and self.head_h or 0), w = w, h = h, buffer = buffer,
  }, cap)

  if not reply then return false, why end
  if not reply.ok then return false, reply.error end
  return true
end

-- The inset's `buffer` shown from now, and what changed in it - `damage`
-- in its own pixels, all of it when there is none. Said, never inferred:
-- the engine knows which of its two it finished.
function window:inset_show(buffer, damage)
  local reply = fs.send("/Running/wm", {
    type = "inset_show", window = self.handle, buffer = buffer,
    x = damage and damage.x, y = damage and damage.y,
    w = damage and damage.w, h = damage and damage.h,
  })

  return reply ~= nil and reply.ok == true
end

--
-- **A window that draws its own pixels, at a new size** (`roadmap.md` 6zz
-- e): a region of two surfaces that size, handed to the window manager in
-- place of the one it has, and the old one let go once it has been. The
-- window manager went on showing the old picture stretched to the new frame
-- until now, and keeps the new region aside until the first frame drawn in
-- it is committed - so the window is never blank between. `w` and `h` are
-- the region's, which is the window less any menu bar.
--
function window:take_size(w, h)
  if not self.region then return false, "this window does not draw its own pixels" end

  -- A new region: the band drawn into its buffers afresh, once it is here.
  if self.band then self.band.drawn = {} end

  -- A window drawing itself, in the screen's pixels at the scale now (D2c).
  if self.draws_itself then
    self.pct = scale_now()
    w, h = at_scale(w, self.pct), at_scale(h, self.pct)
  end

  local region, cap = direct_region(w, h)

  if not region then return false, "no memory for a surface that size" end

  local reply, why = fs.send("/Running/wm", { type = "surface",
                                          window = self.handle, w = w, h = h },
                             cap)

  if not reply or not reply.ok then
    sys.release(cap)
    return false, why or (reply and reply.error)
  end

  local old = self.shared_cap

  region.draw_into = reply.draw_into or 1
  self.region, self.shared_cap = region, cap

  if old then sys.release(old) end

  self:prime_band()

  return true
end

--
-- A property. `set` may be nil, and then it is read-only - as `width` and
-- `height` are: a window changes size through `window:resize`, which the
-- window manager answers, rather than by having a number written to it.
--
-- Registers this window under `name` in /Running, where other programs read
-- and set its properties. The name may come back with a number after it,
-- when another window has it already.
function window:take_name(name)
  local ep = self.control or sys.endpoint()

  if not ep then return end

  local registered = fs.send("/Running", { type = "register", name = name }, ep)

  if not registered then
    sys.destroy(ep)
    self.control = nil
    return
  end

  self.control = ep
  self.name = registered.name

  -- Asked from inside this process, the name is answered here rather than
  -- through `ep`: a call to its own endpoint would wait for this very loop,
  -- which is the one waiting (`roadmap.md` 6zb).
  fs.answer_here("/Running/" .. self.name, function(req)
    local reply, wrote = self:property_reply(req)

    if wrote then self.written_here = true end

    return reply
  end)
end

-- Takes this window's name out of /Running. A program that starts itself
-- again does this first, so that the new one gets the same name.
function window:give_name()
  if not self.control then return end

  fs.answer_here("/Running/" .. self.name, nil)
  fs.send("/Running", { type = "unregister", name = self.name })
end

function window:publish(name, get, set)
  self.properties[name] = { get = get, set = set }
end

function window:move(x, y)
  self.x, self.y = x, y

  -- And the origin with it, or a menu opened after a move appears where the
  -- window used to be.
  self.origin_x, self.origin_y = x, y

  fs.send("/Running/wm", { type = "move", window = self.handle, x = x, y = y })
end

--
-- **A window asking for its own size**, which is what a window that folds
-- needs: Music's mini player is this window with its list put away.
--
-- The window manager has served the request since 2 September and refuses
-- only a window that draws its own pixels - those buffers are the
-- application's own region, sized for exactly those dimensions, and cannot be
-- grown from this side. **Nothing in the userland ever asked**, so this is the
-- half that was missing rather than a new feature.
--
-- **The size is taken from the reply**, not from the `resize` event that
-- follows it. The event lays the view tree out again and leaves `self.w` and
-- `self.h` as they were, so a window that resized itself and then read its own
-- width got the old one.
--
function window:resize(w, h)
  local reply, why = fs.send("/Running/wm", { type = "resize",
                                          window = self.handle, w = w,
                                          h = h + (self.head_h or 0) })

  if not reply then return false, why end

  -- Refused, it says so, and the window keeps the size it has: this took
  -- the reply's fields whatever they were, and a refusal has none.
  if not reply.ok then return false, reply.error end

  self.w, self.h = reply.w, reply.h - (self.head_h or 0)
  self.frame:resize(reply.w, reply.h)

  return true, self.w, self.h
end

--------------------------------------------------------------------------
-- **Every control, published by what a person sees** (`docs/automations.md`
-- A1; Diego, 12 October 2026: "How are ui kit elements addressed in Lua
-- automations?"). A window answers `/Running/<name>/controls` - its kinds,
-- `controls/button` the buttons by their words, and `controls/button/Send`
-- itself: `read` what it shows, `write` what it is set to, `press` what a
-- click does - **the same handler a click calls**, so an automation can do
-- nothing a person could not. Nobody writes this per application: the kit's
-- own controls describe themselves here, and a view an application drew
-- itself (Calculator's keys) says `control = "button"`, a `label` and a
-- `press`, and is one.
--------------------------------------------------------------------------

local function word_of(x)
  if type(x) == "table" then return tostring(x.label or x.text or x[2] or x[1] or "") end
  return tostring(x or "")
end

local function on_or_off(s)
  s = tostring(s or ""):lower():gsub("%s+$", "")
  return s == "on" or s == "true" or s == "1" or s == "yes"
end

-- A menu's items, each `menu/<menu>/<item>`.
local function menu_controls(menus, out)
  for _, m in ipairs(menus or {}) do
    for _, it in ipairs(ui.menu_items(m)) do
      -- A heading is words over a group, not something to choose: Chat's
      -- dots have a Conversation heading, and published it named the same
      -- as the conversation itself, which an automation then refused as
      -- two controls (`testing.md` 18.1134).
      if type(it) == "table" and it.text and not it.separator and not it.heading then
        -- An item with a tick reads "on" or "off", as a switch does (Chat's
        -- View menu).
        out[#out + 1] = { kind = "menu", label = tostring(m.title) .. "/" .. tostring(it.text),
                          disabled = it.disabled,
                          read = it.mark ~= nil and function() return it.mark and "on" or "off" end
                                 or nil,
                          press = it.on_choose and function() it.on_choose(it) end }
      end
    end
  end
end

-- Each kind of the kit's controls: what it is called and what it does, as a
-- list of entries `{ kind, label, read, write, press }` - most one, segments
-- and tabs one an item.
local CONTROLS = {}

CONTROLS.button = function(v)
  -- The kit's own by its words and `on_click`; one an application drew
  -- itself by the `label` and `press` it gave it.
  local out = { { kind = "button", label = v.name or v.text or v.label or v.icon,
                  read = function()
                    return tostring(v.read and v:read() or v.text or v.label or "")
                  end,
                  press = (v.on_click and function() v.on_click(v) end)
                          or (v.press and function() v:press() end) } }

  -- What it opens, when it says: the dots' menu is `menu/more/<item>`.
  if v.menu then
    menu_controls({ { title = v.name or v.text or v.icon, items = v.menu } }, out)
  end

  return out
end

CONTROLS.checkbox = function(v)
  return { { kind = "checkbox", label = v.name or v.text or v.label,
             read = function() return v.checked and "on" or "off" end,
             write = function(value)
               local on = on_or_off(value)
               if on ~= v.checked then
                 v.checked = on
                 if v.on_change then v.on_change(v, on) end
               end
             end,
             press = function()
               v.checked = not v.checked
               if v.on_change then v.on_change(v, v.checked) end
             end } }
end

CONTROLS.switch = function(v)
  return { { kind = "switch", label = v.name or v.label or v.text,
             read = function() return v.on and "on" or "off" end,
             write = function(value)
               local on = on_or_off(value)
               if on ~= v.on then
                 v.on = on
                 if v.on_change then v.on_change(v, on) end
               end
             end,
             press = function()
               v.on = not v.on
               if v.on_change then v.on_change(v, v.on) end
             end } }
end

CONTROLS.dropdown = function(v)
  local function current()
    for _, c in ipairs(v.choices or {}) do
      local value = type(c) == "table" and c[1] or c
      if value == v.value then return word_of(c) end
    end
    return tostring(v.value or "")
  end

  return { { kind = "dropdown", label = v.name or v.label,
             read = current,
             write = function(word)
               word = tostring(word or ""):gsub("%s+$", "")
               for _, c in ipairs(v.choices or {}) do
                 local value = type(c) == "table" and c[1] or c
                 if word_of(c) == word or tostring(value) == word then
                   v.value = value
                   if v.on_change then v.on_change(v, value) end
                   return
                 end
               end
               error("no choice called " .. word)
             end } }
end

CONTROLS.field = function(v)
  return { { kind = "field", label = v.name or v.label or v.hint,
             -- A password reads as the bullets on the screen.
             read = function() return v:masked(tostring(v.text or "")) end,
             write = function(text)
               v.text = tostring(text or "")
               v.caret, v.anchor = #v.text + 1, nil
               if v.on_change then v.on_change(v, v.text) end
             end,
             press = v.on_submit and function() v.on_submit(v, v.text) end } }
end

local function items_of(v, kind)
  local out = {}

  for i, item in ipairs(v.items or {}) do
    out[#out + 1] = { kind = kind, label = word_of(item),
                      read = function() return v.on == i and "on" or "off" end,
                      press = function()
                        if v.on ~= i then
                          v.on = i
                          if v.on_change then v.on_change(v, i) end
                        end
                      end }
  end

  return out
end

--
-- A list (`ui.list`), by its name: `read` its chosen rows' text, `|`
-- between them; `write` chooses the rows so named - several for a list
-- that takes `many`; `press` opens the row the keyboard is on, as Enter
-- does. A list with no name is not published. `row_name(item)` names a row
-- that is more than words: Mail's, by its subject.
--
CONTROLS.list = function(v)
  local function name_of(it) return v.row_name and v.row_name(it) or word_of(it) end

  return { { kind = "list", label = v.name,
             read = function()
               local out = {}

               for _, it in ipairs(v:chosen_items()) do out[#out + 1] = name_of(it) end
               return table.concat(out, "|")
             end,
             write = function(text)
               local want, found = {}, {}

               for word in tostring(text or ""):gsub("%s+$", ""):gmatch("[^|]+") do want[word] = true end

               for _, it in ipairs(v.items or {}) do
                 if want[name_of(it)] then found[#found + 1] = it end
               end

               if #found == 0 and next(want) then error("no row called " .. tostring(text)) end
               if not v.many then found = { found[1] } end

               v:choose(found)
             end,
             press = (v.on_open or v.on_select) and function()
               local item = v.items[v.selected]

               if v.on_select then v.on_select(v, item, v.selected) end
               if v.on_open then v.on_open(v, item, v.selected) end
             end } }
end

--
-- A sidebar (`ui.sidebar`), by its name, as a list is: `read` the chosen
-- row's words, `write` chooses the row so named - never a heading or a
-- link - as a press on it would. A sidebar with no name is not published.
-- A row with a `path` can be chosen by that too, which tells apart two rows
-- of one name. A sidebar with a `read` of its own says that instead.
--
CONTROLS.sidebar = function(v)
  if not v.name then return {} end

  return { { kind = "list", label = v.name,
             read = v.read and function() return tostring(v:read()) end or function()
               for _, it in ipairs(v.items or {}) do
                 if it.id ~= nil and it.id == v.selected then return tostring(it.name or "") end
               end
               return ""
             end,
             write = function(text)
               local want = tostring(text or ""):gsub("%s+$", "")

               for _, it in ipairs(v.items or {}) do
                 if not (it.gap or it.heading or it.link)
                    and (it.path == want or tostring(it.name or "") == want) then
                   v.selected = it.id
                   if v.on_select then v.on_select(v, it.id) end
                   return
                 end
               end

               error("no row called " .. want)
             end } }
end

-- A named editor (`ui.editor{ name = ... }`): its text, read and written.
CONTROLS.text = function(v)
  return { { kind = "text", label = v.name, read = function() return v:content() end,
             write = not v.read_only and function(text)
               v:edit("selectall")
               v:insert(tostring(text or ""))
             end or nil } }
end

CONTROLS.segments = function(v) return items_of(v, "segment") end
CONTROLS.picks = function(v) return items_of(v, "pick") end
CONTROLS.tabs = function(v) return items_of(v, "tab") end

CONTROLS.slider = function(v)
  return { { kind = "slider", label = v.name or v.label,
             read = function() return tostring(v.value or 0) end,
             write = function(n)
               n = tonumber(n)
               if not n then error("a slider is set to a number") end
               v.value = math.max(v.min or 0, math.min(v.max or 100, n))
               if v.on_change then v.on_change(v, v.value) end
             end } }
end

-- Every control the window shows now, each with its address: hidden views
-- left out, and two of one address told apart by `#2`.
function window:controls()
  local out, seen = {}, {}

  local function add(entry, view)
    if entry.label == nil or entry.label == "" then return end

    local address = entry.kind .. "/" .. tostring(entry.label)

    seen[address] = (seen[address] or 0) + 1
    if seen[address] > 1 then address = address .. "#" .. seen[address] end

    entry.address = address
    entry.view = view
    out[#out + 1] = entry
  end

  -- `row` is the words of the row a view stands in (`row_words`), which
  -- name a control that has no words of its own.
  local sheet = self:sheet()

  local function walk(v, row)
    if v.hidden or v == sheet then return end

    row = v.row_words or row

    local describe = v.control and CONTROLS[v.control]

    if describe then
      for _, e in ipairs(describe(v)) do
        if e.label == nil or e.label == "" then e.label = row end
        add(e, v)
      end
    elseif v.control then
      -- A view the application drew itself, saying what it is.
      add({ kind = v.control, label = v.name or v.label or row,
            read = v.read and function() return tostring(v:read()) end,
            write = v.write and function(value) v:write(value) end,
            press = v.press and function() v:press() end }, v)
    end

    if v.control == "menubar" then
      local items = {}
      menu_controls(v.menus, items)
      for _, e in ipairs(items) do add(e, v) end
    end

    for _, child in ipairs(v.children or {}) do walk(child, row) end
  end

  -- An open sheet's come first, so `button/Rename` is the sheet's and the
  -- window's own of that name is `button/Rename#2`.
  if sheet then
    for _, child in ipairs(sheet.children) do walk(child) end
  end

  local direct = {}
  menu_controls(self.direct_menus, direct)
  for _, e in ipairs(direct) do add(e, nil) end

  -- **A window that draws its own controls says what they are**
  -- (`publish_controls`): Mail's buttons are pixels, not views, so nothing
  -- above could find them. Each entry is `{ kind, label, read, write, press,
  -- disabled }`; a `menu` entry's label is `<menu>/<item>`.
  if self.drawn_controls then
    local ok, list = pcall(self.drawn_controls)

    for _, e in ipairs(ok and list or {}) do add(e, nil) end
  end

  walk(self.root)

  -- An open menu's rows, chosen as a click would.
  for _, m in ipairs(self.menus or {}) do
    for i, it in ipairs(m.items or {}) do
      if it.text and not it.separator and not it.heading and not it.value then
        add({ kind = "menu", label = "open/" .. tostring(it.text), disabled = it.disabled,
              press = function()
                if it.submenu then self:open_submenu(m, i) return end
                self:close_menus()
                if it.on_choose then it.on_choose(it) end
              end }, nil)
      end
    end
  end

  local drawn, again = self:drawn_things()

  for _, e in ipairs(drawn) do add(e, nil) end
  return out, again
end

--
-- **What a window drew that can be clicked**, by its words or its icon's
-- name, so that an application is driven by a script without writing
-- anything for it. The window is drawn once into a list and each thing in
-- sight kept when the view under it answers the pointer. Pressing one is a
-- click on it. Words drawn twice are named with their row's first words:
-- `words/K380/Add`.
--
local function answers_pointer(v)
  -- A control is published above, but a list's and a sidebar's rows.
  if v.control and v.control ~= "list" and v.control ~= "sidebar" then return false end
  -- A page of cards takes the pointer only to select its words.
  if v.cards then return false end
  return v.on_click ~= nil or v.mouse ~= view.mouse
end

local function row_words(noted, n)
  local best

  for _, o in ipairs(noted) do
    if o ~= n and o.view == n.view and o.kind == "words" and o.label ~= n.label
       and o.x < n.x and o.y < n.y + n.h and n.y < o.y + o.h
       and (not best or o.x < best.x or (o.x == best.x and o.y < best.y)) then
      best = o
    end
  end

  return best and best.label
end

function window:drawn_things()
  if not self.frame then return {} end

  local noted
  local own = self.region and not self.draws_itself

  if own then
    -- Heard as it is drawn. A window in `run` draws now; one with a loop of
    -- its own is asked to, and answers the next time.
    self:listen()
    if not self.heard and self.in_run then self:paint() end
    if not self.heard then
      wmproto.inject(self.handle, { type = "redraw" })
      return {}, true
    end
    noted = self.heard
  else
    local g = new_gc()

    g.cw, g.ch, g.noted = self.frame.w, self.frame.h, {}
    if not pcall(self.frame.paint, self.frame, g) then return {} end
    noted = g.noted
  end

  local kept, times = {}, {}

  for _, n in ipairs(noted) do
    local label = tostring(n.label):gsub("%c+", " "):gsub("^%s+", ""):gsub("%s+$", "")

    if n.kind == "icon" then label = label:match("([^/]+)$") or label end
    if #label > 80 then label = label:sub(1, (utf8.offset(label, 0, 81) or 81) - 1) end

    local x, y = n.x + n.w // 2, n.y + n.h // 2
    local v, vx, vy = nil, nil, nil
    local bar = false

    if not own then
      v, vx, vy = self.frame:hit(x, y)
      bar = v.moves_window
      if type(bar) == "function" then bar = v:moves_window(vx, vy) end
    end

    -- A word outlined is drawn several times, a pixel apart: once is enough.
    local last = kept[#kept]
    local again = last and last.label == label and last.kind == n.kind
                  and math.abs(last.x - n.x) <= 3 and math.abs(last.y - n.y) <= 3

    if label ~= "" and not bar and not again and (own or answers_pointer(v)) then
      n.label, n.view, n.at_x, n.at_y = label, v, x, y
      kept[#kept + 1] = n
      times[n.kind .. label] = (times[n.kind .. label] or 0) + 1
    end
  end

  local out = {}

  for _, n in ipairs(kept) do
    local row = times[n.kind .. n.label] > 1 and row_words(kept, n)

    out[#out + 1] = { kind = n.kind, label = row and (row .. "/" .. n.label) or n.label,
                      disabled = n.view and n.view.disabled,
                      read = function() return n.label end,
                      press = function() self:click_at(n.at_x, n.at_y) end }
  end

  return out
end

-- Shows what a second launch asked for (`show`, wm.lua): `args` begins with
-- a sidebar row's id, and that row is chosen as a click chooses it. Returns
-- true when it was. An application with more to show replaces this.
function window:on_open(args)
  local id = args:match("^%s*(%S+)")

  local function walk(v)
    if v.control == "sidebar" and not v.hidden then
      for _, it in ipairs(v.items or {}) do
        if id and it.id == id and not (it.gap or it.heading) then
          v.selected = id
          if v.on_select then v:on_select(id) end
          return true
        end
      end
    end

    for _, child in ipairs(v.children or {}) do
      if walk(child) then return true end
    end
  end

  return walk(self.root) or false
end

-- What a window that draws itself publishes beside its views: `fn` returns
-- its controls as `controls()` lists them - each `{ kind =, label =, read =,
-- write =, press =, disabled = }`, `menu` entries labelled `<menu>/<item>` -
-- asked whenever somebody asks, so it says what is there now. **The press
-- is the function the click runs**, never a second copy of it.
function window:publish_controls(fn)
  self.drawn_controls = fn
end

-- A menu's items as published controls, for `publish_controls`: `items` the
-- list a menu opens with, `title` the menu's name in the address.
function ui.menu_controls(title, items)
  local out = {}

  menu_controls({ { title = title, items = items } }, out)
  return out
end

-- A place clicked and keys pressed, for a window that is a canvas - Paint's,
-- a map, a game - where nothing has a name; and any window closed.
local POINTED = { click = true, keys = true, close = true }

local function pointed(self, req)
  if req.type == "click" then
    local x, y = math.tointeger(req.x), math.tointeger(req.y)

    if not (x and y and x >= 0 and y >= 0 and x < self.w and y < self.h) then
      return { ok = false, error = "outside the window" }
    end

    self:click_at(x, y, req.button == "right" and "right" or nil)
    return { ok = true }, true
  elseif req.type == "keys" then
    local codes, why = keys.named(req.key)

    if not codes then return { ok = false, error = why } end

    if not self.in_run then
      for _, c in ipairs({ keys.bytes(codes):byte(1, -1) }) do
        wmproto.inject(self.handle, { type = "key", code = c })
      end
    elseif not (#self.menus > 0 and self:menu_key(codes)) then
      self:key_in(codes)
    end

    return { ok = true }, true
  end

  -- `close`: as its close box does, once this has been answered.
  if self.in_run then
    self:soon(function() self:try_close() end)
  else
    wmproto.inject(self.handle, { type = "close" })
  end

  return { ok = true }, true
end

-- A request under `controls`: `rest` is what follows it, "" for the folder.
function window:control_reply(req, rest)
  if rest == "" and POINTED[req.type] then return pointed(self, req) end

  local list, again = self:controls()

  if rest == "" then
    local kinds, have = {}, {}

    for _, c in ipairs(list) do
      if not have[c.kind] then have[c.kind] = true kinds[#kinds + 1] = c.kind end
    end

    table.sort(kinds)

    if req.type == "list" then return { ok = true, entries = kinds } end
    if req.type == "getattr" then return { ok = true, attrs = { kind = "directory" } } end

    -- **Every address, a page at a time**, and what each can be asked: a
    -- request a page where walking the folders is one a level, so a script
    -- that names a control by its label alone - "Send" - finds `button/Send`
    -- in a round trip or two (`automate.lua`). Each entry is four letters -
    -- `r`, `w`, `p` for what it can be asked and `d` when disabled, `-` for
    -- each it is not - and the address. **A page because a message is 2048
    -- bytes**: the Text Editor with its find bar open did not fit in one,
    -- and the caller waited for a reply that could never be sent.
    -- `from` is where a page starts and `next` where the following one
    -- does, absent on the last.
    if req.type == "addresses" then
      local out, size = {}, 0
      local from = math.max(1, math.floor(tonumber(req.from) or 1))

      for i = from, #list do
        local c = list[i]
        local off = c.disabled or (c.view and c.view.disabled)
        local entry = (c.read and "r" or "-") .. (c.write and "w" or "-")
                      .. (c.press and "p" or "-") .. (off and "d" or "-") .. c.address

        if size + #entry + 8 > 1200 and #out > 0 then
          return { ok = true, entries = out, next = i }
        end

        out[#out + 1] = entry
        size = size + #entry + 8
      end

      -- `again`: a window with a loop of its own is drawing; ask once more.
      return { ok = true, entries = out, again = again }
    end

    return { ok = false, error = "controls is a folder: its kinds" }
  end

  -- A folder on the way to a control - `button`, or `menu/more` - lists
  -- the next part of each address under it.
  local names, have = {}, {}

  for _, c in ipairs(list) do
    if c.address:sub(1, #rest + 1) == rest .. "/" then
      local part = c.address:sub(#rest + 2):match("^[^/]+")

      if part and not have[part] then have[part] = true names[#names + 1] = part end
    end
  end

  if #names > 0 then
    if req.type == "list" then return { ok = true, entries = names } end
    if req.type == "getattr" then return { ok = true, attrs = { kind = "directory" } } end
  end

  local found

  for _, c in ipairs(list) do
    if c.address == rest then found = c break end
  end

  if not found then return { ok = false, error = "no control at " .. rest } end

  if found.disabled or (found.view and found.view.disabled) then
    return { ok = false, error = "disabled" }
  end

  if req.type == "getattr" then
    return { ok = true, attrs = { kind = "control", control = found.kind,
                                  writable = found.write ~= nil, pressable = found.press ~= nil } }
  elseif req.type == "read" then
    if not found.read then return { ok = false, error = rest .. " cannot be read" } end
    local ok, value = pcall(found.read)
    return ok and { ok = true, value = tostring(value) } or { ok = false, error = tostring(value) }
  elseif req.type == "write" then
    if not found.write then return { ok = false, error = rest .. " cannot be written" } end
    local ok, why = pcall(found.write, (tostring(req.value or ""):gsub("\n$", "")))
    return ok and { ok = true } or { ok = false, error = tostring(why) }, true
  elseif req.type == "press" then
    if not found.press then return { ok = false, error = rest .. " cannot be pressed" } end
    local ok, why = pcall(found.press)
    return ok and { ok = true } or { ok = false, error = tostring(why) }, true
  end

  return { ok = false, error = "a control is read, written or pressed" }
end

-- What follows `controls` in a request's path, or nil when it is for one of
-- the window's properties.
local function under_controls(path)
  path = tostring(path or "")
  return path:match("^/?controls/?(.*)$") or path:match("/controls/?(.*)$")
end

--
-- The answer to one request about this window's properties, and whether it
-- wrote one. From the endpoint below, or from this process asking about its
-- own name, which `fs.answer_here` hands straight to this (`roadmap.md` 6zb).
--
function window:property_reply(req)
  -- Under `controls`: every control, by what a person sees (above).
  local path = tostring(req.path or "")
  local rest = under_controls(path)

  if rest ~= nil then
    return self:control_reply(req, (rest:gsub("/$", "")))
  end

  local name = path:match("([^/]+)$")
  local p = name and self.properties[name]
  local reply, wrote = nil, false

  if req.type == "list" then
    local names = {}
    for key in pairs(self.properties) do names[#names + 1] = key end
    table.sort(names)
    reply = { ok = true, entries = names }

  elseif not p then
    reply = { ok = false, error = "no such property" }

  elseif req.type == "read" then
    reply = { ok = true, value = tostring(p.get()) }

  elseif req.type == "getattr" then
    reply = { ok = true, attrs = { kind = "property",
                                   size = #tostring(p.get()),
                                   writable = p.set ~= nil } }

  elseif req.type == "write" then
    if not p.set then
      reply = { ok = false, error = name .. " is read-only" }
    else
      -- A trailing newline is what `write` from a shell sends and never
      -- what a property means.
      local ok, err = pcall(p.set, (tostring(req.value):gsub("\n$", "")))
      reply = ok and { ok = true } or { ok = false, error = tostring(err) }
      wrote = true
    end

  else
    reply = { ok = false, error = "no such operation on a property" }
  end

  return reply, wrote
end

--
-- What a request under `controls` may do that a person has to have allowed
-- (`wm/consent.lua`). Reading and listing are open.
local DRIVES = { press = true, write = true, click = true, keys = true, close = true }

-- Nil when the request may go on, or the reply that refuses it.
local function not_allowed(req)
  local rest = under_controls(req.path)

  if not rest or not DRIVES[req.type] then return nil end

  local from = sys.sender()
  local r, why = fs.send("/Running/wm", { type = "may_drive", pid = from and from.id or -1, what = req.type,
                                          control = rest, because = req.because })

  if r and r.ok then return nil end
  return { ok = false, error = tostring(why or (r and r.error) or "not allowed") }
end

--
-- One request from the shell, or from anything else holding this window's
-- endpoint. Non-blocking, drained every pass of the loop below, so a slow
-- reader cannot slow the interface down. A write this process made to its
-- own name counts as a change on the next pass, as one from outside does.
--
-- The request being carried out, `{ who, answered }`. A press that opens a
-- window with a loop of its own - a Save window - is answered as that loop
-- starts (`window:run`), so a script is not left waiting for a person to
-- close it.
local under_way = nil

local function answer_under_way()
  if under_way and not under_way.answered then
    under_way.answered = pcall(sys.reply, under_way.who, { ok = true })
  end
end

local function serve_properties(self)
  if not self.control then return false end

  local changed = self.written_here or false

  self.written_here = false

  -- **Until the window has gone**, too: a request can close it - Send in
  -- the composer does - and `close` takes the endpoint with it, so the next
  -- receive would be on nothing and end the whole process (Mail did).
  while self.control do
    local req, who = sys.receive(self.control, true)

    if not req then return changed end

    local done, reply, wrote = true, not_allowed(req), false

    local request, before = { who = who }, under_way

    if not reply then
      self.answering, under_way = true, request
      done, reply, wrote = pcall(self.property_reply, self, req)
      self.answering, under_way = false, before
    end

    if not done then reply = { ok = false, error = tostring(reply) } end
    if wrote then changed = true end

    -- **Answered, always.** A reply that does not fit in a message raises,
    -- and swallowing that left the caller blocked on an answer that would
    -- never come - a script asking the Text Editor for its controls hung
    -- for good. So it is told why instead.
    if not request.answered and not pcall(sys.reply, who, reply) then
      pcall(sys.reply, who, { ok = false, error = "the answer does not fit in one message" })
    end

    -- And a window that request closed lets its endpoint go now.
    if self.close_control then
      self.close_control = nil
      sys.destroy(self.control)
      self.control = nil
    end
  end

  return changed
end

-- The same, for a window that runs its own loop: `wmproto.poll` calls it.
-- True when a request changed something, as `serve_properties` says - and
-- kept for `run`, which polls through `wmproto.poll` too and would otherwise
-- find the request already answered and nothing to repaint.
function window:serve()
  local changed = serve_properties(self)

  if changed then self.served_change = true end

  return changed
end

--
-- **Something to do on the window's next pass, not now** - and never in a
-- paint, which draws what the window has already heard (`CLAUDE.md`,
-- *nothing on the desktop waits on a server*). The carousel asks for its
-- thumbnails this way, one a pass, so the window manager decodes one
-- picture at a time between frames rather than twenty in one request.
--
function window:soon(fn)
  self.soon_list = self.soon_list or {}
  self.soon_list[#self.soon_list + 1] = fn
end

-- Out of the window, with the keyboard kept on whatever it was on - or on
-- the first thing that takes it, when it was on what went.
function window:remove(child)
  local had = self.frame:focusables()[self.focus]
  local gone = self.root:remove(child)

  for i, t in ipairs(self.ticking or {}) do
    if t == child then table.remove(self.ticking, i) break end
  end

  -- A sheet gives the keyboard back to whatever had it.
  if child.modal then had = child.focus_before end

  if not (had and had ~= child and self:focus_on(had)) then self.focus = 1 end

  return gone
end

function window:add(child)
  local had = self.frame:focusables()[self.focus]
  local added = self.root:add(child)

  -- A sheet takes the keyboard, and nothing in it has it until its
  -- application says, so Return presses no button by accident.
  if type(child) == "table" and child.modal then
    child.focus_before, self.focus = had, 0
  end

  -- Which window this widget is in. Absent until now, and a menu bar
  -- cannot open a menu without it: a menu is a window placed on the
  -- *screen*, so a widget that opens one has to be able to ask where its
  -- own window is.
  if type(child) == "table" then
    child.window = self

    -- A view that places itself by its window - a sheet, centring its
    -- panel - does so now, before its first paint, rather than in that
    -- paint: what it holds was laid out by where it was before.
    if child.on_added then child:on_added(self) end
  end

  if type(child) == "table" and child.tick then
    self.ticking = self.ticking or {}
    self.ticking[#self.ticking + 1] = child

    -- A second, in counter ticks. Read the first time a window has
    -- anything that ticks at all, so an ordinary window never asks /Devices/cpu
    -- a question it has no use for. Without this the default was "every
    -- pass", which is a full repaint per yield and would drown the window
    -- manager in messages about a clock that changes once a second.
    if not self.tick_every or self.tick_every == 0 then
      local cpu = fs.read("/Devices/cpu")
      -- Once a second. Anything that ticks here is showing a number a
      -- person reads - a clock, a meter - and a person cannot read two a
      -- second, so redrawing twice as often is twice the work for nothing.
      self.tick_every = (cpu and cpu.counter_hz or 62500000)
    end
  end

  return added
end

--
-- **Put the keyboard on a widget.**
--
-- The window keeps `focus` as an index into `root:focusables()`, because
-- that is what a click sets and what Tab steps through. An application has
-- a *view*, not an index, so it had to walk the list itself - and Tracker
-- did, in a function of its own, under a comment saying there was no
-- `win:focus(v)` in the kit and that adding one for a single caller would
-- be a widget change made for an application.
--
-- **That argument expired the day there were two callers**, and the way it
-- expired is why this is here rather than in Tracker. The second caller was
-- written as `win:focus(search)` - the name the field already has - which
-- is `self.focus(self, v)` on a *number*, so pressing Find ended Tracker
-- every time. Diego, on the ThinkCentre M700: "the tracker closed on me a
-- couple of times".
--
-- Nothing could have caught it but running it: Lua resolves the call at the
-- moment of the press, so the file loads, the window opens, and the button
-- is there and wrong.
--
-- Returns false when the view is not focusable or not in this window, which
-- is a question worth being able to ask rather than a silent nothing.
--
function window:focus_on(view)
  for i, v in ipairs(self.frame:focusables()) do
    if v == view then
      self.focus = i
      return true
    end
  end

  return false
end

--
-- **Where the three go**, told to the window manager, which draws them
-- (`roadmap.md` 6zj): `view` is the header leaving room for them and `x`,
-- `y` are that room's corner inside it. Said once, and again only when the
-- place changes - a header measures itself on every paint, and a message
-- per paint would be a round trip for nothing.
--
function window:place_lights(view, x, y)
  local vx, vy = view:in_window()

  x, y = vx + x, vy + y

  local told = self.lights_told

  if told and told.x == x and told.y == y then return end

  self.lights_told = { x = x, y = y }

  local reply, why = fs.send("/Running/wm", { type = "lights",
                                              window = self.handle,
                                              x = x, y = y })

  if not (reply and reply.ok) then
    print(("ui: %s's three were not placed: %s"):format(
          tostring(self.title), tostring(reply and reply.error or why)))
  end
end

-- The three taken away, for a window folded to something small. A header
-- shown again puts them back.
function window:hide_lights()
  self.lights_told = nil
  fs.send("/Running/wm", { type = "lights", window = self.handle, off = true })
end

-- Kept above the other windows, or no longer.
function window:keep_above(on)
  self.above = on and true or false
  fs.send("/Running/wm", { type = "keep_above", window = self.handle, on = self.above })
end

-- What this window plays, for the Deskbar's previous, pause and next, which
-- arrive at `win:on_media` as the keyboard's do. No words: nothing. Told to
-- the desktop only when it changes, so it may be called on every frame.
function window:now_playing(words, paused)
  local key = words and (words .. (paused and "\0paused" or "\0")) or ""

  if key == (self.playing_told or "") then return end

  self.playing_told = key

  -- 96 bytes at most, cut between two letters.
  if words and #words > 96 then
    local cut = 97

    while cut > 1 and words:byte(cut) & 0xC0 == 0x80 do cut = cut - 1 end
    words = words:sub(1, cut - 1)
  end

  fs.send("/Running/wm", { type = "now_playing", window = self.handle,
                           words = words, paused = paused and true or nil })
end

--
-- **A press on a band that moves the window** (`moves_window`), in a
-- window whose header is its title bar: the rest of the press is handed to
-- the window manager as a drag, from `x`, `y` in the window, so the point
-- pressed stays under the pointer. A second press soon after is a double
-- click, and maximises or restores it, as a title bar's did.
--
function window:take_hold(x, y)
  local now = sys.ticks()

  if self.held_at and now - self.held_at < ui_again() then
    self.held_at = nil

    fs.send("/Running/wm", { type = "maximise", window = self.handle })
    return
  end

  self.held_at = now
  fs.send("/Running/wm", { type = "move_begin", window = self.handle,
                           x = x, y = y })
end

--
-- **Asking before a window closes with changes in it** (`docs/release1.md`
-- R1-8, `docs/texteditor-review.md` b1). Every way a window is closed -
-- its close box, Super+Q, the switcher, its own Close or Quit - comes to
-- `try_close`, and a window that said what its changes are asks
-- Save, Don't Save or Cancel instead of going:
--
--   win:ask_before_closing{
--     changed = function() return page.dirty end,
--     name    = function() return "Notes.md" end,      -- what is asked about
--     save    = function(after) ... after() end }      -- once it is written
--
-- `save` is handed a function to call once the document is safely written,
-- because saving can itself ask - a new document has no name yet and opens
-- Save As - and only the application knows when that is over. Not calling
-- it leaves the window open, which is right when the save was cancelled
-- or failed.
--
-- One sheet for every application, so the question is worded once and
-- placed the same way in all of them.
--
function window:ask_before_closing(spec)
  self.close_ask = spec
end

-- Close now, or ask and say so: true when the window has gone.
function window:try_close()
  local ask = self.close_ask

  if ask and ask.changed and ask.changed(self) then
    if not self.close_sheet then self:show_close_sheet() end
    return false
  end

  if self.on_close then self.on_close(self) end
  if self.running then self:close() end

  return true
end

-- Runs `fn`, which puts another document in place of this one: at once, or
-- when the same sheet has been answered Save or Don't Save.
function window:before_replacing(fn)
  local ask = self.close_ask

  if not (ask and ask.changed(self)) then
    fn()
  elseif not self.close_sheet then
    self:show_close_sheet(fn)
  end
end

-- `instead` runs in place of closing the window.
function window:show_close_sheet(instead)
  local ask = self.close_ask
  local name = ask.name and ask.name(self) or "this document"
  local SW, SH = 460, 150
  local s = ui.sheet{ title = ("Save the changes to %s?"):format(name), w = SW, h = SH }

  -- What had the keys before the sheet, given them back when it goes: a
  -- Cancel that left the focus on a button that no longer exists sent the
  -- next keys nowhere, and the page looked unedited.
  local list = self.frame:focusables()
  local had = list[self.focus or 0]

  s:put(ui.label{ x = 18, y = 50, role = "ui", color = "text_dim",
                  text = "If you don't save, the changes are lost." })

  local function done()
    s:close()
    self.close_sheet = nil
    if had then self:focus_on(had) end
    self.dirty = true
  end

  local function go()
    done()
    if instead then return instead() end
    if self.on_close then self.on_close(self) end
    if self.running then self:close() end
  end

  local save = ui.button{ x = SW - 18 - 90, y = SH - 50, w = 90, text = "Save", go = true,
                          name = "Save",
    on_click = function()
      done()
      if ask.save then ask.save(go) else go() end
    end }
  local cancel = ui.button{ x = save.x - 10 - 90, y = SH - 50, w = 90, text = "Cancel",
                            name = "Cancel", on_click = done }
  local drop = ui.button{ x = 18, y = SH - 50, w = 120, text = "Don't Save",
                          name = "Don't Save", on_click = go }

  s:put(drop)
  s:put(cancel)
  s:put(save)
  self.close_sheet = s
  self:add(s)
  self.dirty = true

  -- Where each answer is, for whoever drives the window from outside.
  print(("ui: asking to save %s; save %d,%d cancel %d,%d don't %d,%d"):format(name,
        s.panel.x + save.x + save.w // 2, s.panel.y + save.y + save.h // 2,
        s.panel.x + cancel.x + cancel.w // 2, s.panel.y + cancel.y + cancel.h // 2,
        s.panel.x + drop.x + drop.w // 2, s.panel.y + drop.y + drop.h // 2))
end

function window:close()
  if self.closed then return end

  -- Its worker, let go (`window:ask`): it ends when the job it is in is
  -- done, and that answer is dropped.
  if self.asking then
    self.asking.worker:close()
    self.asking = nil
  end

  -- A folder it watched, taken back: its server lets the door go.
  self:unwatch_folder()

  -- And every other code it was told by.
  for code in pairs(self.code_watches or {}) do self:drop_code(code) end

  wmproto.banded[self.handle] = nil
  wmproto.served[self.handle] = nil
  self.closed = true
  self.running = false

  fs.send("/Running/wm", { type = "close", window = self.handle })

  -- Its pixels' region, which the window manager has let go of with the
  -- window: kept, it was the process's until the process ended.
  if self.shared_cap then
    sys.release(self.shared_cap)
    self.shared_cap, self.region = nil, nil
  end

  if self.control then
    self:give_name()

    -- **Closed by the request being answered** - an automation pressing
    -- Cancel - the endpoint stays until the answer has gone: destroyed
    -- here, the caller heard "no such path" for a press that worked.
    if self.answering then
      self.close_control = true
    else
      sys.destroy(self.control)
      self.control = nil
    end
  end
end

--
-- **A ring once the keyboard is in use, and not before** (`roadmap.md` 5zp).
--
-- The drawings never show a focus ring, and a window that opened with one
-- round its first control - which is every window, since something always
-- holds the focus - drew a box the page does not. So a widget draws its
-- ring only while `keyed`: set by the window on any key, cleared on a
-- press with the pointer. Tab still moves the focus the moment it is
-- pressed, and the ring appears with it; a person using the mouse never
-- sees one. A field's border and a caret are not rings and do not wait.
--
local function apply_focus(self)
  local list = self.frame:focusables()

  for i, v in ipairs(list) do
    v.focused = (i == self.focus)
    v.keyed = self.keyed or false
  end

  return list
end

--------------------------------------------------------------------------
-- The menu bar.
--
-- A row of titles across the top of a window. Clicking one opens its menu
-- as a window below it, which is what lets a dropdown fall outside the
-- frame and over whatever is behind.
--
-- **It is an ordinary widget in the window's own view tree**, not a band
-- the window manager reserves. The survey that preceded this found that a
-- menu bar in the client rectangle would push every application's content
-- down by its height and break all of them at once - so it does not push
-- anything: an application that wants one adds it at y = 0 and lays its own
-- content out below, and an application that does not is untouched.
--------------------------------------------------------------------------

--
-- A menu's items, which may be a list or a function that returns one.
--
-- A list is built once and read every time the menu opens, so anything it
-- says about the *state* of the program - which view mode is in force,
-- which column it is sorted on, how big the icons are - would be however it
-- was when the window was made. A function is called when the menu opens,
-- which is the only moment the answer is known to be current.
--
local function menu_items(of)
  local items = of and of.items

  if type(items) == "function" then
    local ok, made = pcall(items)

    return (ok and type(made) == "table") and made or {}
  end

  return items or {}
end

ui.menu_items = menu_items

function ui.menubar(spec)
  local v = ui.view(spec)
  v.control = v.control or "menubar"     -- published by name (`window:controls`)

  v.h = v.h > 0 and v.h or ROW
  v.menus = v.menus or {}
  v.follow = { left = true, right = true, top = true }

  -- Where each title starts and ends, worked out once per draw and read by
  -- the hit test. Two functions agreeing about geometry by coincidence is
  -- how a control ends up drawn in one place and clickable in another.
  local function spans(self)
    local out, x = {}, 4

    for i, m in ipairs(self.menus) do
      local w = gfx.measure(tostring(m.title or "")) + 16

      out[i] = { x = x, w = w }
      x = x + w
    end

    return out
  end

  function v:draw(g)
    -- The same gradient the window tab above it gets, from the same pair of
    -- functions, so the two pieces of chrome at the top of a window are lit
    -- from the same direction. The groove underneath still separates the
    -- bar from the content; the gradient is what stops it reading as a
    -- painted rectangle.
    local top, bottom = theme.chrome(theme.raised)

    theme.vgradient(g, 0, 0, self.w, self.h - 2, top, bottom, 0, self.h - 2)
    g:groove(0, self.h - 2, self.w, 2)

    for i, m in ipairs(self.menus) do
      local s = spans(self)[i]
      local open = (self.open_index == i)

      if open then g:fill(s.x, 0, s.w, self.h - 2, "accent") end

      g:text(s.x + 8, centred(self.h - 2), tostring(m.title or ""),
             open and theme.text_on or theme.text,
             open and theme.accent or theme.raised)
    end
  end

  function v:mouse(action, x, y)
    if action ~= "press" then return true end

    local win = self.window

    if not win then return true end

    for i, s in ipairs(spans(self)) do
      if x >= s.x and x < s.x + s.w then
        -- Screen coordinates: the menu is a window of its own, so it is
        -- placed on the screen rather than inside this one. `win.origin`
        -- is where this window's content begins.
        self.open_index = i
        win:open_menu(win.origin_x + self.x + s.x,
                      win.origin_y + self.y + self.h,
                      menu_items(self.menus[i]))
        return true
      end
    end

    return true
  end

  return v
end

--------------------------------------------------------------------------
-- Menus.
--
-- `roadmap.md` M13 item 2. A menu is a *window* - undecorated, above
-- everything, owned by whoever opened it - so it drops over other windows
-- and outside its own frame, which is the thing the milestone is about.
--
-- **Not a nested run loop, and that is the one decision worth defending.**
-- The obvious shape is `local choice = win:menu(...)` blocking until the
-- user picks, and it would wedge every window that is also a server: the
-- Terminal answers `write` for the programs it runs from inside its own
-- pass, so a Terminal with a menu open would stop delivering output until
-- the menu closed. Asynchronous costs a callback and keeps one loop.
--
-- **One flat view, hit-tested by arithmetic.** Not a parent with an
-- item-view per row: `view:hit` returns the deepest child and the press
-- grabs it until release, so a row that captured the press would eat the
-- drag that a menu is driven by. The panel is one rectangle that works out
-- which row a coordinate is in.
--
-- Its events arrive on the *owner's* queue tagged with the menu's handle,
-- so an application still polls one window. See `wm.lua`'s pointer routing.
--------------------------------------------------------------------------

local MENU_PAD = 8

-- Room on the right for the marker that says "there is more this way".
local MENU_ARROW = 12

-- A menu item's picture, drawn at its own size because nothing here scales
-- one. A menu with any pictures in it gives every row their height, so the
-- names still line up down the left whether a row has a picture or not.
local MENU_ICON = 32

--
-- **A mark says which of a set of choices is in force**, or that something
-- is switched on - "as icons" against "as list", Check Spelling as You Type.
-- A tick at the right of the row (`hig.md` 4.3; it was a diamond in a
-- column on the left until the guidelines). **`mark = false` is not the
-- same as no mark**, which is why it reads `~= nil`: an item that *can* be
-- marked and is not still keeps the tick's room, so its shortcut does not
-- move when the tick comes and goes.
--

--
-- **A word on the right of an item, dim** (`docs/rightclick.html`): what
-- Open will open a file in - "Open ... Video" - or where Delete sends it.
-- `hint` on the item, measured into the menu's width with this much room
-- between it and the item's own words, so the two never meet.
--
local MENU_HINT_GAP = 24

local function menu_pictured(items)
  for _, it in ipairs(items) do
    if it.icon then return true end
  end

  return false
end

local function menu_lined(items)
  for _, it in ipairs(items) do
    if it.line then return true end
  end

  return false
end

local function menu_marked(items)
  for _, it in ipairs(items) do
    if it.mark ~= nil then return true end
  end

  return false
end

--
-- **The application menu's pieces** (`docs/hig.md` section 4, agreed 4
-- December 2026). Diego: "apps just say 'i need a menu with these items,
-- this icons, this shortcuts' and the ux maanger will draw them based on
-- HIG". So an item describes itself and this draws it:
--
--   `line = "save"`    a line icon at 15 in a column of its own
--   `tile = true`      one of up to three tiles across the top, its icon
--                      above a short name
--   `heading = true`   names the group under it; the group sits on a
--                      faintly raised band
--   `mark = true`      a tick at the right while it is on
--   `value = fn`       a value changed in place: `less` and `more` are its
--                      - and +, and pressing them leaves the menu open
--   `foot = "left"`    in the footer: Help on the left, Settings on the
--                      right, drawn as links in the accent
--
-- A menu with none of these lays out exactly as before, so nothing that
-- presses a row by where it is moves - unless its list says `panel = true`,
-- as a picker's does (`window:open_picker`): the same panel as the dots',
-- with no tiles to make room for.
--
local MENU_LINE   = 15    -- a line icon, and the column it sits in
local MENU_LINE_W = 24
local MENU_TILE_H = 58
local MENU_FOOT_H = 30
local MENU_STEP   = 26    -- a value's - and +, round
local MENU_TICK_W = 20

local function menu_new_style(items)
  if items.panel then return true end

  for _, it in ipairs(items) do
    if it.tile or it.foot then return true end
  end

  return false
end

--
-- **A separator is a third of a row** (`roadmap.md` 6zc). Every item was one
-- row, separators included, so Tracker's `...` menu - eleven items, four
-- separators - was fifteen rows tall, with bands of nothing between its
-- groups. Diego, on the M700: "it shouldnt occupy all this vertical space".
--
-- **Where everything is, worked out once a menu**: a list of lines, each a
-- top, a height and the items in it with where each starts and how wide it
-- is. Tiles share one line, and so does the footer; every other item is a
-- line of its own. The drawing, the height, the item under the pointer and
-- where a submenu opens all read this, so no two of them can disagree about
-- where an item is.
--
local function menu_layout(items, row, w)
  local fresh = menu_new_style(items)
  local pad = fresh and MENU_PAD or 2
  local lines, y = {}, pad
  local tiles, foot = {}, {}

  for i, it in ipairs(items) do
    if it.tile then tiles[#tiles + 1] = i end
    if it.foot then foot[#foot + 1] = i end
  end

  if #tiles > 0 then
    local gap = 8
    local tw = (w - pad * 2 - gap * (#tiles - 1)) // #tiles
    local cells = {}

    for k, i in ipairs(tiles) do
      cells[k] = { i = i, x = pad + (k - 1) * (tw + gap), w = tw }
    end

    lines[#lines + 1] = { y = y, h = MENU_TILE_H, cells = cells, kind = "tiles" }
    y = y + MENU_TILE_H + 8
  end

  for i, it in ipairs(items) do
    if not it.tile and not it.foot then
      local h = it.separator and row // 3 or row

      if it.heading and fresh then h = row - 4 end

      lines[#lines + 1] = { y = y, h = h, kind = it.separator and "sep"
                            or (it.heading and "heading" or "row"),
                            cells = { { i = i, x = 0, w = w } } }
      y = y + h
    end
  end

  if #foot > 0 then
    local cells = {}

    for _, i in ipairs(foot) do
      local half = (w - pad * 2) // 2
      local left = items[i].foot ~= "right"

      cells[#cells + 1] = { i = i, x = left and pad or pad + half, w = half,
                            right = not left }
    end

    y = y + 4
    lines[#lines + 1] = { y = y, h = MENU_FOOT_H, cells = cells, kind = "foot" }
    y = y + MENU_FOOT_H
  end

  return lines, y + pad
end

-- The line item `n` is in, and that cell.
local function menu_find(lay, n)
  for _, line in ipairs(lay) do
    for _, c in ipairs(line.cells) do
      if c.i == n then return line, c end
    end
  end

  return nil
end

-- Where item `n` starts.
local function menu_item_y(lay, n)
  local line = menu_find(lay, n)

  return line and line.y or 2
end

-- Which item is at `x`, `y`: nil on the edges and between tiles.
local function menu_item_at(lay, x, y)
  for _, line in ipairs(lay) do
    if y >= line.y and y < line.y + line.h then
      for _, c in ipairs(line.cells) do
        if x >= c.x and x < c.x + c.w then return c.i end
      end

      return nil
    end
  end

  return nil
end

local function menu_metrics(items)
  local widest = 0
  local deep = false
  local pictured = menu_pictured(items)
  local valued = false

  for _, it in ipairs(items) do
    if not it.tile and not it.foot then
      -- Measured, not counted. A character count is a width only while every
      -- glyph is the same width, and the interface font need not be.
      local n = gfx.measure(tostring(it.text or ""))
                + (it.hint and gfx.measure(tostring(it.hint)) + MENU_HINT_GAP or 0)

      if it.value then
        n = n + MENU_STEP * 2 + 52 + MENU_HINT_GAP
        valued = true
      end

      if n > widest then widest = n end
      if it.submenu then deep = true end
    end
  end

  -- A row of the fixed layout, or tall enough for its 32-pixel icon.
  local row = pictured and math.max(ROW, MENU_ICON + 4) or ROW

  local w = widest + MENU_PAD * 2 + 12 + (deep and MENU_ARROW or 0)
            + (pictured and MENU_ICON + 6 or 0)
            + (menu_lined(items) and MENU_LINE_W or 0)
            + (menu_marked(items) and MENU_TICK_W or 0)

  -- Tiles want room for three names across, and a footer for two links.
  if menu_new_style(items) then w = math.max(w, items.panel and 180 or 300) end

  local lay, h = menu_layout(items, row, w)

  return w, h, row, lay
end

-- A value's - and +, at the right of its row: where each is.
local function menu_steppers(m, y)
  local plus_x = m.w - MENU_PAD - 4 - MENU_STEP
  local minus_x = plus_x - 52 - MENU_STEP

  return minus_x, plus_x, y + (m.row - MENU_STEP) // 2
end

-- The band a group sits on: the menu's ground a little toward its text.
local function menu_band()
  return theme.mix(theme.raised, theme.text, 60)
end

--
-- Draw one menu into its own window.
--
-- The same graphics context and the same batching as any window, because it
-- *is* a window. `gc:raised` gives it the edge that says it is sitting on
-- top of what is behind it.
--
function window:paint_menu(m)
  if not m then return end

  local g = new_gc()

  g.cw, g.ch = m.w, m.h

  --
  -- **In a flat look, the whole square and a hairline at the window
  -- manager's corner.** A menu is a window of its own, so nothing of this
  -- one's is painted under its corners but what it paints: `gc:raised`
  -- leaves a flat control's square alone, and a menu's corners came out
  -- the surface's dark ground. The compositor rounds a menu at
  -- `theme.metrics.corner`, so the line is drawn on that same arc - and
  -- with rounding switched off the square is the menu, in its own colour.
  --
  --
  -- **Under a glass look** (Liquid Glass LG4) the ground is the look's tint,
  -- its own alpha kept - a fill writes the colour, it does not blend it -
  -- and the window manager frosts what is behind it with the wallpaper's
  -- glass, as it does the dock and the banners; the hairline is the rim.
  -- Its words are drawn without a ground of their own, which over a
  -- see-through ground would be a box round each one.
  --
  local glass = theme.glassy()

  if glass then
    g:fill(0, 0, m.w, m.h, theme.glass_tint)
    g:frame_round(0, 0, m.w, m.h, 0x60ffffff, theme.metrics.corner or 0)
  elseif theme.flat then
    g:fill(0, 0, m.w, m.h, "raised")
    g:frame_round(0, 0, m.w, m.h, theme.line_soft, theme.metrics.corner or 0)
  else
    g:raised(0, 0, m.w, m.h, "raised")
  end

  local lined  = menu_lined(m.items)
  local text_x = MENU_PAD + 4
                 + (menu_pictured(m.items) and MENU_ICON + 6 or 0)
                 + (lined and MENU_LINE_W or 0)

  --
  -- **The bands groups sit on** (`hig.md` 4.2): from a heading's next row to
  -- the row before the next heading, separator or the footer.
  --
  local band_from = nil

  local function band_to(last)
    if band_from and last and last.y + last.h > band_from then
      g:fill_round(MENU_PAD - 4, band_from - 2, m.w - (MENU_PAD - 4) * 2,
                   last.y + last.h - band_from + 4, menu_band(), theme.radius.control)
    end

    band_from = nil
  end

  local prev = nil

  for _, line in ipairs(m.lay) do
    if line.kind == "heading" then
      band_to(prev)
      band_from = line.y + line.h
    elseif line.kind ~= "row" then
      band_to(prev)
    end

    prev = line
  end

  band_to(prev)

  local function ink_of(it, hot)
    if it.disabled or ((it.install == "offered" or it.install == "waiting") and not hot) then
      return theme.text_dim
    end

    return hot and theme.text_on or theme.text
  end

  for _, line in ipairs(m.lay) do
    for _, c in ipairs(line.cells) do
      local i, it, y = c.i, m.items[c.i], line.y
      local hot = (i == m.hot) and not it.disabled and not it.heading
                  and not it.value

      if line.kind == "sep" then
        g:groove(MENU_PAD, y + (line.h - 2) // 2, m.w - MENU_PAD * 2, 2)

      elseif line.kind == "tiles" then
        --
        -- A tile: a rounded outline, its icon in the accent above a short
        -- name; lit like a row when the pointer is on it.
        --
        if hot then
          g:fill_round(c.x, y, c.w, line.h, "accent", theme.radius.card)
        else
          g:frame_round(c.x, y, c.w, line.h, theme.line_soft, theme.radius.card)
        end

        local name = tostring(it.text or "")
        local nh = gfx.height()
        local top = y + (line.h - MENU_LINE - 6 - nh) // 2

        if it.line then
          g:line_icon(c.x + (c.w - MENU_LINE) // 2, top, it.line,
                      hot and theme.text_on or theme.accent, MENU_LINE)
        end

        g:text(c.x + (c.w - gfx.measure(name)) // 2, top + MENU_LINE + 6, name,
               ink_of(it, hot), nil)

      elseif line.kind == "foot" then
        local name = tostring(it.text or "")
        local wd = gfx.measure(name) + (it.line and MENU_LINE + 6 or 0)
        local x0 = c.right and (c.x + c.w - wd - 4) or (c.x + 4)

        if hot then
          g:fill_round(x0 - 6, y + 2, wd + 12, line.h - 4, theme.line_soft, 6)
        end

        if it.line then
          g:line_icon(x0, y + (line.h - MENU_LINE) // 2, it.line, theme.accent, MENU_LINE)
          x0 = x0 + MENU_LINE + 6
        end

        g:text(x0, y + centred(line.h), name,
               it.disabled and theme.text_dim or theme.accent, nil)

      else
        -- A greyed item is drawn and never lit: it is there to say the thing
        -- exists and is not ready, which a missing item cannot say.
        local bg = hot and theme.accent or nil

        if hot then g:fill_round(MENU_PAD - 2, y, m.w - (MENU_PAD - 2) * 2, line.h, "accent", 7) end

        if it.icon then
          local ix, iy = MENU_PAD + 2, y + (m.row - MENU_ICON) // 2

          g:icon(ix, iy, it.icon .. ".png", MENU_ICON,
                 (it.install == "offered" or it.install == "waiting") and ui.OFFERED_FADE or nil)

          -- Not quite here: offered by the package server, or made for
          -- another Kosmos (`gc:install_mark`; `docs/packages.md` P6).
          if it.install then g:install_mark(ix, iy, MENU_ICON, it.install) end
        end

        if it.line then
          g:line_icon(text_x - MENU_LINE_W, y + (line.h - MENU_LINE) // 2, it.line,
                      hot and theme.text_on or theme.text_dim, MENU_LINE)
        end

        --
        -- A heading names the rows under it: a plain word in the text
        -- colour, at the edge, never lit or chosen (`hig.md` 4.2).
        --
        if it.heading then
          g:text(MENU_PAD + 4, y + centred(line.h), tostring(it.text or ""),
                 theme.text, nil, "heading")
        else
          g:text(text_x, y + centred(line.h), tostring(it.text or ""),
                 ink_of(it, hot), nil)
        end

        local right = m.w - MENU_PAD - 4

        --
        -- The tick, while it is on (`hig.md` 4.3): the last thing on the
        -- right, in the accent - or the lit row's ink, where the accent is
        -- the ground.
        --
        if it.mark then
          g:line_icon(right - MENU_LINE, y + (line.h - MENU_LINE) // 2, "check",
                      hot and theme.text_on or theme.accent, MENU_LINE)
        end

        if it.mark ~= nil then right = right - MENU_TICK_W end

        if it.hint then
          local hint = tostring(it.hint)
          local hx = right - gfx.measure(hint) - (it.submenu and MENU_ARROW or 0)

          -- How far one on its way has come, in the accent (`docs/updating.html`).
          g:text(hx, y + centred(line.h), hint,
                 (hot and not it.disabled) and theme.text_on
                 or (type(it.install) == "number" and theme.accent) or theme.text_dim,
                 bg)
        end

        --
        -- **A value, changed in place**: its - and +, round, with what it is
        -- between them, and pressing them leaves the menu open.
        --
        if it.value then
          local mx, px, sy = menu_steppers(m, y)
          local v = tostring((type(it.value) == "function" and it.value()) or it.value)
          local on = m.step_hot

          for k, sx in ipairs({ mx, px }) do
            local lit = on and on.i == i and on.k == k

            g:fill_round(sx, sy, MENU_STEP, MENU_STEP,
                         theme.mix(theme.raised, theme.text, lit and 260 or 140),
                         MENU_STEP // 2)
            g:line_icon(sx + (MENU_STEP - MENU_LINE) // 2, sy + (MENU_STEP - MENU_LINE) // 2,
                        k == 1 and "minus" or "plus", theme.text, MENU_LINE)
          end

          g:text(mx + MENU_STEP + (52 - gfx.measure(v)) // 2, y + centred(line.h), v,
                 theme.text, nil)
        end

        --
        -- The submenu marker, built out of fills because there is no line and
        -- no triangle a window can draw. Five stacked rows, widest in the
        -- middle: at this size that reads as an arrow and costs five
        -- rectangles, where a real triangle would cost a new op in the
        -- compositor and a new verb in this file.
        --
        if it.submenu then
          local ax = m.w - MENU_ARROW - 4
          local ay = y + (m.row - 5) // 2
          local ink = hot and theme.text_on or theme.text

          for k = 0, 4 do
            local run = 3 - math.abs(k - 2)

            if run > 0 then g:fill(ax, ay + k, run, 1, ink) end
          end
        end
      end
    end
  end

  -- Drawn here and committed (D2d); a menu closed has nothing to draw into.
  if not m.region then return end

  ui.paint_ops(m.region[m.region.draw_into], g.ops, m.pct)

  local r = fs.send("/Running/wm", { type = "commit", window = m.handle,
                                     x = 0, y = 0, w = m.region.w, h = m.region.h })

  m.region.draw_into = (r and r.draw_into) or ((m.region.draw_into == 1) and 2 or 1)
end

-- A menu let go of: its region given back, when it drew itself.
local function let_go_menu(m)
  if m and m.cap then
    sys.release(m.cap)
    m.cap, m.region = nil, nil
  end
end

--
-- Open a menu, and push it on the stack.
--
-- A stack rather than one menu, because a submenu is a menu: the same
-- record, the same window, the same routing. What makes it a submenu is
-- only that something above it in the stack is still open.
--
function window:push_menu(x, y, items, above)
  local w, h, row, lay = menu_metrics(items)

  if above then y = y - h end

  -- **A menu draws itself too** (`docs/astra-display.md` D2d): a region
  -- at the scale, painted here and committed as it changes, given back
  -- when it closes.
  local pct = scale_now()
  local region, cap = direct_region(at_scale(w, pct), at_scale(h, pct))

  -- Blended under a glass look (Liquid Glass LG4), so its ground can be
  -- the look's tint and the window manager frost what is behind it.
  local reply = fs.send("/Running/wm", { type = "open", kind = "menu",
                                     owner = self.handle,
                                     x = x, y = y, w = w, h = h,
                                     blend = theme.glassy() or nil,
                                     draws_itself = region and true or nil }, cap)

  if not reply or not reply.ok or not reply.draws_itself then
    if reply and reply.ok then fs.send("/Running/wm", { type = "close", window = reply.window }) end
    if cap then sys.release(cap) end
    return nil
  end

  -- Where it actually went, which is not always where it was asked for: the
  -- window manager pulls a menu back onto the screen and says so in the
  -- reply. A caller that did not read this could not place a submenu beside
  -- its parent.
  local m = { handle = reply.window, items = items, row = row, lay = lay,
              x = reply.x, y = reply.y, w = reply.w, h = reply.h,
              hot = nil, region = region, cap = cap, pct = pct }

  self.menus[#self.menus + 1] = m
  self:paint_menu(m)

  -- Every menu says where it landed and how wide it is, a context menu or a
  -- submenu as much as one under the dots: the tick is at its right edge
  -- (`hig.md` 4.3), and a suite reading it has to know where that is.
  print(("ui: menu placed %d wide at %d,%d"):format(m.w, m.x, m.y))

  return m
end

--
-- **A direct window's menu events**, for an application that runs its own
-- loop rather than `window:run` - the Super Nintendo does, because it paces
-- itself by frames. Hand every event here first; true means it was the
-- menu bar's or a menu's, and taken.
--
-- `menubar` is the window manager saying a title in the strip it draws was
-- pressed, and where under it the menu goes; a mouse event tagged `menu` is
-- a menu this window has open, handled exactly as a kit window handles it.
--
--
-- Menus the window manager closed - a press outside them - forgotten here,
-- and their regions given back: from `run`, and from `direct_event` for a
-- window that runs its own loop, which never heard of them before D2d.
--
function window:menus_gone(handles)
  local went, kept = {}, {}

  for _, h in ipairs(handles or {}) do went[h] = true end

  for _, m in ipairs(self.menus) do
    if went[m.handle] then let_go_menu(m) else kept[#kept + 1] = m end
  end

  for i = #self.menus, 1, -1 do self.menus[i] = nil end
  for i, m in ipairs(kept) do self.menus[i] = m end
end

function window:direct_event(ev)
  if ev.type == "redraw" then return true end

  if ev.type == "menus_gone" then
    self:menus_gone(ev.menus)
    return true
  end

  -- Moved, by a drag or by whoever asked: menus are windows placed on the
  -- screen from the origin, so without this every menu a direct window
  -- opens after a drag opens where the window used to be - which is what
  -- Diego saw of Cafesa3D's Add menu on 26 September. `run` does the same.
  if ev.type == "moved" then
    self.origin_x, self.origin_y = ev.x, ev.y
    self.x, self.y = ev.x, ev.y
    return true
  end

  -- Resized, for one that runs its own loop: a region the new size, and
  -- the event left for the application, which lays out for it (6zz e).
  if ev.type == "resize" and self.region then
    -- `ev.h` is already the height under a band (`band_events`); the
    -- region is the band's and that.
    self.w, self.h = ev.w, ev.h
    self:take_size(ev.w, ev.h + (self.band and self.head_h or 0))
    return false
  end

  -- When the pointer was last pressed or let go, as `dispatch_mouse` notes
  -- it for the kit's own windows: a direct window's three dots open their
  -- menu from it, and `open_menu` times the menu from here - the window
  -- manager's counter when the event carries it, so the post is in it.
  if ev.type == "mouse" and (ev.action == "press" or ev.action == "release") then
    self.input_at = tonumber(ev.at) or sys.ticks()
  end

  --
  -- **An edit intent its application does not take** (`docs/clipboard.md`,
  -- C2): answered by the kit - a widget of its with the focus, or the
  -- notice - so a window with a loop of its own is never silent on
  -- Control-C. `takes_edits` names the kinds the application answers
  -- itself, as PDF Viewer's copy and Mail's select-all; those are left to
  -- it, as before.
  --
  if ui.EDIT_INTENTS[ev.type] and not (self.takes_edits and self.takes_edits[ev.type]) then
    self:edit_command(ev.type)
    return true
  end

  --
  -- **Control-A, C, X and V as keys** (`keys.md` decision 6): the edit
  -- they name, answered as an intent is above, or handed on as that
  -- intent when the application takes it itself. A window whose keys are
  -- all its own, a game or a sandbox's screen, says `takes_keys`.
  --
  local kind = ev.type == "key" and not self.takes_keys and ui.EDIT_KEYS[ev.code]

  if kind then
    if self.takes_edits and self.takes_edits[kind] then
      ev.type, ev.code = kind, nil
      return false
    end

    self:edit_command(kind)
    return true
  end

  if ev.type == "menubar" then
    local m = self.direct_menus and self.direct_menus[ev.index]

    if m then
      self.menu_from = tonumber(ev.at)
      self:open_menu(ev.x, ev.y, menu_items(m))
    end

    return true
  end

  if ev.type == "mouse" and ev.menu then
    self:menu_mouse(ev)
    return true
  end

  -- A sheet up over a window with a loop of its own has the pointer.
  if (ev.type == "mouse" or ev.type == "wheel") and self:sheet() then
    self:sheet_event(ev)
    return true
  end

  -- A new look: applied here, and the event left for the application,
  -- which draws itself again in it.
  if ev.type == "theme" then
    apply_look(ev)
    return false
  end

  -- A new double-click speed, from Preferences: nothing to draw.
  if ev.type == "clicks" then
    set_double_click(ev.double_click_ms)
    return true
  end

  -- A folder this window watches changed (`watch_folder`).
  if ev.type == "changed" then
    self:folder_changed(ev)
    return true
  end

  -- What the clipboard holds now, its kinds and sizes (`docs/clipboard.md`
  -- C1), kept for Paste to be greyed from; left for the application too.
  if ev.type == "clipboard" then self.clipboard = ev end

  return false
end

--
-- **A folder that tells this window when it changes** (`docs/pulses.md`
-- P4): `fn(path)` is called when a name in `path` is added, removed,
-- renamed or written - by anything, in any program - with nothing looked
-- at on a clock. One folder a window, the one it shows: watching another
-- lets the first go, and `nil` stops. True, or nil and why - a place whose
-- server cannot tell (a share, a drive) says so, and the window looks as
-- before.
--
-- The window manager hands the code and a door to itself; the folder's
-- server keeps the door and pulses it; the manager turns the pulse into a
-- `changed` event in this window's poll (`wm.lua`, `folder_told`).
--
function window:watch_folder(path, fn)
  self:unwatch_folder()

  if path == nil then return true end

  local r, why = fs.send("/Running/wm", { type = "watch_code", window = self.handle })

  if not (r and r.code and r.passed) then return nil, why or "the window manager gave no code" end

  local ok, no = fs.watch_folder(path, r.code, r.passed)

  -- Its copy is the server's now; this process's goes.
  pcall(sys.release, r.passed)

  if not ok then
    pcall(fs.send, "/Running/wm", { type = "drop_code", code = r.code, window = self.handle })
    return nil, no
  end

  self.folder_watch = { path = path, code = r.code, fn = fn }
  return true
end

function window:unwatch_folder()
  local w = self.folder_watch

  if not w then return end

  self.folder_watch = nil
  pcall(fs.unwatch_folder, w.path, w.code)
  pcall(fs.send, "/Running/wm", { type = "drop_code", code = w.code, window = self.handle })
end

--
-- **A code that tells this window, for anything that pulses** - the audio
-- server's list of devices (`audio.watch`), a kit's news. The window
-- manager hands a code and a door to itself, as for a folder; the caller
-- gives both to whatever will tell, and `fn(code)` is called in this
-- window's poll each time it does. Returns the code and the door, or nil
-- and why. The door is the caller's to hand on, and then to release.
-- `window:drop_code(code)` stops it; closing the window drops them all.
--
-- `watch_folder` is this, for a folder's server. JetSki wrote it by hand
-- before it was here (`jetski.lua`, WebKit's wake).
--
function window:watch_code(fn)
  local r, why = fs.send("/Running/wm", { type = "watch_code", window = self.handle })

  if not (r and r.code and r.passed) then return nil, why or "the window manager gave no code" end

  self.code_watches = self.code_watches or {}
  self.code_watches[r.code] = fn
  return r.code, r.passed
end

function window:drop_code(code)
  if self.code_watches then self.code_watches[code] = nil end
  pcall(fs.send, "/Running/wm", { type = "drop_code", code = code, window = self.handle })
end

function window:folder_changed(ev)
  local w = self.folder_watch

  if w and w.code == ev.code and w.fn then
    local ok, err = pcall(w.fn, w.path)

    if not ok then print("ui: a folder's change was not taken: " .. tostring(err)) end

    self.served_change = true
    return
  end

  local fn = self.code_watches and self.code_watches[ev.code]

  if fn then
    local ok, err = pcall(fn, ev.code)

    if not ok then print("ui: a pulse was not taken: " .. tostring(err)) end

    self.served_change = true
  end
end

--
-- **`window:ask`: work that may wait, done where waiting costs the window
-- nothing** (`docs/nowait.md` N3). Nebula answers a call when the server
-- does, and a window that asks a slow server itself stops drawing and
-- taking events until it has. So the asking is done on a worker - a Lua
-- state of its own on a thread of this process (`/Kosmos/Kits/thread`,
-- N2) - and the answer comes back into this window's loop, as a click
-- does:
--
--   win:ask(source, args, function(answer, why) ... end)
--
-- `source` is Lua *text*: a chunk run on the worker with `args` as its
-- `...`, in a program's world - `fs`, `use`, `print` over a copy of this
-- program's namespace - and nothing of this window's tables, which are
-- another state's. What it returns, `answer, why`, crosses back as a copy
-- and `done(answer, why)` is called here, on the window's thread; an error
-- in it arrives as `done(nil, error)`.
--
-- **Text, and not a function**, because a function cannot cross to another
-- state honestly: `string.dump` is bytecode, which Kosmos never loads, and
-- a function's source is not something Lua will hand back without the
-- debug library, which no process has. `win:ask_with(path, name, args,
-- done)` is the same for a function in a library file: the worker `use`s
-- the library and calls `name` in it.
--
-- **One worker a window**, made on the first ask and kept while the window
-- is open (decision 1, as recommended). Asks queue behind each other and
-- run in order, one at a time. The window manager's code for this window
-- (`watch_code`) is what the worker pulses when an answer is ready; the
-- thread kit keeps the door it pulses, and lets it go with the worker.
-- Closing the window lets the worker go too: it ends when the job it is
-- in is done, and that job's answer is dropped.
--
-- **Where there is no worker** - an image without the thread kit, or no
-- code from the window manager - the work runs in the window, on the next
-- pass, said once in the log. Late, but `done` is still never called
-- inside `ask`.
--
local ASK_WORKER = [[
local channel = ...
local compiled, count = {}, 0
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

while true do
  local job = channel:receive()

  if job == nil then return end           -- the window let go

  local fn, why = compiled[job.source], nil

  if not fn then
    fn, why = load(job.source, "=" .. tostring(job.name or "ask"), "t", _ENV)

    if fn then
      -- The same text compiled once: a window asks the same few things.
      if count >= 32 then compiled, count = {}, 0 end
      compiled[job.source], count = fn, count + 1
    end
  end

  local reply

  if not fn then
    reply = { id = job.id, ok = false, why = tostring(why) }
  else
    local t0 = sys.ticks()
    local ok, answer, said = pcall(fn, job.args)
    local ms = (sys.ticks() - t0) * 1000 // hz

    if ms >= 1000 then
      print(("ui: %s's ask %s took %d ms"):format(tostring(job.window), tostring(job.name), ms))
    end

    if ok then
      reply = { id = job.id, ok = true, answer = answer, why = said }
    else
      reply = { id = job.id, ok = false, why = tostring(answer) }
    end
  end

  local sent, no = channel:send(reply)

  -- An answer that cannot cross - a function in it, or too large - is
  -- still an answer the window waits for.
  if not sent and no ~= "closed" then
    channel:send({ id = job.id, ok = false,
                   why = "its answer could not cross to the window: " .. tostring(no) })
  end
end
]]

-- The worker's answers, taken in the loop when it pulses.
local function asks_answered(self)
  local a = self.asking

  while a and self.asking == a do
    local reply, why, said = a.worker:receive()

    if reply == nil then
      if why == "ended" then
        -- The worker stopped - an error in its own loop, or it was let
        -- go. What it was doing is answered so, and the next ask makes a
        -- new one.
        local job = a.busy

        self.asking = nil
        self:drop_code(a.code)
        a.worker:close()
        print(("ui: %s's worker ended: %s"):format(tostring(self.title), tostring(said)))

        -- One that ended before it ever answered would end again: the
        -- window asks for itself from here.
        if not a.answered then self.ask_inline = true end

        if job then
          local ok, err = pcall(job.done, nil, "the worker stopped: " .. tostring(said))

          if not ok then print("ui: an answer was not taken: " .. tostring(err)) end
        end

        for _, queued in ipairs(a.queue) do self:ask(queued.source, queued.args, queued.done, queued.name) end
      end

      return
    end

    local job = a.busy

    if job and job.id == reply.id then
      a.busy = nil
      a.answered = true

      local answer = nil

      if reply.ok then answer = reply.answer end

      local ok, err = pcall(job.done, answer, reply.why)

      if not ok then print("ui: an answer was not taken: " .. tostring(err)) end

      -- `done` returns "same" for an answer that changes nothing drawn.
      if err ~= "same" then self.dirty = true end
    end

    -- The next one, if any waited.
    if self.asking == a and not a.busy then self:ask_next() end
  end
end

-- The next queued ask, to the worker.
function window:ask_next()
  local a = self.asking

  if not a or a.busy or #a.queue == 0 then return end

  local job = table.remove(a.queue, 1)
  local sent, why = a.worker:send({ id = job.id, source = job.source, args = job.args,
                                    name = job.name, window = self.title })

  if not sent then
    -- Its args could not cross: answered so, on the next pass, and the
    -- queue moves on.
    self:soon(function()
      local ok, err = pcall(job.done, nil, "its args could not cross to the worker: " .. tostring(why))

      if not ok then print("ui: an answer was not taken: " .. tostring(err)) end

      self:ask_next()
    end)
    return
  end

  a.busy = job
end

-- The worker, the first time a window asks.
local function asker(self)
  if self.asking then return self.asking end
  if self.ask_inline then return nil end

  local ok, kit = pcall(use, "/Kosmos/Kits/thread")
  local code, door, worker, why

  if ok then
    code, door = self:watch_code(function() asks_answered(self) end)

    if code then
      worker, why = kit.start(ASK_WORKER, { name = tostring(self.title) .. " ask",
                                            door = door, code = code })

      if not worker then
        self:drop_code(code)
        pcall(sys.release, door)
      end
    else
      why = door
    end
  else
    why = kit
  end

  if not worker then
    self.ask_inline = true
    print(("ui: %s has no worker (%s): it asks in the window"):format(tostring(self.title),
                                                                       tostring(why)))
    return nil
  end

  -- The door is the kit's from here: it is dropped with the worker.
  self.asking = { worker = worker, code = code, queue = {}, busy = nil, next_id = 1 }
  return self.asking
end

function window:ask(source, args, done, name)
  if self.closed then return nil, "the window is closed" end

  if type(source) ~= "string" then
    error("ask: the work is Lua source text, not a " .. type(source), 2)
  end

  done = done or function() end

  local a = asker(self)

  if not a then
    -- In the window, on the next pass: what a worker would have done,
    -- with the window waiting for it.
    self:soon(function()
      local fn, why = load(source, "=" .. tostring(name or "ask"), "t", _ENV)
      local ok, answer, said

      if fn then ok, answer, said = pcall(fn, args) else ok, answer = false, why end

      local fine, err

      if ok then fine, err = pcall(done, answer, said) else fine, err = pcall(done, nil, tostring(answer)) end

      if not fine then print("ui: an answer was not taken: " .. tostring(err)) end
    end)
    return true
  end

  a.queue[#a.queue + 1] = { id = a.next_id, source = source, args = args, done = done,
                            name = name }
  a.next_id = a.next_id + 1
  self:ask_next()
  return true
end

-- A function in a library file, on the worker: `use(path)[name](args)`.
function window:ask_with(path, name, args, done)
  return self:ask(("local args = ... return use(%q)[%q](args)"):format(path, name),
                  args, done, name)
end

-- Everything from `from` upward, closed. `close_menus()` closes the lot.
function window:close_menus(from)
  from = from or 1

  for i = #self.menus, from, -1 do
    fs.send("/Running/wm", { type = "close", window = self.menus[i].handle })
    let_go_menu(self.menus[i])
    self.menus[i] = nil
  end

  return true
end

-- The single-menu name, kept because the menu bar and anything else that
-- only ever wants one still reads better this way.
--
-- `above`: `y` is where the menu's bottom edge goes rather than its top -
-- the dock's Kosmos menu, which opens upwards from the foot of the screen
-- (`roadmap.md`, a dock at the bottom).
--
--
-- **How long from the press to the menu drawn**, said each time a menu
-- opens: from the counter at the press this process saw last - or, for a
-- title in a direct window's strip, the one the window manager saw
-- (`ev.at`), so the post between them is in it. Committed is drawn: `push_menu` paints and commits
-- before it returns, and composing it is the window manager's next pass.
--
local COUNTER_HZ = (sys.info() or {}).counter_hz or 62500000

function window:open_menu(x, y, items, above)
  self:close_menus()

  local m = self:push_menu(x, y, items, above)
  local from = self.menu_from or self.input_at

  self.menu_from = nil

  -- And how high its rows are, so a suite can press one by where it is.
  if m and m.row then
    print(("ui: %s's menu, rows of %d, %d wide at %d,%d"):format(
          tostring(self.title), m.row, m.w, m.x, m.y))
  end

  if m and from then
    local ms = (sys.ticks() - from) * 1000 / COUNTER_HZ

    if ms >= 0 and ms < 10000 then
      print(("ui: %s's menu drawn %.2f ms after the press"):format(tostring(self.title), ms))
    end
  end

  return m
end

-- The window's place of a view of the kit's, or of a rectangle a window
-- that draws its own pixels drew a button in: `{ x, y, w, h }`.
local function button_place(button)
  if button.in_window then return button:in_window() end

  return button.x, button.y
end

--
-- **Where each item is**, on the screen, said once as the menu opens: the
-- suites of every application press the dots, or a picker's tool, and then
-- a command by its name, and the layout - tiles, headings, bands - is the
-- kit's to know.
--
local function say_menu_items(win, m, items)
  if not (m and m.lay) then return end

  for n, it in ipairs(items) do
    local line, c = menu_find(m.lay, n)

    if line and c and it.text and not it.heading then
      print(("ui: %s's menu item %s at %d,%d"):format(tostring(win.title),
            tostring(it.text), m.x + c.x + c.w // 2, m.y + line.y + line.h // 2))
    end
  end
end

--
-- **The application menu, under its dots** (`hig.md` 4.1): the panel's
-- right edge lined up with the button's, just below the header. What an
-- application says is the button and the items; where the panel goes is
-- the kit's, so it is the same in every window.
--
function window:open_app_menu(button, items)
  items = self:with_edit_items(items)

  local bx, by = button_place(button)
  local w = menu_metrics(items)
  local L = ui.layout
  local m = self:open_menu(self.origin_x + math.max(0, bx + button.w - w),
                           self.origin_y + math.max(by + button.h + 4, L.head), items)

  say_menu_items(self, m, items)
  return m
end

--
-- **A picker**, opened by a tool (`hig.md` 5): the same panel and rows as
-- the dots', below its tool and starting where the tool does - Write's
-- Shape and Chart.
--
function window:open_picker(button, items)
  local bx, by = button_place(button)

  items.panel = true
  local m = self:open_menu(self.origin_x + bx, self.origin_y + by + button.h + 4, items)

  say_menu_items(self, m, items)
  return m
end

--
-- **A submenu, beside its row**: to the right, overlapping by the border so
-- the two read as one shape - or, when the window manager had to pull it
-- back onto the screen because there was no room there, to the left
-- (`hig.md` 4.4). An application menu sits at the window's right edge, so
-- its submenus usually open to the left.
--
function window:open_submenu(m, row)
  local item = m.items[row]
  local y = m.y + menu_item_y(m.lay, row)
  local want = m.x + m.w - 2
  local sub = self:push_menu(want, y, item.submenu)

  if sub and sub.x < want - 2 then
    self:close_menus(#self.menus)
    sub = self:push_menu(math.max(0, m.x - sub.w + 2), y, item.submenu)
  end

  say_menu_items(self, sub, item.submenu)
  return sub
end

--
-- **A menu from the keyboard** (`hig.md` 4.5): the arrows move the light
-- through the deepest menu open, Right goes into a submenu and Left comes
-- out of one, Return chooses and Escape closes. A key that is none of
-- these is the window's, as though no menu were open.
--
local function menu_choosable(it)
  return it and not it.separator and not it.heading and not it.disabled
end

function window:menu_key(c)
  local depth = #self.menus
  local m = self.menus[depth]

  if not m then return false end

  local key = keys.parts(c)

  if key == 27 then
    if depth > 1 then self:close_menus(depth) else self:close_menus() end
    return true
  end

  if c == keys.UP or c == keys.DOWN then
    local n, step = #m.items, (c == keys.DOWN) and 1 or -1
    local i = m.hot or (step == 1 and 0 or n + 1)

    for _ = 1, n do
      i = i + step
      if i < 1 then i = n elseif i > n then i = 1 end
      if menu_choosable(m.items[i]) then break end
    end

    if menu_choosable(m.items[i]) then
      m.hot = i
      self:paint_menu(m)
    end

    return true
  end

  local item = m.hot and m.items[m.hot]

  if c == keys.RIGHT then
    if item and item.submenu then
      local sub = self:open_submenu(m, m.hot)

      if sub then
        for i, it in ipairs(sub.items) do
          if menu_choosable(it) then sub.hot = i break end
        end

        self:paint_menu(sub)
      end
    elseif item and item.value and item.more then
      pcall(item.more, item)
      self:paint_menu(m)
    end

    return true
  end

  if c == keys.LEFT then
    if item and item.value and item.less then
      pcall(item.less, item)
      self:paint_menu(m)
    elseif depth > 1 then
      self:close_menus(depth)
    end

    return true
  end

  if key == 10 or key == 13 then
    if item and item.submenu then return self:menu_key(keys.RIGHT) end
    if not menu_choosable(item) or item.value then return true end

    self:close_menus()

    if item.on_choose then pcall(item.on_choose, item) end

    return true
  end

  return false
end

--
-- A mouse event that arrived tagged with a menu handle.
--
-- Highlighting follows the pointer while a button is held, which is how a
-- menu is used: press on the title, slide down, release on the item. An item
-- with a submenu opens it on the way past rather than on a click, which is
-- what every menu does and is why sliding along a row of them works.
--
function window:menu_mouse(ev)
  local at, m = nil, nil

  for i, one in ipairs(self.menus) do
    if one.handle == ev.menu then at, m = i, one break end
  end

  if not m then return false end

  local row, inside = nil, false

  if ev.x >= 0 and ev.x < m.w and ev.y >= 0 and ev.y < m.h then
    local i = menu_item_at(m.lay, ev.x, ev.y)

    inside = true

    if i and not m.items[i].separator and not m.items[i].heading then
      row = i
    end
  end

  local item = row and m.items[row]

  --
  -- A right press on a row asks about it rather than choosing it.
  --
  -- The menu closes first, because whatever answers is going to put a
  -- window on the screen and a menu left standing over it is a menu nobody
  -- can get rid of. Then `on_menu_context` is told which item, and a window
  -- that has no such handler gets a closed menu and nothing else - which is
  -- the right answer for every menu in the system except the Deskbar's.
  --
  if ev.button == "right" then
    if ev.action ~= "press" then return false end

    self:close_menus()

    if item and self.on_menu_context then
      pcall(self.on_menu_context, self, item)
      return true
    end

    return true
  end

  --
  -- **A value's - and +** (`hig.md` 4.4): pressed, the value moves and the
  -- menu stays, so Zoom can be stepped three times without opening it three
  -- times. Which one the pointer is on is drawn lit.
  --
  if item and item.value then
    local mx, px, sy = menu_steppers(m, menu_item_y(m.lay, row))
    local k = nil

    if ev.y >= sy and ev.y < sy + MENU_STEP then
      if ev.x >= mx and ev.x < mx + MENU_STEP then k = 1
      elseif ev.x >= px and ev.x < px + MENU_STEP then k = 2 end
    end

    local was = m.step_hot

    m.step_hot = k and { i = row, k = k } or nil

    if ev.action == "release" then
      local fn = k == 1 and item.less or (k == 2 and item.more) or nil

      if fn then pcall(fn, item) end

      self:paint_menu(m)
      return true
    end

    if m.hot ~= row or (was and was.k) ~= k then
      m.hot = row
      self:close_menus(at + 1)
      self:paint_menu(m)
    end

    return true
  elseif m.step_hot then
    m.step_hot = nil
  end

  if ev.action == "release" then
    --
    -- Releasing on something that opens a submenu is not a choice. The
    -- submenu is already open and the pointer is on its way there; closing
    -- everything here would make a menu impossible to reach by sliding,
    -- which is how they are used.
    --
    if item and item.submenu then return false end

    -- `disabled`: drawn, and a press on it does nothing - the menu stays.
    -- So does a release on a heading or a separator, inside the menu.
    if item and item.disabled then return true end
    if not item and inside then return true end

    self:close_menus()

    if item and item.on_choose then
      pcall(item.on_choose, item)
    end

    return true
  end

  if row == m.hot then return false end

  m.hot = row

  -- Anything this menu opened is no longer what the pointer is over.
  self:close_menus(at + 1)
  self:paint_menu(m)

  if item and item.submenu then
    self:open_submenu(m, row)
  end

  return true
end

-- A key going down, repeating (`ev.again`) or coming up: to the focused
-- widget's `keydown` or `keyup`, then the window's `on_keydown` or
-- `on_keyup`. Returns true when one of them took it; `on_event` has it
-- otherwise. `ev` holds `code`, `base`, `text` and `mods`.
function window:key_moved(ev)
  local name = ev.down and "keydown" or "keyup"
  local target = apply_focus(self)[self.focus]

  if target and target[name] and target[name](target, ev) then return true end

  local own = self["on_" .. name]

  return own ~= nil and own(self, ev) == true
end

function window:paint()
  --
  -- **A window that draws itself** (D2): the same frame as below, its
  -- commands drawn here into the buffer the screen is not showing, and that
  -- buffer committed. The commands never leave this process.
  --
  if self.draws_itself then
    -- Closed, and its region given back: nothing to draw into, as a window
    -- sending its drawing had nobody to send it to.
    if not self.region then return end

    apply_focus(self)

    local g = new_gc()
    g.cw, g.ch = self.frame.w, self.frame.h

    -- Glass when the window manager was told it may be and the look is: a
    -- popup the tint at its own alpha, as a menu is; a window the quieter
    -- ground it is read on (`theme.glass_for`, `theme.glass_ground`).
    if self.glassable and theme.glass_for(self.popup) then
      glass_ground = self.popup and theme.glass_tint or theme.glass_ground()
    else
      glass_ground = nil
    end

    if self.background ~= false then
      g.ops[#g.ops + 1] = { op = "fill", x = 0, y = 0,
                            w = self.frame.w, h = self.frame.h,
                            color = self.background or shade("window") }
    end

    self.frame:paint(g)
    self:paint_notice(g)
    glass_ground = nil
    ui.paint_ops(self:surface(), g.ops, self.pct)

    -- The whole region, in its own pixels.
    self:commit{ x = 0, y = 0, w = self.region.w, h = self.region.h }
    return
  end

  --
  -- A window whose pixels the application draws has nothing to send. Its
  -- views, if it has any, would be drawing into the compositor's copy -
  -- which is not the one on screen. So it is told instead (`on_paint`),
  -- with the focus settled first: a direct window that wears the kit's
  -- widgets - the browser's header (`roadmap.md` 6zz d1) - paints them
  -- itself with `ui.paint_view`, and a press on one changes how it looks.
  --
  if self.region then
    apply_focus(self)

    if self.on_paint then self.on_paint(self) end

    return
  end
end

--
-- One key, to whoever should have it.
--
-- Tab is the window's, and Shift+Tab goes back the other way: a control
-- that could swallow Tab is a control you can get stuck in. **The one
-- exception is a widget that says `takes_tab`** - a code editor, which
-- indents with Tab and outdents with Shift+Tab - and it still cannot trap
-- anybody, because **Control with Tab always moves the focus**, whoever has
-- it. Everything else is offered to the focused widget first, and what it
-- does not want falls back to the window.
--
local function dispatch(self, c)
  self.keyed = true

  local key, mods = keys.parts(c)
  local list = apply_focus(self)
  local target = list[self.focus]

  if key == 9 and not (target and target.takes_tab
                       and mods & keys.CTRL == 0) then
    if #list > 0 then
      if mods & keys.SHIFT ~= 0 then
        self.focus = (math.max(1, self.focus) - 2) % #list + 1
      else
        self.focus = self.focus % #list + 1
      end
    end

    return true
  end

  if target and target.key and target:key(c) then
    return true
  end

  if self.on_key and self.on_key(self, c) then return true end

  -- Shift-Return is a key of its own (`hal/keys.c`), and whoever has no
  -- use for Shift takes it as Return: a field, a button, a window's own.
  if c == SHIFT_RETURN then return dispatch(self, 10) end

  return false
end

--
-- One mouse event, to the view under it.
--
-- The press decides who gets everything until the release, mirroring the
-- grab the window manager keeps on the window: without it, sliding off a
-- button before letting go would deliver the release to whatever the
-- pointer had wandered onto, and both widgets would be half-operated.
--
-- A press also moves the focus, so clicking a control and then typing does
-- what it looks like it should. That is the one place clicking and Tab have
-- to agree.
--
--------------------------------------------------------------------------
-- Select-all, copy, cut and paste.
--
-- **The window's part is routing, and that is deliberately all of it.**
-- The window manager decided which keys mean this; a widget decides what
-- its selection is and what pasting into it does; and in between there is
-- this, which knows only that the focused widget is the one being asked.
--
-- A widget joins in by having an `edit` method taking one of these four
-- names. Everything without one is unaffected, which is most of the kit -
-- a button has no selection and a paste into it means nothing.
--
-- The clipboard itself is never touched here. `ui.editor` sends its own
-- `wmproto.copy`, because the widget is what knows the bytes and this is
-- what would have to be told them.
--------------------------------------------------------------------------

local EDITS = {
  selectall = true, copy = true, cut = true, paste = true,
}
ui.EDIT_INTENTS = EDITS     -- the same four, for `direct_event` above

-- Control-A, C, X and V, as the edits they name (`keys.md` decision 6).
local EDIT_KEYS = { [1] = "selectall", [3] = "copy", [24] = "cut", [22] = "paste" }
ui.EDIT_KEYS = EDIT_KEYS

local CLOSE_KEY = 23        -- Control-W

--------------------------------------------------------------------------
-- **The Edit items, from one list** (`docs/clipboard.md` C2, decision 1).
-- Cut, Copy, Paste and Select All, put by the kit into every window's ⋮
-- menu - after its Edit heading, or as an Edit group before the foot - and
-- offered on a right click that nothing else answered. An application never
-- writes them; `tools/clipcheck.py` fails one that does.
--
-- Each is greyed when it cannot act: from the focused widget's `can_edit`
-- (a field with nothing selected cannot copy), the window's `edit_can`, and
-- for Paste what the clipboard holds, as the `clipboard` event last said
-- (`win.clipboard`) - asked once of the window manager if this window has
-- not heard yet. `win.pastes` says what the window takes, "text" unless it
-- says more.
--------------------------------------------------------------------------

--
-- **A row as words**: the list's `row_words(item)` when it has one, its
-- `columns` (`ui.columns`) when it was given them, each shown column's value
-- with a tab between, else the row's label or text, as a script reads it.
--
function ui.row_text(list, item)
  if list.row_words then return tostring(list.row_words(item) or "") end

  if list.columns and type(item) == "table" then
    local cells = {}

    for _, col in ipairs(list.columns.all or {}) do
      if col.shown then cells[#cells + 1] = tostring(item[col.key] or "") end
    end

    return table.concat(cells, "\t")
  end

  if type(item) == "table" then
    return tostring(item.label or item.text or item.name or item[2] or item[1] or "")
  end

  return tostring(item or "")
end

ui.EDIT_ROWS = {
  { kind = "cut",       text = "Cut",        line = "cut",   hint = "Ctrl X" },
  { kind = "copy",      text = "Copy",       line = "copy",  hint = "Ctrl C" },
  { kind = "paste",     text = "Paste",      line = "paste", hint = "Ctrl V" },
  { kind = "selectall", text = "Select All",                 hint = "Ctrl A" },
}

-- Whether the clipboard holds something this window takes.
function window:clipboard_holds()
  if not self.clipboard then
    self.clipboard = wmproto.clip_kinds() or { kinds = "" }
  end

  local held = " " .. tostring(self.clipboard.kinds or "") .. " "

  for word in tostring(self.pastes or "text"):gmatch("%S+") do
    if held:find(" " .. word .. " ", 1, true) then return true end
  end

  return false
end

-- Whether `kind` can act now, in the focused widget or the window.
function window:can_edit(kind)
  local list = apply_focus(self)
  local target = list[self.focus]
  local can = false

  if target and target.edit then
    can = (not target.can_edit) or target:can_edit(kind) and true or false
  end

  if not can and self.on_edit then
    can = (not self.edit_can) or self.edit_can(self, kind) and true or false
  end

  if can and kind == "paste" then can = self:clipboard_holds() end

  return can
end

-- The four rows as menu items, greyed as they are now.
function window:edit_items()
  local out = {}

  for _, r in ipairs(ui.EDIT_ROWS) do
    out[#out + 1] = { text = r.text, line = r.line, hint = r.hint, edit = r.kind,
                      disabled = (not self:can_edit(r.kind)) or nil,
                      on_choose = function() self:edit_command(r.kind) end }
  end

  return out
end

-- An application's ⋮ items with the kit's Edit rows in them.
function window:with_edit_items(items)
  if items.edit_merged then return items end

  local rows, out, at = self:edit_items(), {}, nil

  for i, it in ipairs(items) do
    if it.heading and it.text == "Edit" then at = i break end
  end

  local function put(it) out[#out + 1] = it end

  if at then
    for i = 1, at do put(items[i]) end
    for _, r in ipairs(rows) do put(r) end
    for i = at + 1, #items do put(items[i]) end
  else
    local foot = #items + 1

    for i, it in ipairs(items) do
      if it.foot then foot = i break end
    end

    for i = 1, foot - 1 do put(items[i]) end
    put({ heading = true, text = "Edit" })
    for _, r in ipairs(rows) do put(r) end
    for i = foot, #items do put(items[i]) end
  end

  for k, v in pairs(items) do
    if math.type(k) ~= "integer" then out[k] = v end
  end

  out.edit_merged = true
  return out
end

--
-- **The notice** (decision 2): a plate under the header for a second and a
-- half, in the look's sunken colour, saying why nothing happened - painted
-- on the next pass, from what this window already knows.
--
function window:notice(text)
  -- A window that runs its own loop paints nothing of the kit's after its
  -- own picture, so the window manager draws the plate over it, from the
  -- same words (`docs/clipboard.md`, *Every window answers*).
  if not self.in_run then
    pcall(wmproto.notice, self.handle, text)
    return
  end

  ui_again()
  self.notice_text = text
  self.notice_until = sys.ticks() + cached_counter_hz * 3 // 2
  self.dirty = true
end

function window:paint_notice(g)
  if not self.notice_text then return end

  local L = ui.layout
  local w = math.max(80, self.frame.w - 48)
  local th = gfx.height("ui")
  local h = th + 16
  local y = (self.header_drawn == false and 12) or (L.head + 12)
  local tw = gfx.measure(self.notice_text, "ui")

  g:fill_round(24, y, w, h, theme.sunken, theme.radius.float)
  g:text(24 + math.max(8, (w - tw) // 2), y + 8, self.notice_text, theme.text,
         theme.sunken, "ui")
end

-- What the notice says when `kind` found nothing to act on.
function window:edit_refusal(kind)
  local list = apply_focus(self)
  local target = list[self.focus]
  local gives = (target and target.edit) or self.on_edit
  local title = tostring(self.title or "This window")

  if kind == "paste" then
    if not gives then return title .. " does not take text" end
    if not self:clipboard_holds() then return "Nothing to paste" end
    return "Nothing here takes what was copied"
  end

  if not gives then
    return kind == "selectall" and "Nothing to select here" or "Nothing to copy here"
  end

  return "Nothing selected"
end

--
-- An Edit item chosen, or the window manager's intent: done, or the notice.
-- One line said either way, which `tools/run_clipboard.py` reads: silence
-- is never an answer.
--
function window:edit_command(kind)
  if self:dispatch_edit(kind) then
    print(("ui: edit %s in %s: done"):format(kind, tostring(self.title)))
    return true
  end

  local why = self:edit_refusal(kind)

  print(("ui: edit %s in %s: notice %s"):format(kind, tostring(self.title), why))
  self:notice(why)
  return false
end

--
-- Hand one of them to whatever has the focus.
--
-- Falls back to the window's own `on_edit`, the same way key dispatch falls
-- back to `on_key`: a window that draws its own content rather than filling
-- itself with widgets should still be able to answer a copy.
--
function window:dispatch_edit(kind)
  local list = apply_focus(self)
  local target = list[self.focus]

  if target and target.edit and target:edit(kind) then
    return true
  end

  if self.on_edit then return self.on_edit(self, kind) end

  return false
end

--
-- A key from the run loop. Control-A, C, X and V go to the focused widget
-- and the window as the edit they name, then as keys, and nobody taking
-- one is the notice. Control-W that nothing takes closes the window, as
-- its close box does (`keys.md` decision 7). True when something changed.
--
function window:key_in(c)
  local kind = EDIT_KEYS[c]

  if kind and self:dispatch_edit(kind) then
    print(("ui: edit %s in %s: done"):format(kind, tostring(self.title)))
    return true
  end

  if dispatch(self, c) then
    if kind then
      print(("ui: edit %s in %s: done, as a key"):format(kind, tostring(self.title)))
    end
    return true
  end

  if kind then
    local why = self:edit_refusal(kind)

    print(("ui: edit %s in %s: notice %s"):format(kind, tostring(self.title), why))
    self:notice(why)
    return true
  end

  if c == CLOSE_KEY then
    print(("ui: Control-W closes %s"):format(tostring(self.title)))
    self.close_asked = true
    return true
  end

  return false
end

--
-- The right button, which never touches focus, the grab, or a widget.
--
-- It is a different question from a click - "tell me about what is under the
-- pointer" rather than "press it" - so routing it through the same path
-- would press whatever it landed on, which is the bug this whole opt-in
-- exists to prevent. A window says what to do about it by having
-- `on_context`; one that does not gets nothing, which is why `ui.lua` can
-- ask the window manager for right presses on behalf of every window it
-- opens without changing how any of them behave.
--
-- The release is dropped too. A context menu opens on the press and
-- everything after that is the menu's, which the window manager routes by
-- handle - so there is nothing for a right release to mean here, and a
-- handler that received one would have to know to ignore it.
--
local function dispatch_context(self, ev)
  if ev.action ~= "press" then return false end

  --
  -- The view under it first, then the window. Same order and same reason as
  -- a drop: a view answers in its own coordinates and does not have to know
  -- where in the window it sits, and a window can answer everywhere without
  -- giving every widget a handler.
  --
  local target, lx, ly = self.frame:hit(ev.x, ev.y)

  if target and target.on_context then
    return target.on_context(target, lx, ly) and true or false
  end

  if self.on_context and self.on_context(self, ev.x, ev.y) then return true end

  --
  -- **Nothing else answered: the Edit items** (`docs/clipboard.md` C2), on
  -- any text or row that has them, or a window that answers edits. A widget
  -- that edits takes the focus first, so its items act on what was clicked.
  --
  if target and target.edit then self:focus_on(target) end

  if (target and target.edit) or self.on_edit then
    self:open_menu(self.origin_x + ev.x, self.origin_y + ev.y, self:edit_items())
    return true
  end

  return false
end

local function dispatch_mouse(self, ev)
  -- When this window last saw the pointer pressed or let go, for a menu
  -- that opens from it (`window:open_menu`).
  if ev.action == "press" or ev.action == "release" then self.input_at = sys.ticks() end

  if ev.button == "right" then
    return dispatch_context(self, ev)
  end

  if ev.action == "press" then
    local target, lx, ly = self.frame:hit(ev.x, ev.y)

    self.grab = nil

    --
    -- **The band of a header that is the title bar**: the window's to
    -- move, not a widget's to press (`window:take_hold`). Nothing is
    -- grabbed, so the rest of this press is nobody's here.
    --
    local moves = target and target.moves_window

    if type(moves) == "function" then moves = target:moves_window(lx, ly) end

    if moves and self.headed then
      self:take_hold(ev.x, ev.y)
      return false
    end

    if target and target.mouse then
      self.grab = { view = target, dx = ev.x - lx, dy = ev.y - ly }
    end

    -- A press puts the rings away: see `apply_focus`.
    self.keyed = false

    if target and target.focusable then
      for i, v in ipairs(self.frame:focusables()) do
        if v == target then
          self.focus = i
          break
        end
      end
    end
  end

  local g = self.grab

  --
  -- **The pointer passing over, no button held**: sent only to a window
  -- that asked (`wmproto.track`), and handed to its `on_hover` - the
  -- browser's status line saying where a link goes (`roadmap.md` 6zz d1).
  --
  if not g and ev.hover then
    return self.on_hover ~= nil and self.on_hover(self, ev.x, ev.y) == true
  end

  if not g then return false end

  -- The modifiers held, when the window manager says (`ui.SHIFT`, `ui.CTRL`):
  -- a list's Shift-press and Control-press (`ui.list`'s `many`).
  local handled = g.view:mouse(ev.action, ev.x - g.dx, ev.y - g.dy, ev.mods)

  if ev.action == "release" then
    self.grab = nil
  end

  return handled and true or false
end

-- A click on a place in the window, as the pointer makes one: into the queue
-- of a window with a loop of its own, and straight to the view otherwise.
function window:click_at(x, y, button)
  local function send(action)
    local ev = { type = "mouse", action = action, x = x, y = y, button = button, mods = 0 }

    if self.in_run then dispatch_mouse(self, ev) else wmproto.inject(self.handle, ev) end
  end

  send("press")
  send("release")
end

--
-- Where something was let go, to whatever is under it.
--
-- Hit-tested exactly as a press is, so a view answers `drop` in its own
-- coordinates and does not have to know where in the window it sits. A view
-- that has no `drop` does not stop the search: the drop belongs to whoever
-- can take it, and a label lying over a list should not swallow it.
--
-- The window's own `on_drop` is the fallback, so a window can take drops
-- anywhere on it without giving every widget a handler.
--
--
-- **The wheel** (`roadmap.md` 5zv): to the deepest view under the pointer
-- that scrolls, and outwards from there to the first that takes it - a
-- label inside a list is under the pointer and has nothing to scroll - and
-- then to the window's own `on_wheel`, for an application that draws its
-- own rows. `n` is notches, positive away from the person: up, towards the
-- start. `mods` after the place, the modifiers held, in `keys.lua`'s bits -
-- Control and the wheel zoom Photo Viewer's picture. The window manager
-- sends it to the window under the pointer whether or not that window has
-- the focus, as every desktop does.
--
ui.WHEEL_ROWS = 3               -- rows a notch, everywhere the kit scrolls

local function dispatch_wheel(self, ev)
  local path = {}
  local v, x, y = self.frame, ev.x or 0, ev.y or 0

  while v do
    path[#path + 1] = { v, x, y }

    local next_v = nil

    for i = #v.children, 1, -1 do
      local c = v.children[i]

      if not c.hidden and x >= c.x and x < c.x + c.w
         and y >= c.y and y < c.y + c.h then
        next_v, x, y = c, x - c.x, y - c.y
        break
      end
    end

    v = next_v
  end

  for i = #path, 1, -1 do
    local view = path[i][1]

    if view.wheel and view:wheel(ev.n or 0, path[i][2], path[i][3], ev.mods or 0) then
      return true
    end
  end

  if self.on_wheel then return self:on_wheel(ev.n or 0, ev.x, ev.y, ev.mods or 0) end

  return false
end

-- **A sheet in a window that draws itself and runs its own loop** (Mail):
-- `sheet` is the one up, or nil; `paint_sheet` draws it over the picture;
-- `direct_event` sends it the pointer, and the application its keys, by
-- `window:key_in`.
function window:sheet()
  for i = #self.root.children, 1, -1 do
    local c = self.root.children[i]

    if c.modal and not c.hidden then return c end
  end
end

function window:sheet_event(ev)
  if ev.type == "wheel" then return dispatch_wheel(self, ev) end
  return dispatch_mouse(self, ev)
end

function window:paint_sheet(surface)
  local s = self:sheet()

  if s then
    apply_focus(self)
    ui.paint_view(s, surface, 0, 0)
  end
end

local function dispatch_drop(self, ev)
  local target, lx, ly = self.frame:hit(ev.x, ev.y)

  while target do
    if target.drop then
      return target:drop(ev.kind, ev.payload, lx, ly) and true or false
    end

    if not target.parent then break end

    -- Up one, and the point comes with it: a child sits at `(x, y)` in its
    -- parent, so the parent's coordinates are the child's plus that.
    lx, ly = lx + target.x, ly + target.y
    target = target.parent
  end

  if self.on_drop then
    return self.on_drop(self, ev.kind, ev.payload, ev.x, ev.y) and true or false
  end

  return false
end

--
-- Starting a drag, and calling it off.
--
-- `payload` is a string both ends agree about and the desktop never reads -
-- `wm.lua` says why it is a string rather than a table. `label` is what the
-- pointer carries while it is held, and is the only feedback there is that
-- a drag is happening at all, so a caller that leaves it out gets none.
--
--
-- A new name for a window, which is also a new label in the Deskbar.
--
-- A method rather than only a published property, because an application
-- retitling *itself* should not have to go out through the namespace and
-- back to do it. The property's setter is this function, so the two cannot
-- disagree about what renaming means - which they did, briefly, when
-- writing `win.title` looked like it worked and only set a field.
--
--
-- **Where a glass strip's glass is** (Liquid Glass LG4): the rounded
-- rectangle inside the window's picture - its pill, its card - at `x`, `y`
-- from its corner and `w` by `h`, rounded at `r`, so the window manager
-- bends and lights its rim there. Said from a paint; told only when it
-- changed, so a paint that draws the same shape sends nothing. `r` 0 for
-- a square one - a strip's, along whose top the Starlight look draws its horizon
-- (S3) - and no arguments for none.
--
function window:rim(x, y, w, h, r)
  -- A shape is any rectangle, square or round; none when nothing is said.
  local key = x and ("%d %d %d %d %d"):format(x, y, w, h, r or 0) or ""

  if key == self.rim_said then return true end

  self.rim_said = key
  return fs.send("/Running/wm", { type = "rim", window = self.handle,
                              x = x, y = y, w = w, h = h, r = r or 0 })
end

function window:retitle(text)
  self.title = tostring(text)

  if self.auto_header then
    self.auto_header.title = self.title
    self.dirty = true
  end

  -- A direct window's band is drawn by this kit into its buffers, once a
  -- version: the new title is a new version, drawn into each buffer as it
  -- is next asked for. Without this the PDF Viewer's band said "PDF
  -- Viewer" over every document it opened.
  if self.band then self.band.version = self.band.version + 1 end

  return fs.send("/Running/wm", { type = "retitle", window = self.handle,
                              title = self.title })
end

function ui.drag(win, kind, payload, label)
  return fs.send("/Running/wm", { type = "drag", window = win.handle,
                              kind = kind, payload = payload,
                              label = label })
end

--
-- What became of a drop, sent back to whoever started the drag.
--
-- Only the window that was just handed one may say this, and only once -
-- the desktop holds that right and takes it away after. Without the answer
-- the source cannot know its directory has changed, because nothing else
-- tells it.
--
function ui.dropped(win, ok, count, err)
  return fs.send("/Running/wm", { type = "dropped", window = win.handle,
                              ok = ok and true or false,
                              count = count or 0, error = err })
end

function window:run()
  answer_under_way()

  local decode_key = ui.key_decoder()

  self.in_run = true     -- painted here, so its notice is painted here too
  self:paint()

  while self.running do
    --
    -- How long this window is prepared to wait.
    --
    -- The window manager holds the answer until something happens or this
    -- runs out, so between events the process is blocked rather than
    -- running. Asking with no wait at all - which is what this used to do -
    -- meant every window span for ever, and a desktop with four of them
    -- open sat at ninety-six per cent doing nothing.
    --
    --
    -- How long this window is prepared to wait.
    --
    -- A window with nothing to do sleeps until its next tick, which is a
    -- second, and the machine idles. A window that is also a *server* -
    -- the terminal - cannot: every `write` from a program it is running
    -- blocks in `sys.call` until this loop wakes up and answers, so a
    -- second of sleep is a second per line of output. `ls` came out one
    -- line at a time, which is not slow, it is a window answering its
    -- children once a second.
    --
    -- `poll_wait_ticks` is in scheduler ticks and overrides that. It is not the
    -- default because it is a real cost: a window that wakes a hundred
    -- times a second is a window that is running a hundred times a second.
    --
    --
    -- **Three numbers, and two of them were the wrong unit.**
    --
    -- `wait` on the wire is a timeout, so it is scheduler ticks - the same
    -- as `sys.sleep` and `sys.receive` and `fs.wait_input`, and the same as
    -- `poll_wait_ticks`'s own comment above. `tick_every` is *not*: it is
    -- compared against `sys.ticks()` further down, which is the counter, so
    -- it is counter units at every call site that sets it. Feeding it
    -- straight into `wait` mixed them.
    --
    -- The lazy default mixed them the other way. `counter_hz // 4` is a
    -- quarter of a second in counter units and was sent as a *tick* count:
    -- fifteen million ticks, seventeen hours. It looked like it worked only
    -- because the window manager was adding it to a counter timestamp, so
    -- the two errors cancelled - and the moment either was fixed alone, the
    -- desktop would have hung or spun.
    --
    -- So both convert here, and nothing downstream has to know.
    --
    local wait = self.poll_wait_ticks

    if not wait then
      if self.tick_every and self.tick_every > 0 then
        wait = math.max(1, self.tick_every // ui_per_tick())
      else
        wait = math.max(1, ui_tick_hz() // 4)     -- a quarter of a second
      end
    end

    -- Another program may ask of it by name, however far off its tick is:
    -- a quarter of a second at most, and no later than the tick itself.
    local quarter = math.max(1, ui_tick_hz() // 4)

    if self.control and not self.poll_wait_ticks and wait > quarter then
      local left = (self.last_tick or 0) + self.tick_every - sys.ticks()

      wait = math.max(1, math.min(quarter, left // ui_per_tick() + 1))
    end

    -- Something to do on the next pass (`window:soon`): a tick's wait at
    -- most, so it is done promptly and still never inside a paint.
    if self.soon_list and #self.soon_list > 0 then wait = 1 end

    -- A notice showing is taken down on time, an eighth of a second late at most.
    if self.notice_until then wait = math.min(wait, math.max(1, ui_tick_hz() // 8)) end

    local reply = wmproto.poll(self.handle, wait)

    --
    -- The window manager went away, which is the ordinary end of an
    -- application here: Control-C stops the manager and everything it
    -- started stops with it.
    --
    -- Leaving by `return` was wrong and took a while to show itself. The
    -- registration in /Running outlived the process, so the *next* run of the
    -- same program registered as "gallery2" and anything written to
    -- /Running/gallery went to an endpoint whose process no longer existed.
    -- Nothing failed loudly; the name was simply taken by a ghost.
    --
    if not reply then break end

    -- Whoever is scripting this window, before its own events: a property
    -- write is somebody asking for something and an event is something
    -- that already happened.
    local changed = serve_properties(self) or self.served_change

    self.served_change = false

    --
    -- For a window that is also a server.
    --
    -- The terminal is one: it answers `write` for the programs it runs, and
    -- it has to do that every pass rather than on the tick, or a program
    -- that prints a screenful would deliver one line a second.
    --
    if self.on_frame and self:on_frame() then
      changed = true
    end

    for _, ev in ipairs(reply.events) do
      if ev.type == "close" then
        --
        -- The desktop asking, not telling. An application that gets this
        -- far has a second to leave; one that never reads its events is
        -- ended instead, which is the only thing that works on something
        -- that has stopped listening.
        --
        -- A window holding changes nobody saved asks first
        -- (`ask_before_closing`), and tells the desktop to hold its second
        -- while the person answers: `keep` takes the deadline back, so the
        -- sheet is not taken down by force halfway through being read. A
        -- window that has stopped listening never sends it, and is ended
        -- as before.
        --
        if self:try_close() then return end

        fs.send("/Running/wm", { type = "keep", window = self.handle })
        changed = true
      elseif ev.type == "media" then
        -- A keyboard's play, next, previous or stop, which the desktop
        -- sends to the window making sound (`wm.lua`, `media_key`).
        if self.on_media and self:on_media(ev.action) then changed = true end
      elseif ev.type == "open" then
        -- Launched again with `show`: this window goes to what was asked.
        if self:on_open(tostring(ev.args or "")) then changed = true end
      elseif ev.type == "clicks" then
        -- Preferences' double-click speed, for every double click here.
        set_double_click(ev.double_click_ms)
      elseif ev.type == "changed" then
        -- A folder this window watches changed (`watch_folder`).
        self:folder_changed(ev)
      elseif ev.type == "clipboard" then
        -- What the clipboard holds now (`docs/clipboard.md` C1), for Paste.
        self.clipboard = ev
      elseif ev.type == "theme" then
        --
        -- The desktop changed its appearance and every window is being told.
        --
        -- The palette table is *mutated*, never replaced: every widget
        -- above reads `theme.text` at the moment it draws, so changing the
        -- fields of the one table changes what the next repaint looks like
        -- across all of them. Swapping in a new table would leave every
        -- one of those references pointing at the old one, and the theme
        -- would change only for windows opened afterwards.
        --
        -- The application is told nothing and does nothing. That is the
        -- point: an application that had to know about themes would be an
        -- application that could get them wrong.
        --
        apply_look(ev)

        -- A look that takes the title bars off, or puts them back: the
        -- header makes room for the three or gives it back, and says
        -- where they are again.
        if ev.headed ~= nil and ev.headed ~= self.headed then
          self.headed = ev.headed
          self.lights_told = nil
        end

        -- A window that draws its own pixels draws its own text, so it
        -- needs the faces as well as the colours (`apply_look`). One that
        -- sends commands is unaffected: the compositor drew that text and
        -- has already changed.

        changed = true
      elseif ev.type == "resize" then
        --
        -- The window was resized - by the grip, or by whoever asked.
        --
        -- `view:resize` walks the tree applying follow modes, which is the
        -- whole of layout here and is why this is three lines rather than a
        -- relayout pass: a widget that said it follows the right edge moves
        -- with the right edge, and one that said nothing stays put.
        --
        -- The compositor has already thrown away the old surface and filled
        -- the new one, so this repaints unconditionally rather than only
        -- when something moved. There is nothing underneath to keep.
        --
        -- **And the window's own size with it.** This laid the tree out and
        -- left `self.w` and `self.h` as they were, so after a drag on the
        -- grip the window's own numbers were the ones it opened with - and
        -- `window.width` reads the root view instead, which is why nothing
        -- caught it. Found writing `window:resize`, where the same two
        -- fields are taken from the reply.
        --
        -- A band's window was told its height under the band already
        -- (`band_events`); a kit window's is the window's, its header in it.
        local whole = self.band and (ev.h + self.head_h) or ev.h

        self.w, self.h = ev.w, whole - (self.head_h or 0)

        -- A window that draws its own pixels gets a region the new size
        -- first, so what it draws next is drawn at it (6zz e).
        if self.region then self:take_size(ev.w, whole) end

        self.frame:resize(ev.w, self.band and self.h or whole)

        if self.on_resize then pcall(self.on_resize, self, self.w, self.h) end

        changed = true
      elseif ev.type == "moved" then
        --
        -- The window was moved - by a drag, or by whoever asked. Menus are
        -- windows placed on the *screen*, so anything that opens one needs
        -- this or it opens where the window used to be.
        --
        self.origin_x, self.origin_y = ev.x, ev.y
        self.x, self.y = ev.x, ev.y
      elseif ev.type == "menus_gone" then
        --
        -- Menus the window manager closed - a press outside them - which
        -- this window would otherwise go on believing were open.
        --
        self:menus_gone(ev.menus)

        changed = true
      elseif ev.type == "mouse" and ev.menu then
        -- Tagged with a menu handle by the window manager, so it belongs to
        -- the open menu rather than to any widget in this window.
        if self:menu_mouse(ev) then changed = true end
      elseif ev.type == "mouse" then
        if dispatch_mouse(self, ev) then changed = true end
      elseif ev.type == "wheel" then
        if dispatch_wheel(self, ev) then changed = true end
      elseif ev.type == "drop" then
        -- Something was let go over this window. The desktop found it; what
        -- was carried is a string this window and whoever sent it agree
        -- about, and the desktop never looked inside it.
        if dispatch_drop(self, ev) then changed = true end
      elseif ev.type == "dropped" then
        -- The other end of that, back at the source: what the destination
        -- did with what it was handed.
        if self.on_dropped then
          self.on_dropped(self, ev.ok, ev.count, ev.error)
          changed = true
        end
      elseif ev.type == "key" then
        -- One byte in, up to *two* codes out - see `ui.key_decoder`: an
        -- Escape that turned out not to start a sequence resolves both
        -- itself and the byte that disproved it.
        self.from_key = ev.keyed
        local a, b = decode_key(ev.code)

        -- An open menu has the keys first (`hig.md` 4.5).
        if a and #self.menus > 0 and self:menu_key(a) then
          changed, a = true, nil
        end
        if b and #self.menus > 0 and self:menu_key(b) then
          changed, b = true, nil
        end

        if a and self:key_in(a) then changed = true end
        if b and self:key_in(b) then changed = true end
      elseif EDITS[ev.type] then
        -- Select-all, copy, cut or paste asked for by name, as an
        -- automation does (`docs/automations.md`).
        self:edit_command(ev.type)
        changed = true
      elseif ev.type == "rawkey" and self:key_moved(ev) then
        changed = true
      elseif self.on_event then
        --
        -- **Anything else, handed to the application.**
        --
        -- Until this existed the chain above ended in silence: an event the
        -- kit did not recognise was dropped, so the window manager had no
        -- way to tell an application anything the kit had not been taught.
        --
        -- That is how the Windows key ended up wedging the desktop. With no
        -- way to *post* to the Deskbar, the compositor called it instead -
        -- and a synchronous call from the key path to a process that does
        -- not answer stops the whole machine reading the keyboard. `post`
        -- was always the right mechanism; there was just nowhere for it to
        -- land.
        --
        -- Returning true means it was handled and the window should redraw.
        --
        if self.on_event(self, ev) then changed = true end
      end
    end

    -- The batch has ended: an Escape the decoder still holds started no
    -- sequence, and is the key itself (`keys.lua`).
    do
      local held = decode_key(nil)

      -- An open menu has it first, as it has every other key: a lone
      -- Escape is resolved only here, and it is the key that closes one.
      if held and #self.menus > 0 and self:menu_key(held) then
        changed, held = true, nil
      end

      if held and self:key_in(held) then changed = true end
    end

    -- Control-W, taken by nothing: the window closes as its close box
    -- closes it, asking first when it holds changes.
    if self.close_asked then
      self.close_asked = nil
      if self:try_close() then return end
      changed = true
    end

    -- The notice's second and a half over (`window:notice`).
    if self.notice_until and sys.ticks() >= self.notice_until then
      self.notice_text, self.notice_until = nil, nil
      changed = true
    end

    -- What was asked to be done on this pass (`window:soon`), each once.
    if self.soon_list and #self.soon_list > 0 then
      local list = self.soon_list

      self.soon_list = {}

      for _, fn in ipairs(list) do fn() end

      changed = true
    end

    -- A replicant with a `tick` is something that changes on its own - a
    -- clock is the archetype - so the window repaints on a slow clock of its
    -- own rather than only when a key arrives.
    if self.ticking and #self.ticking > 0 then
      local now = sys.ticks()

      if now - (self.last_tick or 0) > self.tick_every then
        self.last_tick = now

        for _, r in ipairs(self.ticking) do r:tick() end

        changed = true
      end
    end

    -- **A window that asked to be drawn again**: `win.dirty = true`, which
    -- is how the tutorial and eighteen applications ask - from a timer, a
    -- property, a menu, a frame. Nothing read it until 20 November 2026:
    -- it worked only where something else on the same pass repainted, and
    -- the dock's lens left the dock empty for it (`testing.md` 18.939).
    if self.dirty then
      self.dirty = false
      changed = true
    end

    if changed then self:paint() end

    sys.yield()
  end

  -- However the loop ended. `close` tells the window manager and the
  -- registry, and both calls are harmless if the thing being told is
  -- already gone.
  self:close()
end


--
-- **A sentence in a small window, and OK** - what a program started from
-- the dock says when it cannot go on: "Doom needs doom1.wad in
-- /Home/Apps/Doom." A print reaches nobody there (`docs/uireview.md`,
-- item 8). Doom, Quake and the Super Nintendo each had this, line for
-- line, the day it was written. Without a desktop there is no window and
-- this returns at once; it returns when the window is closed.
--
function ui.notice(title, sentence)
  local W = 440
  local lines = ui.wrapped(sentence, W - 48, "text")
  local LH = gfx.height("text") + 4
  local H = 24 + #lines * LH + 64
  local win = ui.window{ title = title, w = W, h = H, centre = true }

  if not win then return end

  for i, line in ipairs(lines) do
    win:add(ui.label{ x = 24, y = 24 + (i - 1) * LH, text = line })
  end

  local ok = ui.button{ text = "OK", go = true }

  ok.x, ok.y = W - 24 - ok.w, H - 44
  ok.on_click = function() win:close() end
  win:add(ok)
  win:focus_on(ok)

  function win:on_key(c)
    if c == 27 or c == 10 or c == 13 then win:close() return true end
    return false
  end

  win:run()
end

return ui
