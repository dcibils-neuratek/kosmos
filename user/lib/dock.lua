-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Deskbar as a dock: what is in it, where, and what a press hit.
--
-- `roadmap.md`, a dock at the bottom - Diego, 3 October 2026: "an
-- appearance setting to place the taskbar on the bottom center and
-- replicate as mich as possible the design language of googlebook", drawn
-- in `docs/dock.html` and agreed: "everything else is just perfect!". The
-- same Deskbar - the Kosmos button, what is running, what is pinned - laid
-- out as Googlebook's dock rather than BeOS's bar.
--
-- **Arithmetic here, pixels in the Deskbar.** Which cells there are and
-- where each one is are questions with answers that can be checked on the
-- Mac (`tools/test_dock.lua`) without booting anything; what each looks like
-- is drawn by the Deskbar with the kit's commands, as the bar is.
--
-- **A cell an application, not a window**, as Googlebook's dock and every
-- dock since NeXT's: an application's picture once, however many windows
-- it has open, with a mark under it while it runs. What is pinned is there
-- whether or not it runs, in the order it was pinned; what runs and is not
-- pinned comes after a separator, in the order it started.

local dock = {}

dock.H        = 60      -- the dock's height, at its Medium size (below); 64 until 7 October
dock.STRIP_H  = 32      -- the strip across the top, which holds the time
dock.ICON     = 36      -- an application's picture
dock.CELL     = 50      -- the square a picture is pressed in
dock.GAP      = 4       -- between cells
dock.PAD      = 10      -- at each end of the dock
dock.SEP      = 13      -- a separator's room
dock.KOSMOS_H = 42      -- the Kosmos button, a pill
dock.KOSMOS_IN = 16     -- inside it, either side
dock.MARK     = 22      -- the Kosmos button's picture
dock.RADIUS   = 18      -- the dock's own corners: `theme.radius.float`

--
-- **What is pinned, until somebody pins something else**: the drawing's
-- eight (`docs/dock.html`), by the name `launch` takes. A person's own list
-- is `/Home/Preferences/dock`, `{ pins = { ... } }`, read in its place.
--
--
-- **The dock's size, a setting** (Diego, 7 October: "can you make the dock 4
-- points shorter in height", then "can we add a preferences setting for
-- it?", "so we can resize as needed"): Appearance's `dock_size`, each size
-- its height and what is in it, scaled together. Medium is the 60 he asked
-- for; 64 was the drawing's.
--
--
-- **Its corners are the same at every size and in every look** (Diego, 8
-- October: "rounded corners should always stay the same regardless of the
-- color theme, use the dark one as the default"): 18, `theme.radius.float`,
-- what floats over the desktop, as `docs/dock.html` draws it. This said
-- "a window's (`theme.CORNER`)", which was true for one morning on 8
-- October while the corner was 18; it went back to 10 that afternoon.
--
--
-- Each size says its gap and its ends as well, though they are the same at
-- every size, so taking one after the one bar's (`dock.one_bar`) puts all
-- of them back.
--
dock.SIZES = {
  small  = { H = 52, ICON = 30, CELL = 42, KOSMOS_H = 36, MARK = 20, RADIUS = 18, GAP = 4, PAD = 10 },
  medium = { H = 60, ICON = 36, CELL = 50, KOSMOS_H = 42, MARK = 22, RADIUS = 18, GAP = 4, PAD = 10 },
  large  = { H = 72, ICON = 44, CELL = 60, KOSMOS_H = 50, MARK = 26, RADIUS = 18, GAP = 4, PAD = 10 },
  larger = { H = 84, ICON = 52, CELL = 70, KOSMOS_H = 58, MARK = 30, RADIUS = 18, GAP = 4, PAD = 10 },
}

--
-- **The one bar** (Diego, 6 December 2026: "if i wanted just 1 dock and no
-- status bar, how would that look if we integrate all docks icons and
-- launchers with status bar icons and dattime like windows does?", then
-- "all as recommended, and build the one bar too"; the last section of
-- `docs/dockposition.html`): the dock and the strip's tray in one window
-- the whole length of an edge, and no strip at the top. Its own size, as
-- drawn, and not one of Appearance's: 52 tall along the foot, 76 wide
-- down a side, a cell 40 square every 46, a picture 32 across, the Kosmos
-- button a round 40 with the rocket and no word, 8 in from the end. Not in
-- `SIZES`, so Appearance's Size cannot choose it.
--
dock.ONE = { H = 52, SIDE = 76, ICON = 32, CELL = 40, GAP = 6, PAD = 8,
             KOSMOS_H = 40, MARK = 22, RADIUS = 18 }

function dock.one_bar()
  for k, v in pairs(dock.ONE) do dock[k] = v end

  return dock
end

-- The sizes taken for this process's dock, by name; Medium for any other.
function dock.sized(name)
  local s = dock.SIZES[tostring(name or "")] or dock.SIZES.medium

  for k, v in pairs(s) do dock[k] = v end

  return dock
end

dock.PINS = { "tracker", "jetski", "terminal", "music", "groove",
              "cafesa3d", "ide", "shortcuts", "preferences" }

-- An application's name from the program the window manager reports:
-- `/Kosmos/Apps/groove.lua` is `groove`, and so is `groove`.
function dock.name(program)
  if type(program) ~= "string" or program == "" then return nil end

  return (program:match("([^/]+)%.lua$") or program:match("([^/]+)$")):lower()
end

--
-- The cells, left to right: the Kosmos button, the pinned applications, a
-- separator, and what runs that is not pinned. `running` is the Deskbar's
-- list - each `{ handle, title, icon, program, focused, hidden, starting,
-- installing }`
-- - and `icon_of(name)` a pinned application's picture when none of its
-- windows is open to say.
--
function dock.items(pins, running, icon_of)
  local by, order = {}, {}
  local pinned_name = {}

  for _, name in ipairs(pins or {}) do pinned_name[name] = true end

  for _, row in ipairs(running or {}) do
    local name = dock.name(row.program)

    if name then
      if not by[name] then
        by[name] = {}
        order[#order + 1] = name
      end

      local list = by[name]

      list[#list + 1] = row
    end
  end

  local function cell(name)
    local rows = by[name] or {}
    local front, icon, title, starting, installing = false, nil, nil, false, nil

    for _, row in ipairs(rows) do
      if row.focused and not row.hidden then front = true end
      if row.starting then starting = true end
      -- Being brought from the package server first, this far (P6).
      if row.installing then installing = row.installing end
      icon = icon or row.icon
      title = title or row.title
    end

    return { kind = "app", name = name, windows = rows,
             running = #rows > 0 and not (starting and #rows == 1 and rows[1].starting),
             starting = starting, installing = installing,
             front = front, pinned = pinned_name[name] or nil,
             icon = icon or (icon_of and icon_of(name)) or "app",
             title = title or name }
  end

  local items, pinned = { { kind = "kosmos" } }, {}

  for _, name in ipairs(pins or {}) do
    if not pinned[name] then
      pinned[name] = true
      items[#items + 1] = cell(name)
    end
  end

  local rest = {}

  for _, name in ipairs(order) do
    if not pinned[name] then rest[#rest + 1] = cell(name) end
  end

  if #rest > 0 then
    items[#items + 1] = { kind = "separator" }

    for _, c in ipairs(rest) do items[#items + 1] = c end
  end

  return items
end

--
-- Where each cell goes, given how wide "Kosmos" is in the face in force:
-- each item's `x` and `w` set, and the dock's whole width returned.
--
-- **Along the dock, whichever way it runs.** `x` and `w` are a place and a
-- length along the row: across the screen for a dock at the bottom, and
-- down it for one standing upright on a side (`dock.EDGES`, below). Upright
-- (`upright` true) the Kosmos button is a square cell with the rocket and
-- no word, since a column as narrow as the dock has no room for "Kosmos".
--
function dock.layout(items, kosmos_text_w, upright)
  local x = dock.PAD

  for i, item in ipairs(items) do
    if i > 1 then x = x + dock.GAP end

    if item.kind == "kosmos" and upright then
      item.w = dock.CELL
    elseif item.kind == "kosmos" then
      item.w = dock.KOSMOS_IN * 2 + dock.MARK + 8 + (kosmos_text_w or 0)
    elseif item.kind == "separator" then
      item.w = dock.SEP
    else
      item.w = dock.CELL
    end

    item.x = x
    x = x + item.w
  end

  return x + dock.PAD
end

--
-- **Which edge of the screen the dock is on, and how it lines up** (Diego,
-- 6 December 2026: "i want to be able to select wether the dock is centered
-- like now or alighed to the left of the screen like windows does", "this is
-- only when dock is un full width mode", and "like macos, we could have the
-- dock position on to the side of the screen?"). Appearance's `dock_edge`
-- and `dock_align`, `docs/dockposition.html`.
--
--   dock_edge    "bottom", "left" or "right": along the foot, or standing
--                upright down that side, the Kosmos button at the top;
--   dock_align   "centre" or "start": the cells in the middle of a dock the
--                whole width (or height), or from its start - the left end
--                at the bottom, the top on a side. A floating dock is as
--                long as its cells and so always centred; this says nothing
--                to it.
--
dock.EDGES = { bottom = true, left = true, right = true }
dock.ALIGNS = { centre = true, start = true }

function dock.edge(v)
  v = tostring(v or "")

  return dock.EDGES[v] and v or "bottom"
end

function dock.align(v)
  v = tostring(v or "")

  return dock.ALIGNS[v] and v or "centre"
end

-- A point in the dock's window, as a place along the row: `x` at the
-- bottom, `y` on a side.
function dock.along(edge, x, y)
  return edge == "bottom" and x or y
end

--
-- **How far a point is into the dock from its inner edge**: the `y` a dock
-- at the bottom hears - negative above it, its height at the screen's edge
-- - worked out for a dock on a side too, so what `dock.drop` says about an
-- icon dragged off the dock is the same on every edge. `w` and `h` the
-- dock's window.
--
function dock.away(edge, x, y, w, h)
  if edge == "left" then return w - x end
  if edge == "right" then return x end

  return y
end

-- Where the row starts along the dock: from its start when it is the whole
-- length and lined up there, else centred in it. `length` the dock's own
-- along the row, `used` what `dock.layout` returned; a floating dock is as
-- long as `used`, so either way it is 0.
function dock.offset(align, length, used, floating)
  if floating or align == "start" then return 0 end

  return (length - used) // 2
end

--
-- **The one bar's tray** (`docs/dockposition.html`, *One bar and no
-- strip*): the strip's indicators and the clock at the far end of the bar,
-- the time over the date. Where each goes, in the bar's own coordinates -
-- `bw` by `bh` - for `edge`:
--
--   bottom   along the foot: the clock 10 in from the right end, 8 either
--            side of its words; the indicators 12 before it, in a row, 10
--            between each and 8 either end - `widths` each one's own, an
--            icon and any words beside it, left to right;
--   left,    upright: the clock 10 above the foot, centred across; the
--   right    indicators 8 above it in two columns of `icon` each, 10
--            between the columns and 9 between the rows, left to right and
--            down - `widths` is read only for how many.
--
-- `clock_w` is the wider of the clock's two lines and `line` a line's
-- height; `icon` an indicator's side. A box is `{ x, y, w, h }`. Returned:
-- `pieces`, a box each in the order given; `icons`, the box round them all
-- (nil with none); `clock`; and `start`, how far along the bar the tray
-- begins - the room the cells have is the bar's length less what is past
-- it (`dock.tray_room`).
--
dock.TRAY = { END = 10, GAP = 12, BETWEEN = 10, IN_X = 8, IN_Y = 6,
              CLOCK_X = 8, CLOCK_Y = 4, ROW = 9, UP_GAP = 8 }

function dock.tray(edge, bw, bh, widths, clock_w, line, icon)
  local T = dock.TRAY
  local n = #widths
  local out = { pieces = {} }
  local cw, ch = clock_w + 2 * T.CLOCK_X, 2 * line + 2 * T.CLOCK_Y

  if edge ~= "left" and edge ~= "right" then
    local cx = bw - T.END - cw

    out.clock = { x = cx, y = (bh - ch) // 2, w = cw, h = ch }
    out.start = cx

    if n == 0 then return out end

    local total = 2 * T.IN_X + T.BETWEEN * (n - 1)

    for _, w in ipairs(widths) do total = total + w end

    local ix, ih = cx - T.GAP - total, icon + 2 * T.IN_Y
    local x = ix + T.IN_X

    out.icons = { x = ix, y = (bh - ih) // 2, w = total, h = ih }

    for i, w in ipairs(widths) do
      out.pieces[i] = { x = x, y = (bh - icon) // 2, w = w, h = icon }
      x = x + w + T.BETWEEN
    end

    out.start = ix
    return out
  end

  cw = math.min(cw, bw)

  local cy = bh - T.END - ch

  out.clock = { x = (bw - cw) // 2, y = cy, w = cw, h = ch }
  out.start = cy

  if n == 0 then return out end

  local rows = (n + 1) // 2
  local iw = 2 * icon + T.BETWEEN + 2 * T.IN_X
  local ih = rows * icon + (rows - 1) * T.ROW + 2 * T.IN_Y
  local ix, iy = (bw - iw) // 2, cy - T.UP_GAP - ih

  out.icons = { x = ix, y = iy, w = iw, h = ih }

  for i = 1, n do
    local col, row = (i - 1) % 2, (i - 1) // 2

    out.pieces[i] = { x = ix + T.IN_X + col * (icon + T.BETWEEN),
                      y = iy + T.IN_Y + row * (icon + T.ROW), w = icon, h = icon }
  end

  out.start = iy
  return out
end

-- The length along the bar its cells may use: up to where the tray begins,
-- less the tray's own gap - so a row centred is centred in the room the
-- tray leaves, as the drawing has it.
function dock.tray_room(t)
  return math.max(0, t.start - dock.TRAY.GAP)
end

--
-- What a press at `x, y` in the bar hit in its tray: "clock", the number
-- of the indicator - half the gap between two counts as either's - or nil.
--
function dock.tray_hit(t, x, y)
  local function inside(b, pad)
    return b and x >= b.x - pad and x < b.x + b.w + pad and y >= b.y - pad and y < b.y + b.h + pad
  end

  if inside(t.clock, 0) then return "clock" end
  if not inside(t.icons, 0) then return nil end

  local half = dock.TRAY.BETWEEN // 2

  for i, p in ipairs(t.pieces) do
    if inside(p, half) then return i end
  end

  return nil
end

--
-- **Where what the tray opens is anchored**, on the screen: quick settings
-- and the notifications open from the bar's edge, as the launcher grid
-- does from the dock's (`docs/dockposition.html`, *What a click does*).
-- Along the foot, above the bar, its right edge 12 in from the bar's end;
-- on the left edge, beside it to the right, its foot 12 above the bar's;
-- on the right, beside it to the left. `x, y, w, h` the bar's window.
--
-- The point a popup's foot sits on, and the side it grows from - its
-- left edge on the left, its right edge otherwise (`dock.popup_at`).
--
function dock.tray_anchor(edge, x, y, w, h)
  if edge == "left" then return x + w + 8, y + h - 12 end
  if edge == "right" then return x - 8, y + h - 12 end

  return x + w - 12, y - 8
end

-- A popup `w` by `h` put on that anchor, and kept on a screen `sw` by `sh`.
function dock.popup_at(edge, ax, ay, w, h, sw, sh)
  local x = (edge == "left") and ax or (ax - w)
  local y = ay - h

  if sw then x = math.max(0, math.min(x, sw - w)) end
  if sh then y = math.max(0, math.min(y, sh - h)) end

  return x, y
end

--
-- The anchor as words, for a program's command line and the Deskbar's
-- `tray` - "--from bottom,1708,1380" - and read back: the edge and the
-- point, or nil from anything else, an empty `tray` among them.
--
function dock.from_words(edge, x, y)
  return ("--from %s,%d,%d"):format(edge, x, y)
end

function dock.read_from(text)
  local edge, x, y = tostring(text or ""):match("%-%-from%s+(%a+),(%-?%d+),(%-?%d+)")

  if not (edge and dock.EDGES[edge]) then return nil end

  return edge, tonumber(x), tonumber(y)
end

-- The cell a press at `x` landed in, or nil: between cells, the ends and a
-- separator are nothing to press.
function dock.hit(items, x)
  for _, item in ipairs(items) do
    if item.kind ~= "separator" and item.x and x >= item.x and x < item.x + item.w then
      return item
    end
  end

  return nil
end

--
-- **Magnified under the pointer** (Diego, 8 November 2026: "a setting in
-- preferences that allow to magnify between off and large (a slider)
-- icons upon hoverig them"; made a priority on 17 November: "i want to see
-- it working"). The cells as they are drawn with the pointer at `px`, in
-- the same coordinates as `items`: each application's cell and picture
-- grown by up to `peak` times - the most under the pointer, less with
-- distance, nothing past `dock.REACH` cells away, along half a cosine so
-- the growth has no corner in it. The Kosmos button and a separator keep
-- their size.
--
-- **The cell under the pointer stays under it.** The row grows outward
-- from the pointer: the point of the row under `px` is where it was, so an
-- icon does not slide away from the pointer that is over it - the shift
-- that keeps it there is worked out from where `px` falls, in a cell or
-- between two, and is the same function either side of every edge, which
-- is what keeps the row from jumping as the pointer crosses one.
--
-- A new list, each entry the cell's own fields with `x`, `w` and `size` -
-- the picture's side - of its own; `items` is not changed.
--
dock.REACH = 2.5

function dock.magnify(items, px, peak)
  local reach = dock.REACH * (dock.CELL + dock.GAP)
  local out, x = {}, nil

  for i, it in ipairs(items) do
    local s = 1

    if it.kind == "app" and peak > 1 then
      local d = math.abs(it.x + it.w / 2 - px)

      if d < reach then s = 1 + (peak - 1) * (math.cos(math.pi * d / reach) + 1) / 2 end
    end

    x = x and (x + (it.x - (items[i - 1].x + items[i - 1].w))) or it.x

    local w = (it.kind == "app") and math.floor(it.w * s + 0.5) or it.w
    local cell = setmetatable({ x = x, w = w, orig = it,
                                size = (it.kind == "app") and math.floor(dock.ICON * s + 0.5) or nil },
                              { __index = it })

    out[i] = cell
    x = x + w
  end

  -- Where `px` lands in the grown row, and the shift that puts it back.
  local at = nil

  for i, it in ipairs(items) do
    if px < it.x then
      at = out[i].x - (it.x - px)
      break
    elseif px < it.x + it.w then
      at = out[i].x + (px - it.x) * out[i].w / it.w
      break
    end
  end

  if not at and #items > 0 then
    local last, grown = items[#items], out[#items]

    at = grown.x + grown.w + (px - (last.x + last.w))
  end

  local shift = math.floor(px - (at or px) + 0.5)

  for _, c in ipairs(out) do rawset(c, "x", c.x + shift) end

  return out
end

--
-- **What a press on an application does**, as a word for the window
-- manager and the window it is about - the Deskbar's own rule, a cell
-- rather than a button:
--
--   not running        `launch` it;
--   in front           `minimise` it - a second press puts it away, as a
--                      bar's button does;
--   running behind     `raise` the window of it nearest the front, or bring
--                      back one that was put away.
--
-- An application with several windows raises the first that is showing,
-- else the first.
--
function dock.action(item)
  if not item or item.kind ~= "app" then return nil end

  if item.starting and not item.running then return "wait" end

  if not item.running then return "launch", item.name end

  if item.front then
    for _, row in ipairs(item.windows) do
      if row.focused and not row.hidden then return "minimise", row.handle end
    end
  end

  for _, row in ipairs(item.windows) do
    if not row.hidden and not row.starting then return "raise", row.handle end
  end

  for _, row in ipairs(item.windows) do
    if not row.starting then return "raise", row.handle end
  end

  return "wait"
end

--------------------------------------------------------------------------
-- **Arranged by hand** (Diego, 3 October 2026: "we need a way to move apps
-- around the dock to reorder them as the user wants. also how do i add or
-- remove apps from the dock?"): an icon dragged along the dock lands where
-- it is let go, dragged up off it is taken out, and a running one kept is
-- pinned. These are the lists; the Deskbar writes them to
-- `/Home/Preferences/dock`.
--------------------------------------------------------------------------

-- How far above the dock an icon has to be let go to be taken out of it.
dock.REMOVE_ABOVE = 40

-- `pins` with `name` at `at` (1 the first; nil, the end) - moved there if
-- it was elsewhere in it. A new table; `pins` is not changed.
function dock.pin(pins, name, at)
  local out = {}

  for _, n in ipairs(pins or {}) do
    if n ~= name then out[#out + 1] = n end
  end

  at = math.max(1, math.min(#out + 1, at or #out + 1))
  table.insert(out, at, name)

  return out
end

-- `pins` without `name`. A new table.
function dock.unpin(pins, name)
  local out = {}

  for _, n in ipairs(pins or {}) do
    if n ~= name then out[#out + 1] = n end
  end

  return out
end

--
-- **Where a dragged icon would land**, let go at `x` in the dock: its place
-- among the pins - one more than the number of pinned cells, other than
-- itself, whose middle is left of `x` - or nil when `x` is past the last of
-- them, in the part after the separator, which is what runs unpinned.
-- `items` laid out (`dock.layout`); `name` the icon being dragged.
--
function dock.drop_at(items, x, name)
  local before, last_right = 0, nil

  for _, it in ipairs(items) do
    if it.kind == "app" and it.pinned then
      last_right = it.x + it.w

      if it.name ~= name and it.x + it.w // 2 < x then before = before + 1 end
    end
  end

  if last_right and x > last_right + dock.SEP then return nil end

  return before + 1
end

--
-- **What letting go of a dragged icon does**, at `x, y` in the dock (`y`
-- negative above it): the new pins and a word for it -
--
--   "removed"   let go well above the dock, and it was pinned;
--   "moved"     a pinned one to another place among the pins;
--   "kept"      a running one dropped among the pins - pinned there;
--   "unpinned"  a pinned one dropped after the separator;
--
-- or the pins as they were and nil, for a drop that changes nothing.
--
function dock.drop(pins, items, name, x, y)
  local was = false

  for _, n in ipairs(pins or {}) do
    if n == name then was = true end
  end

  if y < -dock.REMOVE_ABOVE then
    if was then return dock.unpin(pins, name), "removed" end

    return pins, nil
  end

  local at = dock.drop_at(items, x, name)

  if at then
    local out = dock.pin(pins, name, at)

    for i, n in ipairs(out) do
      if n ~= (pins or {})[i] then return out, was and "moved" or "kept" end
    end

    if #out ~= #(pins or {}) then return out, "kept" end

    return pins, nil
  end

  if was then return dock.unpin(pins, name), "unpinned" end

  return pins, nil
end

return dock
