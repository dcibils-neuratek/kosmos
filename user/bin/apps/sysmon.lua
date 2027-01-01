-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon sysmon
-- kosmos: name System Monitor
-- kosmos: section System
-- kosmos: about Processor, memory, graphics, disks and network, as they are used
-- kosmos: needs network processes blocks usb gpu sandboxes models
-- kosmos: place cpu | Processor | cpu busy cores
-- kosmos: place memory | Memory | ram
-- kosmos: place gpu | Graphics | gpu
-- kosmos: place disks | Disks | drives storage
-- kosmos: place network | Network traffic | internet
-- kosmos: place heat | Heat and power | temperature battery fan
-- kosmos: place processes | Programs | processes running end
-- kosmos: folders all
-- System Monitor: whether the machine is fine, what each part of it is
-- doing, and which programs are behind it (`docs/sysmonitor-redesign.md`).
--
--   wm sysmon                  the Overview
--   wm sysmon:processor        a page: processor (or cpu), memory, graphics
--                              (gpu), disks, network, heat, programs
--                              (processes)
--   wm sysmon:disks /Home      the Disks page, that drive chosen
--   wm sysmon:--tell cpu       and what it shows, in lines for a suite
--
-- Every reading is taken once a pace by `sysmon/sample.lua`, whichever page
-- shows, so a page opened late has its last minute. This file is the
-- window: the sidebar, the header and its menu, the page that scrolls, and
-- the pointer over a graph.
--
-- `needs processes` is End Program's; `needs network` is the network's
-- counts. The window has one size on every page, and keeps a size a person
-- gives it.

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local theme = ui.theme
local L = ui.layout
local sample = use("/Kosmos/Libraries/sysmon/sample.lua")
local parts = use("/Kosmos/Libraries/sysmon/parts.lua")
local cpu_page = use("/Kosmos/Libraries/sysmon/cpu.lua")
local overview_page = use("/Kosmos/Libraries/sysmon/overview.lua")
local processes_page = use("/Kosmos/Libraries/sysmon/processes.lua")
local gpu_page = use("/Kosmos/Libraries/sysmon/gpu.lua")
local disks_page = use("/Kosmos/Libraries/sysmon/disks.lua")
local network_page = use("/Kosmos/Libraries/sysmon/network.lua")
local memory_page = use("/Kosmos/Libraries/sysmon/memory.lua")
local heat_page = use("/Kosmos/Libraries/sysmon/heat.lua")

local WIDTH, HEIGHT = 1000, 656       -- the window, its header in it
local LEAST_W, LEAST_H = 820, 480
local SIDE = 200

-- A page's name on screen, for the names the pages go by here.
local CALLED = { processor = "cpu", graphics = "gpu", programs = "processes" }

-- The page and the drive that words like "disks /Home" ask for.
local function asked(words)
  local found = {}

  for word in tostring(words or ""):gmatch("%S+") do
    if word:sub(1, 1) ~= "-" then found[#found + 1] = word end
  end

  local id = (found[1] or ""):lower()

  return CALLED[id] or id, found[2]
end

local TELL = tostring(args or ""):find("--tell", 1, true) ~= nil
local START, START_DRIVE = asked(args)

local CPU = fs.read("/Devices/cpu") or {}
local counter_hz = CPU.counter_hz or 62500000

-- How often it samples, in halves of a second. A graph holds sixty.
local PACES = {
  { half = 1, item = "Every 0.5 Seconds", menu = "Update every 0.5 s", heading = "Last 30 seconds",
    ago = "30 seconds ago", span = "30 seconds" },
  { half = 2, item = "Every Second", menu = "Update every 1 s", heading = "Last minute",
    ago = "1 minute ago", span = "minute" },
  { half = 4, item = "Every 2 Seconds", menu = "Update every 2 s", heading = "Last 2 minutes",
    ago = "2 minutes ago", span = "2 minutes" },
}
local pace = PACES[2]
local bits = false

local function pace_ticks(p) return counter_hz * p.half // 2 end

local S = sample.new(counter_hz, 60)

S.pace_ticks = pace_ticks(pace)
S.span = 0

-- What a person left open on every page.
local open = prefs.open("sysmon", { cores = false })

--------------------------------------------------------------------------
-- The pages.
--------------------------------------------------------------------------

local P = cpu_page.processor(S.cores)
local win, err
local show, relayout, show_program, page_at    -- defined with the window, below

local function the_pace() return pace end
local function in_bits() return bits end

local PAGE_W = WIDTH - SIDE

-- What a page is given: `more` is what only it needs.
local function given(more)
  local spec = { S = S, w = PAGE_W, pace = the_pace, bits = in_bits, processor = P, open = open,
                 changed = function(what) relayout(("%s %s"):format(what, open[what] and "shown" or "hidden")) end,
                 show_program = function(id) show_program(id) end }

  for k, v in pairs(more or {}) do spec[k] = v end

  return spec
end

local pages = {
  cpu = cpu_page.new(given()),
  overview = overview_page.new(given{ show_page = function(id, why) show(id, why) end }),
  processes = processes_page.new(given{ cpu = CPU, tell = TELL and function() return page_at() end or nil,
                                        changed = function(why) relayout(why) end }),
  gpu = gpu_page.new(given()),
  disks = disks_page.new(given()),
  network = network_page.new(given()),
  memory = memory_page.new(given()),
  heat = heat_page.new(given()),
}

if START_DRIVE then pages.disks:choose(START_DRIVE) end

-- The order `--tell` says them in: a suite waits for the Network page's.
local TOLD = { "overview", "cpu", "memory", "heat", "processes", "gpu", "disks", "network" }

local showing = pages[START] and START or "overview"

print(("sysmon: processor %s | %s | %s"):format(P.maker, P.model, P.facts))
print("sysmon: features " .. P.feature_words)
print(("sysmon: chip %s | %s"):format(P.lid, P.part))

if not S.gpu_lib then print("sysmon: no GPU tile: " .. tostring(S.gpu_why or "no GPU library")) end

--------------------------------------------------------------------------
-- The sidebar: a row a part, with an amber dot on the one in trouble.
--------------------------------------------------------------------------

local function side_items()
  local trouble = pages.overview.verdict.part
  local items = { { id = "overview", name = "Overview", icon = "dashboard" } }

  for _, p in ipairs(overview_page.PARTS) do
    if overview_page.has(S, p.id) then
      items[#items + 1] = { id = p.id, name = p.name, icon = p.icon, dot = trouble == p.id and "warn" or nil }
    end
  end

  items[#items + 1] = { id = "processes", name = "Programs", icon = "bullets" }
  return items
end

win, err = ui.window{ title = "System Monitor", w = WIDTH, h = HEIGHT, x = 90, y = 40, header = true }

if not win then
  print("sysmon: " .. tostring(err))
  return
end

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = HEIGHT, follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "System Monitor", theme.text, nil, "title")
end

local side = ui.sidebar{ x = 0, y = L.head, w = SIDE - 1, h = HEIGHT - L.head, name = "Pages",
                         items = side_items(), selected = showing, between = 3,
                         follow = { "left", "top", "bottom" } }

-- The pointer chooses here; the arrows are the Programs page's.
side.focusable = false

--------------------------------------------------------------------------
-- The header: the page's name, the Programs page's search, and the menu.
--------------------------------------------------------------------------

-- A sample now, or only the header and the page again.
local sampler = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local header, more, search

local function header_for(id)
  local page = pages[id]

  search.hidden = (id ~= "processes") or nil
  header.title = page.title
  header.sub = page.status and page:status() or nil
end

local function refresh(now)
  if now then sampler:tick() end
  header_for(showing)
  win:paint()
end

local function end_program()
  pages.processes:end_selected()
  refresh()
end

search = ui.field{ w = 200, text = "", hint = "Search", icon = "search", name = "Search programs",
                   on_change = function(_, words) pages.processes:search(words) end }

local paced_at = sys.ticks()
local told_ticks = 0                  -- how long `--tell` has taken since `paced_at`

-- The window's clock at another pace, and every history begun again: one
-- graph cannot hold samples taken at two.
local function set_pace(p)
  pace = p
  win.tick_every = pace_ticks(p)
  win.last_tick = sys.ticks()
  S.pace_ticks = win.tick_every
  S:restart()
  paced_at, told_ticks = win.last_tick, 0

  print(("sysmon: %s, %s"):format(p.menu:lower(), p.heading:lower()))
  win:paint()
end

local function set_bits(on)
  bits = on
  print("sysmon: rates in " .. (on and "bits" or "bytes") .. " a second")
  win:paint()
end

local function set_cores(on)
  open:set("cores", on)
  if showing ~= "cpu" then show("cpu") end
  relayout("cores " .. (on and "shown" or "hidden"))
end

local function menu_items()
  local chosen = showing == "processes" and pages.processes:chosen()
  local items = { { heading = true, text = "Update" } }

  local function add(item) items[#items + 1] = item end

  for _, p in ipairs(PACES) do
    add{ text = p.item, mark = p == pace, on_choose = function() set_pace(p) end }
  end

  add{ heading = true, text = "View" }

  if S.cores > 1 then
    add{ text = "Speed and Heat of Each Core", mark = open.cores,
         on_choose = function() set_cores(not open.cores) end }
  end

  add{ text = "Bits a Second", mark = bits, on_choose = function() set_bits(not bits) end }
  add{ text = "Columns", submenu = pages.processes.table.columns:menu() }
  add{ heading = true, text = "Program" }
  add{ text = "End Program", disabled = not chosen or chosen.synthetic or nil, on_choose = end_program }
  add{ text = "Refresh", on_choose = function() refresh(true) end }
  add(ui.shortcuts_foot())
  return items
end

more = ui.dots(menu_items)

do
  local open_menu = more.on_click

  -- How many samples the pace in use has taken, by the counter: a suite
  -- holds it to the pace the menu ticks.
  more.on_click = function(self)
    print(("sysmon: %d samples in %.1f s, %.1f s of it telling"):format(S.samples,
          (sys.ticks() - paced_at) / counter_hz, told_ticks / counter_hz))
    open_menu(self)
  end
end

header = ui.header{ x = SIDE, y = 0, w = PAGE_W, title = "", title_bar = true,
                    right = { search, more } }
header_for(showing)

--------------------------------------------------------------------------
-- The page, in a view that scrolls.
--------------------------------------------------------------------------

local body = ui.view{ x = SIDE, y = L.head, w = PAGE_W, h = HEIGHT - L.head,
                      follow = { "left", "right", "top", "bottom" } }
local bar = ui.view{ x = PAGE_W - ui.SCROLL_W - 4, y = 0, w = ui.SCROLL_W + 4, h = body.h, hidden = true,
                     follow = { "right", "top", "bottom" } }
local scroll = 0
local hover = nil                     -- { x, y, words }: the graph's column under the pointer

body:add(bar)

-- Where the page's top left corner is in the window.
function page_at() return body.x, body.y - scroll end

-- The page laid out in the body as it is now, and scrolled no further than
-- it goes, or to where it asks to be.
local function place()
  local page = pages[showing]

  page.w, page.room, page.scroll = body.w, body.h, scroll
  page:measure()
  scroll = math.max(0, math.min(page.wanted or scroll, page.h - body.h))
  page.scroll, page.wanted = scroll, nil
  bar.hidden = page.h <= body.h
end

local function scroll_to(to)
  local was = scroll

  scroll = to
  place()
  if scroll == was then return false end

  -- What was under the pointer has moved from it.
  hover, pages[showing].hot = nil, nil
  return true
end

function body:wheel(n) return scroll_to(scroll - n * ui.WHEEL_ROWS * 16) end

function bar:draw(g) ui.scrollbar(g, self.w, self.h, pages[showing].h, body.h, scroll + 1) end

function bar:mouse(action, x, y)
  local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, pages[showing].h, body.h, scroll + 1)

  if to == nil then return false end

  scroll_to(to - 1)
  return true
end

-- Every word a page draws selects by a drag, and Control-C copies it.
local sel = ui.selection()

local painted = { ticks = 0, kb = 0 }

--------------------------------------------------------------------------
-- Where things are, in lines for a suite: said again when they move.
--------------------------------------------------------------------------

local said = {}

local function say(what, line)
  if said[what] == line then return end

  said[what] = line
  print("sysmon: " .. what .. " " .. line)
end

local function say_places()
  local mx, my = more:in_window()

  say("window at", ("%d,%d; more at %d,%d"):format(win.origin_x or 0, win.origin_y or 0,
                                                   mx + more.w // 2, my + more.h // 2))

  for _, it in ipairs(side.items) do
    local y, h = side:row_of(it.id)

    say("sidebar " .. it.id, ("at %d,%d"):format(side.x + side.w // 2, side.y + y + h // 2))
  end

  if showing == "processes" then
    local x, y = search:in_window()

    say("search at", ("%d,%d"):format(x + search.w // 2, y + search.h // 2))
  end

  if showing == "overview" then
    local out = {}

    for i, t in ipairs(pages.overview:places()) do
      out[i] = ("%s at %d,%d %dx%d"):format(t.id, body.x + t.x, body.y + t.y - scroll, t.w, t.h)
    end

    say("tiles", table.concat(out, "; "))
  end
end

-- Where a page's rows that open are.
local function say_parts(page)
  local out = {}

  for _, r in ipairs(page.open and page.hits or {}) do
    if not r.key:find("^program:") then
      out[#out + 1] = ("%s@%d,%d"):format(r.key, body.x + r.x + r.w // 2, body.y + r.y + r.h // 2 - scroll)
    end
  end

  say(showing .. " parts", table.concat(out, "; "))
end

-- The header places its buttons as it draws, so what is where is said after.
do
  local draw = header.draw

  function header:draw(g)
    draw(self, g)
    say_places()
  end
end

-- The words under the pointer, in a small box beside it.
local function draw_hover(g)
  local w, h = gfx.measure(hover.words) + 20, 24
  local x = math.max(4, math.min(hover.x - body.x + 12, body.w - w - 8))
  local y = hover.y - body.y + 16

  if y + h > body.h - 4 then y = hover.y - body.y - h - 8 end

  g:fill_round(x, y, w, h, theme.raised, 6)
  g:frame_round(x, y, w, h, theme.line, 6)
  g:text(x + 10, y + (h - gfx.height()) // 2, hover.words, theme.text, theme.raised, "ui")
end

function body:draw(g)
  local t0, kb = sys.ticks(), collectgarbage("count")
  local page = pages[showing]

  ui.history.forget()

  local saved = g:push(0, -scroll, self.w, math.max(page.h, self.h))

  page:draw(sel:through(g))
  g:pop(saved)
  if TELL then say_parts(page) end

  painted.ticks, painted.kb = sys.ticks() - t0, collectgarbage("count") - kb
  if hover then draw_hover(g) end
end

-- A drag selects words; a press and a release in one place is a click.
function body:mouse(action, x, y)
  local page = pages[showing]

  y = y + scroll
  if page.grab and page:grab(action, x, y) then return true end

  local selected = (action == "press" or action == "move") and sel:pointer(action, x, y)

  -- A second quick press on a row that acts is a click, and selects no word.
  if action == "press" and sel:range() and parts.hit_at(page, x, y) then sel:clear() end

  if action == "release" and sel:range() then
    page.click_key, page.click_act = nil, nil
    return true
  end

  return page.mouse and page:mouse(action, x, y) or selected
end

function body:on_context(x, y)
  local page = pages[showing]
  local items = page.context and page:context(x, y + scroll)

  if not items then return false end

  win:open_menu((win.origin_x or 0) + self.x + x, (win.origin_y or 0) + self.y + y, items)
  return true
end

--------------------------------------------------------------------------
-- What `--tell` says: every row of the inventory, and what a sample cost.
--------------------------------------------------------------------------

local function tell_rows()
  for _, name in ipairs(TOLD) do
    for _, r in ipairs(pages[name]:rows()) do
      print(("sysmon: row %d %s: %s = %s"):format(r[1], name, r[2], r[3]))
    end
  end

  print(("sysmon: row 85 overview: Under the sentence, since the machine started = %s"):format(
        pages.network:since()))

  print("sysmon: core temperatures " .. pages.cpu:temperatures())
  print("sysmon: first core " .. pages.cpu:bars_line())
  print("sysmon: cut core words " .. pages.cpu:cut_words())
  print("sysmon: heat limits " .. pages.heat:limits())
  print("sysmon: heat shows " .. pages.heat:shape())
  print("sysmon: memory spaces " .. pages.memory:spaces())
  print("sysmon: memory most " .. pages.memory:most_line())
  print("sysmon: gpu temperature " .. pages.gpu:temperature())
  print("sysmon: strip " .. pages.processes:strip_words())

  local v, f = pages.overview.verdict, S:facts()

  print(("sysmon: sentence %s | %s | hard for %d s, memory %d of %d MB, slow %s"):format(v.title, v.words,
        f.hard_s, f.used_mb or 0, f.total_mb or 0, f.slow or "none"))

  local slow = {}

  for _, src in ipairs(S.sources) do
    if src.slow then slow[#slow + 1] = src.name end
  end

  print("sysmon: slow to answer " .. (#slow > 0 and table.concat(slow, ", ") or "none"))
end

local function tell_cost()
  local c = S.cost

  if not c then return end

  local function ms(ticks) return ticks * 1000 / counter_hz end

  -- A count that fell is a collection that ran in between.
  local function kb(n) return n >= 0 and ("%.1f KB"):format(n) or "a collection" end

  print(("sysmon: cost of a sample: asking %.2f ms, differences %.2f ms, painting %.2f ms; "
         .. "%d messages, %d calls; allocated %s sampling, %s painting")
        :format(ms(c.asking), ms(c.taking), ms(painted.ticks), c.messages, c.calls,
                kb(c.kb), kb(painted.kb)))
end

--------------------------------------------------------------------------
-- A sample, on the window's own clock. The tick repaints the window.
--------------------------------------------------------------------------

function sampler:tick()
  S:take()
  pages.processes:tick(showing == "processes")
  pages.overview:stale()
  header_for(showing)
  side.items = side_items()
  place()

  local line = TELL and pages[showing].tell_line and pages[showing]:tell_line()

  if line then print(("sysmon: %s %s"):format(showing, line)) end

  -- Timed, since telling can make the next tick late on a slow machine.
  if TELL and (S.samples == 3 or S.samples % 10 == 0) then
    local t0 = sys.ticks()

    tell_rows()
    tell_cost()
    told_ticks = told_ticks + (sys.ticks() - t0)
  end
end

--------------------------------------------------------------------------
-- A page shown, and the window's size.
--------------------------------------------------------------------------

function relayout(why)
  place()
  print(("sysmon: %s, %dx%d, the page %d wide and %d tall"):format(why, win.w, win.h, body.w, pages[showing].h))
  win:paint()
end

local function first_line(id)
  if id == "overview" then return "tiles " .. pages.overview:names() end
  return pages[id]:heading()
end

-- What is asked only while a page shows.
local function wants_for(id)
  S:want("windows", id == "processes")
  S:want("rendering", id == "gpu")
  S:want("programs", id == "disks" or id == "processes")
  S:want("connections", id == "network" or id == "processes")
  S:want("adapter", id == "network")
  S:want("game", id == "cpu")
end

-- What a page says as it is shown: its first line, and where a suite finds
-- its graph and its drives.
local function say_page(id)
  local page = pages[id]

  print(("sysmon: page %s shown: %s"):format(id, first_line(id)))

  local x, y, w, h

  if page.graph_box then x, y, w, h = page:graph_box() end

  if x then
    print(("sysmon: %s graph at %d,%d, %dx%d"):format(id, body.x + x, body.y + y - scroll, w, h))
  end

  for _, d in ipairs(page.places and id == "disks" and page:places() or {}) do
    print(("sysmon: drive %s at %d,%d"):format(d.key, body.x + d.x, body.y + d.y - scroll))
  end
end

function show(id, why)
  -- What was selected was words of the page going away.
  sel:clear()

  showing, side.selected, scroll, hover = id, id, 0, nil

  for _, page in pairs(pages) do page.hot = nil end

  wants_for(id)
  if id == "processes" then pages.processes:refresh() end

  header_for(id)
  relayout(why or ("page " .. id))
  say_page(id)
end

-- The Programs page with a program's row open.
function show_program(id)
  if search.text ~= "" then
    search:set_text("")
    pages.processes:search("")
  end

  show("processes", "program " .. id)
  pages.processes:select(id)
  win:paint()
end

side.on_select = function(_, id) show(id, "sidebar " .. id) end

-- The words a second launch asks for, "disks /Home" among them.
function win:on_open(words)
  local id, drive = asked(words)

  if not pages[id] then return false end

  if drive then pages.disks:choose(drive) end
  show(id, "asked for " .. id)
  return true
end

-- A window made smaller than it can be read at is put back to that.
function win:on_resize(w, h)
  if w < LEAST_W or h < LEAST_H then
    self:resize(math.max(w, LEAST_W), math.max(h, LEAST_H))
  end

  relayout(("resized to %dx%d"):format(w, h))
end

-- Copy and Select All, for the page shown.
win.on_edit = function(_, kind) return sel:edit(kind) end
win.edit_can = function(_, kind) return sel:can_edit(kind) end

win.on_key = function(_, c)
  local page = pages[showing]

  return page.key and page:key(c) or false
end

-- What a page draws and a click presses, by name, for automation.
win:publish_controls(function()
  local out = {}

  for i, r in ipairs(pages[showing].hits or {}) do
    out[i] = { kind = "button", label = r.label, press = r.act }
  end

  return out
end)

--------------------------------------------------------------------------
-- The pointer passing over: a graph's column says when it was and what it
-- holds, and a row that can be clicked is lit.
--------------------------------------------------------------------------

local function ago(at)
  return ("%d s ago"):format(math.max(0, (sys.ticks() - at + counter_hz // 2) // counter_hz))
end

wmproto.track(win.handle, true)

win.on_hover = function(_, x, y)
  local page = pages[showing]
  local inside = x >= body.x and y >= body.y
  local under = inside and page.hits and parts.hit_at(page, x - body.x, y - body.y + scroll)
  local column = inside and ui.history.at(x, y)
  local words = column and ui.history.words(column, ago) or nil
  local hot = under and under.key or nil

  -- Painted only when something changes.
  if words == (hover and hover.words) and hot == page.hot then return false end

  if words and TELL and words ~= (hover and hover.words) then print("sysmon: hover " .. words) end

  page.hot = hot
  hover = words and { x = x, y = y, words = words } or nil
  win:paint()
  return true
end

-- The body before the header: a line of text scrolled half out of the page
-- is drawn whole, and the header covers it.
win:add(side_ground)
win:add(side)
win:add(body)
win:add(header)
win:add(sampler)

wants_for(showing)
if showing == "processes" then pages.processes:refresh() end
place()
say_page(showing)

win.tick_every = pace_ticks(pace)
win:run()
