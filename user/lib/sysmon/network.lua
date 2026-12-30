-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Network page: what comes in and goes out over the last
-- minute, what the computer is connected by, the programs using it most,
-- and every connection in a row that opens.
--
--   local page = use("/Kosmos/Libraries/sysmon/network.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     bits = function() return bits end, changed = function(key) end,
--     show_program = function(id) end }
--
-- `open` keeps what is open: `net_wired` and `net_conns`. The network
-- server counts the machine's traffic and not an adapter's, so the adapter
-- in use shows the machine's. The page draws what the window's sample
-- heard and asks nothing.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local hardware = use("/Kosmos/Libraries/hardware.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local sample = use("/Kosmos/Libraries/sysmon/sample.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local SHOWN = 4                         -- the programs listed
local LINE = 28                         -- a connection

function M.new(spec)
  local S = spec.S
  local pace = spec.pace
  local bits = spec.bits
  local open = spec.open
  local page = { name = "network", title = "Network", w = spec.w, hits = {} }

  parts.opens(page, open, spec.changed)

  local function rate(b) return files.rate(b, bits()) end

  -- The settings of what the computer is connected by, or nil with no card.
  local function info()
    local i = S.net_info

    return i and i.card and i or nil
  end

  local function by_radio() return info() ~= nil and info().iface == "radio" end
  local function link() return info() and not by_radio() and hardware.link_words(info().wired_link) or nil end

  local function connected()
    if by_radio() then return true end

    return info() ~= nil and not info().wired_off and link() ~= "No link"
  end

  -- The header's word beside the page's name.
  function page:status() return connected() and "Connected" or "Not connected" end

  local function facts_line()
    local i = info()

    return i and ("%s \u{b7} MTU %d"):format(sample.address(i.address), i.mtu or 0) or "Not connected"
  end

  local function peaks()
    local p = ui.history.peaks(S.net_h)

    return p[1] or 0, p[2] or 0
  end

  local function dropped()
    local s = S.net_s or {}
    local n = (s.dropped_in or 0) + (s.dropped_out or 0)

    return n > 0 and parts.thousands(n) or "None"
  end

  local function adapter_facts()
    local i, s = info(), S.net_s or {}
    local list = { { "Card", S.card or "No network card", span = 2 },
                   { "Address", i and sample.address(i.address) or "None" } }

    if link() then list[#list + 1] = { "Link", link() } end
    if not connected() then return list end

    list[#list + 1] = { "Received since start", files.size(s.bytes_in) }
    list[#list + 1] = { "Sent since start", files.size(s.bytes_out) }
    list[#list + 1] = { "Packets", ("%s in, %s out"):format(sample.count(s.frames_in), sample.count(s.frames_out)) }
    list[#list + 1] = { "Dropped", dropped() }
    list[#list + 1] = { "Largest packet", parts.thousands(i.mtu or 0) .. " bytes" }
    list[#list + 1] = { parts.most_name(pace()), rate(math.max(peaks())) }
    return list
  end

  -- The programs with something open to somewhere, the busiest first.
  local function using()
    local talks, out = {}, {}

    for _, c in ipairs(S.conns) do
      if not c.waits then talks[c.process] = true end
    end

    for _, p in ipairs(S.net_programs or {}) do
      if (talks[p.process] or p.rin + p.rout > 0) and #out < SHOWN then out[#out + 1] = p end
    end

    return out
  end

  function page:measure()
    local m = {}
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y
    y = y + parts.top_height() + parts.HEAD_GAP
    m.heading = y
    y = y + parts.HEAD
    m.card = y
    m.facts_h = open.net_wired
                and parts.FOLD_IN + parts.facts_height(m.w, adapter_facts()) + parts.FOLD_FOOT or 0
    m.card_h = 2 + parts.ROW + m.facts_h
    y = y + m.card_h + parts.HEAD_GAP
    m.using = y
    y = y + parts.HEAD
    m.programs, m.list = y, using()
    y = y + parts.programs_height(#m.list) + parts.HEAD_GAP
    m.folds = y
    m.folds_h = 2 + parts.FOLD + (open.net_conns and parts.FOLD_IN + math.max(1, #S.conns) * LINE
                                                     + parts.FOLD_FOOT or 0)
    self.h = y + m.folds_h + L.page_foot
    self.m = m
    return m
  end

  -- Where the minute is, for a suite to look at.
  function page:graph_box() return parts.top_graph(self.m) end

  local function moved(v) return ("%s received, %s sent"):format(rate(v[1] or 0), rate(v[2] or 0)) end

  local function draw_adapter(g, m)
    local body = ui.type("body")
    local y = parts.fold(g, page, m.x, m.card + 1, m.w, "net_wired",
                         { name = by_radio() and "Wi-Fi" or "Ethernet", h = parts.ROW, first = true, last = true })

    if S:slow("network") then
      parts.pair(g, m.x, m.card + 1, m.w, parts.ROW, nil, "Slow to answer", theme.text_dim, body)
    elseif not connected() then
      parts.pair(g, m.x, m.card + 1, m.w, parts.ROW, nil, "Not connected", theme.text_dim, body)
    else
      parts.pair(g, m.x, m.card + 1, m.w, parts.ROW, rate(S.net.rin), rate(S.net.rout), theme.text, body)
    end

    if open.net_wired then parts.facts(g, page, m.x, y + parts.FOLD_IN, m.w, adapter_facts()) end
  end

  -- What a connection moves, in the room there is: both ways, or the most.
  local function moves(c, room, face)
    if c.rin + c.rout < 1 then return "Quiet" end

    local both = ("%s in, %s out"):format(rate(c.rin), rate(c.rout))

    if gfx.measure(both, face) <= room then return both end

    return c.rin >= c.rout and rate(c.rin) .. " in" or rate(c.rout) .. " out"
  end

  local function draw_connections(g, m, y)
    local body = ui.type("body")

    if #S.conns == 0 then parts.line(g, m.x + 15, y, LINE, "Nothing open", theme.text_dim, body) end

    for i, c in ipairs(S.conns) do
      local ly = y + (i - 1) * LINE
      local x = {}

      for k = 1, 3 do
        local cx, cw = ui.grid_column(m.w, k)

        parts.line(g, m.x + cx, ly, LINE, ui.fitted(k == 1 and c.program or k == 2 and c.to or c.state, cw, body),
                   k == 3 and theme.text_dim or theme.text, body)
        x[k] = cx
      end

      local right = m.w - 15
      local room = right - x[3] - gfx.measure(c.state, body) - 12

      parts.line(g, m.x + right, ly, LINE, moves(c, room, body), theme.text, body, true)
    end
  end

  function page:draw(g)
    local m = self.m

    self.hits = {}

    parts.top(g, m.x, m.top, m.w, { { rate(S.net.rin), "Receiving", theme.io_in },
                                    { rate(S.net.rout), "Sending", theme.io_out } },
              nil, pace(), function(x, y, w, h) parts.two_way(g, x, y, w, h, S.net_h, S.columns, moved) end)

    parts.pair_heading(g, m.x, m.heading, m.w, "Connected by", "Receiving", "Sending")
    ui.card_ground(g, m.x, m.card, m.w, m.card_h)
    draw_adapter(g, m)

    parts.pair_heading(g, m.x, m.using, m.w, "Using it most", "Receiving", "Sending")
    parts.movers(g, self, m.x, m.programs, m.w, m.list, S.net_programs, rate, spec.show_program)

    ui.card_ground(g, m.x, m.folds, m.w, m.folds_h)

    local y = parts.fold(g, self, m.x, m.folds + 1, m.w, "net_conns",
                         { name = "Every connection", note = ("%d open"):format(S.net_open or 0),
                           first = true, last = true })

    if open.net_conns then draw_connections(g, m, y + parts.FOLD_IN) end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- "Up 2 h 14 min" (row 85): under the Overview's sentence.
  function page:since() return "Up " .. sample.since(sys.ticks() // S.hz) end

  function page:heading() return ("%s | %s"):format(S.card or "No network card", facts_line()) end

  --
  -- A line a sample, for a suite: the machine's rates and its busiest
  -- connection, then each program's, its connections added up.
  --
  function page:tell_line()
    local top, by = S.conns[1], {}

    for i, p in ipairs(S.net_programs or {}) do
      by[i] = ("%s:%d:%d"):format(p.program:gsub("%s", "_"), p.count, math.floor(p.rin))
    end

    return ("in %d B/s, out %d B/s; %d open; busiest %s %d %d; by program %s")
           :format(math.floor(S.net.rin), math.floor(S.net.rout), S.net_open or 0,
                   top and top.program or "-", top and math.floor(top.rin) or 0,
                   top and math.floor(top.rout) or 0, #by > 0 and table.concat(by, " ") or "-")
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    local s, most_in, most_out = S.net_s or {}, peaks()
    local conns = {}

    for i, c in ipairs(S.conns) do
      conns[i] = ("%s to %s %s %s/%s"):format(c.program, c.to, c.state, rate(c.rin), rate(c.rout))
    end

    return {
      { 75, "The card's maker and model", S.card or "No network card" },
      { 76, "Its address and MTU", facts_line() },
      { 77, "In now, out now", rate(S.net.rin) .. " | " .. rate(S.net.rout) },
      { 78, "The minute, in over out", ("%d columns, two ways"):format(#S.net_h) },
      { 79, "The peak each way", ("peak %s in, %s out"):format(rate(most_in), rate(most_out)) },
      { 80, "Received", files.size(s.bytes_in) },
      { 81, "Sent", files.size(s.bytes_out) },
      { 82, "Packets in, out", sample.count(s.frames_in) .. " \u{b7} " .. sample.count(s.frames_out) },
      { 83, "Dropped", dropped() },
      { 84, "Connections", ("%d open%s"):format(S.net_open or 0,
              #conns > 0 and ": " .. table.concat(conns, ", ") or "") },
      { 85, "Since the machine started", self:since() },
      { 86, "Bytes or bits a second", bits() and "bits, from the dots" or "bytes, from the dots" },
    }
  end

  page:measure()
  return page
end

return M
