-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Heat and power page: the processor's temperature over
-- the last minute, each core's as a histogram, and two rows that open: the
-- power over the minute, and the processor's limits.
--
--   local page = use("/Kosmos/Libraries/sysmon/heat.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     changed = function(key) end }
--
-- `open` keeps what is open: `heat_power` and `heat_limits`. What this
-- machine does not measure is left out, and `rows` says that it is not
-- measured. The page draws what the window's sample heard and asks nothing.

local ui = use("/Kosmos/Libraries/ui.lua")
local cpu_page = use("/Kosmos/Libraries/sysmon/cpu.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local L = ui.layout

local M = {}

local UNMEASURED = cpu_page.UNMEASURED
local COLDEST, HOTTEST = 30, 100        -- a core's histogram, in degrees
local TOP = 105                         -- and the page's graph

local function degrees(v) return ("%d \u{b0}C"):format(math.floor(v + 0.5)) end
local function watts(v) return ("%.1f W"):format(v) end

function M.new(spec)
  local S = spec.S
  local CORES = S.cores
  local pace = spec.pace
  local open = spec.open
  local page = { name = "heat", title = "Heat and power", w = spec.w, hits = {} }

  parts.opens(page, open, spec.changed)

  local function heat() return S.hot.heat or {} end
  local function gpu_watts() return S.gpu_lib and S.gpu.watts or nil end

  -- A power graph's top: the limit where it is over all of it, or the next
  -- five watts.
  local function watts_top(list, limit)
    local most = ui.history.most(list)

    return limit and limit >= most and limit or math.max(5, math.ceil(most / 5) * 5)
  end

  local function figures()
    local h, b, out = heat(), S.battery, {}

    if h.temp_c then out[#out + 1] = { degrees(h.temp_c), "Processor" } end
    if h.watts then out[#out + 1] = { ("%.0f W"):format(h.watts), "Processor power" } end
    if gpu_watts() then out[#out + 1] = { watts(gpu_watts()), "Graphics power" } end
    if b then out[#out + 1] = { ("%d%%"):format(b.percent), "Battery, " .. tostring(b.state or "") } end

    return out
  end

  -- The graphs that open: the processor's power and the graphics chip's.
  local function powers()
    local h, out = heat(), {}

    if h.watts then
      out[#out + 1] = { "Processor", S.watts_h, watts_top(S.watts_h, h.burst_w or h.limit_w), h.limit_w }
    end

    if gpu_watts() then out[#out + 1] = { "Graphics", S.gpu_watts_h, watts_top(S.gpu_watts_h) } end

    return out
  end

  local function limits()
    local h, out = heat(), {}

    if h.limit_c then out[#out + 1] = { "Slows down at", degrees(h.limit_c) } end
    if h.limit_w then out[#out + 1] = { "Most power, for long", ("%.0f W"):format(h.limit_w) } end
    if h.burst_w then out[#out + 1] = { "Most power, briefly", ("%.0f W"):format(h.burst_w) } end
    if h.window_s then out[#out + 1] = { "Briefly means", ("%.0f seconds"):format(h.window_s) } end
    if h.limit_c then out[#out + 1] = { "Slowed down", parts.slowed(S, pace()), span = 2 } end

    return out
  end

  local function limits_note()
    local held = heat().held

    if held == "hot" then return "Slowed down, too hot" end
    if held == "power" then return "At its power limit" end

    return parts.held_columns(S) > 0 and "Slowed down for " .. parts.slowed(S, pace()) or "Not slowed down"
  end

  local function cells()
    local many = CORES > 8

    return { of = many and 8 or 4, bars = many and 20 or 30, tall = 38, columns = S.columns,
             least = COLDEST, most = HOTTEST }
  end

  -- The rows that open, those this machine has something for.
  local function folds(w)
    local out = {}

    if #powers() > 0 then
      out[1] = { "heat_power", "Power over the last " .. pace().span, 19 + parts.GRAPH }
    end

    if #limits() > 0 then
      out[#out + 1] = { "heat_limits", "Limits", parts.facts_height(w, limits()), note = limits_note() }
    end

    return out
  end

  -- The page's graph: the temperature, or the power where only that is
  -- measured; nil where neither is. Its samples, its most, its scale's
  -- word, its limit and its words under the pointer.
  local function main_graph()
    local h = heat()

    if h.temp_c then
      local top = math.max(TOP, h.limit_c and h.limit_c + 5 or 0)

      return S.heat_h, top, h.limit_c and "Slows down at " .. degrees(h.limit_c) or degrees(top),
             h.limit_c, degrees
    end

    local p = powers()[1]

    if p then return p[2], p[3], ("%.0f W"):format(p[3]), p[4], watts end
  end

  local FIGURES = 1 + 12 + 49 + 12      -- the top card without a graph

  function page:measure()
    local m = {}
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y
    y = y + (main_graph() and parts.top_height() or FIGURES)

    if S:hottest() then
      y = y + parts.HEAD_GAP
      m.heading = y
      y = y + parts.HEAD
      m.cores, m.cells = y, cells()
      m.cells_h = ui.levels.height(CORES, m.cells)
      m.cores_h = 1 + 11 + m.cells_h + 12 - 6 + parts.WHEN + 11 + 1
      y = y + m.cores_h
    end

    m.list = folds(m.w)

    if #m.list > 0 then
      y = y + parts.HEAD_GAP
      m.folds, m.folds_h = y, 2

      for _, f in ipairs(m.list) do
        f.h = open[f[1]] and parts.FOLD_IN + f[3] + parts.FOLD_FOOT or 0
        m.folds_h = m.folds_h + parts.FOLD + f.h
      end

      y = y + m.folds_h
    end

    self.h = y + L.page_foot
    self.m = m
    return m
  end

  -- Where the page's graph is, or nil.
  function page:graph_box()
    if main_graph() then return parts.top_graph(self.m, true) end
  end

  local function draw_filled(g, x, y, w, h, list, top, limit, say)
    ui.history.draw(g, x, y, w, h, list, { mode = "area", columns = S.columns, most = top,
                                           tell = function(v) return say(v[1] or 0) end })
    if limit and limit < top then parts.limit(g, x, y, w, h, limit / top) end
  end

  local function draw_cores(g, m)
    local list = {}

    parts.heading(g, m.x, m.heading, m.w, "Cores", ("%d to %d \u{b0}C"):format(COLDEST, HOTTEST), 26)

    for c = 1, CORES do
      list[c] = { name = m.cells.of == 8 and tostring(c) or "Core " .. c,
                  value = S.temps[c] and degrees(S.temps[c]) or "-", history = S.core_heat[c],
                  tell = function(v) return degrees(v[1] or 0) end }
    end

    ui.card_ground(g, m.x, m.cores, m.w, m.cores_h)
    ui.levels.draw(g, m.x, m.cores + 12, m.w, list, m.cells)
    parts.when(g, m.x + 15, m.cores + 12 + m.cells_h + 6, m.w - 30, pace())
  end

  local function draw_powers(g, x, y, w)
    for i, p in ipairs(powers()) do
      local cx, cw = ui.grid_column(w, i, nil, 2)

      parts.graph(g, x + cx, y, cw, ("%s, up to %.0f W"):format(p[1], p[3]), function(gx, gy, gw, gh)
        draw_filled(g, gx, gy, gw, gh, p[2], p[3], p[4], watts)
      end)
    end
  end

  function page:draw(g)
    local m = self.m
    local list, top, word, limit, say = main_graph()

    self.hits = {}

    if list then
      parts.top(g, m.x, m.top, m.w, figures(), word, pace(), function(x, y, w, h)
        draw_filled(g, x, y, w, h, list, top, limit, say)
      end)
    else
      ui.card_ground(g, m.x, m.top, m.w, FIGURES)
      ui.figures(g, m.x, m.top + 13, m.w, figures())
    end

    if m.cores then draw_cores(g, m) end
    if m.folds then ui.card_ground(g, m.x, m.folds, m.w, m.folds_h) end

    local y = (m.folds or 0) + 1

    for i, f in ipairs(m.list) do
      y = parts.fold(g, self, m.x, y, m.w, f[1], { name = f[2], note = f.note, first = i == 1, last = i == #m.list })

      if open[f[1]] and f[1] == "heat_power" then
        draw_powers(g, m.x, y + parts.FOLD_IN, m.w)
      elseif open[f[1]] then
        parts.facts(g, self, m.x, y + parts.FOLD_IN, m.w, limits())
      end

      y = y + f.h
    end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- The first line, when the page is shown: the package's now.
  function page:heading()
    local h = heat()

    if not h.temp_c then return "the package: " .. UNMEASURED end

    return ("the package: %d \u{b0}C%s"):format(h.temp_c, h.watts and (" \u{b7} %.1f W"):format(h.watts) or "")
  end

  local function said(v, form) return v and form:format(v) or UNMEASURED end

  function page:limits()
    local h = heat()

    return ("TjMax %s; PL1 %s; its window %s; PL2 %s"):format(said(h.limit_c, "%d \u{b0}C"),
           said(h.limit_w, "%.0f W"), said(h.window_s, "%.1f s"), said(h.burst_w, "%.0f W"))
  end

  -- What the page has on it here, for a suite: its figures, whether each
  -- core has a histogram, and its rows that open.
  function page:shape()
    local names, rows = {}, {}

    for i, f in ipairs(figures()) do names[i] = f[2] end
    for i, f in ipairs(folds(self.m.w)) do rows[i] = f[2] end

    return ("%s; %d histograms; %s"):format(#names > 0 and table.concat(names, ", ") or "nothing",
           S:hottest() and CORES or 0, #rows > 0 and table.concat(rows, ", ") or "nothing")
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    local h, b = heat(), S.battery
    local held = h.limit_c and limits_note():lower() or UNMEASURED

    return {
      { 7, "The package's temperature, against TjMax",
        h.temp_c and ("%d \u{b0}C, slows down at %s"):format(h.temp_c, said(h.limit_c, "%d \u{b0}C")) or UNMEASURED },
      { 8, "The package's power, against PL1 and PL2",
        h.watts and ("%.1f W, PL1 %s, PL2 %s"):format(h.watts, said(h.limit_w, "%.0f W"),
                                                    said(h.burst_w, "%.0f W")) or UNMEASURED },
      { 9, "What held it back", held },
      { 54, "The GPU's power", said(gpu_watts(), "%.2f W") },
      { 102, "The battery", b and ("%d%%, %s"):format(b.percent, tostring(b.state or "-"))
                            or "none on this machine" },
    }
  end

  page:measure()
  return page
end

return M
