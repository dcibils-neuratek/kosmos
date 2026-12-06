-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon sysmon
-- kosmos: name System Monitor
-- kosmos: section System
-- kosmos: about Processors, memory, disks, network and GPU, as they are used
-- kosmos: needs network processes
-- Every monitor Kosmos has, in one window: the whole machine at a glance,
-- and a page for each part of it (`docs/sysmonitor.md`, drawn in
-- `docs/sysmonitor.html`).
--
--   wm sysmon                  the Overview
--   wm sysmon:cpu              the CPU page
--   wm sysmon:processes        the Processes page
--   wm sysmon:memory           the Memory page; heat, Heat and power
--   wm sysmon:gpu              the GPU page; disks, network the same
--   wm sysmon:disks /Home      the Disks page, that drive chosen
--   wm sysmon:--tell cpu       and a line a sample, for a suite
--
-- Diego, 22 November 2026: "i want to have 1 place to see all the system
-- complnents usage in a way i can see all at once, or specigic components
-- with specific graphs", and "i dont want to loose any of the metrics we
-- have now". **This was Monitor**, the processors in a window, and it is
-- the file, the name and the icon System Monitor keeps (decision 1): its
-- window is the CPU page now (`/Kosmos/Libraries/sysmon/cpu.lua`), with
-- each core's temperature added, and it opens on the Overview
-- (`sysmon/overview.lua`), which the Deskbar's meters open too. Step S3.
-- Process Viewer's table, band and End are its Processes page since S4
-- (`sysmon/processes.lua`), with the chosen process's minute under them;
-- GPU Monitor's, Disk Monitor's and Network Monitor's windows are its GPU,
-- Disks and Network pages since S5 (`sysmon/gpu.lua`, `disks.lua`,
-- `network.lua`); S9 retired those windows, and their names open the pages.
-- Memory and Heat and power are pages of their own since S6
-- (`sysmon/memory.lua`, `heat.lua`) - TjMax, PL1 and PL2 drawn for the
-- first time - and the CPU page has the Scheduler's lanes, by the kit's
-- `ui.lanes`, with switches a second, the keys' wait and game mode.
--
-- **The window is the thinnest layer** (*Kits supply, applications
-- orchestrate*): it counts nothing. Every number is the kernel's, a
-- driver's or a server's, every difference is `meters.lua`'s, every graph
-- the Series Kit's through `ui.history`, and what is asked when is
-- `sysmon/sample.lua`'s. This holds the sidebar, the header and the dots,
-- shows a page, and says what it shows with `--tell`.
--
-- **The sidebar always shows**, a row for each part of this machine with
-- a live number, and a row for each drive under Disks that opens the page
-- with that drive chosen. **The parts are the machine's**: the LLM, a
-- program, has no row here and stays in LLM Monitor (Diego, 24 November
-- 2026: "system monitor is for hardware components").
--
-- **What it may do** (decision 7): `needs network`, for the network's
-- counts, which Network Monitor held alone, and `needs processes`, for
-- End on the Processes page, which Process Viewer held alone - so one
-- window now holds both. Nothing it reads is secret: `sys.processes()` is
-- anyone's, and the authority to end a process is the one Process Viewer
-- had, used only by End.
--
-- **How often it samples is chosen in the dots' menu** (`roadmap.md` 6p):
-- every half second, second or two seconds, for every page at once, and a
-- history's sixty columns are that many of them.
--
-- **How far back every graph looks is chosen in the header** (S7): 1
-- minute, 10 minutes or 1 hour, for every page at once. The minute is the
-- pace's sixty columns; ten minutes and an hour are the Series Kit's
-- coarser steps, sixty columns of ten seconds and of a minute, each its
-- mean as the bar and its busiest second as a tick over it. They are kept
-- from the moment the window opens - an hour fills in an hour - and begun
-- again with the minute when the pace changes. The pointer over a column
-- says its time and its numbers.

local ui = use("/Kosmos/Libraries/ui.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme
local L = ui.layout
local sample = use("/Kosmos/Libraries/sysmon/sample.lua")
local cpu_page = use("/Kosmos/Libraries/sysmon/cpu.lua")
local overview_page = use("/Kosmos/Libraries/sysmon/overview.lua")
local processes_page = use("/Kosmos/Libraries/sysmon/processes.lua")
local gpu_page = use("/Kosmos/Libraries/sysmon/gpu.lua")
local disks_page = use("/Kosmos/Libraries/sysmon/disks.lua")
local network_page = use("/Kosmos/Libraries/sysmon/network.lua")
local memory_page = use("/Kosmos/Libraries/sysmon/memory.lua")
local heat_page = use("/Kosmos/Libraries/sysmon/heat.lua")

local ARGS = tostring(args or "")
local TELL = ARGS:find("%-%-tell") ~= nil     -- a line a sample, for its suite

local START = "overview"
local START_DRIVE = nil               -- `sysmon disks /Home`: the drive chosen

do
  local words = {}

  for word in ARGS:gmatch("%S+") do
    if word:sub(1, 1) ~= "-" then words[#words + 1] = word end
  end

  if words[1] then START = words[1]:lower() end
  START_DRIVE = words[2]
end

-- The counter's rate, for the window's clock and for every rate, read where
-- it is used as every piece of counter arithmetic here does
-- (`architecture.md` §5).
local CPU = fs.read("/Devices/cpu") or {}
local counter_hz = CPU.counter_hz or 62500000

--
-- The three paces, and what sixty columns of each come to. A second to
-- start with, every time the window opens: how often one window looks is
-- that window's to say, as a Terminal's text size is (`settings.lua`).
--
local PACES = {
  { half = 1, menu = "Update every 0.5 s", heading = "Last 30 seconds" },
  { half = 2, menu = "Update every 1 s",   heading = "Last minute" },
  { half = 4, menu = "Update every 2 s",   heading = "Last 2 minutes" },
}
local pace = PACES[2]
local bits = false

--
-- **The three windows of history** (S7): the minute, whose words are the
-- pace's, and the kit's two coarser steps, whose words are their own.
--
local SPANS = {
  { word = "1 min" },
  { word = "10 min", heading = "Last 10 minutes" },
  { word = "1 hour", heading = "Last hour" },
}
local span = 1

local function pace_ticks(p) return counter_hz * p.half // 2 end

local S = sample.new(counter_hz, 60)

S.pace_ticks = pace_ticks(pace)
S.span = 0                            -- the step every page draws: 0, 1 or 2
if START_DRIVE then S.chosen_drive = START_DRIVE end

local CORES = S.cores
local WIDE = CORES > 16 and CORES <= 32
local SIDE = 200                              -- the sidebar, `docs/sysmonitor.html`'s 206 less its rule
local MW = WIDE and 1180 or 680               -- a page

--------------------------------------------------------------------------
-- The pages, and the windows that show a part until its page is here.
--------------------------------------------------------------------------

local P = cpu_page.processor(CORES)
-- What the pages say over their graphs: the pace's words for the minute,
-- the span's for the longer two. `minute` is the pace's own, for a graph
-- that keeps only the minute (the Processes strip).
local function the_pace()
  if span == 1 then return pace end

  local w = SPANS[span]

  return { heading = w.heading, menu = pace.menu, half = pace.half, minute = pace }
end
local function in_bits() return bits end

local win, err                                -- the window, made once the pages say how tall
local side                                    -- the sidebar, made below
local drive_chosen                            -- forward: the Disks page's choice said in the sidebar

local pages = {
  cpu = cpu_page.new{ S = S, w = MW, pace = the_pace, processor = P },
  overview = overview_page.new{ S = S, w = MW, pace = the_pace, bits = in_bits, processor = P },
  processes = processes_page.new{ S = S, w = math.max(MW, processes_page.WIDTH), pace = the_pace,
                                  cpu = CPU, window = function() return win end },
  gpu = gpu_page.new{ S = S, pace = the_pace, prefix = "sysmon: gpu" },
  disks = disks_page.new{ S = S, pace = the_pace, bits = in_bits, prefix = "sysmon: disks",
                          on_choose = function(key) drive_chosen(key) end },
  network = network_page.new{ S = S, w = math.max(MW, network_page.WIDTH), pace = the_pace, bits = in_bits },
  memory = memory_page.new{ S = S, w = MW, pace = the_pace },
  heat = heat_page.new{ S = S, w = MW, pace = the_pace },
}

-- How wide each page is: its own `w`, the window's width the sidebar and it.
-- That is the narrowest it is drawn: a window a person grows with the grip
-- lays the page out again at the width it was given (`natural_w` kept).
for _, page in pairs(pages) do
  page.w = page.w or MW
  page.natural_w = page.w
end

-- The pages in the order `--tell` says them: the Network page's last,
-- whose row 86 is what a suite waits for.
local TOLD = { "overview", "cpu", "memory", "heat", "processes", "gpu", "disks", "network" }

local showing = pages[START] and START or "overview"

print(("sysmon: processor %s | %s | %s"):format(P.maker, P.model, P.facts))
print("sysmon: features " .. P.feature_words)
print(("sysmon: chip %s | %s, %d square"):format(P.lid, P.part, pages.cpu.chip_size))

if not S.gpu_lib then print("sysmon: no GPU tile: " .. tostring(S.gpu_why or "no GPU library")) end

--------------------------------------------------------------------------
-- The sidebar: a row a part, each with its number now.
--------------------------------------------------------------------------

local function rate(b) return files.rate(b, bits) end

local function side_items()
  local cpu = S.cpu
  local t = S.totals
  local items = {
    { id = "overview", name = "Overview" },
    { gap = true },
    { heading = true, name = "Hardware" },
    { id = "cpu", name = "CPU", note = cpu.taken[1] and ("%d%%"):format(S:busy()) or nil },
    { id = "memory", name = "Memory", note = t.used_mb and ("%.1f GB"):format(t.used_mb / 1024) or nil },
    { id = "processes", name = "Processes", note = S.alive > 0 and tostring(S.alive) or nil },
  }

  if S.gpu_lib then
    items[#items + 1] = { id = "gpu", name = "GPU",
                          note = ("%d%%"):format(math.floor((S.gpu.busy or 0) * 100 + 0.5)) }
  end

  if #S.drives > 0 then
    items[#items + 1] = { id = "disks", name = "Disks" }

    for _, d in ipairs(S.drives) do
      local m = S.drive[d.key]

      items[#items + 1] = { id = "drive:" .. d.key, name = d.name, indent = true,
                            note = m and not m.silent and rate(m.rin + m.rout) or nil }
    end
  end

  if S.card then
    items[#items + 1] = { id = "network", name = "Network", note = rate(S.net.rin + S.net.rout) }
  end

  local heat = S.hot.heat

  items[#items + 1] = { id = "heat", name = "Heat and power",
                        note = heat and heat.temp_c and ("%d °C"):format(heat.temp_c) or nil }
  return items
end

side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = 400, items = side_items(),
                   selected = showing, follow = { "left", "top", "bottom" } }

--
-- **Chosen by the pointer only, until every row is a page** (S9): the
-- arrows choose as they land, and a row whose page is not here yet opens
-- another window - so an arrow held down the list would open five.
--
side.focusable = false

-- How tall the sidebar's rows are, for the window's height.
local function side_need()
  local last = side.items[#side.items]
  local y, h = side:row_of(last.id)

  return (side.y - L.head) + (y or 0) + (h or 0) + L.page_foot
end

--
-- **The size a person chose, kept** (Diego, 23 November 2026: "system
-- monitor is not resizing its contents when i resize the window"). Each
-- page was laid out once at the width it was made with, so a window grown
-- by the grip showed the same page in a corner of it. A size from the grip
-- is kept as `chosen` and every page is laid out at it from then on, never
-- narrower than its own nor shorter than it and the sidebar need. `echoes`
-- counts the resizes this asked for whose `resize` event has not come: the
-- window manager posts one for each it grants, in order, so those are this
-- window's own. Told by the size instead, two quick pages made the first
-- one's echo look like a person's, and the window kept it.
--
local chosen_w, chosen_h
local echoes = 0

local function height()
  local need = math.max(side_need(), pages[showing].h)

  return chosen_h and math.max(chosen_h, need) or need
end

local function width()
  local need = SIDE + pages[showing].natural_w

  return chosen_w and math.max(chosen_w, need) or need
end

win, err = ui.window{ title = "System Monitor", w = width(), h = L.head + height(), x = 90, y = 130,
                      header = true }

if not win then
  print("sysmon: " .. tostring(err))
  return
end

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = L.head + height(),
                             follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "System Monitor",
         theme.text, nil, "title")
end

side.h = height() - 2

--------------------------------------------------------------------------
-- The header: the page's name, what the two colours mean, and the dots.
--------------------------------------------------------------------------

-- What a page's two colours mean: the processors' user and kernel, a
-- drive's reading and writing, the network's in and out.
local function make_legend(parts)
  local v = ui.view{ w = 2 * (10 + 6) + 14 + gfx.measure(parts[1][2]) + gfx.measure(parts[2][2]), h = 26 }

  function v:draw(g)
    local y = (self.h - 10) // 2
    local ty = (self.h - gfx.height()) // 2
    local x = 0

    for _, part in ipairs(parts) do
      g:fill_round(x, y, 10, 10, part[1], 3)
      x = x + 10 + 6
      g:text(x, ty, part[2], theme.text_dim, theme.raised, "ui")
      x = x + gfx.measure(part[2]) + 14
    end
  end

  return v
end

local legend = make_legend({ { cpu_page.USER_COL, "User" }, { cpu_page.KERNEL_COL, "Kernel" } })
local legend_io = make_legend({ { theme.io_in, "Read" }, { theme.io_out, "Write" } })
local legend_net = make_legend({ { theme.io_in, "In" }, { theme.io_out, "Out" } })

-- Declared here and defined with the sampling, which is what they change.
local set_pace, set_bars, set_per_core, set_bits, set_span, show, refresh
local paced_at = sys.ticks()
local told_ticks = 0                  -- how long `--tell` has taken since `paced_at`

local more = ui.iconbutton{ icon = "more" }

-- The history's window, beside the dots, for every page (S7).
local spans = ui.segments{ items = { SPANS[1].word, SPANS[2].word, SPANS[3].word }, on = span,
                           name = "History", on_change = function(_, i) set_span(i) end }

-- The Processes page's one action, in the header while it shows: the
-- process chosen ended, said in the header's line at once.
local end_button

end_button = ui.button{ text = "End", on_click = function()
  pages.processes:end_selected()
  refresh()
end }

-- Rebuilt on every press, so each mark is on what is in use.
more.on_click = function()
  local items = {}

  for _, p in ipairs(PACES) do
    items[#items + 1] = { text = p.menu, mark = (p == pace),
                          on_choose = function() set_pace(p) end }
  end

  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Show core bars", mark = pages.cpu.show_bars,
                        on_choose = function() set_bars(not pages.cpu.show_bars) end }

  if pages.cpu.machine then
    items[#items + 1] = { text = "Graph per core", mark = pages.cpu.per_core,
                          on_choose = function() set_per_core(not pages.cpu.per_core) end }
  end

  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Show bits/s", mark = bits,
                        on_choose = function() set_bits(not bits) end }

  -- Process Viewer's Refresh, on its page: a sample now (row 41).
  if showing == "processes" then
    items[#items + 1] = { text = "Refresh", on_choose = function() refresh(true) end }
  end

  local mx = more:in_window()
  local m = win:open_menu(win.origin_x + mx, win.origin_y + L.head, items)

  -- Where the menu is, and how many samples the pace in use has taken in
  -- how long by the counter - which is what `tools/run_sysmon.py` holds
  -- to the pace, since the words above the history could say a second
  -- while the clock kept another.
  if m then
    print(("sysmon: more menu at %d,%d, %d wide, rows of %d; %d samples in %.1f s, %.1f s of it telling")
          :format(m.x, m.y, m.w, m.row, S.samples, (sys.ticks() - paced_at) / counter_hz,
                  told_ticks / counter_hz))
  end
end

local header = ui.header{ x = SIDE, y = 0, w = pages[showing].w, title = pages[showing].title,
                          right = { legend, legend_io, legend_net, end_button, spans, more },
                          title_bar = true }

-- What the header holds on each page: the processors' colours where there
-- are graphs of them, a drive's and the network's on theirs, End with the
-- machine's line on Processes. How long the machine has been up (row 85)
-- is the Overview's own last line.
local function header_for(id)
  legend.hidden = (id ~= "overview" and id ~= "cpu") or nil
  legend_io.hidden = (id ~= "disks") or nil
  legend_net.hidden = (id ~= "network") or nil
  end_button.hidden = (id ~= "processes") or nil
  header.sub = id == "processes" and pages.processes:summary() or nil
end

header_for(showing)

--------------------------------------------------------------------------
-- The page shown, as one view; on the Overview a click on a tile opens its
-- part, on the release over the tile it was pressed on.
--------------------------------------------------------------------------

local body = ui.view{ x = SIDE, y = L.head, w = pages[showing].w, h = pages[showing].h }

-- A page that takes the pointer and the keys itself - Processes' table -
-- is a view of its own in the body, there only while its page shows.
for id, page in pairs(pages) do
  if page.view then
    body:add(page.view)
    page.view.hidden = (id ~= showing) or nil
  end
end

--
-- **Every word a page draws selects by a drag** and copies with Control-C
-- (`docs/clipboard.md` C3): the page's drawing goes through the kit's
-- selection (`sel:through`), so its numbers, its headings and its cards'
-- words are pieces in the order they were drawn, without the eight files
-- knowing. The Processes page is a view of its own and has a selection of
-- its own (`page.sel`); the window answers Copy and Select All for
-- whichever page shows (`win.on_edit`, below), since the body is never
-- focused and the Processes table, when it is, has no `edit`.
--
local sel = ui.selection()

local function selection()
  return pages[showing].sel or sel
end

local painted = { ticks = 0, kb = 0 }
local hover = nil                     -- { x, y, words }: the column under the pointer
local open_part                       -- forward: a tile and the sidebar call it

-- Where everything a suite presses is, in the window: once at the first
-- paint, and the tiles again whenever they are laid out again.
local told_tiles = nil

local function say_where()
  local mx, my = more:in_window()

  print(("sysmon: window at %d,%d; more at %d,%d"):format(
        win.origin_x or 0, win.origin_y or 0, mx + more.w // 2, my + more.h // 2))

  local sx, sy = spans:in_window()

  print(("sysmon: history at %d,%d, %d wide, %d segments"):format(sx, sy + spans.h // 2,
        spans.w, #spans.items))
end

-- The sidebar's rows, said again whenever the set of them changes: a
-- stick's row arrives when it is plugged in, after the first paint, and
-- a suite that read the rows once would not have it to click.
local told_side = nil

local function say_side()
  local ids = {}

  for _, it in ipairs(side.items) do
    if it.id and not it.heading then ids[#ids + 1] = it.id end
  end

  local key = table.concat(ids, " ")

  if key == told_side then return end

  told_side = key

  for _, id in ipairs(ids) do
    local y, h = side:row_of(id)

    print(("sysmon: sidebar %s at %d,%d"):format(id, side.x + side.w // 2, side.y + y + h // 2))
  end
end

local function say_tiles()
  if showing ~= "overview" then return end

  local key = {}

  for _, t in ipairs(pages.overview.tiles) do
    key[#key + 1] = ("%s at %d,%d %dx%d"):format(t.id, body.x + t.x, body.y + t.y, t.w, t.h)
  end

  key = table.concat(key, "; ")

  if key ~= told_tiles then
    told_tiles = key
    print("sysmon: tiles " .. key)
  end
end

function body:draw(g)
  -- Below a page shorter than the window a person chose, the window's own.
  if self.h > pages[showing].h then
    g:fill(0, pages[showing].h, self.w, self.h - pages[showing].h, theme.window)
  end

  if not self.told and more.x then
    say_where()
    self.told = true
  end

  if self.told then say_side() end

  say_tiles()

  -- What a paint costs, by the counter and the collector, for `--tell`.
  local t0, kb = sys.ticks(), collectgarbage("count")

  local page = pages[showing]

  ui.history.forget()
  if page.draw then page:draw(sel:through(g)) end

  painted.ticks, painted.kb = sys.ticks() - t0, collectgarbage("count") - kb

  -- The column under the pointer, said beside it (S7).
  if hover and hover.words then
    local tw = gfx.measure(hover.words) + 20
    local th = 24
    local hx = math.max(4, math.min(hover.x - self.x + 12, self.w - tw - 4))
    local hy = hover.y - self.y + 18

    if hy + th > self.h - 4 then hy = hover.y - self.y - th - 8 end

    g:fill_round(hx, hy, tw, th, theme.raised, 6)
    g:frame_round(hx, hy, tw, th, theme.line_soft, 6)
    g:text(hx + 10, hy + (th - gfx.height()) // 2, hover.words, theme.text, theme.raised, "ui")
  end
end

--
-- A press and a drag select, as well as press what they land on: a press
-- and a release in one place is still a click - a tile opened, a drive
-- chosen, the Scheduler's link - and a press that became a selection
-- opens nothing.
--
function body:mouse(action, x, y)
  local page = pages[showing]

  -- Below the Processes page, in a window grown taller: nothing drawn there.
  if page.sel then return false end

  local selected = false

  if action == "press" or action == "move" then selected = sel:pointer(action, x, y) end

  if action == "release" and sel:range() then
    page.click_key, page.click_act = nil, nil
    self.click_key, self.click_act = nil, nil
    return true
  end

  local handled = false

  if page.mouse then
    handled = page:mouse(action, x, y)
  elseif showing == "overview" then
    handled = ui.click(self, action, x, y, function(px, py)
      local t = pages.overview:tile_at(px, py)

      if t then return t.id, function() open_part(t.opens, "tile " .. t.id) end end

      return nil
    end)
  end

  return handled or selected
end

--------------------------------------------------------------------------
-- What the window says with `--tell`: every row of the inventory each page
-- shows, and what a sample cost (`sysmonitor.md`, *How it is tested* and
-- *The busiest path*).
--------------------------------------------------------------------------

local function ms(ticks) return ticks * 1000 / counter_hz end

local function tell_rows()
  for _, name in ipairs(TOLD) do
    for _, r in ipairs(pages[name]:rows()) do
      print(("sysmon: row %d %s: %s = %s"):format(r[1], name, r[2], r[3]))
    end
  end

  -- Row 85, the Overview's last line.
  print(("sysmon: row 85 overview: The header, since the machine started = %s"):format(pages.network:since()))

  print("sysmon: core temperatures " .. pages.cpu:temperatures())
  print("sysmon: heat limits " .. pages.heat:limits())
  print("sysmon: memory spaces " .. pages.memory:spaces())
  print("sysmon: gpu temperature " .. pages.gpu:temperature())
  print("sysmon: strip " .. pages.processes:strip_words())

  local slow = {}

  for _, src in ipairs(S.sources) do
    if src.slow then slow[#slow + 1] = src.name end
  end

  print("sysmon: slow to answer " .. (#slow > 0 and table.concat(slow, ", ") or "none"))
end

local function tell_cost()
  local c = S.cost

  if not c then return end

  -- A count that fell is a collection that ran inside the span: said so,
  -- rather than as an allocation below nothing.
  local function kb(n) return n >= 0 and ("%.1f KB"):format(n) or "a collection" end

  print(("sysmon: cost of a sample: asking %.2f ms, differences %.2f ms, painting %.2f ms; "
         .. "%d messages, %d calls; allocated %s sampling, %s painting")
        :format(ms(c.asking), ms(c.taking), ms(painted.ticks), c.messages, c.calls,
                kb(c.kb), kb(painted.kb)))
end

--------------------------------------------------------------------------
-- The sampling, on the window kit's own clock set to the pace: a sample a
-- tick for every page. A tick repaints the window by itself
-- (`window:run`), so nothing here asks for it.
--------------------------------------------------------------------------

local relayout                        -- forward

local sampler = ui.view{ x = 0, y = 0, w = 0, h = 0 }

local function same_rows(a, b)
  if #a ~= #b then return false end

  for i = 1, #a do
    if a[i].id ~= b[i].id or a[i].gap ~= b[i].gap then return false end
  end

  return true
end

function sampler:tick()
  S:take()
  pages.processes:tick(showing == "processes")
  if showing == "processes" then header_for(showing) end

  -- The sidebar's numbers, and its rows when a part came or went.
  local items = side_items()
  local moved = not same_rows(items, side.items)

  side.items = items

  if pages.overview:stale() then
    pages.overview:arrange()
    moved = true
  end

  -- A stick came or went: the Disks page's list as long as the drives.
  if showing == "disks" and pages.disks:stale() then moved = true end

  if moved then relayout("the parts changed") say_where() end

  -- The shown page's line a sample, for a suite - the GPU's, a drive's,
  -- the network's - as their windows said theirs (row 60).
  local line = TELL and pages[showing].tell_line and pages[showing]:tell_line()

  if line then print(("sysmon: %s %s"):format(showing, line)) end

  -- Telling is the suite's, and on TCG its 90 lines are long enough to
  -- make the tick that tells late: so it is timed, and the menu's line
  -- says how much of the span it took (`x86-sysmon`'s pace check).
  if TELL and (S.samples == 3 or S.samples % 10 == 0) then
    local t0 = sys.ticks()
    tell_rows()
    tell_cost()
    told_ticks = told_ticks + (sys.ticks() - t0)
  end
end

--------------------------------------------------------------------------
-- The window grown or shrunk to what is shown, and painted at once.
--------------------------------------------------------------------------

function relayout(why)
  local page = pages[showing]

  page.w = width() - SIDE
  page:measure()
  body.w, body.h = page.w, height()

  -- The page's width and the taller of it and the sidebar, below the
  -- header - as it was opened, and as every page since - or what a person
  -- chose, where that is more. Asked only when it differs, and what the
  -- window manager answered kept, so its event is known for this one's.
  local ok, w, h = true, win.w, win.h

  if width() ~= win.w or L.head + height() ~= win.h then
    ok, w, h = win:resize(width(), L.head + height())
    if ok then echoes = echoes + 1 end
  end

  -- The page's own height and the sidebar's beside the window's: the
  -- window is the taller of the two, so on a machine of few cores the
  -- sidebar decides it and the page alone grows (`x86-sysmon`).
  print(("sysmon: %s, %s, its page %d, the sidebar %d, the page %d wide"):format(why,
        ok and ("%dx%d"):format(w, h) or "not resized", page.h, side_need(), page.w))
  win:paint()

  -- The dots are at the header's right end, so a page of another width
  -- moves them: said again, for a suite that clicks them after a page.
  local mx, my = more:in_window()
  print(("sysmon: the dots at %d,%d"):format(mx + more.w // 2, my + more.h // 2))

  local sx, sy = spans:in_window()
  print(("sysmon: history at %d,%d, %d wide, %d segments"):format(sx, sy + spans.h // 2,
        spans.w, #spans.items))
end

-- A page shown: the header's name, the sidebar's choice and the page, all
-- in the same paint as the click that asked for them.
local function first_line(id)
  if id == "processes" then return pages.processes:summary(true) end
  if id == "overview" then return "tiles " .. pages.overview:names() end
  return pages[id]:heading()
end

--
-- **What a page asks while it shows** (*Sampling*): the window manager's
-- windows for Processes' **draws**, its rendering mode for the GPU's, the
-- chosen drive's programs for Disks and every drive's for the Processes
-- strip, and the connections as rows for Network and that strip.
--
local function wants_for(id)
  S:want("windows", id == "processes")
  S:want("rendering", id == "gpu")
  S:want("programs", id == "disks" and "chosen" or id == "processes" and "all" or nil)
  S:want("connections", id == "network" or id == "processes")
  S:want("game", id == "cpu")
end

-- Where a page's minute is in the window, for a suite to look at.
local function say_graph(id)
  local page = pages[id]

  if not page.graph_box then return end

  local gx, gy, gw, gh = page:graph_box()

  print(("sysmon: %s graph at %d,%d, %dx%d"):format(id, body.x + gx, body.y + gy, gw, gh))
end

-- The Disks page's choice, in the sidebar's rows.
function drive_chosen(key)
  if showing == "disks" then
    side.selected = "drive:" .. tostring(key)
    win:paint()
  end
end

function show(id, why)
  -- What was selected was words of the page going away.
  sel:clear()
  if pages[id].sel then pages[id].sel:clear() end

  showing = id
  side.selected = id
  header.title = pages[id].title
  told_tiles = nil

  for pid, page in pairs(pages) do
    if page.view then page.view.hidden = (pid ~= id) or nil end
  end

  -- What only this page asks, from the next sample; Processes' rows from
  -- what the sample last heard, so the page paints at once.
  wants_for(id)
  if id == "processes" then pages.processes:refresh() end
  if id == "disks" and S.chosen_drive then side.selected = "drive:" .. S.chosen_drive end

  header_for(id)
  relayout(why or ("page " .. id))

  print(("sysmon: page %s shown: %s"):format(id, first_line(id)))
  say_graph(id)

  if id == "processes" then
    local ex, ey = end_button:in_window()

    print(("sysmon: end at %d,%d"):format(ex + end_button.w // 2, ey + end_button.h // 2))
  end
end

--
-- **The header's line and the page at once** after End, and a sample now
-- after Refresh: never a wait for the next tick to say what a click did.
--
function refresh(sample)
  if sample then sampler:tick() end
  header_for(showing)
  win:paint()
end

--
-- A part opened, from the sidebar or a tile: its page, the page standing
-- in for it, or the window that shows it until its page is here - and
-- then the sidebar's choice stays where it was, since this window did not
-- change page.
--
function open_part(id, from)
  id = tostring(id or "")

  -- A drive's row: the Disks page with that drive chosen.
  local key = id:match("^drive:(.+)$")

  if key then
    pages.disks:choose(key)
    show("disks", from)
    side.selected = id
    win:paint()
    return
  end

  if pages[id] then
    show(id, from)
    return
  end

  side.selected = showing
  win:paint()
end

side.on_select = function(_, id) open_part(id, "sidebar " .. id) end

function set_bars(on)
  pages.cpu.show_bars = on
  if showing ~= "cpu" then show("cpu") end
  relayout(on and "bars shown" or "bars hidden")
end

function set_per_core(on)
  pages.cpu.per_core = on
  if showing ~= "cpu" then show("cpu") end
  relayout(on and "a graph a core" or "one graph")
end

function set_bits(on)
  bits = on
  print("sysmon: rates in " .. (on and "bits" or "bytes") .. " a second")
  win:paint()
end

-- A window of history chosen: every page's graphs at once, from the
-- columns already kept, painted in the click that chose it.
function set_span(i)
  span = i
  S.span = i - 1
  spans.on = i
  hover = nil
  print(("sysmon: history %s, %s"):format(SPANS[i].word, the_pace().heading:lower()))
  win:paint()
end

--
-- A pace chosen: the window's clock set to it, and every history begun
-- again, since columns taken at one pace drawn beside columns at another
-- would be a time axis that lies. The words change at once; the first
-- column arrives a pace later, from a reading taken now.
--
function set_pace(p)
  pace = p
  win.tick_every = pace_ticks(p)
  win.last_tick = sys.ticks()
  S.pace_ticks = win.tick_every
  S:restart()
  paced_at = win.last_tick
  told_ticks = 0

  print(("sysmon: %s, %s"):format(p.menu:lower(), p.heading:lower()))
  win:paint()
end

-- Copy and Select All, for the page shown (`selection`, above).
win.on_edit = function(_, kind) return selection():edit(kind) end
win.edit_can = function(_, kind) return selection():can_edit(kind) end

win:add(side_ground)
win:add(side)
win:add(header)
win:add(body)
win:add(sampler)

wants_for(showing)
if showing == "processes" then pages.processes:refresh() end
if showing == "disks" and S.chosen_drive then side.selected = "drive:" .. S.chosen_drive end

print(("sysmon: page %s shown: %s"):format(showing, first_line(showing)))
say_graph(showing)

-- After the sampler, which is what makes the kit read a clock at all.
win.tick_every = pace_ticks(pace)
-- The grip: a size a person chose is kept and the page laid out at it. The
-- event that follows this window's own `resize` is its echo, and is not.
function win:on_resize(w, h)
  if echoes > 0 then
    echoes = echoes - 1
    return
  end

  chosen_w, chosen_h = w, h - L.head
  relayout(("resized to %dx%d"):format(w, h))
end

--
-- **The pointer over a graph** (S7): its column's time and numbers, from
-- what `ui.history` remembered of the last paint. The counter is turned
-- into a time of day from one reading of the board's clock beside it.
--
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local clock_dev = fs.read("/Devices/clock")
local epoch0, ticks0 = type(clock_dev) == "table" and clock_dev.epoch or 0, sys.ticks()

local function time_of(at, plus)
  local t = clock.at(epoch0 + (at - ticks0) // counter_hz + (plus or 0))

  return ("%02d:%02d:%02d"):format(t.hour, t.min, t.sec)
end

wmproto.track(win.handle, true)

win.on_hover = function(_, x, y)
  local hit = ui.history.at(x, y)
  local words = hit and ui.history.words(hit, time_of) or nil

  -- Painted again only when the words change: within one column the
  -- pointer moves nothing.
  if (hover and hover.words) == words then return false end

  hover = words and { x = x, y = y, words = words } or nil
  if words and TELL then print("sysmon: hover " .. words) end
  win:paint()
  return true
end

win:run()
