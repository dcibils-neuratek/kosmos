-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The file view (`user/lib/fileview.lua`, `docs/openpanel.md` O1), on this
-- computer with no machine booted: what a click, a double click, a rubber
-- band, a heading and the keys choose, and the order rows are shown in.
--
-- Tracker's suites hold the view from the other side, drawn on a real
-- desktop; this holds the decisions, with the kit stood in for, so the
-- Open and Save panel can rely on them before it is built.
--
--   build/host/lua tools/test_fileview.lua

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

--------------------------------------------------------------------------
-- What the view stands on, stood in for.
--------------------------------------------------------------------------

local now = 1000

sys = { ticks = function() return now end }
gfx = { height = function() return 18 end, measure = function(t) return #tostring(t) * 8 end }

local dragged_out = nil

local function columns(spec)
  local c = { first = 1, drag = nil, spec = spec }

  function c:headings() end
  function c:cell() return 10 end
  function c:guide() end
  function c:shown() return {} end
  function c:text() return "" end
  function c:arrows_press() return false end

  -- Name from 10 to 340, Size to 420, Kind beyond.
  function c:press(x)
    if x < 340 then return "title", { key = "name" } end
    if x < 420 then return "title", { key = "size" } end
    return "title", { key = "kind" }
  end

  return c
end

local ui = {
  theme = setmetatable({ flat = true, mix = function() return 0 end },
                       { __index = function() return 0 end }),
  metrics = { row = 30 },
  SCROLL_W = 10, WHEEL_ROWS = 3,
  view = function(spec)
    spec.in_window = function() return 0, 0 end
    return spec
  end,
  columns = columns,
  scrollbar = function() return nil end,
  scrollbar_mouse = function() return nil end,
  double_click_ticks = function() return 100 end,
  drag = function(_, kind, payload, label)
    dragged_out = { kind = kind, payload = payload, label = label }
    return true
  end,
}

local stubs = {
  ["/Kosmos/Libraries/ui.lua"] = ui,
  ["/Kosmos/Libraries/files.lua"] = {
    label = function(e) return e.name end,
    size = function(n) return tostring(n) end,
    icon = function() end,
  },
  ["/Kosmos/Libraries/filetypes.lua"] = { describe = function() return "file" end },
  ["/Kosmos/Libraries/iconlayout.lua"] = {
    label = function(t) return t end,
    place = function(items, w, h) local out = {} for i in ipairs(items) do out[i] = { x = 2, y = 2 + (i - 1) * h } end return out end,
  },
}

function use(path)
  if stubs[path] then return stubs[path] end
  return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
end

local fileview = dofile("user/lib/fileview.lua")

local g = setmetatable({}, { __index = function() return function() end end })

--------------------------------------------------------------------------
-- A folder of five, and a view over it.
--------------------------------------------------------------------------

local entries = {
  { name = "notes.txt",  kind = "file",      size = 300 },
  { name = "Photos",     kind = "directory", size = 0 },
  { name = "big.iso",    kind = "file",      size = 9000 },
  { name = "a.lua",      kind = "file",      size = 10 },
  { name = "Music",      kind = "directory", size = 0 },
}

local opened, said = {}, {}

local fv = fileview.new{
  name = "test", win = { origin_x = 0, origin_y = 0 },
  x = 0, y = 0, w = 600, h = 400,
  icons = { size = function() return 32 end },
  list = function() return entries end,
  path_of = function(e) return "/Home/" .. e.name end,
  where = function() return "/Home" end,
  on_open = function(e) opened[#opened + 1] = e and e.name end,
  say = function(text) said[#said + 1] = text end,
}

local view = fv.view

local function names(list)
  local out = {}
  for i, e in ipairs(list) do out[i] = e.name end
  return table.concat(out, " ")
end

local function marked_names()
  local out = {}
  for _, e in ipairs(fv:marked_entries()) do out[#out + 1] = e.name end
  return table.concat(out, " ")
end

-- The middle of row n, as `draw` placed it: a heading of 30 and a rule.
local function row_y(n) return 31 + (n - 1) * 30 + 15 end

local function click(n)
  view:mouse("press", 100, row_y(n))
  view:mouse("release", 100, row_y(n))
end

view:draw(g)

--------------------------------------------------------------------------
-- 1. The order: folders first, then by name; by size; reversed.
--------------------------------------------------------------------------

check(names(view.shown) == "Music Photos a.lua big.iso notes.txt",
      "by name, folders first: " .. names(view.shown))

check(names(fileview.sort(entries, "size", false)) == "Music Photos a.lua notes.txt big.iso",
      "by size: " .. names(fileview.sort(entries, "size", false)))

check(names(fileview.sort(entries, "name", true)) == "Photos Music notes.txt big.iso a.lua",
      "by name reversed, folders still first: " .. names(fileview.sort(entries, "name", true)))

check(#entries == 5 and entries[1].name == "notes.txt", "sorting leaves the folder's own list as it was")

--------------------------------------------------------------------------
-- 2. A click chooses one row: the cursor and the selection together.
--------------------------------------------------------------------------

click(3)
check(fv.selected == 3 and marked_names() == "a.lua", "a click on row 3 chooses a.lua: "
      .. fv.selected .. " " .. marked_names())
check(#opened == 0, "one click opens nothing")

--------------------------------------------------------------------------
-- 3. Twice on the same row inside the span opens it; outside it, not.
--------------------------------------------------------------------------

now = now + 50
click(3)
check(opened[1] == "a.lua", "a double click opens the row: " .. tostring(opened[1]))

now = now + 500
click(4)
now = now + 500
click(4)
check(#opened == 1, "two clicks further apart than the span open nothing")

-- A click, then a folder entered: the next click there is a first click.
now = now + 500
click(1)
fv:forget_click()
now = now + 10
click(1)
check(#opened == 1, "a folder entered forgets the last click")

--------------------------------------------------------------------------
-- 4. A rubber band from empty space chooses what it touches, and dragging
-- back unchooses.
--------------------------------------------------------------------------

view:mouse("press", 300, row_y(7))                 -- below the last row
check(fv.selected == 0 and marked_names() == "", "a press on empty space chooses nothing")

view:mouse("move", 100, row_y(4))
check(marked_names() == "big.iso notes.txt", "a band up to row 4 chooses rows 4 and 5: "
      .. marked_names())

view:mouse("move", 100, row_y(2))
check(marked_names() == "Photos a.lua big.iso notes.txt", "further up, rows 2 to 5: "
      .. marked_names())

view:mouse("move", 100, row_y(5))
check(marked_names() == "notes.txt", "back down, only row 5: " .. marked_names())

view:mouse("release", 100, row_y(5))

--------------------------------------------------------------------------
-- 5. A press on a chosen row and a move past the slop drags all of it.
--------------------------------------------------------------------------

fv:select_all()
check(fv:marked_count() == 5, "Select All chooses all five")

view:mouse("press", 100, row_y(2))
view:mouse("move", 100 + fileview.DRAG_SLOP - 1, row_y(2))
check(dragged_out == nil, "a move inside the slop is not a drag")

view:mouse("move", 100 + fileview.DRAG_SLOP + 2, row_y(2))
check(dragged_out and dragged_out.kind == "files" and dragged_out.label == "5 items",
      "past the slop the whole selection is dragged")
check(dragged_out and select(2, dragged_out.payload:gsub("\n", "")) == 4
      and dragged_out.payload:find("/Home/Photos", 1, true),
      "as five paths, a line each")
check(fv.dragged and fv.dragged.x == 100, "where the press was is kept for the drop")
view:mouse("release", 100, row_y(2))
check(fv:marked_count() == 5, "a drag leaves the selection as it was")

--------------------------------------------------------------------------
-- 6. A heading sorts by its column, and again the other way.
--------------------------------------------------------------------------

view:mouse("press", 380, 10)
view:draw(g)
check(fv.sort_by == "size" and not fv.reversed
      and names(view.shown) == "Music Photos a.lua notes.txt big.iso",
      "the Size heading sorts by size: " .. names(view.shown))

view:mouse("press", 380, 10)
check(fv.sort_by == "size" and fv.reversed, "pressed again, the other way")
fv:sort_on("name")
check(fv.sort_by == "name" and not fv.reversed, "Sort By Name from another column: by name")
fv:sort_on("name")
check(fv.sort_by == "name" and fv.reversed, "and again: by name, reversed")
fv:sort_on("name")
view:draw(g)
check(names(view.shown) == "Music Photos a.lua big.iso notes.txt", "and back: " .. names(view.shown))

--------------------------------------------------------------------------
-- 7. The keys: the arrows move the cursor and stop at the ends, Return
-- opens, Escape chooses nothing, and anything else is the caller's.
--------------------------------------------------------------------------

fv:mark_only(1)
fv:key(-1)
check(fv.selected == 1, "Up on the first row stays there")
fv:key(-2) fv:key(-2)
check(fv.selected == 3 and marked_names() == "a.lua", "Down twice: row 3 and only it")
for _ = 1, 9 do fv:key(-2) end
check(fv.selected == 5, "Down stops at the last row")

local before = #opened
fv:key(13)
check(#opened == before + 1 and opened[#opened] == "notes.txt", "Return opens the cursor's row")

fv:key(27)
check(fv.selected == 0 and fv:marked_count() == 0, "Escape chooses nothing")
check(fv:key(8) == false, "Backspace is the caller's")

--------------------------------------------------------------------------
-- 8. Icons: the same choosing in a grid of cells.
--------------------------------------------------------------------------

fv:set_mode("icons")
view:draw(g)

local cw, ch = fv:cell()
check(cw == 112 and ch == 32 + 8 + 2 * 18, "the cell is iconsize's: " .. cw .. "x" .. ch)
check(fv:at(2 + cw + 5, 5) == 2, "the second cell across is row 2")

view:mouse("press", 2 + cw + 5, 5)
view:mouse("release", 2 + cw + 5, 5)
check(fv.selected == 2 and marked_names() == "Photos", "a click on an icon chooses it")

print(("fileview: %d checks, %d failed"):format(checks, failed))
os.exit(failed == 0 and 0 or 1)
