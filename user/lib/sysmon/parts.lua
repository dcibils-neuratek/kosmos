-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What System Monitor's pages are put together from: the kit's cards and
-- rows, where they go on the page, and what in them is pressed.
--
--   local at = parts.page(page, w)     -- at.x, at.w: the column of cards
--   parts.heading(g, at.x, y, at.w, "Using it most")
--   parts.programs(g, page, at.x, y, at.w, list, "processor", show)
--
-- A page's `hits` are the things on it that a click presses, noted as they
-- are drawn: `{ x, y, w, h, key, label, act }`, in the page's coordinates.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

M.QUIET = 500 * 1024             -- a two-way graph's least scale, in bytes a second
M.WIDEST = 1112                  -- a page, its margins in it
M.HEAD_GAP, M.HEAD = 16, 26      -- above a heading, and the heading
M.ROW = 32                       -- a program's row
M.WHEN = 20                      -- the words under a graph
M.TOP_GRAPH = 86

-- The column of cards in a page `w` wide, centred when there is more room.
function M.column(w)
  local page = math.min(w, M.WIDEST)

  return (w - page) // 2 + L.page_side, page - 2 * L.page_side
end

-- Words centred in a line `h` high, over what is there, or on `ground`.
-- `right` puts their end at `x`.
function M.line(g, x, y, h, text, colour, face, right, ground)
  g:text(right and x - gfx.measure(text, face) or x, y + (h - gfx.height(face)) // 2, text,
         colour, ground, face)
end

-- Something a click presses. `label` is its name for automation.
function M.hit(page, x, y, w, h, key, label, act)
  page.hits[#page.hits + 1] = { x = x, y = y, w = w, h = h, key = key, label = label, act = act }
end

function M.hit_at(page, x, y)
  for _, r in ipairs(page.hits) do
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then return r end
  end
end

-- A page's `mouse`: the thing pressed and let go on.
function M.mouse(page, action, x, y)
  return ui.click(page, action, x, y, function(px, py)
    local r = M.hit_at(page, px, py)

    if r then return r.key, r.act end
  end)
end

-- A group's name over its card, and small words at its right end; `inset`
-- keeps those clear of an arrow.
function M.heading(g, x, y, w, name, right, inset)
  local small = ui.type("small")

  M.line(g, x + 3, y, 20, name, theme.text, "heading", false, theme.window)
  if right then
    M.line(g, x + w - 15 - (inset or 0), y, 20, right, theme.text_dim, small, true, theme.window)
  end
end

-- When a graph's two ends were: "1 minute ago" and "Now".
function M.when(g, x, y, w, pace)
  local small = ui.type("small")

  M.line(g, x, y + 2, 18, pace.ago, theme.text_dim, small)
  M.line(g, x + w, y + 2, 18, "Now", theme.text_dim, small, true)
end

--
-- The card at the top of a page: figures, one graph, and when. `graph`
-- draws it into the place it is given; `most` is the scale's word. Returns
-- its height, and where the graph is.
--
function M.top(g, x, y, w, figures, most, pace, graph)
  local small = ui.type("small")
  local gy = y + 1 + 12 + 49 + 12
  local gh = M.TOP_GRAPH - 1
  local room = most and 15 or 0
  local h = M.top_height()

  ui.card_ground(g, x, y, w, h)
  ui.figures(g, x, y + 13, w, figures)
  if most then M.line(g, x + 15, gy, 14, most, theme.text_dim, small) end
  graph(x + 15, gy + room, w - 30, gh - room)
  g:fill(x + 15, gy + gh, w - 30, 1, theme.line_soft)
  M.when(g, x + 15, gy + M.TOP_GRAPH, w - 30, pace)

  return h
end

function M.top_height() return 1 + 12 + 49 + 12 + M.TOP_GRAPH + M.WHEN + 8 + 1 end

-- Where `M.top`'s graph is, in a page measured as `m`; `word` when its scale
-- is said over it.
function M.top_graph(m, word)
  local room = word and 15 or 0

  return m.x + 15, m.top + 1 + 12 + 49 + 12 + room, m.w - 30, M.TOP_GRAPH - 1 - room
end

-- A graph of two directions about a middle line. `tell` is the pointer's words.
function M.two_way(g, x, y, w, h, list, columns, tell)
  g:fill(x, y + h // 2, w, 1, theme.line_soft)
  ui.history.draw(g, x, y, w, h, list, { mode = "two-way", columns = columns, least = M.QUIET, tell = tell })
end

-- A dashed line across a filled graph at `share` of its scale.
function M.limit(g, x, y, w, h, share)
  local ly = y + math.floor(h - h * 0.98 * share + 0.5)

  for dx = 0, w - 1, 7 do g:fill(x + dx, ly, math.min(3, w - dx), 1, theme.text_dim) end
end

-- A graph in what a row opens, under its name, with a line along its foot:
-- `draw` is handed its place. Returns its height.
M.GRAPH = 60

function M.graph(g, x, y, w, name, draw)
  local top = name and 19 or 0

  if name then M.line(g, x, y, 19, name, theme.text_dim, ui.type("small")) end
  draw(x, y + top, w, M.GRAPH - 1)
  g:fill(x, y + top + M.GRAPH - 1, w, 1, theme.line_soft)
  return top + M.GRAPH
end

-- A program's share of the processor, in tenths while it is small.
function M.share(r)
  local tenths = r.tenths or 10 * (r.pct or 0)

  return tenths < 100 and ("%d.%d%%"):format(tenths // 10, tenths % 10) or ("%d%%"):format((tenths + 5) // 10)
end

--
-- A card of programs, each with a bar and its value: their share of the
-- processor, or their memory beside the largest's. A click runs `show` on
-- the program's id. Returns the card's height.
--
function M.programs(g, page, x, y, w, list, by, show, total_mb)
  local h = M.programs_height(#list)
  local body = ui.type("body")
  local memory = by == "memory"
  local most = memory and list[1] and math.max(1, list[1].bytes) or 1000

  ui.card_ground(g, x, y, w, h)

  if #list == 0 then M.line(g, x + 15, y + 1, M.ROW, "Nothing now", theme.text_dim, body) end

  for i, r in ipairs(list) do
    local ry = y + 1 + (i - 1) * M.ROW
    local key = "program:" .. r.id
    local bx, bw = ui.grid_column(w, 3)
    local vx, vw = ui.grid_column(w, 4)
    local name = verdict.name_of(r)

    ui.fold(g, x, ry, w, { h = M.ROW, name = name, goes = true, hot = page.hot == key,
                           first = i == 1, last = i == #list })
    ui.levels.bar(g, x + bx, ry + (M.ROW - 6) // 2, bw,
                  (memory and r.bytes or r.tenths or 0) / most,
                  memory and total_mb and r.bytes > total_mb * 1048576 / 2)
    M.line(g, x + vx + vw - 26, ry, M.ROW, memory and files.size(r.bytes) or M.share(r),
           theme.text, body, true)
    M.hit(page, x, ry, w, M.ROW, key, name, function() show(r.id) end)
  end

  return h
end

function M.programs_height(n) return math.max(1, n) * M.ROW + 2 end

--
-- Two values in a row's last two columns, clear of its arrow: what is read
-- and written, or received and sent. A heading says what they are with the
-- same call.
--
function M.pair(g, x, y, w, h, first, second, colour, face, ground)
  local ax, aw = ui.grid_column(w, 3)
  local bx, bw = ui.grid_column(w, 4)

  if first then M.line(g, x + ax + aw - 26, y, h, first, colour, face, true, ground) end
  M.line(g, x + bx + bw - 26, y, h, second, colour, face, true, ground)
end

function M.pair_heading(g, x, y, w, name, first, second)
  M.heading(g, x, y, w, name)
  M.pair(g, x, y, w, 20, first, second, theme.text_dim, ui.type("small"), theme.window)
end

--
-- A card of programs with what each moves both ways: `{ process, program,
-- rin, rout }`. A click runs `show` on the program's id; the kernel's own
-- (0) and one that has ended go nowhere. `heard` is false until the first
-- answer. Its height is `programs_height`.
--
function M.movers(g, page, x, y, w, list, heard, rate, show)
  local body = ui.type("body")

  ui.card_ground(g, x, y, w, M.programs_height(#list))

  if #list == 0 then
    M.line(g, x + 15, y + 1, M.ROW, heard and "Nothing now" or "Not read yet", theme.text_dim, body)
  end

  for i, r in ipairs(list) do
    local ry = y + 1 + (i - 1) * M.ROW
    local key = "program:" .. r.process

    ui.fold(g, x, ry, w, { h = M.ROW, name = r.program, goes = true, hot = page.hot == key,
                           first = i == 1, last = i == #list })
    M.pair(g, x, ry, w, M.ROW, rate(r.rin), rate(r.rout), theme.text, body)

    if r.process > 0 and r.alive ~= false then
      M.hit(page, x, ry, w, M.ROW, key, r.program, function() show(r.process) end)
    end
  end
end

--------------------------------------------------------------------------
-- Rows that open, and what is in them.
--------------------------------------------------------------------------

M.FOLD, M.FOLD_IN, M.FOLD_FOOT = 40, 4, 14     -- the row; above and under what it opens

-- What a page has open is kept in `open`, a program's settings; `changed`
-- is told which row opened or closed.
function M.opens(page, open, changed)
  page.open = open

  function page:toggle(key)
    open:set(key, not open[key])
    changed(key)
  end
end

--
-- A row of a card that opens where it is, `key` its name in the settings.
-- `o` holds `name`, `note`, `first`, `last` and `h`. Returns where what is
-- under it begins.
--
function M.fold(g, page, x, y, w, key, o)
  local h = o.h or M.FOLD
  local is = page.open[key]

  ui.fold(g, x, y, w, { h = h, name = o.name, note = o.note, open = is, hot = page.hot == key,
                        first = o.first, last = o.last and not is })
  M.hit(page, x, y, w, h, key, o.name, function() page:toggle(key) end)
  return y + h
end

M.FACT, M.FACT_GAP = 37, 12

-- How many columns facts stand in: two where four would be too narrow.
function M.across(w) return w < 700 and 2 or 4 end

-- Facts put in rows: `put` is handed each with its first column, its last
-- and its row. Returns how many rows there are.
local function flow(w, list, put)
  local of = M.across(w)
  local col, row = 1, 0

  for _, f in ipairs(list) do
    local span = math.min(f.span or 1, of)

    if col + span - 1 > of then col, row = 1, row + 1 end
    if put then put(f, col, col + span - 1, row, of) end
    col = col + span
  end

  return #list > 0 and row + 1 or 0
end

function M.facts_height(w, list)
  return math.max(0, flow(w, list) * (M.FACT + M.FACT_GAP) - M.FACT_GAP)
end

--
-- Facts in the grid, each a small name over its value: `{ name, value }`
-- with `span`, how many columns it takes; `path`, cut at its front; and
-- `act`, what a click on it does. Returns their height.
--
function M.facts(g, page, x, y, w, list)
  local body, small = ui.type("body"), ui.type("small")

  flow(w, list, function(f, first, last, row, of)
    local cx, cw = ui.grid_column(w, first, last, of)
    local fy = y + row * (M.FACT + M.FACT_GAP)

    M.line(g, x + cx, fy, 19, ui.fitted(f[1], cw, small), theme.text_dim, small)
    M.line(g, x + cx, fy + 19, 18, ui.fitted(f[2], cw, body, f.path), f.act and theme.accent or theme.text, body)
    if f.act then M.hit(page, x + cx, fy, cw, M.FACT, f[1], f[2], f.act) end
  end)

  return M.facts_height(w, list)
end

-- 2104 as "2,104".
function M.thousands(n)
  local s, more = ("%d"):format(n), 1

  while more > 0 do s, more = s:gsub("^(%d+)(%d%d%d)", "%1,%2") end

  return s
end

-- "Most in the last minute": the name of a peak at this pace.
function M.most_name(pace)
  return pace.span == "minute" and "Most in the last minute" or "Most in " .. pace.span
end

-- How many of the history's columns the processor was held in, and that in
-- words.
function M.held_columns(S)
  local n = 0

  for _, col in ipairs(S.held_h) do
    if col[1] then n = n + 1 end
  end

  return n
end

function M.slowed(S, pace)
  local n = M.held_columns(S)

  if n == 0 then return "Not in the last " .. pace.span end

  return ("%d s of the last %s"):format(math.max(1, n * pace.half // 2), pace.span)
end

return M
