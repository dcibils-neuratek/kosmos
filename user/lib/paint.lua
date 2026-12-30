-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Drawing commands onto a surface.
--
-- A kit widget draws as a list of commands - `fill`, `text`, `tint` and
-- the rest - which `ui.lua`'s drawing context makes, and the kit paints
-- them into the window's own region, in the application's process
-- (`ui.paint_ops`, `ui.paint_view`). These are those drawings, one function
-- a command.
--
-- **In a library since 27 September** (`roadmap.md` 6n, step 6): they were
-- a table inside `wm.lua`, which drew every window's commands then, and a
-- program that draws its own pixels could not draw a kit widget - so
-- Cafesa3D could not hold the IDE's editor in its Script panel. Every
-- window draws itself now (`docs/astra-display.md` D2), and the window
-- manager no longer loads this file.
--
-- `paint.new(picture, sized)` makes the table: `picture(name)` is a decoded
-- picture or nil, and `sized(role, px)` the face for a role at a size - each
-- process has its own of both. `paint.run(surface, ops, table)` draws a list.
--

local icon_at = use("/Kosmos/Libraries/pictures.lua").icon_at

local paint = {}

--
-- `always`: every piece of text through `sized`, not only one at a size of
-- its own - a window drawing itself at a scale, whose roles' faces are at
-- its points for laying out and whose text is drawn at the scale's pixels
-- (`docs/astra-display.md` D2c).
--
function paint.new(picture_named, sized, always)
  return {
    -- A history's columns, from its ring, by the Series Kit (`ui.history`, S1).
    series = function(s, o)
      if o.ring then o.ring:paint(s, o) end
    end,

    fill = function(s, o)
      s:fill(o.x or 0, o.y or 0, o.w or 0, o.h or 0, o.color or 0xff000000)
    end,

    -- A colour over what is there by its own alpha: the wash a sheet dims
    -- its window with (`ui.sheet`), `rows.c`'s in the lanes.
    wash = function(s, o)
      s:wash(o.x or 0, o.y or 0, o.w or 0, o.h or 0, o.color or 0x80000000)
    end,

    --
    -- **A rounded rectangle, filled or outlined**, for the controls a flat
    -- look draws (`ui.lua`, `gc:raised`). Blended at the arc, so a button
    -- sits on whatever is behind it without knowing what that is.
    --
    -- `r` is the radius and is clamped by the primitive to half the shorter
    -- side, so a control too small to round is simply square rather than
    -- being drawn wrong.
    --
    fill_round = function(s, o)
      s:fill_round(o.x or 0, o.y or 0, o.w or 0, o.h or 0,
                   o.color or 0xff000000, o.r or 0, o.cx, o.cy, o.cw, o.ch)
    end,

    frame_round = function(s, o)
      s:frame_round(o.x or 0, o.y or 0, o.w or 0, o.h or 0,
                    o.color or 0xff000000, o.r or 0, o.cx, o.cy, o.cw, o.ch)
    end,

    --
    -- **A triangle**, which is the one shape a rectangle cannot stand in for.
    --
    -- An application drawing through commands had `fill`, `text` and `image`,
    -- and `triangle` was a surface method - reachable only by a window that
    -- owns its own pixels. So Music's play arrow was a staircase of thin
    -- fills, visibly stepped at 18 pixels, while the primitive sat in `gfx.c`
    -- unreachable. Diego chose the command over generating seven pictures, and
    -- the restyle after Music wants the same shape for menus, sliders and
    -- disclosure arrows.
    --
    triangle = function(s, o)
      s:triangle(o.x1 or 0, o.y1 or 0, o.x2 or 0, o.y2 or 0,
                 o.x3 or 0, o.y3 or 0, o.color or 0xffffffff)
    end,

    -- A line through points (`ui.lua`, `gc:polyline`), checked here as
    -- the commands' other shapes are: numbers, and pairs of them.
    polyline = function(s, o)
      local xy = type(o.xy) == "table" and o.xy or {}

      for i = 1, #xy do
        if type(xy[i]) ~= "number" then return end
      end

      if #xy >= 4 and #xy % 2 == 0 then
        s:polyline(xy, tonumber(o.width) or 1, o.color or 0xffffffff)
      end
    end,

    -- A filled shape through points (`gc:polygon`), checked as `polyline`
    -- is: the Deskbar's slanted Kosmos plate under the Starlight look.
    polygon = function(s, o)
      local xy = type(o.xy) == "table" and o.xy or {}

      for i = 1, #xy do
        if type(xy[i]) ~= "number" then return end
      end

      if #xy >= 6 and #xy % 2 == 0 then
        s:polygon(xy, o.color or 0xffffffff)
      end
    end,

    text = function(s, o)
      -- `o.role` picks the face. Absent, `gfx` uses the interface font, which
      -- is what every application that does not care wants. `o.px` asks for
      -- that role's font at another size, which is resolved here rather than
      -- sent as a number: a face index means nothing in this process. And
      -- `o.variant` a weight or a slant of it - Text Editor's bold.
      s:text(o.x or 0, o.y or 0, tostring(o.s or ""),
             o.color or 0xffffffff, o.bg,
             (always or o.px or o.variant) and sized(o.role, o.px, o.variant) or o.role)
    end,

    --
    -- Removed, because it could only ever have failed.
    --
    -- This called `s:blend(x, y, w, h, colour)` as though it were an alpha
    -- fill. `l_blend` in `gfx.c` is not one: it is a surface-to-surface alpha
    -- *blit* and wants a surface at argument two, so this passed a number
    -- where a userdata was checked for and raised every time.
    --
    -- It never raised, because nothing could reach it: `ui.lua`'s graphics
    -- context has no `blend` verb, so no application has ever sent the op.
    -- Dead and wrong at the same time, which is the pair that survives
    -- longest - neither the compiler nor the tests have anything to say about
    -- code nobody calls.
    --
    -- An alpha fill is genuinely wanted for a dimmed control or a wash behind
    -- a menu, and when it arrives it is new C in `gfx.c` plus a verb in the
    -- kit, not this line.
    --
    blend = function(s, o)
      local _ = s, o
    end,

    --
    -- A picture, named rather than carried.
    --
    -- Every other command carries what it draws. This one cannot: a decoded
    -- image is megabytes and a message is two kilobytes, so a surface can no
    -- more travel in one than a window's contents can.
    --
    -- So the application sends a *name* and this process loads it. That is
    -- not a workaround, it is the same rule as everywhere else here - the
    -- compositor owns the pixels, which is why a hung application still has a
    -- window - applied to pictures. An application says what it wants drawn;
    -- it never holds what is drawn.
    --
    -- Decoded once, on first use, and kept. A photograph is four megabytes
    -- and several hundred milliseconds of inflate; doing that per frame would
    -- be a slideshow.
    --
    image = function(s, o)
      local picture = picture_named(tostring(o.asset))

      if not picture then return end

      --
      -- `alpha` picks the compositing rule, and a picture needs both.
      --
      -- A photograph is opaque and wants `blit`, which is a `memcpy` a row at
      -- a time. An icon is not: these are RGBA and the corners outside the
      -- shape are transparent, so copying them would paint a grey square
      -- around every file - and worse, would paint over the selection colour
      -- underneath it.
      --
      -- `blend` is source-over with the source's own alpha, in C, and it is
      -- perhaps three times the work per pixel. Choosing per command rather
      -- than always blending is the difference between the two cases costing
      -- what they need and a full-screen photograph paying an icon's price.
      --
      --
      -- **And `dw`/`dh` mean draw it at that size**, which is what `stretch`
      -- is for. Without them this is a crop: the command says which part of
      -- the picture, and that part lands pixel for pixel. A cover inside an
      -- MP3 is five hundred pixels and Music draws it at 78 and at 44, so a
      -- crop would show the corner of a sleeve twice.
      --
      -- The primitive arrived first and nothing could reach it: an
      -- application draws through commands, and no command carried a size.
      --
      -- `smooth` averages what each pixel covers rather than taking the
      -- nearest (`gfx.c`'s `stretch`): an icon drawn smaller than it is, where
      -- nearest neighbour drops whole rows of its outline.
      --
      local dw = tonumber(o.dw) or 0
      local dh = tonumber(o.dh) or 0

      --
      -- **`fade`, all of it at once**, 0 to 255 over the picture's own
      -- alpha: the Deskbar's button breathing while its program starts
      -- (`docs/launching.html`). Clamped here, because `blend` and `stretch`
      -- refuse anything outside the range with an error, and this is drawing
      -- a command another process sent.
      --
      local fade = math.tointeger(tonumber(o.fade) or 255) or 255

      fade = math.max(0, math.min(255, fade))

      if dw > 0 and dh > 0 then
        s:stretch(picture, o.sx or 0, o.sy or 0, o.w or 0, o.h or 0,
                  o.x or 0, o.y or 0, dw, dh, o.alpha and fade or nil,
                  o.smooth == true)
      elseif o.alpha then
        s:blend(picture, o.sx or 0, o.sy or 0, o.w or 0, o.h or 0,
                o.x or 0, o.y or 0, fade)
      else
        s:blit(picture, o.sx or 0, o.sy or 0, o.w or 0, o.h or 0,
               o.x or 0, o.y or 0)
      end
    end,

    --
    -- **A picture used as a mask**, painted in the command's colour: the
    -- mockups' line icons (`gc:line_icon`, `gfx.c`'s `tint`). The picture
    -- is white with its coverage as alpha, so the colour is the caller's and
    -- the look's rather than the file's.
    --
    -- A window's canvas alone (`window:canvas`): surfaces its application
    -- holds, and pixels it puts in itself, in their turn.
    blit = function(s, o) s:blit(o.from, o.sx, o.sy, o.w, o.h, o.x, o.y) end,

    stretch = function(s, o)
      if o.cx then
        s:stretch(o.from, o.sx, o.sy, o.sw, o.sh, o.x, o.y, o.w, o.h, o.alpha, o.smooth,
                  o.cx, o.cy, o.cw, o.ch)
      else
        s:stretch(o.from, o.sx, o.sy, o.sw, o.sh, o.x, o.y, o.w, o.h, o.alpha, o.smooth)
      end
    end,

    own = function(s, o) o.fn(s) end,

    tint = function(s, o)
      local picture = picture_named(tostring(o.asset))

      if not picture then return end

      s:tint(picture, 0, 0, o.w or 0, o.h or 0, o.x or 0, o.y or 0,
             o.color or 0xff000000)
    end,
  }
end

-- A list of commands into a surface, in order; one it does not know is
-- skipped, as the window manager always skipped it.
-- Points to pixels, to the nearest: the same sum as the window manager's
-- `scale.px`.
local function px(v, pct)
  return math.floor(v * pct / 100 + 0.5)
end

--
-- **A drawing command, in the screen's pixels at a scale** (`ui.md` 16.18).
-- A rectangle by its two edges, so neighbours still meet at a step that is
-- not whole; text at its place, since its face is already loaded at the
-- scale (`apply_fonts`, `sized`); a triangle's corners, which `gfx` takes
-- as doubles; an icon drawn again at the scaled size; and any other picture
-- averaged to it.
--
function paint.scale(o, pct)
  local kind = o.op

  if kind == "fill" or kind == "wash" or kind == "fill_round" or kind == "frame_round" then
    local x, y = tonumber(o.x) or 0, tonumber(o.y) or 0
    local w, h = tonumber(o.w) or 0, tonumber(o.h) or 0
    local x0, y0 = px(x, pct), px(y, pct)

    o.x, o.y = x0, y0
    o.w, o.h = px(x + w, pct) - x0, px(y + h, pct) - y0

    -- A line has one thickness wherever it lands.
    if kind == "fill" and w == 1 then
      local thick = px(1, pct)

      if o.far_x then o.x = x0 + o.w - thick end
      o.w = thick
    end

    if kind == "fill" and h == 1 then
      local thick = px(1, pct)

      if o.far_y then o.y = y0 + o.h - thick end
      o.h = thick
    end

    -- The radius is a length like any other, so a control at 150 per cent
    -- is rounded a half more rather than keeping the pixels of a smaller
    -- screen.
    if o.r then o.r = px(o.r, pct) end

    -- And a rounded shape's clip, by its two edges as the shape is.
    if o.cx then
      local cx, cy = tonumber(o.cx) or 0, tonumber(o.cy) or 0
      local cw, ch = tonumber(o.cw) or 0, tonumber(o.ch) or 0
      local cx0, cy0 = px(cx, pct), px(cy, pct)

      o.cx, o.cy = cx0, cy0
      o.cw, o.ch = px(cx + cw, pct) - cx0, px(cy + ch, pct) - cy0
    end
  elseif kind == "blit" then
    -- The surface is in the screen's pixels already, so the part of it that
    -- shows starts as far in as its corner is from the surface's.
    local x, y, w, h = o.x, o.y, o.w, o.h

    o.x, o.y = px(x, pct), px(y, pct)
    o.sx, o.sy = o.x - px(x - o.sx, pct), o.y - px(y - o.sy, pct)
    o.w, o.h = px(x + w, pct) - o.x, px(y + h, pct) - o.y
  elseif kind == "stretch" then
    local x, y, w, h = o.x, o.y, o.w, o.h

    o.x, o.y = px(x, pct), px(y, pct)
    o.w, o.h = px(x + w, pct) - o.x, px(y + h, pct) - o.y

    if o.cx then
      local cx, cy = o.cx, o.cy

      o.cx, o.cy = px(cx, pct), px(cy, pct)
      o.cw, o.ch = px(cx + o.cw, pct) - o.cx, px(cy + o.ch, pct) - o.cy
    end
  elseif kind == "series" then
    o.pct = pct
  elseif kind == "text" then
    o.x = px(tonumber(o.x) or 0, pct)
    o.y = px(tonumber(o.y) or 0, pct)
  elseif kind == "triangle" then
    for _, k in ipairs({ "x1", "y1", "x2", "y2", "x3", "y3" }) do
      o[k] = (tonumber(o[k]) or 0) * pct / 100
    end
  elseif kind == "polygon" then
    local xy = {}

    for i, v in ipairs(type(o.xy) == "table" and o.xy or {}) do xy[i] = (tonumber(v) or 0) * pct / 100 end

    o.xy = xy
  elseif kind == "polyline" then
    local xy = {}

    for i, v in ipairs(type(o.xy) == "table" and o.xy or {}) do xy[i] = (tonumber(v) or 0) * pct / 100 end

    o.xy = xy
    o.width = (tonumber(o.width) or 1) * pct / 100
  elseif kind == "tint" then
    local want = px(tonumber(o.w) or 0, pct)

    o.x, o.y = px(tonumber(o.x) or 0, pct), px(tonumber(o.y) or 0, pct)
    o.asset = icon_at(tostring(o.asset or ""), want) or o.asset
    o.w, o.h = want, want
  elseif kind == "image" then
    local x, y = tonumber(o.x) or 0, tonumber(o.y) or 0
    local dw, dh = tonumber(o.dw) or 0, tonumber(o.dh) or 0

    -- No size given is a crop drawn pixel for pixel: its size is the crop's.
    if dw <= 0 or dh <= 0 then
      dw, dh = tonumber(o.w) or 0, tonumber(o.h) or 0
    end

    local x0, y0 = px(x, pct), px(y, pct)
    local size = tostring(o.asset or ""):match("^icon:(%d+):")

    -- An icon, or the part of one that shows, has a pixel for each of the
    -- screen's: the part starts as far in as its corner is from the icon's.
    if size then
      local want = px(tonumber(size), pct)
      local sx, sy = tonumber(o.sx) or 0, tonumber(o.sy) or 0

      o.asset = icon_at(o.asset, want)
      o.x, o.y = x0, y0
      o.sx, o.sy = x0 - px(x - sx, pct), y0 - px(y - sy, pct)
      o.w = math.min(px(x + dw, pct) - x0, want - o.sx)
      o.h = math.min(px(y + dh, pct) - y0, want - o.sy)
      return
    end

    o.x, o.y = x0, y0
    o.dw, o.dh = px(x + dw, pct) - x0, px(y + dh, pct) - y0
    o.smooth = true
  end
end

function paint.run(surface, ops, table_)
  for _, o in ipairs(ops or {}) do
    local fn = table_[o.op]

    if fn then fn(surface, o) end
  end
end

return paint
