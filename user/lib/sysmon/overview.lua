-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Overview: how the machine is, in a sentence; a row for
-- each part of it with its last minute; and the programs using it most.
--
--   local page = use("/Kosmos/Libraries/sysmon/overview.lua").new{
--     S = S, w = 800, processor = cpu_page.processor(cores), bits = function() ... end,
--     show_page = function(id) end, show_program = function(id) end }
--   page:measure()            -- page.h
--   page:draw(g)
--
-- A part this machine does not have has no row. The page draws what the
-- window's sample last heard and asks nothing.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local cpu_page = use("/Kosmos/Libraries/sysmon/cpu.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local UNMEASURED = cpu_page.UNMEASURED

local ROW, GRAPH_H = 48, 30
local STATE_H, STATE_GAP = 45, 14
local QUIET = 500 * 1024             -- a rate's graph is never drawn to less

-- The parts of a machine: the page each opens, its name and its icon.
M.PARTS = {
  { id = "cpu", name = "Processor", icon = "system" },
  { id = "memory", name = "Memory", icon = "table" },
  { id = "gpu", name = "Graphics", icon = "display" },
  { id = "disks", name = "Disks", icon = "drive" },
  { id = "network", name = "Network", icon = "network" },
  { id = "heat", name = "Heat and power", icon = "thermometer" },
}

-- Whether this machine has a part.
function M.has(S, id)
  if id == "gpu" then return S.gpu_lib ~= nil end
  if id == "disks" then return #S.drives > 0 end
  if id == "network" then return S.card ~= nil end

  if id == "heat" then
    local heat = S.hot.heat or {}

    return (heat.temp_c or heat.watts or S.battery) ~= nil
  end

  return true
end

function M.new(spec)
  local S = spec.S
  local bits = spec.bits
  local P = spec.processor
  local page = { name = "overview", title = "Overview", w = spec.w, hits = {} }

  local function rate(b) return files.rate(b, bits()) end
  local function percent(v) return ("%d%% busy"):format(math.floor(v + 0.5)) end

  local function gpu_busy() return (S.gpu.busy or 0) * 100 end

  local function two(first, second)
    return function(v) return ("%s %s, %s %s"):format(rate(v[1] or 0), first, rate(v[2] or 0), second) end
  end

  -- Each part's value now, and its graph.
  local PART = {
    cpu = {
      value = function() return percent(S:busy()) end, source = "cpu",
      graph = function() return S.all, { mode = "area", most = 100,
        tell = function(v) return percent((v[1] or 0) + (v[2] or 0)) end } end,
    },
    memory = {
      value = function()
        local t = S.totals

        return t.used_mb and ("%.1f of %.1f GB"):format(t.used_mb / 1024, t.total_mb / 1024) or "-"
      end,
      source = "machine",
      graph = function() return S.used_h, { mode = "area", most = S.totals.total_mb or 1,
        colours = verdict.full(S.totals) and { (ui.warning_colours()) } or nil,
        tell = function(v) return ("%.1f GB used"):format((v[1] or 0) / 1024) end } end,
    },
    gpu = {
      value = function() return percent(gpu_busy()) end, source = "gpu",
      graph = function() return S.gpu_h, { mode = "area", most = 100,
        tell = function(v) return percent(v[1] or 0) end } end,
    },
    disks = {
      value = function() return rate(S.disks.rin + S.disks.rout) end,
      graph = function() return S.disks_h, { mode = "two-way", least = QUIET,
        tell = two("read", "written") } end,
    },
    network = {
      value = function() return S.net_info and rate(S.net.rin + S.net.rout) or "No data" end, source = "network",
      graph = function() return S.net_h, { mode = "two-way", least = QUIET,
        tell = two("received", "sent") } end,
    },
    heat = {
      value = function()
        local heat = S.hot.heat or {}

        return heat.temp_c and ("%d \u{b0}C"):format(heat.temp_c)
               or heat.watts and ("%.0f W"):format(heat.watts) or ("%d%%"):format(S.battery.percent)
      end,
      graph = function()
        local temp = (S.hot.heat or {}).temp_c
        local words = temp and "%.0f \u{b0}C" or "%.0f W"

        return temp and S.heat_h or S.watts_h, { mode = "area", most = 105,
          tell = function(v) return words:format(v[1] or 0) end }
      end,
    },
  }

  -- The parts there are, and the page put together again when they change.
  local function present()
    local out = {}

    for _, p in ipairs(M.PARTS) do
      if M.has(S, p.id) then out[#out + 1] = p end
    end

    return out
  end

  -- The programs listed: by memory while memory is the trouble.
  local function most()
    if page.verdict.part ~= "memory" then return S.busiest, "processor" end

    local out = {}

    for i = 1, math.min(5, #S.largest) do out[i] = S.largest[i] end

    return out, "memory"
  end

  function page:measure()
    self.verdict = verdict.of(S:facts())
    self.parts = present()

    local m = {}
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.state = y
    y = y + STATE_H + STATE_GAP
    m.parts, m.parts_h = y, #self.parts * ROW + 2
    y = y + m.parts_h + parts.HEAD_GAP
    m.most = y
    y = y + parts.HEAD
    m.list, m.listed = y, #most()
    self.h = y + parts.programs_height(m.listed) + L.page_foot
    self.m = m
    return m
  end

  -- Judged again, once a sample. True when the page's height has changed.
  function page:stale()
    self.verdict = verdict.of(S:facts())

    local now = present()

    if #now ~= #self.parts or #most() ~= self.m.listed then return true end

    for i, p in ipairs(now) do
      if p ~= self.parts[i] then return true end
    end

    return false
  end

  -- "Show Cafesa3D": the program behind the sentence.
  local function draw_button(g, m, v)
    local body = ui.type("body")
    local words = "Show " .. verdict.name_of(v.program)
    local w = gfx.measure(words, body) + 2 * 14
    local x, y = m.x + m.w - 3 - w, m.state + (STATE_H - 31) // 2
    local ground = page.click_key == "show" and theme.line_soft or theme.raised

    g:fill_round(x, y, w, 31, ground, theme.radius.control)
    g:frame_round(x, y, w, 31, theme.line_soft, theme.radius.control)
    parts.line(g, x + 14, y, 31, words, theme.text, body, false, ground)
    parts.hit(page, x, y, w, 31, "show", words, function() spec.show_program(v.program.id) end)
    return w
  end

  local function draw_state(g, m)
    local v = page.verdict
    local big, small = ui.type("page"), ui.type("small")
    local x = m.x + 3
    local room = m.w - 6 - 18 - (v.program and draw_button(g, m, v) + 12 or 0)

    g:fill_round(x, m.state + 9, 8, 8, v.part and ui.warning_colours() or theme.good, 4)
    parts.line(g, x + 18, m.state, 26, ui.fitted(v.title, room, big), theme.text, big, false, theme.window)
    parts.line(g, x + 18, m.state + 26, 19, ui.fitted(v.words, room, small), theme.text_dim, small,
               false, theme.window)
  end

  local function draw_part(g, m, i, p)
    local part = PART[p.id]
    local y = m.parts + 1 + (i - 1) * ROW
    local body = ui.type("body")
    local nx, nw = ui.grid_column(m.w, 1)
    local vx, vw = ui.grid_column(m.w, 2)
    local gx, gw = ui.grid_column(m.w, 3, 4)
    local value = part.source and S:slow(part.source) and "Slow to answer" or part.value()
    local list, look = part.graph()

    ui.fold(g, m.x, y, m.w, { h = ROW, goes = true, hot = page.hot == p.id, first = i == 1,
                              last = i == #page.parts })
    g:line_icon(m.x + nx, y + (ROW - 15) // 2, p.icon, theme.text_dim)
    parts.line(g, m.x + nx + 27, y, ROW, ui.fitted(p.name, nw - 27, body), theme.text, body)

    value = ui.fitted(value, vw - 16, body)
    parts.line(g, m.x + vx, y, ROW, value, theme.text, body)

    if page.verdict.part == p.id then
      g:fill_round(m.x + vx + gfx.measure(value, body) + 8, y + (ROW - 8) // 2, 8, 8, ui.warning_colours(), 4)
    end

    look.columns = S.columns
    if look.mode == "two-way" then g:fill(m.x + gx, y + ROW // 2, gw - 26, 1, theme.line_soft) end
    ui.history.draw(g, m.x + gx, y + (ROW - GRAPH_H) // 2, gw - 26, GRAPH_H, list, look)
    parts.hit(page, m.x, y, m.w, ROW, p.id, p.name, function() spec.show_page(p.id, "part " .. p.id) end)
  end

  function page:draw(g)
    local m = self.m
    local list, by = most()

    self.hits = {}
    draw_state(g, m)
    ui.card_ground(g, m.x, m.parts, m.w, m.parts_h)
    for i, p in ipairs(self.parts) do draw_part(g, m, i, p) end

    parts.heading(g, m.x, m.most, m.w, by == "memory" and "Using memory most" or "Using the processor most")
    parts.programs(g, self, m.x, m.list, m.w, list, by, spec.show_program, S.totals.total_mb)
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- The rows there are, in their order, for a suite.
  function page:names()
    local out = {}

    for i, p in ipairs(self.parts) do out[i] = p.id end

    out[#out + 1] = "busiest"
    return table.concat(out, ", ")
  end

  -- Where each row is, in the page: `{ id, x, y, w, h }`.
  function page:places()
    local m, out = self.m, {}

    for i, p in ipairs(self.parts) do
      out[i] = { id = p.id, x = m.x, y = m.parts + 1 + (i - 1) * ROW, w = m.w, h = ROW }
    end

    out[#out + 1] = { id = "busiest", x = m.x, y = m.list, w = m.w, h = parts.programs_height(m.listed) }
    return out
  end

  -- What the page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    local heat, b, t = S.hot.heat, S.battery, S.totals
    local ghz = S:speed()
    local busy, top = {}, {}

    for c = 1, S.cores do busy[c] = ("%d:%d%%"):format(c, S.cpu.user[c] + S.cpu.kernel[c]) end
    for i, r in ipairs(S.busiest) do top[i] = ("%s %d%%"):format(r.name, r.pct) end

    local out = {
      { 1, "The chip", ("%s | %s, drawn in This Machine"):format(P.lid, P.part) },
      { 2, "The model", P.model ~= "" and P.model or "-" },
      { 6, "How fast it runs now", ghz and ("%.2f GHz"):format(ghz) or UNMEASURED },
      { 7, "The package's temperature", heat and heat.temp_c and ("%d \u{b0}C"):format(heat.temp_c) or UNMEASURED },
      { 8, "The package's power", heat and heat.watts and ("%.1f W"):format(heat.watts) or UNMEASURED },
      { 10, "Each core busy", table.concat(busy, " ") },
      { 13, "The processor's minute", ("one graph of %d columns"):format(S.columns) },
      { 97, "Switches a second", S.who_ran.switches and tostring(S.who_ran.switches) or "not counted yet" },
      { 100, "How busy the machine is", ("%d%%"):format(S:busy()) },
      { 54, "The GPU's power", S.gpu_lib and S.gpu.watts and ("%.1f W"):format(S.gpu.watts) or UNMEASURED },
      { 102, "The battery", b and ("%d%% %s"):format(b.percent, tostring(b.state or "")) or "none" },
      { 21, "Memory, used of total", t.used_mb and ("%d of %d MB"):format(t.used_mb, t.total_mb) or "-" },
      { 101, "How much memory is spoken for",
        t.used_mb and ("%d%%"):format(t.used_mb * 100 // math.max(1, t.total_mb)) or "-" },
      { 35, "The busiest by processor", #top > 0 and table.concat(top, ", ") or "-" },
    }

    local function add(n, name, value) out[#out + 1] = { n, name, value } end

    if S.gpu_lib then
      local s = S.gpu.now or {}

      add(42, "The card", tostring(S.gpu_model or s.model))
      add(43, "The card's rates", s.mhz and ("%d MHz"):format(s.mhz) or "-")
      add(45, "Busy", percent(gpu_busy()))
    end

    if S.card then
      add(75, "The card", tostring(S.card))
      add(77, "In now, out now", rate(S.net.rin) .. " | " .. rate(S.net.rout))
      add(78, "The minute, in over out", ("%d columns"):format(#S.net_h))
    end

    if #S.drives > 0 then
      local names, rates = {}, {}

      for i, d in ipairs(S.drives) do
        local drive = S.drive[d.key]

        names[i] = d.name .. " " .. d.path
        rates[i] = d.path .. " " .. (drive and (rate(drive.rin) .. "/" .. rate(drive.rout)) or "-")
      end

      add(61, "The drives", table.concat(names, ", "))
      add(64, "Each drive's reading and writing", table.concat(rates, ", "))
    end

    return out
  end

  page:measure()
  return page
end

return M
