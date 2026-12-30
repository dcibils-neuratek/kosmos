-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- System Monitor's Programs page: every program in one card, sorted by its
-- headings and searched by name, each in a row that opens where it is with
-- its last minute, what it uses and End.
--
--   local page = use("/Kosmos/Libraries/sysmon/processes.lua").new{
--     S = S, w = 800, pace = function() return pace end, cpu = fs.read("/Devices/cpu"),
--     bits = function() return bits end, changed = function(why) end,
--     tell = function() return x, y end }     -- or nil: say no places
--   page:tick(shown)          -- after each sample
--   page:select(id)           -- a program's row opened and brought into view
--   page:search(words)        -- only the programs with that in their names
--
-- `proctable.lua` has the rows, their order and the columns; this lays them
-- out and draws them. One row is open at a time: the one chosen. The
-- window hands the page `scroll` and `room`, the part of it in view, and
-- takes `wanted`, where the page asks to be scrolled to. The rows are built
-- a sample at a time from what was heard, and a repaint asks nothing.

local ui = use("/Kosmos/Libraries/ui.lua")
local proctable = use("/Kosmos/Libraries/proctable.lua")
local files = use("/Kosmos/Libraries/files.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local verdict = use("/Kosmos/Libraries/sysmon/verdict.lua")
local theme = ui.theme
local L = ui.layout

local M = {}

local ROW, HEAD = parts.ROW, 32         -- a program, and the headings
local NUMBER, GAP = 48, 10              -- a share's number, and what is before it
local ARROW = 33                        -- kept at a row's right end for its arrow

local memory_of = proctable.memory

-- What `list` has of the program `id`, or nil.
local function of(list, id)
  for _, p in ipairs(list or {}) do
    if p.process == id then return p end
  end
end

-- The graphics memory a program holds: its buffers and their bytes.
local function buffers(S, id)
  local n, bytes = 0, 0

  for _, b in ipairs(S.gpu_lib and S.gpu.now and S.gpu.now.buffers or {}) do
    if b.holder == id then n, bytes = n + 1, bytes + b.bytes end
  end

  return n, bytes
end

-- What a program holds elsewhere, in words for a suite: each drive with its
-- rates, its connections, and its graphics buffers.
function M.holdings(S, id)
  local drives, conns = {}, {}
  local net = of(S.net_programs, id)
  local n, bytes = buffers(S, id)

  for _, d in ipairs(S.drives or {}) do
    local r = of(S.programs[d.key] and S.programs[d.key].list, id)

    if r then drives[#drives + 1] = ("%s %s/%s"):format(d.path, files.rate(r.rin), files.rate(r.rout)) end
  end

  for _, c in ipairs(S.conns or {}) do
    if c.process == id then conns[#conns + 1] = c.to end
  end

  return {
    drives = #drives > 0 and table.concat(drives, ", ") or "none",
    connections = net and ("%d, %s in, %s out (%s)"):format(#conns, files.rate(net.rin), files.rate(net.rout),
                                                           table.concat(conns, ", ")) or "none",
    buffers = n > 0 and ("%d, %s"):format(n, files.size(bytes)) or S.gpu_lib and "none" or "No GPU",
  }
end

function M.new(spec)
  local S = spec.S
  local bits = spec.bits
  local changed = spec.changed
  local privilege, KERNEL_LEVEL = proctable.privilege(spec.cpu)
  local BANDS = (sys.scheduler() or {}).band_names or {}
  local body, small = ui.type("body"), ui.type("small")

  local page = { name = "processes", title = "Programs", w = spec.w, hits = {}, scroll = 0, room = 0,
                 built = nil, said = nil, said_at = 0, ended = nil }

  local declared = nil                  -- what each file declares, read once
  local list = proctable.new{ prefix = "sysmon: processes", cpu = spec.cpu,
                              on_choose = function(id) S:follow(id) end }
  local cols = list.columns

  page.table = list

  local function rate(b) return files.rate(b, bits()) end

  --------------------------------------------------------------------------
  -- The rows, and what is done to them.
  --------------------------------------------------------------------------

  local function say_nebula()
    for _, r in ipairs(list.list) do
      if r.synthetic and (r.kb or 0) > 0 then
        page.said_nebula = true
        print(("sysmon: processes nebula holds %d KB of %d KB"):format(r.kb,
              ((fs.read("/Devices/memory") or {}).total_mb or 0) * 1024))
      end
    end
  end

  -- An ended program seen to have left the list.
  local function see_ended()
    local e = page.ended

    if not e or e.gone then return end

    for _, r in ipairs(list.list) do
      if r.id == e.id and not r.exited then return end
    end

    e.gone = true
    print(("sysmon: process %d gone"):format(e.id))
  end

  function page:refresh()
    if self.built == S.proc_rows then return end

    self.built = S.proc_rows
    list:set(proctable.rows(S.proc_rows, { kernel = S.kernel, video = S.video, declared = declared,
                                           bands = BANDS, kernel_level = KERNEL_LEVEL,
                                           kernel_threads = S.procs.kernel_threads }))
    if not self.said_nebula then say_nebula() end
    see_ended()
  end

  function page:tick(shown)
    if not declared then declared = proctable.declared() end
    if shown then self:refresh() end
  end

  -- The header's words: how many run, or for four seconds what End did.
  function page:status()
    if self.said and sys.ticks() - self.said_at > 4 * S.hz then self.said = nil end

    return self.said or S.procs.count and ("%d running"):format(S.procs.count) or nil
  end

  function page:heading()
    return proctable.summary(S.procs.count, S.procs.threads, S.procs.kernel_threads,
                             S.totals.spaces, sys.ticks() // S.hz)
  end

  function page:chosen() return (list:chosen()) end

  -- Ends the program whose row is open; Nebula cannot be.
  function page:end_selected()
    local r = list:chosen()

    if not r or r.synthetic then return end

    local text, done = proctable.finish(r)

    if done then self.ended = { id = r.id, name = r.name } end

    self.said, self.said_at = text, sys.ticks()
    print("sysmon: processes: " .. text)
    changed("end")
  end

  -- A program's row opened, or none, and brought into view.
  local function choose(id)
    list:choose(id)
    page.reveal = id ~= nil
    if id then print("sysmon: strip " .. page:strip_words()) end
    changed(id and "program opened" or "program closed")
  end

  function page:select(id)
    self:refresh()
    choose(id)
  end

  function page:search(words)
    list:search(words)
    self.kept, self.wanted = nil, 0
    changed("search")
  end

  -- The up and down arrows open the row before or after.
  function page:key(c)
    if c ~= -1 and c ~= -2 then return false end

    local _, at = list:chosen()
    local to = at and at + (c == -1 and -1 or 1) or 1
    local r = list.shown[to]

    if r then choose(r.id) end

    return true
  end

  --------------------------------------------------------------------------
  -- What a row opens.
  --------------------------------------------------------------------------

  local function facts(r)
    local out = {}

    local function add(name, value, span, path)
      out[#out + 1] = { name, value, span = span, path = path }
    end

    local disk, net = of(S.disk_programs, r.id), of(S.net_programs, r.id)
    local n, bytes = buffers(S, r.id)

    add("Disks", disk and disk.rin + disk.rout > 0
                 and ("%s read, %s written"):format(rate(disk.rin), rate(disk.rout)) or "Not in use", 2)
    add("Network", net and ("%d open, %s in, %s out"):format(net.count, rate(net.rin), rate(net.rout))
                   or "Not in use", 2)
    add("File", proctable.file(r), S.gpu_lib and 2 or 4, true)
    if S.gpu_lib then add("Graphics memory", n > 0 and files.size(bytes) or "None", 2) end
    add("ID", tostring(r.id))
    add("Threads", tostring(r.threads or "-"))
    add("Core", r.synthetic and "All" or r.cpu and tostring(r.cpu + 1) or "-")
    add("Priority", proctable.priority(r))
    add("Draws with", proctable.draws(r))
    add("Runs as", (r.synthetic and "Kernel, " or "Program, ") .. privilege(r.level))
    return out
  end

  -- The height of what a row opens; End has a line of its own where the
  -- facts leave no room beside them.
  local function detail_height(r, w)
    local line = (parts.across(w) < 4 and not r.synthetic) and parts.FACT_GAP + parts.FACT or 0

    return parts.FOLD_IN + 19 + parts.GRAPH + 14 + parts.facts_height(w, facts(r)) + line + parts.FOLD_FOOT
  end

  local function draw_detail(g, m, r, y)
    local strip = S.strip
    local gy = y + parts.FOLD_IN

    local function graph(col, name, samples, most, say)
      local cx, cw = ui.grid_column(m.w, col, nil, 2)

      parts.graph(g, m.x + cx, gy, cw, name .. ", last " .. spec.pace().span, function(gx, gy_, gw, gh)
        ui.history.draw(g, gx, gy_, gw, gh, samples or {}, { mode = "area", columns = S.columns, most = most,
                                                            tell = function(v) return say(v[1] or 0) end })
      end)
    end

    graph(1, "Processor", strip.share, math.max(5, ui.history.most(strip.share or {})) * 1.15,
          function(v) return ("%.1f%%"):format(v) end)
    graph(2, "Memory", strip.memory, math.max(1, ui.history.most(strip.memory or {})) * 1.3,
          function(v) return files.size(v * 1024) end)

    local fy = gy + 19 + parts.GRAPH + 14
    local foot = y + detail_height(r, m.w) - parts.FOLD_FOOT

    parts.facts(g, page, m.x, fy, m.w, facts(r))
    if r.synthetic then return end

    local words = "End " .. ui.fitted(verdict.name_of(r), m.w // 2 - 90, body)
    local bw, bh = ui.button_size(words)
    local bx, by = m.x + m.w - 15 - bw, foot - bh

    g:button(bx, by, words, { pressed = page.click_key == "end" })
    parts.hit(page, bx, by, bw, bh, "end", words, function() page:end_selected() end)
    page:tell_at("end", bx + bw // 2, by + bh // 2)
  end

  --------------------------------------------------------------------------
  -- Where everything goes.
  --------------------------------------------------------------------------

  -- Keeps the open row where it is when a sample moves it in the order, and
  -- brings one just opened into view.
  local function follow_open(m)
    local y, h = m.open_y, m.open_h

    if not y then
      page.kept, page.reveal = nil, nil
      return
    end

    local kept = page.kept
    local top = page.scroll

    if page.reveal then
      if y + ROW + h > top + page.room then top = y + ROW + h - page.room + 8 end
      page.wanted = math.min(top, y - HEAD)
    elseif kept and kept.id == list.selected_id and kept.y ~= y
           and kept.y + ROW > top and kept.y < top + page.room then
      page.wanted = top + y - kept.y
    end

    page.kept, page.reveal = { id = list.selected_id, y = y }, nil
  end

  function page:measure()
    local m = {}

    m.x, m.w = parts.column(self.w)
    m.card = L.page_top
    m.rows = m.card + 1 + HEAD

    local r, at = list:chosen()

    m.open_h = at and detail_height(r, m.w) or 0
    m.open_y = at and m.rows + (at - 1) * ROW or nil
    m.card_h = 2 + HEAD + math.max(1, #list.shown) * ROW + m.open_h
    self.h = m.card + m.card_h + L.page_foot
    self.m = m
    follow_open(m)
    return m
  end

  -- The headings stay at the top of what is in view.
  local function head_y(m) return math.max(m.card + 1, page.scroll) end

  local CELL = { right = 0 }

  local function cell(g, r, key, y, colour, face, keep_end)
    CELL.role, CELL.keep_end = face, keep_end
    cols:cell(g, key, y + (ROW - gfx.height(face)) // 2, list.text_of(r, key), colour, theme.raised, CELL)
  end

  local function draw_row(g, m, r, y, first, last)
    local open = r.id == list.selected_id
    local key = "program:" .. r.id
    local dim = theme.text_dim

    ui.fold(g, m.x, y, m.w, { h = ROW, open = open, hot = page.hot == key, first = first, last = last and not open })
    parts.hit(page, m.x, y, m.w, ROW, key, verdict.name_of(r), function() choose(not open and r.id or nil) end)

    cell(g, r, "name", y, r.exited and dim or theme.text, open and ui.type("heading") or body)

    for _, k in ipairs({ "kind", "id", "threads", "core", "priority", "privilege", "draws" }) do
      cell(g, r, k, y, dim, body)
    end

    cell(g, r, "file", y, dim, body, r.from ~= nil)
    cell(g, r, "memory", y, theme.text, body)

    local c = cols:get("processor")

    if not c.x or c.x + c.w > CELL.right then return end

    local inner = c.w - (c.w > 120 and 20 or 8)
    local bar = inner - NUMBER - GAP

    if bar >= 24 then
      ui.levels.bar(g, c.x, y + (ROW - 6) // 2, bar, (r.tenths or 0) / 1000)
    end

    parts.line(g, c.x + inner, y, ROW, list.text_of(r, "processor"), theme.text, body, true)
  end

  local function draw_headings(g, m)
    local y = head_y(m)

    if y > m.card + 1 then g:fill(m.x + 1, y, m.w - 2, HEAD, theme.raised) end
    cols:headings(g, m.x + 15, y, HEAD - 1, CELL.right, theme.raised, list.sort_key, list.sort_down)
    g:fill(m.x + 1, y + HEAD, m.w - 2, 1, theme.line_soft)
  end

  local function head_hits(m)
    for _, c in ipairs(cols:shown(m.x + 15, CELL.right - m.x - 15)) do
      if c.x + c.w <= CELL.right then
        parts.hit(page, c.x - 4, head_y(m), c.w, HEAD, "column:" .. c.key, c.title, function()
          list:sort(c.key)
          page.kept = nil
          changed("sorted by " .. c.key)
        end)
      end
    end

    -- What is behind the headings is not pressed through them.
    parts.hit(page, m.x, head_y(m), m.w, HEAD, "headings", "Headings", function() end)
  end

  function page:draw(g)
    local m = self.m
    local seen = {}
    local y = m.rows

    self.hits = {}
    CELL.right = m.x + m.w - ARROW
    head_hits(m)
    ui.card_ground(g, m.x, m.card, m.w, m.card_h)

    if #list.shown == 0 then
      parts.line(g, m.x + 15, y, ROW, "No program by that name", theme.text_dim, body)
    end

    for i, r in ipairs(list.shown) do
      local h = ROW + (r.id == list.selected_id and m.open_h or 0)

      if y + h > self.scroll and y < self.scroll + self.room then
        draw_row(g, m, r, y, false, i == #list.shown)
        if h > ROW then draw_detail(g, m, r, y + ROW) end

        if y >= head_y(m) + HEAD - 1 and y + ROW <= self.scroll + self.room then
          seen[#seen + 1] = { r.id, y + ROW // 2 }
        end
      end

      y = y + h
    end

    draw_headings(g, m)
    cols:guide(g, head_y(m) + HEAD, math.min(y, self.scroll + self.room))
    self:tell_table(m, seen)
  end

  --------------------------------------------------------------------------
  -- The pointer.
  --------------------------------------------------------------------------

  local function on_headings(y) return y >= head_y(page.m) and y < head_y(page.m) + HEAD end

  -- A heading's edge dragged, or the arrows that move the columns: before
  -- anything else has the pointer.
  function page:grab(action, x, y)
    if cols.drag then return list:drag(action, x) end
    if action ~= "press" or not on_headings(y) then return false end

    return cols:arrows_press(x) or list:drag(action, x)
  end

  function page:mouse(action, x, y) return parts.mouse(self, action, x, y) end

  -- The menu a right click opens: the columns', over their headings.
  function page:context(_, y)
    if not on_headings(y) then return nil end

    print("sysmon: processes the headings' menu")
    return cols:menu()
  end

  --------------------------------------------------------------------------
  -- What it says for a suite.
  --------------------------------------------------------------------------

  local told = {}

  local function tell(what, line)
    if told[what] == line then return end

    told[what] = line
    print(("sysmon: %s %s"):format(what, line))
  end

  function page:tell_at(what, x, y)
    if not spec.tell then return end

    local ox, oy = spec.tell()

    tell(what .. " at", ("%d,%d"):format(ox + x, oy + y))
  end

  -- Where the headings, their edges and the rows in view are.
  function page:tell_table(m, seen)
    if not spec.tell or #list.list == 0 then return end

    local ox, oy = spec.tell()
    local at, edges, places = {}, {}, {}
    local hy = oy + head_y(m) + HEAD // 2

    for _, c in ipairs(cols:shown(m.x + 15, CELL.right - m.x - 15)) do
      at[#at + 1] = ("%s %d,%d"):format(c.key, ox + c.x + c.w // 2, hy)
      edges[#edges + 1] = ("%s@%d"):format(c.key, ox + c.x + c.w - 4)
    end

    for i, p in ipairs(seen) do places[i] = ("%d@%d"):format(p[1], oy + p[2]) end

    tell("processes headings", table.concat(at, "; "))
    tell("processes edges", ("%s, the table's right at %d"):format(table.concat(edges, " "), ox + CELL.right))
    tell("processes places", ("x %d; %s"):format(ox + m.x + 30, table.concat(places, " ")))

    if not self.told_rows then
      self.told_rows = true
      list:say_rows("rows")
    end
  end

  -- The open program's minute in words, and what it holds.
  function page:strip_words()
    local r, strip = list:chosen(), S.strip

    if not r then return "nothing chosen" end

    local share, mem = strip.share or {}, strip.memory or {}
    local held = M.holdings(S, r.id)

    return ("%d %s: share %d columns, now %d%%; memory %d columns, now %s; drives %s; connections %s; "
            .. "buffers %s"):format(
           r.id, r.name, #share, share[#share] and math.floor(share[#share][1] or 0) or 0,
           #mem, memory_of(r), held.drives, held.connections, held.buffers)
  end

  -- What this page shows, a row of the inventory each (`sysmonitor.md`).
  function page:rows()
    self:refresh()

    local chosen, at = list:chosen()
    local r = chosen or list.list[1] or {}
    local nebula = nil

    for _, row in ipairs(list.list) do
      if row.synthetic then nebula = row end
    end

    local function column(n, key)
      return { n, "Column " .. key, ("%s; %s"):format(cols:get(key).shown and "shown" or "hidden", r.id and list.text_of(r, key) or "-") }
    end

    return {
      { 19, "How many run", self:heading() },
      { 20, "What the last End did", self.said or self.ended and "ended " .. self.ended.name
                                   or "nothing ended yet" },
      column(25, "id"), column(26, "name"), column(27, "file"), column(28, "kind"),
      column(29, "privilege"), column(30, "draws"), column(31, "priority"), column(32, "core"),
      column(33, "threads"), column(34, "memory"), column(35, "processor"),
      { 36, "Nebula's own row", nebula and ("holds %s, %d threads, %s"):format(
              memory_of(nebula), nebula.threads or 0, privilege(nebula.level)) or "-" },
      { 37, "Sorted by", ("%s, %s, ties by id, empty cells last"):format(
              list.sort_key, list.sort_down and "descending" or "ascending") },
      { 38, "The columns", cols:text() },
      { 39, "The selection", chosen and ("%d %s, row %d of %d"):format(r.id, r.name, at or 0, #list.shown)
                             or "none" },
      { 40, "End", "in the row that opens, any process (needs processes)" },
      { 41, "Refresh", "in the dots' menu" },
    }
  end

  page:measure()
  return page
end

return M
