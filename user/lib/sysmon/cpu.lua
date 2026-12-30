-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Processor page: how busy it is over the last minute,
-- each core's minute as a histogram, the programs using it most, and two
-- rows that open: what ran on each core, and what the processor is.
--
--   local page = use("/Kosmos/Libraries/sysmon/cpu.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     changed = function() end, show_program = function(id) end }
--   page:measure()       -- page.h
--   page:draw(g)
--
-- `open` keeps what is open: `cores`, `who` and `about`. Nothing here asks
-- a server anything: the page draws what the window's sample last heard.

local ui = use("/Kosmos/Libraries/ui.lua")
local pulse = use("/Kosmos/Libraries/pulse.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

-- The dark ground of the graphs that do not follow the look.
M.GRAPH_GROUND = 0xff16181d

-- The words for what this machine does not measure, in a measurement's
-- place and never as a nought (`sysmonitor.md`, *Sensors*).
M.UNMEASURED = "not measured on this machine"

-- What a feature is for, where its own name says nothing to most people.
local PLAIN = { ["VT-x on"] = "Virtual machines", ["VT-x"] = "Virtual machines",
                ["VT-x off"] = "Virtual machines (turned off)", EL2 = "Virtual machines",
                ["AES-NI"] = "AES", RDRAND = "random numbers" }

--
-- The processor's maker, model, rated clock and features, read once.
-- `full` is the maker's word and the model together. `lid` and `part` are
-- what its chip says: "Core i7-6700" is "i7-6700" there, and a processor
-- with no maker has its model's first word on the lid.
--
function M.processor(cores)
  local maker, model, rated = pulse.processor()
  local cores_words = ("%d %s"):format(cores, cores == 1 and "core" or "cores")
  local facts = cores_words

  if rated then facts = facts .. " \u{b7} rated " .. rated end

  local features, words = {}, {}

  for _, f in ipairs(pulse.processor_features()) do
    features[#features + 1] = PLAIN[f[1]] or f[1]
    words[#words + 1] = f[1]
  end

  local lid = (maker or "") ~= "" and maker or ((model or ""):match("^(%S+)") or "")
  local part = (maker or "") ~= "" and ((model or ""):match("(%S+)$") or ""):gsub("^Cortex%-", "") or ""

  local full = (("%s %s"):format((maker or ""):match("^%S+") or "", model or "")):match("^%s*(.-)%s*$")

  return { maker = maker, model = model, full = full ~= "" and full or "Not known", rated = rated,
           facts = facts, feature_words = table.concat(words, " \u{b7} "),
           can_do = #features > 0 and table.concat(features, ", ") or "Not known",
           lid = lid, part = part }
end

function M.new(spec)
  local S = spec.S
  local CORES = S.cores
  local pace = spec.pace
  local P = spec.processor or M.processor(CORES)
  local open = spec.open
  local INKS = ui.lanes.inks((sys.scheduler() or {}).band_names)
  local LANES = { inks = INKS, lane_h = 10, gap = 4, label_w = 34, face = ui.type("small") }
  local SCHEDULER = "/Kosmos/Apps/scheduler.lua"

  local page = { name = "cpu", title = "Processor", sub = P.full, w = spec.w, hits = {} }

  parts.opens(page, open, spec.changed)

  -- Many cores, closed, are eight across with twenty bars each.
  local function cells()
    local many = CORES > 8 and not open.cores
    local measured = open.cores and (S.cpu.speeds or S:hottest()) and true or false

    return { of = many and 8 or 4, bars = many and 20 or 30, tall = open.cores and 64 or 38,
             columns = S.columns, most = 100, notes = measured }
  end

  local function using()
    local out = {}

    for i = 1, math.min(3, #S.busiest) do out[i] = S.busiest[i] end

    return out
  end

  -- The scheduler's numbers, in words; "-" while one is not known.
  local function who_facts()
    local who, game = S.who_ran, S.game

    return {
      { "Changes of program", who.switches and parts.thousands(who.switches) .. " a second" or "-" },
      { "Longest wait for a key", who.keys_ms and ("%.2f ms"):format(who.keys_ms) or "-" },
      { "Game mode", not game and "-" or game.pid and "On for " .. tostring(game.title or game.pid) or "Off" },
      { "Priorities", "Open Scheduler\u{2026}", act = function()
          fs.send("/Running/wm", { type = "launch", program = SCHEDULER, wait = false })
          print("sysmon: cpu opens the Scheduler")
        end },
    }
  end

  local function who_height(w)
    LANES.w = w - 30
    return parts.FOLD_IN + ui.lanes.height(CORES, LANES) + 12 + parts.facts_height(w, who_facts()) + parts.FOLD_FOOT
  end

  -- What it can do has a line of its own where two columns are too few.
  local function long_list(w)
    local _, cw = ui.grid_column(w, 1, 2)

    return gfx.measure(P.can_do, ui.type("body")) > cw
  end

  local function limit() return S.hot.heat and S.hot.heat.limit_c end

  local function about_facts(w)
    local list = { { "Model", P.full, span = 2 }, { "Cores shown", tostring(CORES) },
                   { "Rated speed", P.rated or "Not known" },
                   { "Can do", P.can_do, span = long_list(w) and 4 or 2 } }

    if limit() then
      list[#list + 1] = { "Slows down at", ("%d \u{b0}C"):format(limit()) }
      list[#list + 1] = { "Slowed down", parts.slowed(S, pace()) }
    end

    return list
  end

  local function about_height(w)
    return parts.FOLD_IN + parts.facts_height(w, about_facts(w)) + parts.FOLD_FOOT
  end

  -- Where each part begins, from the top down.
  function page:measure()
    local m = {}
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y
    y = y + parts.top_height()

    if CORES > 1 then
      y = y + parts.HEAD_GAP
      m.heading = y
      y = y + parts.HEAD
      m.cores, m.cells = y, cells()
      m.cells_h = ui.levels.height(CORES, m.cells)
      m.cores_h = 1 + 11 + m.cells_h + 12 - 6 + parts.WHEN + 11 + 1
      y = y + m.cores_h
    end

    y = y + parts.HEAD_GAP
    m.using = y
    y = y + parts.HEAD
    m.programs, m.programs_n = y, #using()
    y = y + parts.programs_height(m.programs_n) + parts.HEAD_GAP

    m.folds = y
    m.who_h = open.who and who_height(m.w) or 0
    m.about_h = open.about and about_height(m.w) or 0
    m.folds_h = 2 + 2 * parts.FOLD + m.who_h + m.about_h

    self.h = y + m.folds_h + L.page_foot
    self.m = m
    return m
  end

  -- A program more or fewer moves what is under the list.
  function page:stale()
    local m = self.m

    return m.programs_n ~= #using() or (m.cells and m.cells.notes ~= cells().notes) or false
  end

  -- Where the graph of every core is, for a suite to point at.
  function page:graph_box() return parts.top_graph(self.m, true) end

  local function busy_words(v)
    return ("%d%% busy"):format(math.floor((v[1] or 0) + (v[2] or 0) + 0.5))
  end

  local function core_words(v)
    return ("%s, %d%% of it Kosmos itself"):format(busy_words(v), math.floor((v[1] or 0) + 0.5))
  end

  local function figures()
    local heat, ghz = S.hot.heat or {}, S:speed()
    local out = { { ("%d%%"):format(S:busy()), "Busy" } }

    if ghz then out[#out + 1] = { ("%.2f GHz"):format(ghz), "Speed" } end
    if heat.temp_c then out[#out + 1] = { ("%d \u{b0}C"):format(heat.temp_c), "Temperature" } end
    if heat.watts then out[#out + 1] = { ("%.0f W"):format(heat.watts), "Power" } end

    return out
  end

  -- A core's speed and temperature, whichever it has.
  local function core_note(c)
    local mhz, temp = S.cpu.speeds and S.cpu.speeds[c], S.temps[c]
    local speed = mhz and ("%.2f GHz"):format(mhz / 1000)
    local hot = temp and ("%d \u{b0}C"):format(temp)

    return speed and hot and speed .. " \u{b7} " .. hot or speed or hot
  end

  local function draw_cores(g, m)
    local words = open.cores and "Hide speed and heat" or "Show speed and heat"
    local list = {}

    parts.heading(g, m.x, m.heading, m.w, "Cores", words, 26)
    ui.arrow(g, m.x + m.w - 14 - 15, m.heading + 4, open.cores and "up" or "down")
    parts.hit(page, m.x, m.heading, m.w, parts.HEAD, "cores", words,
              function() page:toggle("cores") end)

    for c = 1, CORES do
      list[c] = { name = m.cells.of == 8 and tostring(c) or "Core " .. c,
                  value = ("%d%%"):format(S.cpu.user[c] + S.cpu.kernel[c]),
                  history = S.core[c], tell = core_words, note = m.cells.notes and core_note(c) or nil }
    end

    ui.card_ground(g, m.x, m.cores, m.w, m.cores_h)
    ui.levels.draw(g, m.x, m.cores + 12, m.w, list, m.cells)
    parts.when(g, m.x + 15, m.cores + 12 + m.cells_h + 6, m.w - 30, pace())
  end

  local function draw_who(g, m, y)
    local x, w = m.x, m.w

    LANES.cores, LANES.w, LANES.ground, LANES.background = CORES, w - 30, theme.track, theme.raised
    y = y + parts.FOLD_IN
    ui.lanes.draw(g, x + 15, y, w - 30, S.who_ran.lanes, LANES)
    parts.facts(g, page, x, y + ui.lanes.height(CORES, LANES) + 12, w, who_facts())
  end

  function page:draw(g)
    local m = self.m

    self.hits = {}

    parts.top(g, m.x, m.top, m.w, figures(), "100%", pace(), function(x, y, w, h)
      ui.history.draw(g, x, y, w, h, S.all, { mode = "area", columns = S.columns, tell = busy_words })
    end)

    if m.cores then draw_cores(g, m) end

    parts.heading(g, m.x, m.using, m.w, "Using it most")
    parts.programs(g, self, m.x, m.programs, m.w, using(), "processor", spec.show_program)

    ui.card_ground(g, m.x, m.folds, m.w, m.folds_h)

    local y = parts.fold(g, self, m.x, m.folds + 1, m.w, "who", { name = "What ran on each core", first = true })

    if open.who then draw_who(g, m, y) end
    y = parts.fold(g, self, m.x, y + m.who_h, m.w, "about", { name = "About this processor", last = true })
    if open.about then parts.facts(g, self, m.x, y + parts.FOLD_IN, m.w, about_facts(m.w)) end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- "8 cores \u{b7} 23% busy", for a suite.
  function page:heading()
    return ("%d %s \u{b7} %d%% busy"):format(CORES, CORES == 1 and "core" or "cores", S:busy())
  end

  --
  -- The first core's samples and its histogram's bars, for a suite to hold
  -- one to the other: how many samples to a bar, how many were ever taken,
  -- the samples kept and the bars drawn.
  --
  function page:bars_line()
    local per = S.columns // cells().bars
    local bars, written = ui.history.bars(S.core[1], S.columns, per)
    local samples = {}

    for i, s in ipairs(S.core[1]) do samples[i] = ("%d"):format((s[1] or 0) + (s[2] or 0)) end
    for i, b in ipairs(bars) do bars[i] = ("%d"):format(math.floor(b + 0.5)) end

    return ("%d to a bar of %d; samples %s; bars %s"):format(per, written or 0,
           table.concat(samples, " "), table.concat(bars, " "))
  end

  -- The words in the cores' cells that did not fit their column, for a suite.
  function page:cut_words()
    local spec_ = cells()
    local _, cw = ui.grid_column(self.m.w, 1, 1, spec_.of)
    local face = ui.type(spec_.of == 8 and "small" or "body")
    local out = {}

    for c = 1, CORES do
      local name = spec_.of == 8 and tostring(c) or "Core " .. c
      local note = spec_.notes and core_note(c) or ""

      if gfx.measure(name, face) + 6 + gfx.measure("100%", face) > cw
         or gfx.measure(note, ui.type("small")) > cw then
        out[#out + 1] = name
      end
    end

    return #out > 0 and table.concat(out, ", ") or "none"
  end

  -- How many cores have been read, and how many ticks of the first.
  local function lanes_read()
    local n = 0

    for c = 1, CORES do
      if S.who_ran.lanes[c] then n = n + 1 end
    end

    return n, S.who_ran.lanes[1] and #S.who_ran.lanes[1].bands or 0
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`),
  -- whether or not it is open.
  function page:rows()
    local cpu, heat = S.cpu, S.hot.heat
    local busy, split, speeds = {}, {}, {}

    for c = 1, CORES do
      local mhz = cpu.speeds and cpu.speeds[c]

      busy[#busy + 1] = ("%d:%d%%"):format(c, cpu.user[c] + cpu.kernel[c])
      split[#split + 1] = ("%d:%d/%d"):format(c, cpu.user[c], cpu.kernel[c])
      speeds[#speeds + 1] = mhz and ("%d:%.2f GHz"):format(c, mhz / 1000) or nil
    end

    local ghz, p, shape = S:speed(), pace(), cells()
    local read, ticks = lanes_read()
    local who, game = S.who_ran, S.game

    return {
      { 1, "The chip", ("%s | %s, drawn in This Machine"):format(P.lid, P.part) },
      { 2, "The model", P.model ~= "" and P.model or "-" },
      { 3, "How many processors", ("%d %s"):format(CORES, CORES == 1 and "processor" or "processors") },
      { 4, "The rated clock", P.rated and ("rated " .. P.rated) or "not said by this processor" },
      { 5, "The features", P.feature_words ~= "" and P.feature_words or "none said" },
      { 6, "How fast it runs now", ghz and ("%.2f GHz, now, across all cores"):format(ghz) or M.UNMEASURED },
      { 7, "The package's temperature", heat and heat.temp_c and ("%d \u{b0}C"):format(heat.temp_c) or M.UNMEASURED },
      { 8, "The package's power", heat and heat.watts and ("%.1f W"):format(heat.watts) or M.UNMEASURED },
      { 9, "Why it is held", heat and heat.limit_c
                              and (heat.held == "hot" and "held: too hot"
                                   or heat.held == "power" and "held: power limit" or "not held")
                              or M.UNMEASURED },
      { 10, "Each core busy", table.concat(busy, " ") },
      { 11, "Each core user/kernel", table.concat(split, " ") },
      { 12, "Each core's speed", #speeds > 0 and table.concat(speeds, " ") or M.UNMEASURED },
      { 13, "A histogram a core", ("%d of %d bars, %d high, %d samples taken"):format(
              CORES > 1 and CORES or 0, shape.bars, shape.tall, #S.core[1]) },
      { 14, "Speed and heat of each core", open.cores and "shown" or "hidden" },
      { 15, "The whole processor", ("one graph, over %d cores"):format(CORES) },
      { 16, "The heading", self:heading() },
      { 17, "The pace", p.menu:lower() },
      { 18, "The words under the history", p.ago .. ", Now" },
      { 96, "Who ran, the last two seconds", ("%d lanes, %d read, %d ticks each"):format(CORES, read, ticks) },
      { 97, "Switches a second", who.switches and tostring(who.switches) or "not counted yet" },
      { 98, "The keys' longest wait", who.keys_ms and ("%.2f ms"):format(who.keys_ms) or "not counted yet" },
      { 99, "Game mode", not game and "asked while this page shows"
                         or game.pid and ("on for %s"):format(tostring(game.title or game.pid)) or "off" },
    }
  end

  -- Each core's temperature, for `--tell`.
  function page:temperatures()
    local out = {}

    for c = 1, CORES do
      if S.temps[c] then out[#out + 1] = ("%d:%d \u{b0}C"):format(c, S.temps[c]) end
    end

    return #out > 0 and table.concat(out, " ") or M.UNMEASURED
  end

  page:measure()
  return page
end

return M
