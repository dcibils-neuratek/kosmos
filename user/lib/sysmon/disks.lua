-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Disks page: what every drive reads and writes together
-- over the last minute, each drive in a row that opens, the programs using
-- them most, and the last file each program used.
--
--   local page = use("/Kosmos/Libraries/sysmon/disks.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     bits = function() return bits end, changed = function(key) end,
--     show_program = function(id) end }
--   page:choose("/Home")      -- a drive's row opened, from outside
--
-- `open` keeps what is open: `disk_files`, and `disk:` with a drive's key
-- for each drive. The drive opened last is the one `rows` and `tell_line`
-- speak of. The page draws what the window's sample heard and asks nothing.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local SHOWN = 4                         -- the programs listed
local KIND = { disk = "Disk", usb = "USB stick", share = "Share", mem = "RAM disk" }

function M.new(spec)
  local S = spec.S
  local pace = spec.pace
  local bits = spec.bits
  local open = spec.open
  local page = { name = "disks", title = "Disks", w = spec.w, hits = {} }

  parts.opens(page, open, function(key)
    S.chosen_drive = key:match("^disk:(.+)") or S.chosen_drive
    spec.changed(key)
  end)

  local function rate(b) return files.rate(b, bits()) end
  local function meter(d) return d and S.drive[d.key] or {} end

  -- The drive opened last, or the first where that one has gone.
  local function chosen()
    for _, d in ipairs(S.drives) do
      if d.key == S.chosen_drive then return d end
    end

    return S.drives[1]
  end

  function page:choose(key)
    S.chosen_drive = key
    if not open["disk:" .. key] then open:set("disk:" .. key, true) end
  end

  local function list_of(d)
    local p = d and S.programs[d.key]

    return p and p.list or {}
  end

  -- A drive's name, with its place where another has the same name.
  local function name_of(d)
    for _, other in ipairs(S.drives) do
      if other ~= d and other.name == d.name then
        return ("%s, %s"):format(d.name, d.path:match("[^/]+$") or d.path)
      end
    end

    return d.name
  end

  -- How long a read and a write take, over the pace where there were any
  -- and since the start where not, and the share answered from memory.
  local function timings(s)
    local c = s.counts or {}

    local function takes(now, n, ticks, none)
      local ms = now or (n or 0) > 0 and (ticks or 0) / n / S.hz * 1000

      return ms and ("%.2f ms"):format(ms) or none
    end

    local asks = (c.cache_hits or 0) + (c.cache_misses or 0)
    local cache = s.cache or asks > 0 and c.cache_hits * 100 // asks

    return takes(s.read_ms, c.reads, c.read_counter_ticks, "Not yet read"),
           takes(s.write_ms, c.writes, c.write_counter_ticks, "Not yet written"),
           cache and cache .. "%" or "Nothing yet"
  end

  local function peaks(s)
    local p = ui.history.peaks(s.history or {})

    return p[1] or 0, p[2] or 0
  end

  local function drive_facts(d)
    local s = meter(d)
    local c = s.counts or {}
    local read, write, cache = timings(s)

    return {
      { "Where", d.sub or d.path, span = 2 },
      { "Read since start", files.size(c.read_bytes) },
      { "Written since start", files.size(c.write_bytes) },
      { "A read takes", read }, { "A write takes", write },
      { "Answered from memory", cache },
      { parts.most_name(pace()), rate(math.max(peaks(s))) },
    }
  end

  -- The programs moving something now, the most first.
  local function using()
    local out = {}

    for _, p in ipairs(S.disk_programs or {}) do
      if p.rin + p.rout > 0 and #out < SHOWN then out[#out + 1] = p end
    end

    return out
  end

  -- The last file of each program there is, by the program's name.
  local function last_files()
    local out = {}

    for _, p in ipairs(S.disk_programs or {}) do
      if p.alive and p.last then out[#out + 1] = { p.program, p.last, span = 2, path = true } end
    end

    table.sort(out, function(a, b)
      if a[1] ~= b[1] then return a[1] < b[1] end
      return a[2] < b[2]
    end)

    if #out == 0 then out[1] = { "No program", "Nothing yet", span = 2 } end

    return out
  end

  function page:measure()
    local m = { drives = {} }
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y
    y = y + parts.top_height() + parts.HEAD_GAP
    m.heading = y
    y = y + parts.HEAD
    m.card, m.card_h = y, 2 + #S.drives * parts.ROW

    for i, d in ipairs(S.drives) do
      m.drives[i] = open["disk:" .. d.key] and parts.FOLD_IN + parts.GRAPH + parts.FOLD_FOOT
                    + parts.facts_height(m.w, drive_facts(d)) + parts.FOLD_FOOT or 0
      m.card_h = m.card_h + m.drives[i]
    end

    y = y + m.card_h + parts.HEAD_GAP
    m.using = y
    y = y + parts.HEAD
    m.programs, m.list = y, using()
    y = y + parts.programs_height(#m.list) + parts.HEAD_GAP
    m.files = open.disk_files and last_files() or nil
    m.folds, m.folds_h = y, 2 + parts.FOLD + (m.files and parts.FOLD_IN + parts.facts_height(m.w, m.files)
                                                          + parts.FOLD_FOOT or 0)
    self.h = y + m.folds_h + L.page_foot
    self.m = m
    return m
  end

  -- Where the graph of every drive together is, for a suite to look at.
  function page:graph_box() return parts.top_graph(self.m) end

  -- Where each drive's row is, for a suite to press.
  function page:places()
    local m, out = self.m, {}
    local y = m.card + 1

    for i, d in ipairs(S.drives) do
      out[i] = { key = d.key, x = m.x + m.w // 2, y = y + parts.ROW // 2 }
      y = y + parts.ROW + (m.drives[i] or 0)
    end

    return out
  end

  local function moved(v) return ("%s read, %s written"):format(rate(v[1] or 0), rate(v[2] or 0)) end

  local function draw_drive(g, m, i, d, y)
    local s = meter(d)
    local body = ui.type("body")
    local top = y

    y = parts.fold(g, page, m.x, y, m.w, "disk:" .. d.key,
                   { name = name_of(d), h = parts.ROW, first = i == 1, last = i == #S.drives })

    if S:slow(d.key) or not s.counts then
      parts.pair(g, m.x, top, m.w, parts.ROW, nil, S:slow(d.key) and "Slow to answer" or "No data",
                 theme.text_dim, body)
    else
      parts.pair(g, m.x, top, m.w, parts.ROW, rate(s.rin), rate(s.rout), theme.text, body)
    end

    if m.drives[i] == 0 then return y end

    parts.graph(g, m.x + 15, y + parts.FOLD_IN, m.w - 30, nil, function(gx, gy, gw, gh)
      parts.two_way(g, gx, gy, gw, gh, s.history or {}, S.columns, moved)
    end)
    parts.facts(g, page, m.x, y + parts.FOLD_IN + parts.GRAPH + parts.FOLD_FOOT, m.w, drive_facts(d))
    return y + m.drives[i]
  end

  function page:draw(g)
    local m = self.m

    self.hits = {}

    parts.top(g, m.x, m.top, m.w, { { rate(S.disks.rin), "Reading", theme.io_in },
                                    { rate(S.disks.rout), "Writing", theme.io_out } },
              nil, pace(), function(x, y, w, h) parts.two_way(g, x, y, w, h, S.disks_h, S.columns, moved) end)

    parts.pair_heading(g, m.x, m.heading, m.w, "Drives", "Reading", "Writing")
    ui.card_ground(g, m.x, m.card, m.w, m.card_h)

    local y = m.card + 1

    for i, d in ipairs(S.drives) do y = draw_drive(g, m, i, d, y) end

    parts.pair_heading(g, m.x, m.using, m.w, "Using them most", "Reading", "Writing")
    parts.movers(g, self, m.x, m.programs, m.w, m.list, S.disk_programs, rate, spec.show_program)

    ui.card_ground(g, m.x, m.folds, m.w, m.folds_h)
    y = parts.fold(g, self, m.x, m.folds + 1, m.w, "disk_files",
                   { name = "Last file each program used", first = true, last = true })
    if m.files then parts.facts(g, self, m.x, y + parts.FOLD_IN, m.w, m.files) end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  function page:heading()
    local d = chosen()

    return d and ("%s, %s"):format(d.name, d.path) or "no drives"
  end

  --
  -- A line a sample, for a suite: the drive opened last and its busiest
  -- program, then the figures at the top and what each drive moves.
  --
  function page:tell_line()
    local d = chosen()

    if not d then return nil end

    local s, top = meter(d), list_of(d)[1]
    local each = {}

    for i, dd in ipairs(S.drives) do
      local m = meter(dd)

      each[i] = m.silent and "0/0" or ("%d/%d"):format(math.floor(m.rin or 0), math.floor(m.rout or 0))
    end

    return ("%s read %d B/s, wrote %d B/s; busiest %s %d %d; together %d/%d of %s")
           :format(d.key, math.floor(s.rin or 0), math.floor(s.rout or 0),
                   top and top.program or "-", top and math.floor(top.rin) or 0,
                   top and math.floor(top.rout) or 0,
                   math.floor(S.disks.rin), math.floor(S.disks.rout), table.concat(each, " "))
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    local d = chosen()

    if not d then
      local none = {}

      for n = 61, 74 do none[#none + 1] = { n, "The drives", "no drives" } end

      return none
    end

    local s = meter(d)
    local c = s.counts or {}
    local names, kinds, wheres, moving, silent, progs = {}, {}, {}, {}, {}, {}

    for i, dd in ipairs(S.drives) do
      local ms = meter(dd)

      names[i] = dd.name .. " " .. dd.path
      kinds[i] = ("%s %s, drawn in This Machine"):format(dd.path, dd.kind)
      wheres[i] = ("%s (%s)"):format(dd.name, dd.sub or dd.path)
      moving[i] = dd.path .. " " .. (ms.counts and (rate(ms.rin) .. "/" .. rate(ms.rout))
                                     or "says nothing of its reading and writing")
      if ms.silent then silent[#silent + 1] = dd.path end
    end

    for i, p in ipairs(list_of(d)) do
      progs[i] = ("%s %s/%s %s"):format(p.program, rate(p.rin), rate(p.rout), p.last or "-")
    end

    local read, write, cache = timings(s)
    local most_in, most_out = peaks(s)

    return {
      { 61, "The drives", table.concat(names, ", ") },
      { 62, "Each drive's picture", table.concat(kinds, "; ") },
      { 63, "Each drive's name and where", table.concat(wheres, ", ") },
      { 64, "Each drive's reading and writing", table.concat(moving, ", ") },
      { 65, "A drive that does not answer", #silent > 0 and (table.concat(silent, ", ")
                                               .. " says nothing of its reading and writing") or "every drive answers" },
      { 66, "The opened drive's row", ("%s | %s | %s | %s reading | %s writing"):format(
              KIND[d.kind] or "", d.name, d.sub or d.path, rate(s.rin or 0), rate(s.rout or 0)) },
      { 67, "The minute, reading over writing", ("%d columns, two ways"):format(#(s.history or {})) },
      { 68, "The peak each way", ("peak %s reading, %s writing"):format(rate(most_in), rate(most_out)) },
      { 69, "A read takes", read },
      { 70, "A write takes", write },
      { 71, "Cache answered", cache },
      { 72, "Read, written", files.size(c.read_bytes) .. " \u{b7} " .. files.size(c.write_bytes) },
      { 73, "Programs using it", #progs > 0 and table.concat(progs, ", ") or "nothing yet" },
      { 74, "Bytes or bits a second", bits() and "bits, from the dots" or "bytes, from the dots" },
    }
  end

  page:measure()
  return page
end

return M
