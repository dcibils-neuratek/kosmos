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

-- Words centred in a line `h` high; `right` puts their end at `x`.
function M.line(g, x, y, h, text, colour, face, right, ground)
  g:text(right and x - gfx.measure(text, face) or x, y + (h - gfx.height(face)) // 2, text,
         colour, ground or theme.raised, face)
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

-- Where `M.top`'s graph is under the card's top, with a scale's word.
M.TOP_GRAPH_Y, M.TOP_GRAPH_H = 1 + 12 + 49 + 12 + 15, M.TOP_GRAPH - 1 - 15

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

-- A fact: what it is, small, over its value. `last` is its last column.
function M.fact(g, x, y, w, i, last, name, value, colour)
  local cx, cw = ui.grid_column(w, i, last)
  local body = ui.type("body")

  M.line(g, x + cx, y, 19, name, theme.text_dim, ui.type("small"))
  M.line(g, x + cx, y + 19, 18, ui.fitted(value, cw, body), colour or theme.text, body)
end

M.FACT, M.FACT_GAP = 37, 12

return M
