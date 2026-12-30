-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Memory page: how much is used and free over the last
-- minute, the programs using it most, and two rows that open: what the
-- disks, the graphics and Nebula keep in memory, and Nebula's limits.
--
--   local page = use("/Kosmos/Libraries/sysmon/memory.lua").new{
--     S = S, w = 800, pace = function() return pace end, open = settings,
--     changed = function(key) end, show_program = function(id) end }
--
-- `open` keeps what is open: `mem_other` and `mem_kernel`. Nothing here
-- asks a server anything: the page draws what the window's sample heard.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
local L = ui.layout

local M = {}

local SHOWN = 5                         -- the programs listed

local function gb(mb) return mb and ("%.1f GB"):format(mb / 1024) or "-" end

-- Nebula's pools by the devices server's names, and what the page calls them.
local POOLS = { { "processes", "Programs" }, { "threads", "Threads" },
                { "endpoints", "Endpoints" }, { "spaces", "Spaces" } }

function M.new(spec)
  local S = spec.S
  local pace = spec.pace
  local open = spec.open
  local page = { name = "memory", title = "Memory", w = spec.w, hits = {} }

  parts.opens(page, open, spec.changed)

  local function nebula_bytes()
    local k = S.kernel or {}

    return S.nebula_bytes or (k.memory_kb and k.memory_kb * 1024) or nil
  end

  -- The programs with the most memory, Nebula among them.
  local function most()
    local out = {}
    local nb = nebula_bytes()

    for i, r in ipairs(S.largest) do out[i] = r end
    if nb then out[#out + 1] = { id = 0, name = "nebula", bytes = nb } end

    table.sort(out, function(a, b)
      if a.bytes ~= b.bytes then return a.bytes > b.bytes end
      return a.id < b.id
    end)

    for i = #out, SHOWN + 1, -1 do out[i] = nil end

    return out
  end

  -- How many of the drives' reads were answered from memory, in per cent.
  local function answered()
    local hits, asks = 0, 0

    for _, d in ipairs(S.drives) do
      local c = (S.drive[d.key] or {}).counts or {}

      hits, asks = hits + (c.cache_hits or 0), asks + (c.cache_hits or 0) + (c.cache_misses or 0)
    end

    return asks > 0 and ("%d%%"):format(hits * 100 // asks) or "Nothing yet"
  end

  local function gpu_words()
    local now = S.gpu_lib and S.gpu.now

    return now and ("%s in %d buffers"):format(files.size(S.gpu.bytes or 0), #(now.buffers or {})) or nil
  end

  local function other_facts()
    local nb = nebula_bytes()
    local list = { { "Disk reads answered from memory", answered(), span = 2 } }

    if gpu_words() then list[#list + 1] = { "Held by graphics", gpu_words() } end

    list[#list + 1] = { "Held by the kernel", nb and files.size(nb) or "-" }
    return list
  end

  local function pool(name)
    local n, of = S.totals[name], S.totals[name .. "_max"]

    return n and of and ("%s of %s"):format(parts.thousands(n), parts.thousands(of)) or "-"
  end

  local function pools()
    local list, t = {}, S.totals

    for i, p in ipairs(POOLS) do
      local share = (t[p[1]] or 0) / math.max(1, t[p[1] .. "_max"] or 1)

      list[i] = { name = p[2], value = pool(p[1]), share = share, warn = share > 0.9 }
    end

    return list
  end

  function page:measure()
    local m = {}
    local y = L.page_top

    m.x, m.w = parts.column(self.w)
    m.top = y
    y = y + parts.top_height() + parts.HEAD_GAP
    m.using = y
    y = y + parts.HEAD
    m.programs, m.list = y, most()
    y = y + parts.programs_height(#m.list) + parts.HEAD_GAP

    m.levels = { of = parts.across(m.w) }
    m.other_h = open.mem_other
                and parts.FOLD_IN + parts.facts_height(m.w, other_facts()) + parts.FOLD_FOOT or 0
    m.kernel_h = open.mem_kernel
                 and parts.FOLD_IN + ui.levels.height(#POOLS, m.levels) + parts.FOLD_FOOT or 0
    m.folds, m.folds_h = y, 2 + 2 * parts.FOLD + m.other_h + m.kernel_h

    self.h = y + m.folds_h + L.page_foot
    self.m = m
    return m
  end

  function page:graph_box() return parts.top_graph(self.m, true) end

  function page:draw(g)
    local m, t = self.m, S.totals

    self.hits = {}

    parts.top(g, m.x, m.top, m.w,
              { { gb(t.used_mb), "Used" }, { gb(t.used_mb and t.total_mb - t.used_mb), "Free" } },
              gb(t.total_mb), pace(), function(x, y, w, h)
      ui.history.draw(g, x, y, w, h, S.used_h, {
        mode = "area", columns = S.columns, most = t.total_mb or 1,
        colours = verdict.full(t) and { (ui.warning_colours()) } or nil,
        tell = function(v) return gb(v[1] or 0) .. " used" end })
    end)

    parts.heading(g, m.x, m.using, m.w, "Using it most")
    parts.programs(g, self, m.x, m.programs, m.w, m.list, "memory", spec.show_program, t.total_mb)

    ui.card_ground(g, m.x, m.folds, m.w, m.folds_h)

    local y = parts.fold(g, self, m.x, m.folds + 1, m.w, "mem_other",
                         { name = "Disk cache and graphics", first = true })

    if open.mem_other then parts.facts(g, self, m.x, y + parts.FOLD_IN, m.w, other_facts()) end
    y = parts.fold(g, self, m.x, y + m.other_h, m.w, "mem_kernel", { name = "Kernel limits", last = true })
    if open.mem_kernel then ui.levels.draw(g, m.x, y + parts.FOLD_IN, m.w, pools(), m.levels) end
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- "1940 of 8060 MB used · Nebula 64 MB", for a suite.
  function page:heading()
    local t, nb = S.totals, nebula_bytes()

    if not t.used_mb then return "memory not read yet" end

    return ("%d of %d MB used \u{b7} Nebula %s"):format(t.used_mb, t.total_mb, nb and files.size(nb) or "-")
  end

  function page:spaces()
    return ("%s of %s"):format(tostring(S.totals.spaces or "-"), tostring(S.totals.spaces_max or "-"))
  end

  -- The programs listed, in kilobytes and the most first, for a suite.
  function page:most_line()
    local out = {}

    for i, r in ipairs(most()) do out[i] = ("%s %d"):format(verdict.name_of(r), r.bytes // 1024) end

    return table.concat(out, ", ")
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    local t, nb = S.totals, nebula_bytes()
    local holders, caches = {}, {}

    for i, r in ipairs(S.largest) do holders[i] = ("%s %s"):format(r.name, files.size(r.bytes)) end

    for i, d in ipairs(S.drives) do
      local m = S.drive[d.key]

      caches[i] = ("%s %s"):format(d.path, (m and m.cache) and (m.cache .. "%") or "-")
    end

    local function told(n, name)
      return { n, name, ("%s of %s"):format(tostring(t[name] or "-"), tostring(t[name .. "_max"] or "-")) }
    end

    return {
      { 21, "Used, free and Nebula's", t.used_mb and ("%d of %d MB, %d free, Nebula %s; %d columns"):format(
              t.used_mb, t.total_mb, t.total_mb - t.used_mb, nb and files.size(nb) or "-", #S.used_h) or "-" },
      told(22, "threads"), told(23, "processes"), told(24, "endpoints"),
      { 34, "Who holds the most", #holders > 0 and table.concat(holders, ", ") or "-" },
      { 36, "Nebula's part", nb and ("holds %s"):format(files.size(nb)) or "-" },
      { 48, "The GPU's buffers", gpu_words() or "no GPU here" },
      { 71, "The drives' caches answered", #caches > 0 and table.concat(caches, ", ") or "no drives" },
    }
  end

  page:measure()
  return page
end

return M
