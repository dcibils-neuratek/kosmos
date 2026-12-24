-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The launcher as a grid: what is in it, where, and what a press or a key
-- does.
--
-- `roadmap.md`, a dock at the bottom, step 4 - drawn in `docs/dock.html`
-- and agreed by Diego on 3 October: above the dock's Kosmos button, a
-- panel with its search first, then every application A to Z in round
-- tiles - beside the sections' column since 7 October, five to a row. `launchpad` draws it when the Deskbar is a dock and
-- says where (the window manager's `dock`), and its list of names otherwise.
--
-- **Arithmetic here, pixels in `launchpad`**, as `dock.lua` and the
-- Deskbar divide it: which applications match, where each tile is, what a
-- press landed on and where the arrows go are answers `tools/
-- test_launchgrid.lua` checks on the Mac without booting anything.

local grid = {}

--
-- **The sections as a sidebar** (`docs/launcher.html`, agreed 7 October;
-- Diego: "the categories are good but they are small and hard to click",
-- "i want to convert the categories into menus (like a sidebar of items)
-- where i can browse with the mouse without needing to click down"). The
-- pills across the top became rows down a column at the left, each as tall
-- as a menu's row, and the grid moved beside it, five across in a panel
-- grown from 600 to 820 so the tiles keep their size.
--
grid.W        = 820     -- the panel, as the drawing has it
grid.H        = 600
grid.PAD      = 18      -- inside it, all round
grid.SEARCH_H = 50      -- the search pill
grid.SIDE_W   = 236     -- the sections' column, from the panel's left edge
grid.SIDE_TOP = 82      -- its first row, under the search
grid.ROW_H    = 46      -- a section's row: a menu's row, not a pill
grid.ROW_IN   = 10      -- a row's lit band, in from the column's edges
grid.SEP_H    = 13      -- the rule under All
grid.HEAD_Y   = 90      -- "3 of 53" while searching
grid.TOP      = 114     -- where the first row of tiles starts
grid.COLS     = 5
grid.CELL_H   = 96      -- a tile and its name under it
grid.TILE     = 52      -- the round tile
grid.ICON     = 38      -- the picture in it
grid.GAP      = 12      -- between the panel and the dock
grid.FOOT_H   = 56      -- the power row, across the panel's foot

--
-- **Every application, A to Z, each once.** The Deskbar's menu flattened -
-- its sections are how a person browses, and a grid with a search is how a
-- person finds - by name, ignoring case; a program filed twice (in
-- Applications and in a folder of one's own) is one tile, by its program.
--
--
-- **Not the launcher itself, nor the desktop and its bar**, which the menu
-- lists because it lists everything in `/Kosmos/Apps`: nobody starts the
-- thing they are starting from, or the desktop they are looking at.
--
grid.NOT_STARTED_HERE = { launchpad = true, desktop = true, deskbar = true }

local function program_name(program)
  return tostring(program or ""):match("([^/]+)%.lua$") or tostring(program or "")
end

-- What a tile says: the application's name for a person when it declares
-- one (`kosmos: name`, the menu's `title`), else the menu's name with its
-- first letter a capital, as the Deskbar titles a program (`about` is About).
function grid.title(item)
  if type(item) == "table" then
    if item.title and item.title ~= "" then return tostring(item.title) end

    item = item.name
  end

  local name = tostring(item or "")

  return name:sub(1, 1):upper() .. name:sub(2)
end

function grid.everything(items)
  local seen, out = {}, {}

  for _, item in ipairs(items or {}) do
    local key = tostring(item.program or "") .. "\0" .. tostring(item.args or "")

    if item.program and item.program ~= "" and not seen[key]
       and not grid.NOT_STARTED_HERE[program_name(item.program)] then
      seen[key] = true
      out[#out + 1] = item
    end
  end

  table.sort(out, function(a, b)
    local x, y = grid.title(a):lower(), grid.title(b):lower()

    if x ~= y then return x < y end

    return tostring(a.name) < tostring(b.name)
  end)

  return out
end

--
-- **The categories** (Diego, 3 October: "the app launcher needs a category
-- filter", "right now we have 53 apps all at once which makes find one
-- fairly hard"): All, then each of the menu's folders that holds an
-- application, in `order` - the menu's own, Diego's (`deskbarmenu.lua`'s
-- `SECTION_ORDER`) - its folders inside folded into it, so the pages in
-- Documentation are Development's. `item.section` is the folder at the top of the menu; a folder
-- `order` does not name comes after, as the items have it.
--
grid.ALL = "All"
grid.RECENT = "Recent"            -- under All, while it holds anything

function grid.categories(items, order, recent)
  local has, out, seen = {}, { grid.ALL }, {}

  if recent and #recent > 0 then out[#out + 1] = grid.RECENT end

  for _, item in ipairs(items or {}) do
    if item.section and item.section ~= "" then has[item.section] = true end
  end

  for _, s in ipairs(order or {}) do
    if has[s] and not seen[s] then
      seen[s] = true
      out[#out + 1] = s
    end
  end

  for _, item in ipairs(items or {}) do
    local s = item.section

    if s and has[s] and not seen[s] then
      seen[s] = true
      out[#out + 1] = s
    end
  end

  return out
end

--
-- **The sections' rows**: All first - and Recently used under it, when it
-- is there - and a rule under them, then the rest - each `{ name, y, h }`,
-- its `y` from the panel's top.
--
function grid.side_rows(cats)
  local out, y = {}, grid.SIDE_TOP
  local lead = (cats and cats[2] == grid.RECENT) and 2 or 1

  for i, name in ipairs(cats or {}) do
    out[#out + 1] = { name = name, y = y, h = grid.ROW_H }
    y = y + grid.ROW_H + 2

    if i == lead then y = y + grid.SEP_H end
  end

  return out
end

-- The section whose row a point in the panel is on, or nil.
function grid.side_hit(rows, x, y)
  if x < 0 or x >= grid.SIDE_W then return nil end

  for _, r in ipairs(rows or {}) do
    if y >= r.y and y < r.y + r.h then return r.name end
  end

  return nil
end

--
-- **A menu's pause** (the drawing's first question, agreed): a row is taken
-- at once when the pointer comes to it going up or down, and only after a
-- moment when it is heading right, across the rows between, for the grid -
-- the way a menu keeps the submenu you are going for open. "now" or "wait",
-- from where the pointer was to where it is.
--
grid.PAUSE_MS = 90

function grid.aim(from_x, from_y, x, y)
  if not from_x then return "now" end

  local dx, dy = x - from_x, y - from_y

  if dx > 0 and dx >= math.abs(dy) then return "wait" end

  return "now"
end

-- The applications of one section, or every one for All.
function grid.filter(items, category)
  local only = (category and category ~= grid.ALL) and category or nil
  local out = {}

  for _, item in ipairs(items or {}) do
    if not only or item.section == only then out[#out + 1] = item end
  end

  return out
end

--
-- **How well a name answers what was typed**: 0 when it starts with it, 1
-- when one of its words does, 2 when it is inside the name, 3 when one of
-- `words` starts with it - which is returned too - and nil when none does.
-- Case is ignored, and so are hyphens: `wifi` is Wi-Fi.
--
local function folded(s) return (tostring(s or ""):lower():gsub("%-", "")) end

function grid.rank(name, words, typed)
  local want, has = folded(typed), folded(name)
  local at = has:find(want, 1, true)

  if at == 1 then return 0 end

  while at do
    if has:sub(at - 1, at - 1):match("[%s%p]") then return 1 end

    at = has:find(want, at + 1, true)
  end

  if has:find(want, 1, true) then return 2 end

  for word in tostring(words or ""):gmatch("%S+") do
    if folded(word):sub(1, #want) == want then return 3, word end
  end

  return nil
end

--
-- **What a search shows** (`docs/search.html`, Q8): the applications, then
-- the places inside them, then the commands, each group by rank and as it
-- was listed within one. Returns the found, each `{ kind, item, rank,
-- word }`, and which of them is the best: the lowest rank, the first of
-- those.
--
function grid.search(apps, places, typed)
  local found, best = {}, nil

  local function add(kind, list)
    local from = {}

    for i, item in ipairs(list) do
      local rank, word = grid.rank(kind == "app" and grid.title(item) or item.name, item.words, typed)

      if rank then from[#from + 1] = { kind = kind, item = item, rank = rank, word = word, at = i } end
    end

    table.sort(from, function(a, b)
      if a.rank ~= b.rank then return a.rank < b.rank end

      return a.at < b.at
    end)

    for _, f in ipairs(from) do
      found[#found + 1] = f
      if not best or f.rank < found[best].rank then best = #found end
    end
  end

  local of = { place = {}, command = {} }

  for _, p in ipairs(places or {}) do table.insert(of[p.kind], p) end

  add("app", apps or {})
  add("place", of.place)
  add("command", of.command)

  return found, best
end

--
-- **Where each of them is**, across the whole panel: a heading over each
-- group, the applications in tiles, the rest a row each. Sets `x, y, w, h`
-- on every found, from the top of the list, and returns the headings,
-- `{ text, y }`, and the height of it all.
--
grid.FOUND_TOP  = grid.PAD + grid.SEARCH_H + 10   -- under the search
grid.FOUND_COLS = 6
grid.FOUND_HEAD = 32
grid.FOUND_ROW  = 52
grid.HEADINGS   = { app = "Applications", place = "Settings", command = "Commands" }

function grid.lay_found(found, w)
  local heads, y, kind, col = {}, 0, nil, 0
  local left = grid.PAD - 4
  local wide = w - 2 * left
  local cell = wide // grid.FOUND_COLS

  for _, f in ipairs(found) do
    if f.kind ~= kind then
      if kind == "app" then y = y + grid.CELL_H end

      kind, col = f.kind, 0
      heads[#heads + 1] = { text = grid.HEADINGS[kind], y = y }
      y = y + grid.FOUND_HEAD
    end

    if kind == "app" then
      if col == grid.FOUND_COLS then
        col, y = 0, y + grid.CELL_H
      end

      f.x, f.y, f.w, f.h = left + col * cell, y, cell, grid.CELL_H
      col = col + 1
    else
      f.x, f.y, f.w, f.h = left, y, wide, grid.FOUND_ROW
      y = y + grid.FOUND_ROW
    end
  end

  if kind == "app" then y = y + grid.CELL_H end

  return heads, y
end

-- Which of the found is at `x, y`, measured as `lay_found` does, or nil.
function grid.found_at(found, x, y)
  for i, f in ipairs(found) do
    if x >= f.x and x < f.x + f.w and y >= f.y and y < f.y + f.h then return i end
  end
end

-- Where an arrow goes from `sel`: along a row of tiles, or to the nearest
-- one in the next row down or up.
function grid.found_move(found, sel, key)
  local from = found[sel]

  if not from then return found[1] and 1 or nil end

  if key == "left" or key == "right" then
    local to = sel + (key == "right" and 1 or -1)

    return (found[to] and found[to].y == from.y) and to or sel
  end

  local down, best = key == "down", nil

  for i, f in ipairs(found) do
    if (down and f.y > from.y) or (not down and f.y < from.y) then
      local b = best and found[best]
      local nearer = b and math.abs(f.y - from.y) - math.abs(b.y - from.y)
      local across = b and math.abs(f.x - from.x) < math.abs(b.x - from.x)

      if not b or nearer < 0 or (nearer == 0 and across) then best = i end
    end
  end

  return best or sel
end

-- How wide a column is, and how many rows a panel `h` tall shows.
-- Where the grid starts across the panel: right of the sections' column.
grid.GX = grid.SIDE_W + grid.PAD

function grid.cell_w(w)
  return ((w or grid.W) - grid.GX - grid.PAD) // grid.COLS
end

function grid.rows_shown(h)
  return math.max(1, ((h or grid.H) - grid.FOOT_H - grid.TOP - grid.PAD // 2) // grid.CELL_H)
end

function grid.rows(n)
  return (n + grid.COLS - 1) // grid.COLS
end

--
-- Where tile `i` is - its cell's x, y, w, h in the panel - with `top` the
-- first row shown (0 for the top of the list). A tile above or below what
-- shows has a place all the same; the drawing leaves it out.
--
function grid.place(i, top, w)
  local row, col = (i - 1) // grid.COLS, (i - 1) % grid.COLS
  local cw = grid.cell_w(w)

  return grid.GX + col * cw, grid.TOP + (row - (top or 0)) * grid.CELL_H, cw, grid.CELL_H
end

-- The tile a press at `x, y` landed on, of `n`, or nil: the search, the
-- heading, the margins and the cells past the last are nothing to press.
function grid.hit(n, top, w, h, x, y)
  local cw = grid.cell_w(w)

  if x < grid.GX or x >= grid.GX + cw * grid.COLS then return nil end
  if y < grid.TOP or y >= grid.TOP + grid.rows_shown(h) * grid.CELL_H then return nil end

  local col = (x - grid.GX) // cw
  local row = (y - grid.TOP) // grid.CELL_H + (top or 0)
  local i = row * grid.COLS + col + 1

  return (i >= 1 and i <= n) and i or nil
end

--
-- **Where an arrow goes** from tile `sel` of `n`: across by one, down and
-- up by a row. Held at the ends rather than wrapping - the list is ordered,
-- and running off the bottom to reappear at the top moves away from what
-- was wanted (`launchpad`'s rule for its list). Down from a last row that
-- is short goes to the last tile.
--
function grid.move(sel, n, key)
  if n < 1 then return nil end

  sel = math.max(1, math.min(n, sel or 1))

  if key == "left" then
    return math.max(1, sel - 1)
  elseif key == "right" then
    return math.min(n, sel + 1)
  elseif key == "up" then
    return sel - grid.COLS >= 1 and sel - grid.COLS or sel
  elseif key == "down" then
    if sel + grid.COLS <= n then return sel + grid.COLS end

    return grid.rows(sel) < grid.rows(n) and n or sel
  end

  return sel
end

-- The first row to show so that tile `sel` is on screen, moved as little
-- as it can be from `top`.
function grid.keep_visible(sel, top, shown)
  local row = (sel - 1) // grid.COLS

  if row < top then return row end
  if row >= top + shown then return row - shown + 1 end

  return top
end

--
-- **The scrollbar's thumb** (Diego, 8 October: "the app launcher lacks a
-- scrollbar although it scrolls fine but it lacks the indicator"): along
-- the grid's right edge, as long as the grid's height is to the list's and
-- as far down as `top` is - its y from the grid's top and its length, or
-- nil when every row shows.
--
function grid.thumb(n, top, shown)
  local all = grid.rows(n)

  if all <= shown then return nil end

  local track = shown * grid.CELL_H
  local len = math.max(24, track * shown // all)
  local most = all - shown

  return (track - len) * math.min(top or 0, most) // most, len
end

-- The first row after scrolling `by` rows (the wheel's notches), held so
-- the last row is never above the bottom of the panel.
function grid.scroll(top, n, shown, by)
  local most = math.max(0, grid.rows(n) - shown)

  return math.max(0, math.min(most, (top or 0) + (by or 0)))
end

--
-- **What Recently used shows**: each entry the file holds (`recent.lua`),
-- newest first, as the launcher's own item for that program when the menu
-- has one - its name and its picture - and otherwise an item of its own,
-- named after its file, so something started from a Terminal or Tracker is
-- there too.
--
function grid.recent_items(apps, entries)
  local out = {}

  for _, e in ipairs(entries or {}) do
    local found

    -- Not the launcher, nor the desktop and its bar: never shown anywhere.
    if grid.NOT_STARTED_HERE[program_name(e.program)] then goto next end

    for _, item in ipairs(apps or {}) do
      if item.program == e.program and (item.args or "") == (e.args or "") then
        found = item
        break
      end
    end

    found = found or { name = program_name(e.program), program = e.program,
                       args = (e.args ~= "") and e.args or nil }
    out[#out + 1] = found

    ::next::
  end

  return out
end

--
-- **The power row** (`docs/launcher.html`, agreed 8 October; Diego: "the
-- new menu launcher needs a shutdown menu (possibly aligned to the bottom)"):
-- across the panel's foot, Restart and Shut Down at its right as KDE's are.
-- Each `{ name, text, x, y, w, h }` in the panel; the row itself starts at
-- `h - FOOT_H`.
--
grid.POWER = {
  { name = "restart",  text = "Restart",   w = 118 },
  { name = "shutdown", text = "Shut Down", w = 138 },
}

function grid.foot(w, h)
  local out, x = {}, (w or grid.W) - 12
  local y = (h or grid.H) - grid.FOOT_H + (grid.FOOT_H - 38) // 2

  for i = #grid.POWER, 1, -1 do
    local b = grid.POWER[i]

    x = x - b.w
    table.insert(out, 1, { name = b.name, text = b.text, x = x, y = y, w = b.w, h = 38 })
    x = x - 4
  end

  return out
end

-- The power button a point is on, or nil.
function grid.foot_hit(buttons, x, y)
  for _, b in ipairs(buttons or {}) do
    if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then return b.name end
  end

  return nil
end

--
-- **Where the panel goes**, given the Deskbar's anchor - the point above
-- the dock its bottom edge is centred on - and the screen: centred on it,
-- `GAP` above it, as tall as fits below the strip at the top, and on the
-- screen. Its x, y, w, h. `sections`, the number of rows in the sections'
-- column, makes it taller than `H` when they need it: nine sections, All
-- and Recently used are 650 pixels of column, and at 600 the last of them,
-- System, was under the power row (Diego, 1 December 2026).
--
function grid.height(sections)
  local last = grid.SIDE_TOP + (sections or 0) * (grid.ROW_H + 2) + grid.SEP_H

  return math.max(grid.H, last + grid.PAD // 2 + grid.FOOT_H)
end

--
-- **Beside a dock on a side** (`docs/dockposition.html`): `edge` "left" or
-- "right", the anchor the top of the dock's inner edge, and `sh` the
-- screen's height. The panel `GAP` out from the dock, its top level with
-- the dock's - the Kosmos button is at the top end - and no higher than
-- `GAP` under the strip, as tall as fits above the screen's foot. With no
-- `edge`, or "bottom", above the dock as it always was.
--
function grid.panel(ax, ay, sw, top_strip, sections, edge, sh)
  if edge == "left" or edge == "right" then
    local w = math.min(grid.W, (edge == "left" and (sw - ax) or ax) - 2 * grid.GAP)
    local y = math.max((top_strip or 0) + grid.GAP, ay)
    local h = math.min(grid.height(sections), (sh or (y + grid.H + grid.GAP)) - y - grid.GAP)
    local x = edge == "left" and (ax + grid.GAP) or (ax - grid.GAP - w)

    return x, y, w, h
  end

  local h = math.min(grid.height(sections), ay - grid.GAP - (top_strip or 0) - grid.GAP)
  local w = math.min(grid.W, sw - 2 * grid.GAP)
  local x = math.max(0, math.min(sw - w, ax - w // 2))

  return x, ay - grid.GAP - h, w, h
end

return grid
