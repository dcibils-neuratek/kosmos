-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The launcher grid's arithmetic, on the host (`user/lib/launchgrid.lua`;
-- `roadmap.md`, a dock at the bottom, step 4): every application once and
-- A to Z, what a search keeps and in what order, where each tile is, what a
-- press hit, where the arrows and the wheel go, and where the panel sits.

package.path = "user/lib/?.lua;" .. package.path

local grid = dofile("user/lib/launchgrid.lua")

local checks, fails = 0, 0

local function check(ok, what)
  if ok then
    checks = checks + 1
  else
    fails = fails + 1
    print("  " .. what)
  end
end

local function names(items)
  local out = {}

  for _, it in ipairs(items) do out[#out + 1] = it.name end

  return table.concat(out, ",")
end

-- 1. Every application, once, A to Z, ignoring case.
local menu = {
  { name = "Terminal", program = "/Kosmos/Apps/terminal.lua" },
  { name = "about Kosmos", program = "/Kosmos/Apps/about.lua" },
  { name = "Notes", program = "/Kosmos/Apps/texteditor.lua" },
  { name = "Terminal", program = "/Kosmos/Apps/terminal.lua" },       -- filed twice
  { name = "Groove", program = "/Kosmos/Apps/groove.lua" },
  { name = "Docs", program = "" },                                    -- no program
  { name = "Test", program = "/Kosmos/Apps/terminal.lua", args = "--test" },
  { name = "launchpad", program = "/Kosmos/Apps/launchpad.lua" },     -- itself
  { name = "desktop", program = "/Kosmos/Apps/desktop.lua" },         -- what it is on
}
local all = grid.everything(menu)

check(names(all) == "about Kosmos,Groove,Notes,Terminal,Test",
      "every application A to Z was " .. names(all))

check(grid.title("about") == "About" and grid.title("Groove") == "Groove",
      "a tile's name was not given its capital")

-- 2. A search: beginning before containing, A to Z within each.
local function found_names(typed, places)
  local out = {}

  for _, f in ipairs((grid.search(all, places, typed))) do out[#out + 1] = f.item.name end

  return table.concat(out, ",")
end

check(found_names("te") == "Terminal,Test,Notes", "`te` found " .. found_names("te"))
check(found_names("TE") == "Terminal,Test,Notes", "a search cared about case")
check(found_names("zzz") == "" and select(2, grid.search(all, {}, "zzz")) == nil,
      "a name nothing has found something")

-- 3. Where the tiles are: five to a row, right of the sections' column
--    (7 October, `docs/launcher.html`).
local cw = grid.cell_w(820)
check(cw == (820 - grid.SIDE_W - 2 * grid.PAD) // 5, "a column is " .. cw)
local x, y = grid.place(1, 0, 820)
check(x == grid.SIDE_W + grid.PAD and y == grid.TOP,
      "the first tile is not at the top left of the grid, right of the sections")
x, y = grid.place(7, 0, 820)
check(x == grid.GX + cw and y == grid.TOP + grid.CELL_H, "the seventh tile is not the second of the second row")
x, y = grid.place(7, 1, 820)
check(y == grid.TOP, "scrolled a row, the second row is not at the top")

-- 4. What a press hit.
local shown = grid.rows_shown(600)
check(shown == 4, "a 600 panel shows " .. shown .. " rows of tiles, not 4")
check(grid.hit(20, 0, 820, 600, grid.GX + 1, grid.TOP + 1) == 1, "a press on the first tile missed it")
check(grid.hit(20, 0, 820, 600, grid.GX + cw * 2 + 3, grid.TOP + grid.CELL_H + 3) == 8,
      "a press on the eighth tile missed it")
check(grid.hit(20, 1, 820, 600, grid.GX + 1, grid.TOP + 1) == 6, "scrolled, a press missed the sixth")
check(grid.hit(20, 0, 820, 600, grid.GX + 1, 30) == nil, "a press on the search hit a tile")
check(grid.hit(20, 0, 820, 600, grid.SIDE_W - 5, grid.TOP + 5) == nil, "a press on the sections hit a tile")
check(grid.hit(8, 0, 820, 600, grid.GX + cw * 4, grid.TOP + grid.CELL_H + 5) == nil,
      "a press past the last tile hit something")

-- 5. The arrows, five across.
check(grid.move(1, 20, "left") == 1, "left from the first went somewhere")
check(grid.move(1, 20, "right") == 2, "right did not go to the next")
check(grid.move(20, 20, "right") == 20, "right from the last went somewhere")
check(grid.move(3, 20, "down") == 8, "down did not go a row")
check(grid.move(8, 20, "up") == 3, "up did not go a row")
check(grid.move(3, 20, "up") == 3, "up from the first row went somewhere")
check(grid.move(17, 22, "down") == 22, "down to a short last row did not land on the last tile")
check(grid.move(20, 20, "down") == 20, "down from the last row went somewhere")
check(grid.move(1, 0, "down") == nil, "an empty grid has a selection")

-- 6. Kept in view, and the wheel.
check(grid.keep_visible(28, 0, 5) == 1, "the sixth row's tile did not scroll one row")
check(grid.keep_visible(1, 3, 5) == 0, "the first tile did not scroll back to the top")
check(grid.keep_visible(11, 1, 5) == 1, "a tile on screen moved the rows")
check(grid.scroll(0, 40, 5, 3) == 3, "three notches did not scroll three rows")
check(grid.scroll(2, 40, 5, 10) == 3, "the wheel scrolled past the last row (40 is 8 rows, 5 shown)")
check(grid.scroll(1, 40, 5, -4) == 0, "the wheel scrolled above the first row")

-- 7. The sections: in Diego's order, each once, only those with something.
local filed = {
  { name = "Terminal", program = "/a/terminal.lua", section = "Applications" },
  { name = "GL Gears", program = "/a/glgears.lua", section = "Demos" },
  { name = "Plasma", program = "/a/plasma.lua", section = "Demos" },
  { name = "Process Viewer", program = "/a/procs.lua", section = "System" },
  { name = "Mine", program = "/a/mine.lua", section = "Games" },
}
local cats = grid.categories(filed, { "Applications", "System", "Development", "Demos", "Preferences" })
check(table.concat(cats, ",") == "All,Applications,System,Demos,Games",
      "the categories were " .. table.concat(cats, ","))
check(names(grid.filter(filed, "Demos")) == "GL Gears,Plasma", "Demos kept " .. names(grid.filter(filed, "Demos")))
check(#grid.filter(filed, "All") == 5 and #grid.filter(filed) == 5, "All was not everything")

-- 8. The sections as rows down the column: All, a rule, the rest.
local rows_ = grid.side_rows(cats)
check(#rows_ == #cats and rows_[1].name == "All" and rows_[1].y == grid.SIDE_TOP
      and rows_[1].h == grid.ROW_H, "the first row is not All at the column's top")
check(rows_[2].y == rows_[1].y + grid.ROW_H + 2 + grid.SEP_H, "the rule under All is not there")
check(rows_[3].y == rows_[2].y + grid.ROW_H + 2, "a row does not follow the one before")
check(grid.side_hit(rows_, 40, rows_[4].y + 20) == cats[4], "the pointer on the fourth row missed it")
check(grid.side_hit(rows_, grid.SIDE_W + 3, rows_[4].y + 20) == nil, "the grid's edge hit a row")
check(grid.side_hit(rows_, 40, rows_[1].y + grid.ROW_H + 5) == nil, "the rule under All hit a row")

-- 9. A menu's pause: up or down is taken now, heading right for the grid waits.
check(grid.aim(nil, nil, 40, 200) == "now", "the first place the pointer was seen waited")
check(grid.aim(40, 200, 42, 240) == "now", "straight down waited")
check(grid.aim(40, 240, 41, 200) == "now", "straight up waited")
check(grid.aim(40, 200, 90, 230) == "wait", "heading right across the rows for the grid was taken at once")
check(grid.aim(120, 200, 60, 230) == "now", "heading left waited")

-- 10. Where the panel sits: above the button, on the screen, 820 wide.
local px, py, pw, ph = grid.panel(860, 1364, 1720, 32)
check(pw == 820 and ph == 600 and px == 450 and py == 1364 - grid.GAP - 600,
      ("the panel at 1720x1440 is %d,%d %dx%d"):format(px, py, pw, ph))
px, py, pw, ph = grid.panel(640, 644, 1280, 32)
check(ph == 644 - grid.GAP - 32 - grid.GAP and py == 32 + grid.GAP,
      ("on a short screen the panel is %d tall at %d"):format(ph, py))
px = grid.panel(100, 1364, 1720, 32)
check(px == 0, "a panel near the left edge went off the screen")
-- Eleven sections - All, Recently used and nine - fit above the power row.
px, py, pw, ph = grid.panel(860, 1364, 1720, 32, 11)
local rows11 = grid.side_rows({ "All", grid.RECENT, "a", "b", "c", "d", "e", "f", "g", "h", "i" })
local bottom = rows11[11].y + rows11[11].h
check(ph > 600 and bottom <= ph - grid.FOOT_H,
      ("eleven sections end at %d in a panel %d tall, under the power row"):format(bottom, ph))

-- Beside a dock on a side (`docs/dockposition.html`): out from its inner
-- edge, level with its top, under the strip, on the screen.
px, py, pw, ph = grid.panel(60, 32, 1720, 32, nil, "left", 1440)
check(px == 60 + grid.GAP and py == 32 + grid.GAP and pw == 820 and py + ph <= 1440 - grid.GAP,
      ("beside a dock on the left the panel is %d,%d %dx%d"):format(px, py, pw, ph))
px, py, pw, ph = grid.panel(1660, 500, 1720, 32, nil, "right", 1440)
check(px + pw == 1660 - grid.GAP and py == 500 and py + ph <= 1440 - grid.GAP,
      ("beside a dock on the right the panel is %d,%d %dx%d"):format(px, py, pw, ph))

-- 11. Recently used (`recent.lua`): the file read and written, a start
-- moved to the top rather than added twice, fifteen at most, and only an
-- application someone opens counted.
local recent = dofile("user/lib/recent.lua")
local function said(l)
  local out = {}

  for _, e in ipairs(l) do out[#out + 1] = e.program end

  return table.concat(out, ", ")
end

-- Tracker twice - opened on a folder, and as the desktop - is one Tracker.
local list = recent.parse({ { program = "/Kosmos/Apps/terminal.lua" },
                            { program = "/Kosmos/Apps/tracker.lua", args = "desktop" },
                            { program = "not a path" }, "nor a table",
                            { program = "/Kosmos/Apps/tracker.lua" },
                            { program = "/Home/Projects/hello/hello.lua" } })

check(#list == 3 and list[2].program == "/Kosmos/Apps/tracker.lua"
      and list[3].program == "/Home/Projects/hello/hello.lua" and list[2].args == nil,
      "the recent list read as " .. said(list))
check(said(recent.parse(recent.format(list))) == said(list),
      "the recent list did not read back as it was kept")

list = recent.add(list, "/Kosmos/Apps/tracker.lua")
check(#list == 3 and list[1].program == "/Kosmos/Apps/tracker.lua"
      and list[2].program == "/Kosmos/Apps/terminal.lua",
      "opened again, Tracker was not moved to the top once: " .. said(list))
list = recent.add(list, "/Kosmos/Apps/JetSki/jetski.lua")
check(#list == 4 and list[1].program == "/Kosmos/Apps/JetSki/jetski.lua", "JetSki was not added at the top")

local many = {}

for i = 1, 20 do many = recent.add(many, "/Kosmos/Apps/a" .. i .. ".lua") end

check(#many == recent.MOST and many[1].program == "/Kosmos/Apps/a20.lua",
      "twenty started kept " .. #many .. ", the newest first")
check(recent.counts({ kind = "application", section = "applications" })
      and not recent.counts({ kind = "application", section = "none" })
      and not recent.counts({ kind = "program" }) and not recent.counts(nil),
      "the wrong starts counted as an application opened")

-- Its row: under All, the rule under both, and what it shows.
local rcats = grid.categories(filed, { "Applications" }, list)
local rrows = grid.side_rows(rcats)

check(rcats[2] == grid.RECENT and rrows[2].y == rrows[1].y + grid.ROW_H + 2
      and rrows[3].y == rrows[2].y + grid.ROW_H + 2 + grid.SEP_H,
      "Recently used was not under All with the rule under it")
check(grid.categories(filed, { "Applications" }, {})[2] ~= grid.RECENT,
      "an empty Recently used still had a row")

local shownr = grid.recent_items(menu, recent.parse({ { program = "/Kosmos/Apps/groove.lua" },
                                 { program = "/Home/Projects/hello/hello.lua" },
                                 { program = "/Kosmos/Apps/launchpad.lua" } }))

check(#shownr == 2 and shownr[1].name == "Groove" and shownr[2].name == "hello",
      "Recently used showed " .. names(shownr))

-- 12. The power row: Restart and Shut Down at the foot's right, pressed.
local foot = grid.foot(820, 600)

check(#foot == 2 and foot[1].name == "restart" and foot[2].x + foot[2].w == 820 - 12
      and foot[1].x + foot[1].w + 4 == foot[2].x and foot[1].y > 600 - grid.FOOT_H,
      "the power row's buttons are not at the foot's right")
check(grid.foot_hit(foot, foot[2].x + 5, foot[2].y + 5) == "shutdown"
      and grid.foot_hit(foot, foot[1].x + 5, foot[1].y + 5) == "restart"
      and grid.foot_hit(foot, 40, 600 - 20) == nil,
      "a press on the power row hit the wrong thing")
check(grid.TOP + grid.rows_shown(600) * grid.CELL_H <= 600 - grid.FOOT_H,
      "the grid's rows run under the power row")

-- 13. The scrollbar: none when everything shows; at the top, then at the
-- bottom of its track, and as long as what shows is of the whole.
check(grid.thumb(20, 0, 4) == nil, "twenty tiles in four rows had a scrollbar")
local ty, tl = grid.thumb(40, 0, 4)
check(ty == 0 and tl == 4 * grid.CELL_H * 4 // 8, ("the thumb at the top is %s, %s long"):format(ty, tl))
ty, tl = grid.thumb(40, 4, 4)
check(ty + tl == 4 * grid.CELL_H, "scrolled to the end, the thumb is not at the track's foot")

-- 14. How well a name answers: its start, a word's start, inside, a word
-- declared for it; a hyphen is nothing.
check(grid.rank("Screenshot", "", "scr") == 0 and grid.rank("Remote Screen", "", "scr") == 1
      and grid.rank("Notes", "", "te") == 2 and grid.rank("Photo", "", "te") == nil, "a name's rank is wrong")
check(grid.rank("Wi-Fi", "", "wifi") == 0, "`wifi` is not the start of Wi-Fi")
do
  local rank, word = grid.rank("Wallpaper", "background screen", "scr")

  check(rank == 3 and word == "screen", "a declared word did not find its page")
end

-- 15. The best is the lowest rank in any group, an application on a tie;
-- the groups are laid one under another, tiles six to a row.
do
  local apps = { { name = "clock", title = "Clock", program = "c" }, { name = "locks", title = "Locks", program = "l" } }
  local places = { { kind = "command", name = "Lock Screen", words = "" },
                   { kind = "place", name = "Lock", words = "password" } }
  local found, best = grid.search({ apps[1] }, places, "lock")

  check(#found == 3 and found[1].kind == "app" and found[2].kind == "place" and found[3].kind == "command",
        "the groups are not applications, places, commands")
  check(found[best].item.name == "Lock", "`lock` chose " .. found[best].item.name)
  found, best = grid.search(apps, places, "lock")
  check(found[best].item.title == "Locks", "an application did not win a tie")

  local many = {}

  for i = 1, 8 do many[i] = { name = "app" .. i, title = "App " .. i, program = tostring(i) } end

  found = grid.search(many, { { kind = "place", name = "Appearance", words = "" } }, "app")

  local heads, h = grid.lay_found(found, 820)

  check(#heads == 2 and heads[2].text == "Settings" and found[7].y == found[1].y + grid.CELL_H
        and found[9].y == heads[2].y + grid.FOUND_HEAD and h == found[9].y + grid.FOUND_ROW,
        "the found are not laid one group under another")
  check(grid.found_at(found, found[8].x + 5, found[8].y + 5) == 8 and grid.found_at(found, 5, 2) == nil,
        "a press on what was found landed elsewhere")
  check(grid.found_move(found, 2, "down") == 8 and grid.found_move(found, 8, "down") == 9
        and grid.found_move(found, 9, "up") == 7 and grid.found_move(found, 6, "right") == 6
        and grid.found_move(found, 9, "down") == 9, "an arrow among the found went elsewhere")
end

if fails == 0 then
  print(("PASS: %d checks on the launcher grid's arithmetic (every application once and "
         .. "A to Z, a search, where each tile is beside the sections, what a press hit, "
         .. "the sections' rows and the menu's pause, the arrows, the wheel, where the "
         .. "panel sits, Recently used and the power row)."):format(checks))
  os.exit(0)
end

print(("FAIL: %d of %d checks on the launcher grid."):format(fails, checks + fails))
os.exit(1)
