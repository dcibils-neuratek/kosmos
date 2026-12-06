-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The dock's arithmetic, on the host (`user/lib/dock.lua`; `roadmap.md`, a
-- dock at the bottom): which cells there are for what is pinned and what
-- runs, where each one is, what a press hit, and what a press does.

package.path = "user/lib/?.lua;" .. package.path

local dock = dofile("user/lib/dock.lua")

local checks, fails = 0, 0

local function check(ok, what)
  if ok then
    checks = checks + 1
  else
    fails = fails + 1
    print("  " .. what)
  end
end

local function kinds(items)
  local out = {}

  for _, it in ipairs(items) do out[#out + 1] = it.kind == "app" and it.name or it.kind end

  return table.concat(out, ",")
end

-- 1. Names from programs.
check(dock.name("/Kosmos/Apps/groove.lua") == "groove", "a program's path is not its name")
check(dock.name("Groove") == "groove", "a name is not its own name, lowered")
check(dock.name("/Home/Apps/Doom/doom.lua") == "doom", "an installed application's name")
check(dock.name(nil) == nil and dock.name("") == nil, "nothing has a name")

-- 2. The cells: Kosmos, the pins in their order, a separator, what runs
-- unpinned in the order it started - an application once, whatever its
-- windows.
local running = {
  { handle = 4, title = "Terminal", icon = "terminal", program = "/Kosmos/Apps/terminal.lua" },
  { handle = 7, title = "Log", icon = "logview", program = "/Kosmos/Apps/logview.lua", focused = true },
  { handle = 9, title = "Terminal", icon = "terminal", program = "/Kosmos/Apps/terminal.lua", hidden = true },
  { handle = 11, title = "Monitor", icon = "sysmon", program = "/Kosmos/Apps/sysmon.lua" },
}
local asked = {}
local items = dock.items({ "tracker", "terminal", "groove" }, running,
                         function(name) asked[#asked + 1] = name return "Icon_" .. name end)

check(kinds(items) == "kosmos,tracker,terminal,groove,separator,logview,sysmon",
      "the cells were " .. kinds(items))
check(#items[3].windows == 2 and items[3].running, "Terminal's two windows were not one running cell")
check(not items[2].running and items[2].icon == "Icon_tracker",
      "a pinned application that is not running did not ask for its picture")
check(items[3].icon == "terminal", "a running application did not wear its windows' picture")
check(items[6].front and not items[3].front, "the focused window's application was not in front")

-- No separator with nothing unpinned running.
check(kinds(dock.items({ "terminal" }, { running[1] })) == "kosmos,terminal",
      "a separator with nothing after it")

-- A pin named twice is one cell.
check(kinds(dock.items({ "tracker", "tracker" }, {})) == "kosmos,tracker", "a pin twice was two cells")

-- 3. Where they go: the ends, the gaps, the Kosmos pill's width.
local width = dock.layout(items, 60)
local kosmos_w = dock.KOSMOS_IN * 2 + dock.MARK + 8 + 60

check(items[1].x == dock.PAD and items[1].w == kosmos_w, "the Kosmos button was not at the start, its width")
check(items[2].x == dock.PAD + kosmos_w + dock.GAP, "the first pin did not follow the Kosmos button")
check(items[5].w == dock.SEP, "a separator was not its own width")

local want = dock.PAD * 2 + kosmos_w + 5 * dock.CELL + dock.SEP + 6 * dock.GAP

check(width == want, ("the dock is %d wide, not %d"):format(width, want))

-- 4. What a press hit: a cell, and not an end, a gap or a separator.
check(dock.hit(items, items[3].x + 1) == items[3], "a press in Terminal's cell missed it")
check(dock.hit(items, 1) == nil, "a press on the dock's end hit something")
check(dock.hit(items, items[5].x + 2) == nil, "a press on the separator hit something")
check(dock.hit(items, items[2].x - 1) == nil, "a press in a gap hit something")

-- 5. What a press does.
local what, arg = dock.action(items[2])

check(what == "launch" and arg == "tracker", "a pin not running was not launched: " .. tostring(what))

what, arg = dock.action(items[6])
check(what == "minimise" and arg == 7, "the application in front was not put away: " .. tostring(what))

what, arg = dock.action(items[3])
check(what == "raise" and arg == 4, "an application behind did not raise its showing window: "
      .. tostring(what) .. " " .. tostring(arg))

local hidden = dock.items({}, { running[3] })[3]
what, arg = dock.action(hidden)
check(what == "raise" and arg == 9, "an application put away was not brought back")

local starting = dock.items({ "music" }, { { starting = true, program = "music", title = "Music" } })[2]
check(dock.action(starting) == "wait", "an application starting was asked for again")
check(dock.action(items[1]) == nil, "the Kosmos button is an application")

-- 6. Arranged by hand: pinning and unpinning, where a drop lands, what a
-- drop does.
local function list(t) return table.concat(t, ",") end
local pins = { "tracker", "terminal", "groove" }

check(list(dock.pin(pins, "music")) == "tracker,terminal,groove,music", "a pin did not go on the end")
check(list(dock.pin(pins, "music", 1)) == "music,tracker,terminal,groove", "a pin did not go first")
check(list(dock.pin(pins, "groove", 1)) == "groove,tracker,terminal", "a pin moved was not moved")
check(list(pins) == "tracker,terminal,groove", "pinning changed the list it was given")
check(list(dock.unpin(pins, "terminal")) == "tracker,groove", "unpinning did not take it out")
check(items[2].pinned and not items[6].pinned, "a cell did not say whether it is pinned")

-- items: kosmos, tracker, terminal, groove, separator, logview, sysmon
-- (laid out above, 60 wide words for Kosmos).
local tr, te, gr = items[2], items[3], items[4]

check(dock.drop_at(items, tr.x + 2, "groove") == 1, "a drop at the first pin's left half was not first")
check(dock.drop_at(items, te.x + te.w - 2, "tracker") == 2,
      "a drop past the middle of the second, dragging the first, was not second")
check(dock.drop_at(items, items[6].x + 10, "logview") == nil,
      "a drop among what runs unpinned landed among the pins")

local out, what = dock.drop(pins, items, "groove", tr.x + 2, 10)
check(what == "moved" and list(out) == "groove,tracker,terminal", "groove dropped first: " .. tostring(what) .. " " .. list(out))

out, what = dock.drop(pins, items, "terminal", te.x + 20, 10)
check(what == nil and list(out) == list(pins), "a drop back on its own place changed something: " .. tostring(what))

out, what = dock.drop(pins, items, "terminal", te.x + 20, -dock.REMOVE_ABOVE - 5)
check(what == "removed" and list(out) == "tracker,groove", "an icon let go above the dock was not taken out")

out, what = dock.drop(pins, items, "logview", gr.x + gr.w - 2, 10)
check(what == "kept" and list(out) == "tracker,terminal,groove,logview", "a running one dropped on the pins was not kept: " .. tostring(what) .. " " .. list(out))

out, what = dock.drop(pins, items, "groove", items[7].x + 10, 10)
check(what == "unpinned" and list(out) == "tracker,terminal", "a pin dropped after the separator was not let go")

out, what = dock.drop(pins, items, "logview", items[7].x + 10, -dock.REMOVE_ABOVE - 5)
check(what == nil, "an unpinned one let go above the dock did something")

-- 6. Magnified under the pointer: the cell under it the largest, its
-- neighbours less and the same either side, the far ones untouched; the
-- point under the pointer kept there; nothing at a peak of 1; and no jump
-- as the pointer crosses from one cell into the next.
do
  dock.sized("medium")

  local row = { { kind = "kosmos" } }

  for i = 1, 9 do row[#row + 1] = { kind = "app", name = "a" .. i } end

  dock.layout(row, 60)

  local mid = row[6]
  local px = mid.x + mid.w // 2
  local m = dock.magnify(row, px, 1.5)

  check(m[6].size == 54 and m[6].w == 75, "the cell under the pointer did not grow by half: "
        .. tostring(m[6].size) .. " " .. tostring(m[6].w))
  check(m[5].size == m[7].size and m[5].size < 54 and m[5].size > 36,
        "the neighbours did not grow less, alike: " .. tostring(m[5].size) .. " " .. tostring(m[7].size))
  check(m[2].size == 36 and m[10].size == 36, "a cell three away grew")
  check(m[1].w == row[1].w and m[1].size == nil, "the Kosmos button grew")
  check(math.abs(m[6].x + m[6].w / 2 - px) <= 1, "the cell under the pointer moved from under it: "
        .. (m[6].x + m[6].w / 2) .. " for " .. px)
  check(m[6].orig == mid and m[6].name == "a5", "a grown cell is not the cell it grew from")
  check(dock.hit(m, px) and dock.hit(m, px).orig == mid, "a press under the pointer missed the grown cell")

  local flat = dock.magnify(row, px, 1)
  local same = true

  for i, c in ipairs(flat) do
    if c.x ~= row[i].x or c.w ~= row[i].w then same = false end
  end

  check(same, "a peak of 1 moved something")

  -- Across the edge between two cells, the row's ends move by a pixel or two.
  local edge = row[6].x + row[6].w
  local a, b = dock.magnify(row, edge - 1, 1.5), dock.magnify(row, edge + 1, 1.5)

  check(math.abs(a[1].x - b[1].x) <= 3 and math.abs(a[10].x - b[10].x) <= 3,
        "the row jumped as the pointer crossed into the next cell: "
        .. a[1].x .. "/" .. b[1].x .. ", " .. a[10].x .. "/" .. b[10].x)
end

-- The dock's edge and alignment (`docs/dockposition.html`): the words read
-- back, a point turned into a place along the dock and a distance into it
-- on every edge, the Kosmos button a square cell upright, and the row from
-- its start or in the middle.
do
  dock.sized("medium")

  check(dock.edge("left") == "left" and dock.edge("right") == "right"
        and dock.edge("top") == "bottom" and dock.edge(nil) == "bottom",
        "an edge that is not bottom, left or right was not read as bottom")
  check(dock.align("start") == "start" and dock.align("left") == "centre"
        and dock.align(nil) == "centre", "an alignment that is not start was not read as centre")

  check(dock.along("bottom", 30, 7) == 30 and dock.along("left", 30, 7) == 7
        and dock.along("right", 30, 7) == 7, "a point was not along the dock")

  -- Into the dock from its inner edge: the screen's edge is the far side.
  check(dock.away("bottom", 5, 12, 400, 60) == 12, "the bottom dock's own y was changed")
  check(dock.away("left", 0, 9, 60, 400) == 60 and dock.away("left", 60, 9, 60, 400) == 0
        and dock.away("left", 160, 9, 60, 400) == -100,
        "on the left, the screen's edge was not the dock's foot, or a drag off it not above it")
  check(dock.away("right", 60, 9, 60, 400) == 60 and dock.away("right", -100, 9, 60, 400) == -100,
        "on the right, the screen's edge was not the dock's foot, or a drag off it not above it")

  local row = dock.items({ "tracker", "terminal" }, {}, function() return "app" end)
  local flat = dock.layout(row, 60)
  local kosmos_flat = row[1].w
  local tall = dock.layout(row, 60, true)

  check(row[1].w == dock.CELL and kosmos_flat > dock.CELL and tall == flat - (kosmos_flat - dock.CELL),
        "upright, the Kosmos button was not a square cell: " .. row[1].w)

  check(dock.offset("start", 1000, tall, false) == 0, "from its start, the row did not begin at it")
  check(dock.offset("centre", 1000, tall, false) == (1000 - tall) // 2, "in the middle, the row was not centred")
  check(dock.offset("start", tall, tall, true) == 0 and dock.offset("centre", tall, tall, true) == 0,
        "a floating dock lined itself up")
end

-- The one bar (`docs/dockposition.html`, *One bar and no strip*): its own
-- size, as drawn; its tray at the far end - a row and the clock along the
-- foot, two columns over the clock upright - and the room it leaves the
-- cells; a press on it; where what it opens is anchored and put; and the
-- anchor in words, there and back.
do
  dock.one_bar()

  check(dock.H == 52 and dock.SIDE == 76 and dock.CELL == 40 and dock.GAP == 6 and dock.PAD == 8
        and dock.ICON == 32 and dock.KOSMOS_H == 40,
        "the one bar is not 52 tall, 76 wide, a cell 40 every 46, 8 from the end")

  -- Square, the Kosmos button is a cell like the rest: 8 in, every 46.
  local row = dock.items({ "tracker", "terminal" }, {}, function() return "app" end)

  dock.layout(row, 60, true)
  check(row[1].x == 8 and row[2].x == 8 + 46 and row[3].x == 8 + 92,
        ("the one bar's cells are not every 46 from 8: %d, %d, %d"):format(row[1].x, row[2].x, row[3].x))

  -- Along the foot of a 1440-wide screen: three pieces 19, 19 and 45 wide,
  -- a clock 80 wide in a 16-pixel face.
  local t = dock.tray("bottom", 1440, 52, { 19, 19, 45 }, 80, 16, 19)

  check(t.clock.x + t.clock.w == 1440 - 10 and t.clock.w == 96 and t.clock.h == 40
        and t.clock.y == 6, ("the clock is not 10 from the far end, the time over the date: %d,%d %dx%d")
                            :format(t.clock.x, t.clock.y, t.clock.w, t.clock.h))
  check(t.icons.x + t.icons.w == t.clock.x - 12 and t.icons.w == 16 + 19 + 19 + 45 + 20
        and t.icons.h == 31, ("the indicators are not 12 before the clock in a row: %d %dx%d")
                             :format(t.icons.x, t.icons.w, t.icons.h))
  check(t.pieces[1].x == t.icons.x + 8 and t.pieces[2].x == t.pieces[1].x + 29
        and t.pieces[3].x == t.pieces[2].x + 29 and t.pieces[1].y == (52 - 19) // 2,
        "the indicators are not left to right, 10 between each")
  check(t.start == t.icons.x and dock.tray_room(t) == t.icons.x - 12,
        "the cells' room does not end a gap before the tray")
  check(dock.offset("centre", dock.tray_room(t), 200, false) == (dock.tray_room(t) - 200) // 2,
        "centred, the one bar's cells are not centred in the room the tray leaves")

  -- A press: the clock, an indicator - half the gap counts - or nothing.
  check(dock.tray_hit(t, t.clock.x + 3, 26) == "clock", "a press on the clock was not the clock")
  check(dock.tray_hit(t, t.pieces[2].x + 2, 26) == 2 and dock.tray_hit(t, t.pieces[2].x - 4, 26) == 2
        and dock.tray_hit(t, t.pieces[2].x - 6, 26) == 1, "a press was not the indicator under it")
  check(dock.tray_hit(t, t.icons.x - 20, 26) == nil and dock.tray_hit(t, 30, 26) == nil,
        "a press off the tray hit something in it")

  -- Upright, 76 wide and 900 tall: two columns, the clock at the foot.
  local u = dock.tray("left", 76, 900, { 19, 19, 19, 19, 19 }, 40, 16, 19)

  check(u.clock.y + u.clock.h == 900 - 10 and u.clock.x == (76 - 56) // 2,
        ("upright, the clock is not 10 above the foot, centred: %d,%d %dx%d")
        :format(u.clock.x, u.clock.y, u.clock.w, u.clock.h))
  check(u.icons.w == 64 and u.icons.x == 6 and u.icons.y + u.icons.h == u.clock.y - 8
        and u.icons.h == 3 * 19 + 2 * 9 + 12, "upright, the indicators are not two columns over the clock")
  check(u.pieces[2].x == u.pieces[1].x + 29 and u.pieces[3].x == u.pieces[1].x
        and u.pieces[3].y == u.pieces[1].y + 28 and u.pieces[5].y == u.pieces[1].y + 56,
        "upright, the indicators do not run left to right and down")
  check(u.start == u.icons.y, "upright, the tray does not begin at the indicators' top")
  check(dock.tray("right", 76, 900, {}, 200, 16, 19).clock.w == 76,
        "upright, a clock wider than the column was not held to it")

  -- Anchored at the bar's edge, and a panel put there and on the screen.
  check(select(1, dock.tray_anchor("bottom", 0, 1388, 1720, 52)) == 1708
        and select(2, dock.tray_anchor("bottom", 0, 1388, 1720, 52)) == 1380,
        "along the foot, the anchor is not 12 in from the end and 8 above the bar")
  local ax, ay = dock.tray_anchor("left", 0, 0, 76, 1440)

  check(ax == 84 and ay == 1428, "on the left, the anchor is not 8 beside the bar and 12 above its foot")
  ax, ay = dock.tray_anchor("right", 1644, 0, 76, 1440)
  check(ax == 1636 and ay == 1428, "on the right, the anchor is not 8 beside the bar")

  local px, py = dock.popup_at("bottom", 1708, 1380, 380, 300, 1720, 1440)

  check(px == 1328 and py == 1080, "above the bar, a panel's right edge and foot are not on the anchor")
  px, py = dock.popup_at("left", 84, 1428, 380, 300, 1720, 1440)
  check(px == 84 and py == 1128, "beside the left bar, a panel's left edge is not on the anchor")
  px, py = dock.popup_at("left", 84, 100, 380, 300, 1720, 1440)
  check(py == 0, "a panel taller than the room above its anchor left the screen")

  -- The anchor in words, and back; anything else is nothing.
  local words = dock.from_words("left", 84, 1428)
  local e, x, y = dock.read_from("wifi " .. words)

  check(words == "--from left,84,1428" and e == "left" and x == 84 and y == 1428,
        "the anchor did not come back from its words: " .. words)
  check(dock.read_from("") == nil and dock.read_from(nil) == nil
        and dock.read_from("--from top,1,2") == nil and dock.read_from("panel") == nil,
        "words that are not an anchor were read as one")

  -- And a dock's size after it puts the gap and the ends back.
  dock.sized("medium")
  check(dock.GAP == 4 and dock.PAD == 10 and dock.H == 60, "a size after the one bar kept its gap or ends")
end

if fails == 0 then
  print(("PASS: %d checks on the dock's arithmetic (names, the cells for what is pinned "
         .. "and what runs, where each goes, what a press hit and what it does, "
         .. "the dock arranged by hand - pinned, moved, kept, taken out, let go - magnified under the pointer, "
         .. "on each edge and alignment, and the one bar's size, tray and anchor)."):format(checks))
  os.exit(0)
end

print(("FAIL: %d of %d checks on the dock."):format(fails, checks + fails))
os.exit(1)
