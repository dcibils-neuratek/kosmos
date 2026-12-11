-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text picture
-- kosmos: icon backlog
-- kosmos: name Kosmos Backlog
-- kosmos: section Development
-- kosmos: about Bugs, fixes and ideas for Kosmos, written down while using it
--
-- Kosmos Backlog's window (`docs/backlog.md` B3 and B4, drawn in
-- `docs/backlog.html`). The sidebar chooses what the list shows, the list
-- holds the items, and the pane on the right shows the chosen one with its
-- pictures, facts and conversation. New Item opens a sheet that writes a
-- new item. Every file is read and written on the window's worker, and the
-- folder's watch says when one changed.
--
--   backlog            the window, on Open
--   backlog 12         the window at item 12 (or a path to 12.md)

local ui = use("/Kosmos/Libraries/ui.lua")
local backlog = use("/Kosmos/Libraries/backlog.lua")
local docview = use("/Kosmos/Libraries/docview.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme
local L = ui.layout

local FOLDER = "/Home/Backlog"
local W, H = 1200, 780
local SIDE, LISTW = 214, 430
local COLS, ROW, FOOT = 28, 50, 26
local CHUNK = 20                       -- items read in one ask
local THUMB_W, THUMB_H = 150, 94
local LIB = "/Kosmos/Libraries/backlog.lua"

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

-- Each kind's line icon and its colour in a light and a dark look.
local KIND = {
  bug     = { icon = "debug",      light = 0xffd6453d, dark = 0xfff07a72 },
  fix     = { icon = "fix",        light = 0xffc77a14, dark = 0xfff0a95a },
  feature = { icon = "feature",    light = 0xff2a62d6, dark = 0xff8fb3ff },
  app     = { icon = "openwith",   light = 0xff7a4fd0, dark = 0xffb79cf2 },
  idea    = { icon = "idea",       light = 0xffb8960c, dark = 0xffe6cc5a },
  design  = { icon = "appearance", light = 0xffc2407f, dark = 0xffef8fbd },
}

-- Each state's dot, light and dark.
local NEW_INK, PLAN_INK, DONE_INK = { 0xff2a62d6, 0xff8fb3ff }, { 0xff7a4fd0, 0xffb79cf2 },
                                    { 0xff8a8f98, 0xff8a93a3 }
local STATE_INK = {
  new = NEW_INK, read = NEW_INK, question = { 0xffd97706, 0xfff2b25a },
  planned = PLAN_INK, designing = PLAN_INK, built = { 0xff0e8f6a, 0xff4fd1a5 },
  done = DONE_INK, withdrawn = DONE_INK, open = { 0xffd6453d, 0xfff07a72 },
}

local CLAUDE_INK = 0xffd97757
local SOON_RANK = { later = 1, soon = 2, now = 3 }

local CHOICE_NAMES = { open = "Open", waiting = "Waiting for Me", done = "Done", all = "All" }

--------------------------------------------------------------------------
-- The worker's side: Lua run on the window's worker, never in the window.
--------------------------------------------------------------------------

-- An item's two files' sizes and times, to tell when either changed.
local STAMP = [[
local function stamp(b, n)
  local s = {}
  for _, name in ipairs({ n .. ".md", n .. ".answers.md" }) do
    local at = fs.getattr(b:path(name)) or {}
    s[#s + 1] = tostring(at.size or "-") .. ":" .. tostring(at.modified or at.mtime or "")
  end
  return table.concat(s, "/")
end
]]

-- The folder made, its numbers, and when the window was last opened.
local START = [[
local a = ...
local b = use(a.lib).open(a.folder)
local p = use("/Kosmos/Libraries/prefs.lua").open("backlog", { looked = "", sort = "date" })
local looked, sort, now = p.looked, p.sort, b.store.now()
p:set("looked", now)
return { numbers = b:numbers(), looked = looked, sort = sort, now = now }
]]

-- What the list needs of each item in `a.numbers`.
local HEADS = STAMP .. [[
local a = ...
local backlog = use(a.lib)
local b = backlog.open(a.folder)
local out = {}
for _, n in ipairs(a.numbers) do
  local item, answers = b:read(n)
  if item then
    local h = item.head
    local state, at = backlog.state(item, answers)
    local words, answered, read, pictures = { h.title or "", h.about or "", item.body }, "", "", 0
    for _, note in ipairs(item.notes) do words[#words + 1] = note.text end
    for _, note in ipairs(answers and answers.notes or {}) do
      words[#words + 1] = note.text
      if note.time > answered then answered = note.time end
      if note.state == "read" and note.time > read then read = note.time end
    end
    for _ in (h.pictures or ""):gmatch("%S+") do pictures = pictures + 1 end
    out[#out + 1] = { number = n, kind = h.kind or "idea", title = h.title or "", about = h.about or "",
                      soon = h.soon or "soon", written = h.written or "", state = state, changed = at,
                      pictures = pictures, answered = answered, read = read,
                      words = table.concat(words, "\n"):lower(), stamp = stamp(b, n) }
  end
end
return out
]]

-- Every item's stamp, for a pulse to find what changed.
local STAMPS = STAMP .. [[
local a = ...
local b = use(a.lib).open(a.folder)
local out = {}
for _, n in ipairs(b:numbers()) do out[#out + 1] = { n, stamp(b, n) } end
return { stamps = out, now = b.store.now() }
]]

-- One item whole, for the pane, and how many lines its log has.
local READ = [[
local a = ...
local b = use(a.lib).open(a.folder)
local item, answers = b:read(a.number)
if not item then return nil, "there is no item " .. a.number end
local log = item.head.log and fs.read(b:path(item.head.log))
local lines = type(log) == "string" and select(2, log:gsub("\n", "")) or nil
return { head = item.head, body = item.body, notes = item.notes, log_lines = lines,
         answers = answers and { head = answers.head, notes = answers.notes } or nil }
]]

-- A note of Diego's: a reply, Works, Still Broken or a note added.
local NOTE = [[
local a = ...
return use(a.lib).open(a.folder):note(a.number, a.text, a.state)
]]

local WITHDRAW = [[
local a = ...
return use(a.lib).open(a.folder):note(a.number, "", "withdrawn")
]]

-- An item's files into the Trash: its text, its answers, its pictures, its log.
local TRASH = [[
local a = ...
local files = use("/Kosmos/Libraries/files.lua")
for _, name in ipairs(fs.list(a.folder) or {}) do
  if name == a.number .. ".md" or name:match("^" .. a.number .. "[%.%-]") then
    local ok, why = files.to_trash(files.join(a.folder, name))
    if not ok then return nil, why end
  end
end
return true
]]

local SAVE_SORT = [[
local a = ...
return use("/Kosmos/Libraries/prefs.lua").open("backlog", { looked = "", sort = "date" }):set("sort", a.sort)
]]

-- What the New Item sheet shows besides what is typed: every application
-- with its icon, the one used last, the newest captures, and the facts.
local SHEET = [[
local a = ...
local files =use("/Kosmos/Libraries/files.lua")
local types = use("/Kosmos/Libraries/filetypes.lua")
local recent = use("/Kosmos/Libraries/recent.lua")
local apps, seen = {}, {}

local function short(path) return ((tostring(path):match("([^/]+)$") or ""):gsub("%.lua$", ""):lower()) end

local function app(s, title, icon)
  if seen[s] then return end
  seen[s] = title
  apps[#apps + 1] = { title = title, icon = tostring(icon or ""):match("^[%l%d%-]+$") and icon or "app" }
end

for _, file in ipairs(fs.list("/Kosmos/Apps") or {}) do
  local at = fs.getattr("/Kosmos/Apps/" .. file) or {}
  local s = short(file)

  if at.kind == "application" and at.section ~= "none" then
    app(s, (at.title and at.title ~= "") and at.title or (s:sub(1, 1):upper() .. s:sub(2)),
        files.program_icon("/Kosmos/Apps/" .. file))
  end
end

for _, e in ipairs(types.installed(fs)) do
  app(e.name, types.declared(e.source, "name") or e.folder, types.declared(e.source, "icon"))
end

table.sort(apps, function(x, y) return x.title:lower() < y.title:lower() end)

local about = "Other"
local passed = { backlog = true, launchpad = true, deskbar = true }

for _, e in ipairs(recent.parse(use("/Kosmos/Libraries/prefs.lua").read(recent.NAME))) do
  local s = short(e.program)
  if not passed[s] and seen[s] then about = seen[s] break end
end

local captures, listed = {}, fs.list("/Home/Captures")

for _, name in ipairs(listed or {}) do
  local l = name:lower()
  if l:match("%.png$") or l:match("%.jpe?g$") then captures[#captures + 1] = name end
end

table.sort(captures, function(x, y) return x > y end)

local recents = {}

for i = 1, math.min(6, #captures) do
  local name = captures[i]
  local y, mo, d, h, mi = name:match("(%d%d%d%d)%-(%d%d)%-(%d%d)%-(%d%d)(%d%d)")
  recents[i] = { path = "/Home/Captures/" .. name, name = name,
                 when = y and ("%s-%s-%s %s:%s"):format(y, mo, d, h, mi) or nil }
end

local screen = fs.read("/Devices/screen")

return { apps = apps, about = about, recents = recents, captures = listed ~= nil,
         machine = use("/Kosmos/Libraries/hardware.lua").name(sys.info() or {}),
         version = (sys.build() or {}).version,
         screen = type(screen) == "table" and screen.width and (screen.width .. "x" .. screen.height) or nil,
         now = use(a.lib).open(a.folder).store.now() }
]]

-- A new item: its pictures copied in, the log's tail written, the item
-- written through the library. Its number, or nil and why.
local ADD = [[
local a = ...
local b = use(a.lib).open(a.folder)
local files = use("/Kosmos/Libraries/files.lua")
local n = b:next_number()
local names, log = {}, nil

for i, from in ipairs(a.pictures) do
  local name = ("%d-%d.%s"):format(n, i, from:lower():match("%.(%a+)$") or "png")
  local ok, why = files.copy(from, b:path(name))
  if not ok then return nil, ("%s was not copied: %s"):format(from, tostring(why)) end
  names[#names + 1] = name
end

if a.log then
  local lines = {}

  for line in ((sys.log(262144) or "") .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  if lines[#lines] == "" then lines[#lines] = nil end

  log = n .. ".log"
  local ok, why = use("/Kosmos/Libraries/regions.lua").write_string(b:path(log),
                    table.concat(lines, "\n", math.max(1, #lines - 399)) .. "\n")
  if not ok then return nil, "the log was not written: " .. tostring(why) end
end

local screen = fs.read("/Devices/screen")
local got, why = b:add{
  kind = a.kind, title = a.title, body = a.body, about = a.about, soon = a.soon,
  machine = use("/Kosmos/Libraries/hardware.lua").name(sys.info() or {}),
  version = (sys.build() or {}).version,
  screen = type(screen) == "table" and screen.width and (screen.width .. "x" .. screen.height) or nil,
  pictures = table.concat(names, " "), log = log,
}

if not got then return nil, why end
if got ~= n then print(("backlog: #%d written with its files named for #%d"):format(got, n)) end
return { number = got, written = b.store.now(), pictures = #names, log = log ~= nil }
]]

-- A pasted picture, already a PNG, kept in /Temporary until Add copies it.
local PUT = [[
local a = ...
local ok, why = use("/Kosmos/Libraries/regions.lua").write_string(a.path, a.bytes)
if not ok then return nil, why end
return a.path
]]

--------------------------------------------------------------------------
-- What the window knows.
--------------------------------------------------------------------------

local items = {}            -- every item's summary, by number
local count = 0             -- how many of them
local shown = {}            -- the summaries the list shows, in order
local choice = "open"       -- the sidebar's choice: open, waiting, done, all or kind:<kind>
local query = ""
local sort = "date"
local chosen = nil          -- the number on the right
local full = nil            -- that item read whole
local looked = ""           -- when the window was opened before this time
local today = ""            -- the date and time the worker last said
local loading = true
local side_shown = true
local ready = {}            -- a thumbnail's name: true once made, false if it never will be

local first = files.words(args)[1] or ""
local wanted = tonumber(first:match("(%d+)%.md$") or first)

-- `backlog new PATH`, from Super+B: a new item with that picture. One
-- Backlog is enough, so an open one is handed the picture and this one ends.
local new_picture = first == "new" and files.words(args)[2] or nil

if new_picture and fs.getattr("/Running/Backlog") then
  local ok, told = pcall(fs.write, "/Running/Backlog/new", new_picture)

  if ok and told then
    print("backlog: the open Backlog takes " .. new_picture)
    return
  end
end

-- `backlog N`, from a banner's Open Item: an open Backlog shows it.
if wanted and fs.getattr("/Running/Backlog") then
  local ok, told = pcall(fs.write, "/Running/Backlog/show", tostring(wanted))

  if ok and told then
    print(("backlog: the open Backlog shows #%d"):format(wanted))
    return
  end
end

local function dark()
  local w = theme.window or 0

  return ((w >> 16) & 255) * 3 + ((w >> 8) & 255) * 6 + (w & 255) < 1280
end

local function kind_ink(kind)
  local k = KIND[kind] or KIND.idea

  return dark() and k.dark or k.light
end

local function state_ink(state)
  local pair = STATE_INK[state] or NEW_INK

  return dark() and pair[2] or pair[1]
end

local function closed(e) return e.state == "done" or e.state == "withdrawn" end
local function waiting(e) return e.state == "question" or e.state == "built" end

local FITS = {
  open = function(e) return not closed(e) end,
  waiting = waiting,
  done = function(e) return e.state == "done" end,
  all = function() return true end,
}

local function fits(e)
  local kind = choice:match("^kind:(.+)$")

  if kind then
    if e.kind ~= kind or closed(e) then return false end
  elseif not FITS[choice](e) then
    return false
  end

  return query == "" or e.words:find(query:lower(), 1, true) ~= nil
end

local function cap(word) return (word:gsub("^%l", string.upper)) end

--------------------------------------------------------------------------
-- Dates, as "YYYY-MM-DD HH:MM" in local time.
--------------------------------------------------------------------------

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

-- Days since 1970 for a date, and its parts; nil for a date that is not one.
local function day_of(stamp)
  local y, m, d, hh, mm = tostring(stamp):match("^(%d+)%-(%d+)%-(%d+) (%d+):(%d+)")

  if not y then return nil end

  y, m, d = tonumber(y), tonumber(m), tonumber(d)

  local yy = m <= 2 and y - 1 or y
  local era = (yy >= 0 and yy or yy - 399) // 400
  local yoe = yy - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1

  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468,
         { y = y, m = m, d = d, hm = hh .. ":" .. mm }
end

-- A row's date: the time today, the day this week, else the day and month.
local function short_date(stamp)
  local day, t = day_of(stamp)
  local now = day_of(today)

  if not day then return "" end
  if day == now then return t.hm end
  if now and now - day < 7 and day < now then return DAYS[(day + 4) % 7 + 1] end

  return ("%d %s"):format(t.d, MONTHS[t.m])
end

-- A fact's date: "Today, 14:32", "Yesterday, 14:32" or "7 Dec 2026, 14:32".
local function long_date(stamp)
  local day, t = day_of(stamp)
  local now = day_of(today)

  if not day then return tostring(stamp or "") end
  if day == now then return "Today, " .. t.hm end
  if now and day == now - 1 then return "Yesterday, " .. t.hm end

  return ("%d %s %d, %s"):format(t.d, MONTHS[t.m], t.y, t.hm)
end

--------------------------------------------------------------------------
-- The window and its views.
--------------------------------------------------------------------------

local take_picture           -- below: a picture into a new item's sheet
local show_item              -- below: item N chosen, under All

local win, err = ui.window{ title = "Backlog", w = W, h = H, x = 100, y = 60, header = true,
  drops = true,
  properties = {
    -- A picture's path: a new item with it. What a second Backlog hands this one.
    new = { get = function() return "" end, set = function(v) take_picture(v) end },
    -- An item's number: chosen, under All. What `backlog N` hands this one.
    show = { get = function() return "" end, set = function(v) return show_item(tonumber(v)) end },
  } }

if not win then
  print("backlog: " .. tostring(err))
  return
end

local function ask(source, a, done, name)
  a = a or {}
  a.lib, a.folder = LIB, FOLDER
  return win:ask(source, a, done, name)
end

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:fill(0, L.head - 1, self.w - 1, 1, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Backlog", theme.text, nil, "title")
end

local side                  -- made below, once `refresh` exists

local toggle = ui.iconbutton{ icon = "sidebar", name = "Sidebar" }
local search = ui.field{ w = 200, text = "", hint = "Search", icon = "search", name = "Search" }
local new_item = ui.button{ text = "New Item", icon = "plus", go = true }
local dots_items
local dots = ui.dots(function() return dots_items() end)
local header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "Open", sub = "", title_bar = true,
                          left = { toggle }, right = { search, new_item, dots } }

local cols = ui.view{ x = SIDE, y = L.head, w = LISTW, h = COLS }
local list = ui.list{ x = SIDE, y = L.head + COLS, w = LISTW, h = H - L.head - COLS - FOOT,
                      row_h = ROW, bare = true, arrows_choose = true, items = shown }
local pane = ui.view{ x = SIDE + LISTW, y = L.head, w = W - SIDE - LISTW, h = H - L.head - FOOT }
local foot = ui.view{ x = SIDE, y = H - FOOT, w = W - SIDE, h = FOOT }

pane.scroll, pane.extent, pane.spots = 0, 0, {}

-- Everything placed from the window's size and whether the sidebar shows.
local function lay_out()
  local sx = side_shown and SIDE or 0
  local empty = not loading and count == 0

  side_ground.hidden, side.hidden = not side_shown, not side_shown
  side_ground.h, side.h = H, H - L.head - 8
  header.x, header.w = sx, W - sx
  cols.x, cols.hidden = sx, empty
  list.x, list.h, list.hidden = sx, H - L.head - COLS - FOOT, empty
  pane.x = empty and sx or sx + LISTW
  pane.w, pane.h = W - pane.x, H - L.head - FOOT
  foot.x, foot.y, foot.w = sx, H - FOOT, W - sx
  toggle.ground = side_shown and theme.line_soft or nil
  win.dirty = true
end

--------------------------------------------------------------------------
-- Drawing.
--------------------------------------------------------------------------

-- A state as a dot and its word, in the state's colour. Returns the width.
local function draw_state(g, x, y, state, face, lit, words)
  local fh = gfx.height(face)

  words = words or backlog.STATE_NAMES[state] or tostring(state)
  g:fill_round(x, y + (fh - 8) // 2, 8, 8, lit and theme.text_on or state_ink(state), 4)
  g:text(x + 14, y, words, lit and theme.text_on or theme.text, nil, face)
  return 14 + gfx.measure(words, face)
end

local function state_width(state, face)
  return 14 + gfx.measure(backlog.STATE_NAMES[state] or tostring(state), face)
end

function cols:draw(g)
  local small = ui.type("small")
  local y = (self.h - 1 - gfx.height(small)) // 2
  local words = sort == "date" and "Date" or "How Soon"
  local ww = gfx.measure(words, small)

  g:fill(0, 0, self.w, self.h, theme.sunken)
  g:fill(0, self.h - 1, self.w, 1, theme.line_soft)
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(12 + 30, y, "#", theme.text_dim, nil, small)
  g:text(12 + 64, y, "Title", theme.text_dim, nil, small)
  g:text(self.w - 12 - 15 - ww, y, words, theme.text_dim, nil, small)
  g:line_icon(self.w - 12 - 15, (self.h - 1 - 15) // 2, "descending", theme.text_dim)
end

--
-- A row as drawn: the kind's icon in its colour, the number, the title and
-- under it the part, how soon and the pictures; the state and the date at
-- the right. Columns 22, 34, the rest and 84, 8 apart.
--
function list:draw_row(g, e, x, y, w, h, on)
  local lit = on and not theme.flat
  local ink = lit and theme.text_on or theme.text
  local dim = lit and theme.text_on or theme.text_dim
  local small = ui.type("small")
  local top = y + (h - gfx.height("label") - gfx.height(small)) // 2
  local under = top + gfx.height("label")
  local right = x + w - 12
  local tx = x + 64

  g:fill(0, y + h - 1, x + w, 1, theme.line_soft)
  g:line_icon(x, y + (h - 15) // 2, (KIND[e.kind] or KIND.idea).icon, lit and theme.text_on or kind_ink(e.kind))
  g:text(x + 30, y + (h - gfx.height(small)) // 2, tostring(e.number), dim, nil, small)

  draw_state(g, right - state_width(e.state, small), top + (gfx.height("label") - gfx.height(small)) // 2,
             e.state, small, lit)

  local date = short_date(e.written)

  g:text(right - gfx.measure(date, small), under, date, dim, nil, small)

  local room = right - 84 - 8 - tx
  local sub = ui.fitted((e.about ~= "" and e.about or "Other") .. " \u{00b7} " .. cap(e.soon), room - 40, small)

  g:text(tx, top, ui.fitted(e.title, room, "label"), ink, nil, "label")
  g:text(tx, under, sub, dim, nil, small)

  if e.pictures > 0 then
    local px = tx + gfx.measure(sub, small) + 8

    g:line_icon(px, under + (gfx.height(small) - 15) // 2, "attachment", dim)
    g:text(px + 17, under, tostring(e.pictures), dim, nil, small)
  end
end

local list_draw = list.draw
local painted_at = nil      -- how many items were read when rows were first painted
local started = sys.ticks()

function list:draw(g)
  list_draw(self, g)

  if #shown > 0 and not painted_at then
    painted_at = count
    print(("backlog: first rows painted at %d read, after %d ms"):format(
          count, (sys.ticks() - started) * 1000 // counter_hz))
  end

  if #shown == 0 and loading then
    ui.waiting(g, 0, 0, self.w, self.h, "Reading the backlog\u{2026}")
  elseif #shown == 0 then
    ui.empty(g, 0, 0, self.w, self.h,
             query ~= "" and "No matches"
             or choice == "waiting" and "Nothing waiting for you" or "Nothing here")
  end
end

-- A card: the sunken ground and a soft rule, as the kit's cards are.
local function card(g, x, y, w, h)
  g:fill_round(x, y, w, h, theme.sunken, L.card_r)
  g:frame_round(x, y, w, h, theme.line_soft, L.card_r)
end

-- Text in paragraphs, wrapped to `room`.
local function paragraphs(text, room, face)
  local out = {}

  for para in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
    for _, line in ipairs(ui.wrapped(para, room, face)) do out[#out + 1] = line end
  end

  return out
end

-- Diego's notes and Claude's answers, in the order they were written.
local function conversation(t)
  local out = {}

  for i, n in ipairs(t.notes or {}) do out[#out + 1] = { who = "Diego", n = n, i = i } end
  for i, n in ipairs(t.answers and t.answers.notes or {}) do
    out[#out + 1] = { who = "Claude", n = n, i = 1000 + i }
  end

  table.sort(out, function(a, b)
    if a.n.time ~= b.n.time then return a.n.time < b.n.time end
    return a.i < b.i
  end)

  return out
end

local want_thumb             -- below: a thumbnail made on a later pass
local open_sheet             -- below: the New Item sheet
local said_thumbs = {}

-- The kind's badge, the title, and kind, number, part, how soon and state.
local function draw_top(g, e, x, y, w)
  local small = ui.type("small")
  local words = ("%s #%d \u{00b7} %s \u{00b7} %s \u{00b7} "):format(
                backlog.KIND_NAMES[e.kind] or e.kind, e.number,
                e.about ~= "" and e.about or "Other", cap(e.soon))
  local state = backlog.STATE_NAMES[e.state] or e.state
  local version = full and full.number == e.number and full.answers and full.answers.head.version

  if e.state == "built" and version then state = state .. " in " .. version end

  g:fill_round(x, y, 38, 38, theme.line_soft, theme.radius.card)
  g:line_icon(x + 10, y + 10, (KIND[e.kind] or KIND.idea).icon, kind_ink(e.kind), 19)
  g:text(x + 50, y, ui.fitted(e.title, w - 50, "title"), theme.text, nil, "title")

  local my = y + gfx.height("title") + 4

  g:text(x + 50, my, words, theme.text_dim, nil, small)
  draw_state(g, x + 50 + gfx.measure(words, small), my, e.state, small, false, state)
  return math.max(y + 38, my + gfx.height(small))
end

-- What was written, and the pictures as thumbnails with their names.
local function draw_writing(g, t, x, y, w)
  local small = ui.type("small")
  local lines = paragraphs(t.body, w - 28, "text")
  local names = {}

  for name in (t.head.pictures or ""):gmatch("%S+") do names[#names + 1] = name end
  if #lines == 0 and #names == 0 then return y end

  local lh = gfx.height("text")
  local h = 10 + #lines * lh + (#names > 0 and (8 + THUMB_H + 4 + gfx.height(small)) or 0) + 12

  card(g, x, y, w, h)

  for i, line in ipairs(lines) do g:text(x + 14, y + 10 + (i - 1) * lh, line, theme.text, nil, "text") end

  local px, py = x + 14, y + 10 + #lines * lh + 8

  for _, name in ipairs(names) do
    if px + THUMB_W > x + w - 14 then break end

    local path = files.join(FOLDER, name)
    local thumb = ("thumb:%dx%d:%s"):format(THUMB_W, THUMB_H, path)

    if ready[thumb] then
      g:lent(px, py, THUMB_W, THUMB_H, thumb, THUMB_W, THUMB_H)

      if not said_thumbs[name] then
        said_thumbs[name] = true
        print(("backlog: thumbnail %s at %d,%d"):format(name, pane.x + px, pane.y + py))
      end
    else
      g:fill_round(px, py, THUMB_W, THUMB_H, theme.line_soft, 6)
      if ready[thumb] == nil then want_thumb(thumb) end
    end

    g:frame_round(px, py, THUMB_W, THUMB_H, theme.line_soft, 6)
    g:text(px, py + THUMB_H + 4, ui.fitted(name, THUMB_W, small), theme.text_dim, nil, small)
    pane.spots[#pane.spots + 1] = { x = px, y = py, w = THUMB_W, h = THUMB_H, open = "photo", path = path }
    px = px + THUMB_W + 10
  end

  return y + h
end

-- The facts filled in by themselves, two to a row.
local function draw_facts(g, t, x, y, w)
  local small = ui.type("small")
  local h_ = t.head
  local screen = h_.screen and h_.screen:gsub("x", " \u{00d7} ")
  local log = h_.log and (t.log_lines and ("%s, %d lines"):format(h_.log, t.log_lines) or h_.log)
  local facts = {}

  for _, f in ipairs({ { "Machine", h_.machine }, { "Version", h_.version }, { "Screen", screen },
                       { "Written", h_.written and long_date(h_.written) }, { "Log", log, link = true },
                       { "About", h_.about } }) do
    if f[2] and f[2] ~= "" then facts[#facts + 1] = f end
  end

  if #facts == 0 then return y end

  local lh = gfx.height(small) + 4
  local rows = (#facts + 1) // 2
  local h = 8 + rows * lh + 8
  local half = (w - 28) * 3 // 5

  card(g, x, y, w, h)

  for i, f in ipairs(facts) do
    local fx = x + 14 + ((i - 1) % 2 == 0 and 0 or half)
    local fy = y + 8 + ((i - 1) // 2) * lh
    local room = ((i - 1) % 2 == 0 and half or (w - 28 - half)) - 74

    g:text(fx, fy, f[1], theme.text_dim, nil, small)
    g:text(fx + 74, fy, ui.fitted(f[2], room, small), f.link and theme.accent or theme.text, nil, small)

    if f.link then
      pane.spots[#pane.spots + 1] = { x = fx + 74, y = fy, w = gfx.measure(f[2], small), h = lh,
                                      open = "texteditor", path = files.join(FOLDER, h_.log) }
    end
  end

  return y + h
end

--
-- **Answering back** (B7): under the conversation, Still Broken and Works
-- on a Built item, a reply field on a Question. Real controls, placed
-- each time the pane is drawn.
--
local ACT_H = 50
local act = {
  works = ui.button{ x = 0, y = 0, text = "Works", icon = "check", go = true },
  broken = ui.button{ x = 0, y = 0, text = "Still Broken", icon = "undo" },
  reply = ui.field{ x = 0, y = 0, w = 200, text = "", hint = "Reply to Claude", name = "Reply" },
  send = ui.button{ x = 0, y = 0, text = "Reply", go = true },
}
local act_said = {}

for _, k in ipairs{ "works", "broken", "send" } do act[k]:fit() end
for _, k in ipairs{ "works", "broken", "reply", "send" } do
  act[k].hidden = true
  pane:add(act[k])
end

-- What can be answered on item `e` now: "built", "question" or nil.
local function act_for(e)
  return e and (e.state == "built" or e.state == "question") and e.state or nil
end

local function centre(v)
  local x, y = v:in_window()

  return ("%d,%d"):format(x + v.w // 2, y + v.h // 2)
end

-- The row's controls placed in a row at `y`, from `x` to `x + w`.
local function place_act(g, t, kind, x, y, w)
  local small = ui.type("small")
  local cy = y + (ACT_H - 28) // 2

  g:fill(x + 1, y, w - 2, 1, theme.line_soft)

  if kind == "built" then
    local version = t.answers and t.answers.head.version
    local running = (sys.build() or {}).version
    local hint = version and version ~= running and ("Update to %s and check it."):format(version)
                 or "Check it in this build."

    g:text(x + 14, y + (ACT_H - gfx.height(small)) // 2, hint, theme.text_dim, nil, small)
    act.works.x, act.works.y = x + w - 14 - act.works.w, cy
    act.broken.x, act.broken.y = act.works.x - 8 - act.broken.w, cy
  else
    act.send.x, act.send.y = x + w - 14 - act.send.w, cy
    act.reply.x, act.reply.y, act.reply.w = x + 14, cy, act.send.x - 8 - (x + 14)
  end

  act.works.hidden, act.broken.hidden = kind ~= "built", kind ~= "built"
  act.reply.hidden, act.send.hidden = kind ~= "question", kind ~= "question"

  local key = kind .. " " .. t.number

  if not act_said[key] then
    act_said[key] = true
    if kind == "built" then
      print(("backlog: #%d built, Works %s, Still Broken %s"):format(t.number, centre(act.works), centre(act.broken)))
    else
      print(("backlog: #%d a question, Reply field %s, Reply %s"):format(t.number, centre(act.reply), centre(act.send)))
    end
  end
end

-- The conversation: each note with who wrote it, when, and its state.
local function draw_talk(g, t, x, y, w, kind)
  local small = ui.type("small")
  local talk = conversation(t)

  if #talk == 0 then return y end

  local lh = gfx.height("text")
  local blocks, h = {}, 10 + gfx.height(small) + 4

  for _, c in ipairs(talk) do
    local lines = paragraphs(c.n.text, w - 28 - 38, "text")
    local bh = math.max(28, gfx.height("label") + 2 + #lines * lh) + 16

    blocks[#blocks + 1] = { c = c, lines = lines, h = bh }
    h = h + bh
  end

  card(g, x, y, w, h + 4 + (kind and ACT_H or 0))
  g:text(x + 14, y + 10, "Conversation", theme.text_dim, nil, small)

  local by = y + 10 + gfx.height(small) + 4

  for i, b in ipairs(blocks) do
    local c, ax, ty = b.c, x + 14, by + 8

    if i > 1 then g:fill(x + 1, by, w - 2, 1, theme.line_soft) end

    local claude = c.who == "Claude"
    local letter = claude and "C" or "D"

    g:fill_round(ax, ty, 28, 28, claude and CLAUDE_INK or theme.line_soft, 28 // 2)
    g:text(ax + (28 - gfx.measure(letter, "label")) // 2, ty + (28 - gfx.height("label")) // 2, letter,
           claude and 0xffffffff or theme.text, nil, "label")

    local tx = ax + 38
    local when = (long_date(c.n.time):gsub("^Today, ", ""))

    g:text(tx, ty, c.who, theme.text, nil, "label")
    tx = tx + gfx.measure(c.who, "label") + 8
    g:text(tx, ty + (gfx.height("label") - gfx.height(small)) // 2, when, theme.text_dim, nil, small)
    tx = tx + gfx.measure(when, small) + 8
    if c.n.state then draw_state(g, tx, ty + (gfx.height("label") - gfx.height(small)) // 2, c.n.state, small) end

    for k, line in ipairs(b.lines) do
      g:text(ax + 38, ty + gfx.height("label") + 2 + (k - 1) * lh, line, theme.text, nil, "text")
    end

    by = by + b.h
  end

  if kind then
    place_act(g, t, kind, x, y + h + 4, w)
    return y + h + 4 + ACT_H
  end

  return y + h + 4
end

function pane:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  self.spots = {}

  self.empty_box = nil

  if not loading and count == 0 then
    self.empty_box = ui.empty(g, 0, 0, self.w, self.h, "No items yet", "New Item\u{2026}")
    return
  end

  g:fill(0, 0, 1, self.h, theme.line_soft)

  local e = chosen and items[chosen]
  local kind = full and e and full.number == e.number and act_for(e)

  for _, v in pairs(act) do v.hidden = true end

  if not e then return end

  local x, w = 22, self.w - 44
  local y = draw_top(g, e, x, 18 - self.scroll, w) + 12

  if full and full.number == e.number then
    y = draw_writing(g, full, x, y, w)
    y = draw_facts(g, full, x, y + 12, w)
    y = draw_talk(g, full, x, y + 12, w, kind)
  end

  self.extent = y + 18 + self.scroll
end

function pane:wheel(n)
  self.scroll = math.max(0, math.min(self.scroll - n * 40, self.extent - self.h))
  win.dirty = true
  return true
end

-- A thumbnail opens in Photo Viewer, the log in Text Editor; the empty
-- state's button opens the New Item sheet.
function pane:mouse(action, x, y)
  if action ~= "press" then return true end

  local b = self.empty_box

  if b and x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then
    open_sheet()
    return true
  end

  for _, s in ipairs(self.spots) do
    if x >= s.x and x < s.x + s.w and y >= s.y and y < s.y + s.h then
      fs.send("/Running/wm", { type = "launch", program = s.open, args = files.quote(s.path), wait = false })
      return true
    end
  end

  return true
end

-- "today at 17:58", "yesterday at 9:10" or "on 7 Dec 2026 at 14:51".
local function fetched_words(stamp)
  local day = long_date(stamp)
  local today_at, yesterday_at = day:match("^Today, (.+)"), day:match("^Yesterday, (.+)")

  if today_at then return "today at " .. today_at end
  if yesterday_at then return "yesterday at " .. yesterday_at end

  return "on " .. (day:gsub(", ", " at "))
end

function foot:draw(g)
  local small = ui.type("small")
  local open, wait, fetched = 0, 0, ""

  for _, e in pairs(items) do
    if not closed(e) then open = open + 1 end
    if waiting(e) then wait = wait + 1 end
    if e.read > fetched then fetched = e.read end
  end

  g:fill(0, 0, self.w, self.h, theme.sunken)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local y = (self.h - gfx.height(small)) // 2

  if count > 0 then
    g:text(14, y, ("%d open, %d waiting for you"):format(open, wait), theme.text_dim, nil, small)
  end

  if fetched ~= "" then
    local words = "Claude fetched " .. fetched_words(fetched)

    g:text(self.w - 14 - gfx.measure(words, small), y, words, theme.text_dim, nil, small)
  end
end

--------------------------------------------------------------------------
-- What changes it.
--------------------------------------------------------------------------

function want_thumb(thumb)
  if ready[thumb] ~= nil or pane.making then return end

  pane.making = true
  win:soon(function()
    pane.making = false
    ready[thumb] = ui.picture(thumb) and true or false
    win.dirty = true
  end)
end

local function counts()
  local c = { open = 0, waiting = 0, done = 0, all = count }

  for _, k in ipairs(backlog.KINDS) do c[k] = 0 end

  for _, e in pairs(items) do
    if not closed(e) then
      c.open = c.open + 1
      c[e.kind] = (c[e.kind] or 0) + 1
    end
    if waiting(e) then c.waiting = c.waiting + 1 end
    if e.state == "done" then c.done = c.done + 1 end
  end

  return c
end

-- The sidebar's rows, a spinner where each count goes until the heads are read.
local function side_items()
  local c = counts()

  local function n(v) return not loading and tostring(v) or nil end

  local out = {
    { heading = true, name = "Items" },
    { id = "open", name = "Open", icon = "inbox", note = n(c.open), busy = loading },
    { id = "waiting", name = "Waiting for Me", icon = "comment", note = n(c.waiting), busy = loading,
      dot = c.waiting > 0 and "warn" or nil },
    { id = "done", name = "Done", icon = "done", note = n(c.done), busy = loading },
    { id = "all", name = "All", icon = "all", note = n(c.all), busy = loading },
    { heading = true, name = "Kinds" },
  }

  for _, k in ipairs(backlog.KINDS) do
    out[#out + 1] = { id = "kind:" .. k, name = backlog.KIND_NAMES[k], icon = KIND[k].icon,
                      ink = kind_ink(k), note = n(c[k]), busy = loading }
  end

  return out
end

local function subject()
  local kind = choice:match("^kind:(.+)$")

  return kind and backlog.KIND_NAMES[kind] or CHOICE_NAMES[choice]
end

local function since()
  if looked == "" then return "" end

  local n = 0

  for _, e in pairs(items) do
    if e.answered > looked then n = n + 1 end
  end

  return n > 0 and ("%d answered since you looked"):format(n) or ""
end

-- Item `n` read whole for the pane.
local function load_full(n)
  ask(READ, { number = n }, function(t)
    if chosen ~= n or not t then return end

    t.number = n
    full = t
    print(("backlog: showing #%d, %d in the conversation"):format(n, #conversation(t)))
    win.dirty = true
  end, "read #" .. n)
end

local function choose(n)
  if n == chosen then return end

  chosen, full, pane.scroll = n, nil, 0
  act.reply.text = ""
  act_said = {}
  win.dirty = true
  if n then load_full(n) end
end

-- The list again from what is known: filtered, sorted, the choice kept.
local function refresh()
  local out = {}

  for _, e in pairs(items) do
    if fits(e) then out[#out + 1] = e end
  end

  table.sort(out, function(a, b)
    if sort == "soon" and a.soon ~= b.soon then
      return (SOON_RANK[a.soon] or 0) > (SOON_RANK[b.soon] or 0)
    end
    return a.number > b.number
  end)

  shown = out
  list.items = shown
  list.selected = 1

  for i, e in ipairs(shown) do
    if e.number == chosen then list.selected = i end
  end

  side.items = side_items()
  header.title, header.sub = subject(), since()
  lay_out()

  if not (chosen and items[chosen] and fits(items[chosen])) then
    choose(shown[1] and shown[1].number or nil)
  end
end

local function said_counts()
  local c = counts()
  local kinds = {}

  for _, k in ipairs(backlog.KINDS) do kinds[#kinds + 1] = k .. "=" .. c[k] end
  print(("backlog: counts open=%d waiting=%d done=%d all=%d %s"):format(
        c.open, c.waiting, c.done, c.all, table.concat(kinds, " ")))
end

local function said_filter(what)
  print(("backlog: filter %s, %d shown"):format(what, #shown))
end

local function take(list_)
  for _, e in ipairs(list_ or {}) do
    if not items[e.number] then count = count + 1 end
    items[e.number] = e
  end
end

-- The heads of `numbers` from `from` on, a chunk an ask, then `done`.
local function read_heads(numbers, from, done)
  local chunk = {}

  for i = from, math.min(#numbers, from + CHUNK - 1) do chunk[#chunk + 1] = numbers[i] end
  if #chunk == 0 then return done() end

  ask(HEADS, { numbers = chunk }, function(got)
    take(got)
    refresh()
    read_heads(numbers, from + CHUNK, done)
  end, "heads")
end

-- A name in the folder changed: what changed is read again, and nothing else.
local function folder_changed()
  ask(STAMPS, nil, function(got)
    if not got then return end

    local here, again = {}, {}

    today = got.now or today

    for _, s in ipairs(got.stamps) do
      here[s[1]] = true
      if not items[s[1]] or items[s[1]].stamp ~= s[2] then again[#again + 1] = s[1] end
    end

    for n in pairs(items) do
      if not here[n] and not items[n].pending then
        items[n], count = nil, count - 1
        print(("backlog: #%d gone"):format(n))
      end
    end

    if #again == 0 then
      refresh()
      return
    end

    ask(HEADS, { numbers = again }, function(list_)
      take(list_)

      for _, e in ipairs(list_ or {}) do
        print(("backlog: #%d now %s"):format(e.number, backlog.STATE_NAMES[e.state] or e.state))

        -- The item on the right read again, so its conversation is whole.
        if e.number == chosen then
          chosen = nil
          choose(e.number)
        end
      end

      refresh()
      said_counts()
    end, "heads")
  end, "stamps")
end

local function set_choice(id)
  choice = id
  side.selected = id
  list.top = 1
  refresh()
  said_filter(id)
end

local function toggle_side()
  side_shown = not side_shown
  lay_out()
end

local function set_sort(by)
  sort = by
  refresh()
  ask(SAVE_SORT, { sort = by })
end

local function show_in_tracker()
  fs.send("/Running/wm", { type = "launch", program = "tracker", args = files.quote(FOLDER), wait = false })
end

local function withdraw()
  local e = chosen and items[chosen]

  if not e or closed(e) then return end

  e.state = "withdrawn"
  refresh()
  ask(WITHDRAW, { number = e.number }, function(ok, why)
    if not ok then print("backlog: could not withdraw #" .. e.number .. ": " .. tostring(why)) end
  end, "withdraw")
end

-- A note of Diego's on item `e`, with a state or none. The row changes at
-- once; the pane is read again once it is written.
local function write_note(e, text, state, how)
  if state then e.state = state end
  refresh()
  ask(NOTE, { number = e.number, text = text, state = state }, function(ok, why)
    if ok then
      print(("backlog: #%d %s"):format(e.number, how))
      load_full(e.number)
    else
      print(("backlog: could not write a note on #%d: %s"):format(e.number, tostring(why)))
    end
  end, "note")
end

local noting = nil                -- the note sheet, while it is open

local function close_note()
  if not noting then return end
  noting:close()
  noting = nil
  win:focus_on(list)
  win.dirty = true
end

-- Still Broken or Add Note: a sheet with the words, written as a note.
local function note_sheet(spec)
  local e = chosen and items[chosen]

  if noting or not e then return end

  local s = ui.sheet{ title = spec.title, sub = spec.sub, w = 520 }
  local text = docview.new(ui, { x = 18, y = 0, w = 520 - 36, h = 120, text = "", wrap = true, column = 1000,
                                 takes_tab = false, ground = theme.sunken, pad_x = 8, pad_y = 6 })

  s:top(70)
  text.y = 70
  s:put(text)
  s:top(70 + 120 + 8)
  s:foot{ { spec.go, function()
            local words = text:content()

            close_note()
            write_note(e, words, spec.state, spec.how)
          end, true },
          { "Cancel", function() close_note() print("backlog: note cancelled") end } }
  noting = s
  win:add(s)
  win:focus_on(text)

  local at = {}

  for _, b in ipairs(s.panel.children or {}) do
    if b.text == spec.go or b.text == "Cancel" then at[#at + 1] = b.text .. " " .. centre(b) end
  end

  print(("backlog: note sheet %s on #%d, text %s, %s"):format(spec.title, e.number, centre(text),
        table.concat(at, ", ")))
end

local function add_note()
  note_sheet{ title = "Add Note", go = "Add", how = "a note added" }
end

act.works.on_click = function()
  local e = chosen and items[chosen]

  if e and e.state == "built" then write_note(e, "", "done", "works, Done") end
end

act.broken.on_click = function()
  note_sheet{ title = "Still Broken", sub = "What is still wrong. The item opens again.",
              go = "Still Broken", state = "open", how = "still broken, Open again" }
end

local function send_reply()
  local e = chosen and items[chosen]
  local words = act.reply.text

  if not (e and e.state == "question" and words:find("%S")) then return end
  act.reply.text = ""
  write_note(e, words, nil, "replied")
end

act.send.on_click = send_reply
act.reply.on_enter = send_reply

local function to_trash()
  local n = chosen

  if not (n and items[n]) then return end

  items[n], count = nil, count - 1
  chosen = nil
  refresh()
  ask(TRASH, { number = n }, function(ok, why)
    print(ok and ("backlog: #%d moved to the Trash"):format(n)
             or ("backlog: could not move #%d to the Trash: %s"):format(n, tostring(why)))
  end, "trash")
end

--------------------------------------------------------------------------
-- The New Item sheet (B4): kind, title, text, About, How Soon, pictures,
-- the log, and the facts. Add writes it on the worker, and its row is in
-- the list at the press.
--------------------------------------------------------------------------

local SW = 740                         -- the sheet's width, as drawn
local LABEL_R, CX = 114, 124           -- labels end at 114, controls start at 124
local CW = SW - CX - 22
local THUMB_SW, THUMB_SH = 96, 60      -- a recent capture
local ABOUT_W = 210
local SOON_WORDS = { "Later", "Soon", "Now" }
local PLACES = { { "The desktop", "The desktop", line = "monitor" },
                 { "The system", "The system", line = "cpu" },
                 { "Other", "Other", line = "more" } }

local sheet, confirm = nil, nil
local marking = nil           -- the Mark sheet, while it is open
local form = nil              -- the sheet's controls and what it holds

local function is_picture(path)
  local l = tostring(path):lower()

  return l:match("%.png$") or l:match("%.jpe?g$")
end

-- A capture's caption: the time today, Yesterday, else the short date.
local function capture_words(stamp)
  local day, t = day_of(stamp)
  local now = day_of(today)

  if not day then return nil end
  if day == now then return t.hm end
  if now and day == now - 1 then return "Yesterday" end
  return short_date(stamp)
end

-- The machine, the version, the screen and the time, as one dim line.
local function facts_line()
  local f = form and form.facts

  if not f then return "\u{2026}" end

  local parts = {}

  if f.machine then parts[#parts + 1] = f.machine end
  if f.version then parts[#parts + 1] = "Kosmos " .. f.version end
  if f.screen then parts[#parts + 1] = (f.screen:gsub("x", " \u{00d7} ")) end
  parts[#parts + 1] = long_date(f.now)
  return table.concat(parts, " \u{00b7} ")
end

-- A rectangle's edge in dashes, for Add Picture's box.
local function dashed(g, x, y, w, h, ink)
  for i = 0, w - 1, 7 do
    g:fill(x + i, y, math.min(4, w - i), 1, ink)
    g:fill(x + i, y + h - 1, math.min(4, w - i), 1, ink)
  end

  for i = 0, h - 1, 7 do
    g:fill(x, y + i, 1, math.min(4, h - i), ink)
    g:fill(x + w - 1, y + i, 1, math.min(4, h - i), ink)
  end
end

local function attach(path, how)
  if not form then return end

  for _, p in ipairs(form.pictures) do
    if p == path then return end
  end

  form.pictures[#form.pictures + 1] = path
  print(("backlog: attached %s (%s)"):format(path, how))
  win.dirty = true
end

local function detach(path)
  for i, p in ipairs(form and form.pictures or {}) do
    if p == path then
      table.remove(form.pictures, i)
      print("backlog: took off " .. path)
      win.dirty = true
      return
    end
  end
end

-- Mark: the picture large in a sheet of its own. Done keeps a marked copy
-- in its place, and the file it came from is left as it was.
local function mark_picture(path)
  if marking or not form then return end

  local picture = use("/Kosmos/Libraries/pictures.lua").from(path)

  if not picture then
    print("backlog: could not read " .. path)
    return
  end

  local function close_mark()
    marking:close()
    marking = nil
    picture:free()
    win.dirty = true
  end

  marking = use("/Kosmos/Libraries/annotate.lua").sheet{
    win = win, picture = picture, say = print,
    on_done = function(marked, n)
      local folder = "/Temporary/Backlog"
      local base = (path:match("([^/]+)$") or "picture"):gsub("%.%w+$", "")

      files.make_folder(folder)

      local out = files.join(folder, files.free_name(folder, base .. "-marked.png") or (base .. "-marked.png"))
      local ok, why = fs.write(out, gfx.encode_png(marked))

      marked:free()

      if ok and form then
        for i, p in ipairs(form.pictures) do
          if p == path then form.pictures[i] = out end
        end
        print(("backlog: marked %s with %d marks, kept as %s"):format(path, n, out))
      else
        print("backlog: the marked picture was not written: " .. tostring(why))
      end

      close_mark()
    end,
    on_cancel = function()
      print("backlog: marking cancelled")
      close_mark()
    end }

  win:add(marking)
  print("backlog: marking " .. path)
end

-- Add Picture…: the Open window, at the captures when there are any.
local function choose_picture()
  local chooser = use("/Kosmos/Libraries/panel.lua").open{
    start = form and form.captures and "/Home/Captures" or "/Home", title = "Add a picture",
    filter = is_picture,
    on_choose = function(path) attach(path, "chosen") end,
  }

  if chooser then chooser:run() end
end

--
-- A picture from the clipboard: a grey frame at once, then encoded and
-- kept in /Temporary by the worker, then attached. False when the
-- clipboard holds no picture.
--
local function paste_picture()
  if not form then return false end

  local got = use("/Kosmos/Libraries/wmproto.lua").paste_into("picture")

  if not got then return false end

  local f = form

  f.pending = f.pending + 1
  win.dirty = true

  win:soon(function()
    local ok, png = pcall(gfx.encode_png, got.surface)

    use("/Kosmos/Libraries/regions.lua").free(got.region)

    if not ok then
      f.pending = f.pending - 1
      print("backlog: the pasted picture could not be kept: " .. tostring(png))
      return
    end

    ask(PUT, { path = ("/Temporary/backlog-paste-%d.png"):format(sys.ticks()), bytes = png },
        function(path, why)
          f.pending = f.pending - 1
          if path and form == f then attach(path, "pasted") end
          if not path then print("backlog: the pasted picture could not be kept: " .. tostring(why)) end
          win.dirty = true
        end, "paste")
  end)

  return true
end

-- Whether anything was typed or attached, which closing would lose.
local function typed()
  return form ~= nil and (form.title.text:find("%S") ~= nil or form.text:content():find("%S") ~= nil
                          or #form.pictures > 0)
end

-- What the sheet holds, to open it again as it was.
local function draft_of()
  local pictures = {}

  for i, p in ipairs(form.pictures) do pictures[i] = p end

  return { kind = form.kind, title = form.title.text, body = form.text:content(),
           about = form.about.value, soon = backlog.SOON[form.soon.on], pictures = pictures,
           log = form.log.checked }
end

local function close_sheet(how)
  if confirm then confirm:close() end
  confirm = nil
  if not sheet then return end

  sheet:close()
  sheet, form = nil, nil
  print("backlog: new item sheet closed, " .. how)
  win:focus_on(list)
  win.dirty = true
end

local function keep_editing()
  if confirm then confirm:close() end
  confirm = nil
  if form then win:focus_on(form.title) end
  print("backlog: kept editing")
end

-- Escape or Cancel with something typed: asked before it is thrown away.
local function ask_throw()
  if confirm then return end

  local c = ui.sheet{ title = "Throw away this item?", sub = "What you wrote is not kept.", w = 420 }

  c:foot{ { "Keep Editing", keep_editing, true },
          { "Throw Away", function() close_sheet("thrown away") end, stop = true } }
  confirm = c
  win:add(c)

  local at = {}

  for _, b in ipairs(c.panel.children or {}) do
    local which = b.text == "Throw Away" and "throw" or b.text == "Keep Editing" and "keep"

    if which then
      at[#at + 1] = ("%s %d,%d"):format(which, c.panel.x + b.x + b.w // 2, c.panel.y + b.y + b.h // 2)
      if which == "keep" then win:focus_on(b) end
    end
  end

  print("backlog: asking before throwing away the new item; " .. table.concat(at, " "))
end

local function cancel()
  if typed() then ask_throw() else close_sheet("cancelled") end
end

--
-- Add: the sheet closes at the press and the row is in the list from what
-- the window knows, under the number after the highest it has. The worker
-- copies the pictures, writes the log and the item, and the folder's pulse
-- reads it back. If it is refused, the sheet opens again as it was.
-- `after`, when given, is called once the item is written.
--
local function add(after)
  if not form then return end

  local title = form.title.text:match("^%s*(.-)%s*$")

  if title == "" then
    win:focus_on(form.title)
    return
  end

  local draft = draft_of()
  local body = (draft.body:gsub("%s+$", ""))
  local n = 1

  for k in pairs(items) do
    if k >= n then n = k + 1 end
  end

  local e = { number = n, kind = draft.kind, title = title, about = draft.about, soon = draft.soon,
              written = today, state = "new", changed = today, pictures = #draft.pictures,
              answered = "", read = "", stamp = "", pending = true,
              words = table.concat({ title, draft.about, body }, "\n"):lower() }

  close_sheet("added")
  if not items[n] then count = count + 1 end
  items[n] = e

  if query ~= "" then query, search.text, search.caret, search.anchor = "", "", 1, nil end
  if not fits(e) then choice, side.selected = "open", "open" end

  choose(n)
  refresh()
  print(("backlog: adding #%d, %s, %d pictures, log %s"):format(n, draft.kind, #draft.pictures,
        draft.log and "on" or "off"))

  ask(ADD, { kind = draft.kind, title = title, body = body, about = draft.about, soon = draft.soon,
             pictures = draft.pictures, log = draft.log }, function(got, why)
    e.pending = nil

    if got and got.number == n then
      e.written, e.changed = got.written or e.written, got.written or e.changed
      print(("backlog: added #%d, %d pictures, %s"):format(n, got.pictures,
            got.log and "the log attached" or "no log"))
      win.dirty = true
      if after then after() end
      return
    end

    if items[n] == e then items[n], count = nil, count - 1 end

    if got then
      -- Written under another number: the folder's pulse brings that one.
      print(("backlog: added as #%d, not #%d"):format(got.number, n))
      refresh()
      if after then after() end
      return
    end

    print("backlog: not added: " .. tostring(why))
    refresh()
    open_sheet(draft)
  end, "add")
end

-- A picture for a new item: the sheet opened with it, or added to the one open.
show_item = function(n)
  if not (n and items[n]) then return false end

  set_choice("all")
  choose(n)
  refresh()
  return true
end

take_picture = function(path)
  path = tostring(path or "")
  if path == "" then return end

  print("backlog: a new item with " .. path)

  if sheet then
    form.pictures[#form.pictures + 1] = path
    win.dirty = true
    win:focus_on(form.title)
  else
    open_sheet{ pictures = { path } }
  end
end

--
-- The sheet, as `docs/backlog.html` draws it: labels right-aligned in a
-- column of 92, the controls beside them, the pictures, the log's tick,
-- the facts under a rule, and Cancel and Add Item. `draft` fills it again.
--
function open_sheet(draft)
  if sheet then
    win:focus_on(form.title)
    return
  end

  draft = draft or {}

  local small = ui.type("small")
  local y_kind, y_title, y_text, y_about, y_pics = 52, 93, 134, 228, 269
  local y_sub = y_pics + THUMB_H + 4
  local y_log = y_sub + gfx.height(small) + 8
  local y_rule = y_log + 24 + 12
  local y_facts = y_rule + 10
  local y_buttons = y_facts + gfx.height(small) + 14
  local s = ui.sheet{ title = "New Item", w = SW, h = y_buttons + 31 + 16 }
  local kind = draft.kind or "bug"
  local names, icons, inks, on = {}, {}, {}, 1

  for i, k in ipairs(backlog.KINDS) do
    names[i], icons[i], inks[i] = backlog.KIND_NAMES[k], KIND[k].icon, kind_ink(k)
    if k == kind then on = i end
  end

  local soon_on = 2

  for i, w in ipairs(backlog.SOON) do
    if w == draft.soon then soon_on = i end
  end

  local log_on = kind == "bug"

  if draft.log ~= nil then log_on = draft.log end

  local about_value = draft.about or "Other"
  local about_choices = {}

  for _, p in ipairs(PLACES) do about_choices[#about_choices + 1] = p end
  if about_value ~= "Other" then table.insert(about_choices, 1, { about_value, about_value }) end

  local f = {
    kind = kind, pictures = draft.pictures or {}, pending = 0, recents = {}, said = {},
    about_touched = draft.about ~= nil, log_touched = draft.log ~= nil,
    kinds = ui.segments{ x = CX, y = y_kind, items = names, icons = icons, inks = inks, on = on, name = "Kind" },
    title = ui.field{ x = CX, y = y_title, w = CW, text = draft.title or "", hint = "What it is, in a line",
                      name = "Title" },
    -- The words in the body face, wrapped to the box, as Mail's message is.
    text = docview.new(ui, { x = CX, y = y_text, w = CW, h = 84, text = draft.body or "",
                             wrap = true, column = 1000, takes_tab = false, ground = theme.sunken,
                             pad_x = 8, pad_y = 6 }),
    about = ui.dropdown{ x = CX, y = y_about, w = ABOUT_W, value = about_value, choices = about_choices,
                         name = "About" },
    soon = ui.segments{ x = CX + ABOUT_W + 18 + gfx.measure("How soon") + 18, y = y_about,
                        items = SOON_WORDS, on = soon_on, name = "How Soon" },
    strip = ui.view{ x = CX, y = y_pics - 8, w = CW, h = 8 + THUMB_H },
    log = ui.checkbox{ x = CX, y = y_log, h = 24, text = "Attach the log's last 400 lines",
                       checked = log_on, name = "Attach the Log" },
    cancel = ui.button{ text = "Cancel", name = "Cancel" },
    add = ui.button{ text = "Add Item", go = true, name = "Add Item" },
  }

  form, sheet = f, s

  -- Escape is the sheet's, so the title field does not empty itself on it.
  local field_key = f.title.key

  function f.title:key(c)
    if c == 27 then return false end
    return field_key(self, c)
  end

  f.title.on_enter = function() win:focus_on(f.text) end
  f.title.on_change = function()
    f.add.disabled = f.title.text:find("%S") == nil
    win.dirty = true
  end
  f.add.disabled = f.title.text:find("%S") == nil

  f.kinds.on_change = function(_, i)
    f.kind = backlog.KINDS[i]
    if not f.log_touched then f.log.checked = f.kind == "bug" end
    print(("backlog: kind %s, log %s"):format(f.kind, f.log.checked and "on" or "off"))
    win.dirty = true
  end
  f.log.on_change = function(_, ticked)
    f.log_touched = true
    print("backlog: log " .. (ticked and "on" or "off"))
  end
  f.about.on_change = function() f.about_touched = true end

  f.cancel.on_click = cancel
  f.add.on_click = function() add() end
  f.cancel:fit()
  f.add:fit()
  f.add.x, f.add.y = SW - 22 - f.add.w, y_buttons
  f.cancel.x, f.cancel.y = f.add.x - 8 - f.cancel.w, y_buttons

  -- The labels, the line under the pictures, the rule and the facts.
  local panel_draw = s.panel.draw

  function s.panel:draw(g)
    panel_draw(self, g)

    local fh = gfx.height()
    local hint = #f.recents > 0 and "Drop a picture here or paste one. The dimmed ones are your latest captures."
                 or "Drop a picture here or paste one."

    local function label(words, y, middle)
      g:text(LABEL_R - gfx.measure(words), middle and y + (31 - fh) // 2 or y + 6, words, theme.text_dim)
    end

    label("Kind", y_kind, true)
    label("Title", y_title, true)
    label("What happened", y_text)
    label("About", y_about, true)
    label("Pictures", y_pics - 2)
    g:text(CX + ABOUT_W + 18, y_about + (31 - fh) // 2, "How soon", theme.text_dim)
    g:text(CX, y_sub, ui.fitted(hint, CW, small), theme.text_dim, nil, small)
    g:fill(22, y_rule, SW - 44, 1, theme.line_soft)
    g:text(22, y_facts, ui.fitted(facts_line(), SW - 44, small), theme.text_dim, nil, small)
  end

  --
  -- The pictures: each attached one with an × to take it off, a grey frame
  -- for a paste on its way, the recent captures dimmed, and Add Picture….
  --
  -- The text's box, edged as a field is.
  local text_draw = f.text.draw

  function f.text:draw(g)
    text_draw(self, g)
    g:frame_round(0, 0, self.w, self.h, self.focused and theme.ring or theme.line_soft,
                  theme.radius.control)
  end

  local strip = f.strip

  strip.focusable = true

  function strip:draw(g)
    local top, x = 8, 0
    local room = self.w - THUMB_SW
    local shown = {}

    self.spots = {}

    local function thumb(path, w, h)
      local name = ("thumb:%dx%d:%s"):format(w, h, path)

      if ready[name] then
        g:lent(x, top, w, h, name, w, h)
      else
        g:fill_round(x, top, w, h, theme.line_soft, 6)
        if ready[name] == nil then want_thumb(name) end
      end

      g:frame_round(x, top, w, h, theme.line_soft, 6)
    end

    for _, path in ipairs(f.pictures) do
      shown[path] = true

      if x + THUMB_W <= room then
        local bx = x + THUMB_W - 13

        thumb(path, THUMB_W, THUMB_H)
        g:fill_round(bx, 1, 20, 20, theme.text, 20 // 2)
        g:line_icon(bx + 2, 3, "close", theme.window, 15)
        self.spots[#self.spots + 1] = { x = bx, y = 1, w = 20, h = 20, remove = path }

        -- Mark, on the picture's bottom left.
        local mw = 8 + 15 + 5 + gfx.measure("Mark", small) + 9
        local mx, my = x + 6, top + THUMB_H - 6 - 22

        g:fill_round(mx, my, mw, 22, theme.text, 22 // 2)
        g:line_icon(mx + 8, my + 4, "markpen", theme.window, 15)
        g:text(mx + 28, my + (22 - gfx.height(small)) // 2, "Mark", theme.window, nil, small)
        self.spots[#self.spots + 1] = { x = mx, y = my, w = mw, h = 22, mark = path }

        if not f.said["mark " .. path] then
          f.said["mark " .. path] = true
          print(("backlog: sheet picture %s, Mark %d,%d"):format(path, s.panel.x + self.x + mx + mw // 2,
                s.panel.y + self.y + my + 11))
        end
        x = x + THUMB_W + 10
      end
    end

    for _ = 1, f.pending do
      if x + THUMB_W <= room then
        g:fill_round(x, top, THUMB_W, THUMB_H, theme.line_soft, 6)
        x = x + THUMB_W + 10
      end
    end

    for i, r in ipairs(f.recents) do
      if not shown[r.path] and x + THUMB_SW + 10 <= room then
        thumb(r.path, THUMB_SW, THUMB_SH)
        g:wash(x, top, THUMB_SW, THUMB_SH, (theme.raised & 0xffffff) | 0x60000000)
        g:text(x, top + THUMB_SH + 4, ui.fitted(capture_words(r.when) or r.name, THUMB_SW, small),
               theme.text_dim, nil, small)
        self.spots[#self.spots + 1] = { x = x, y = top, w = THUMB_SW, h = THUMB_SH, recent = r.path }

        if not f.said[r.path] then
          f.said[r.path] = true
          print(("backlog: sheet recent %d at %d,%d %s"):format(i, s.panel.x + self.x + x + THUMB_SW // 2,
                s.panel.y + self.y + top + THUMB_SH // 2, r.path))
        end

        x = x + THUMB_SW + 10
      end
    end

    x = math.min(x, room)
    dashed(g, x, top, THUMB_SW, THUMB_SH, theme.line)
    g:line_icon(x + (THUMB_SW - 15) // 2, top + 12, "pictures", theme.text_dim)

    local words = "Add Picture\u{2026}"

    g:text(x + (THUMB_SW - gfx.measure(words, small)) // 2, top + 33, words, theme.text_dim, nil, small)
    self.spots[#self.spots + 1] = { x = x, y = top, w = THUMB_SW, h = THUMB_SH, choose = true }

    if self.focused and self.keyed then g:frame_round(0, 0, self.w, self.h, theme.ring, 6) end
  end

  function strip:mouse(action, x, y)
    if action ~= "press" then return true end

    for _, spot in ipairs(self.spots or {}) do
      if x >= spot.x and x < spot.x + spot.w and y >= spot.y and y < spot.y + spot.h then
        if spot.remove then detach(spot.remove)
        elseif spot.mark then mark_picture(spot.mark)
        elseif spot.recent then attach(spot.recent, "recent")
        else choose_picture() end
        return true
      end
    end

    return true
  end

  -- Control-V here takes a picture from the clipboard.
  function strip:edit(kind_)
    return kind_ == "paste" and paste_picture()
  end

  for _, v in ipairs({ f.kinds, f.title, f.text, f.about, f.soon, f.strip, f.log, f.cancel, f.add }) do
    s:put(v)
  end

  win:add(s)
  win:focus_on(f.title)

  local function at(v, dx)
    return ("%d,%d"):format(s.panel.x + v.x + (dx or v.w // 2), s.panel.y + v.y + v.h // 2)
  end

  local spots = {}

  for i, k in ipairs(backlog.KINDS) do
    local sx, w = f.kinds:segment(i)
    spots[#spots + 1] = "kind:" .. k .. " " .. at(f.kinds, sx + w // 2)
  end

  print(("backlog: new item sheet at %d,%d; %s title %s text %s log %s cancel %s add %s"):format(
        s.panel.x, s.panel.y, table.concat(spots, " "), at(f.title), at(f.text), at(f.log, 9),
        at(f.cancel), at(f.add)))

  ask(SHEET, nil, function(got, why)
    if form ~= f then return end

    if not got then
      print("backlog: the sheet's facts could not be read: " .. tostring(why))
      return
    end

    today = got.now or today
    f.facts, f.recents, f.captures = got, got.recents or {}, got.captures

    local choices = {}

    for _, a in ipairs(got.apps or {}) do choices[#choices + 1] = { a.title, a.title, icon = a.icon } end
    for _, p in ipairs(PLACES) do choices[#choices + 1] = p end

    f.about.choices = choices
    if not f.about_touched then f.about.value = got.about or "Other" end

    print(("backlog: sheet ready, about %s, %d recent captures, %d applications"):format(
          f.about.value, #f.recents, #(got.apps or {})))
    win.dirty = true
  end, "sheet")
end

-- The ⋮ tile: a new item, with the Open window over it for its picture.
local function add_picture()
  open_sheet()
  choose_picture()
end

--
-- The three dots: every command. Edit and the chosen item's Add Picture
-- are dimmed until the sheets that do them arrive.
--
function dots_items()
  local e = chosen and items[chosen]
  local none = (e == nil) or nil

  return {
    { tile = true, text = "New Item", line = "plus", hint = "Ctrl N", on_choose = function() open_sheet() end },
    { tile = true, text = "Add Picture", line = "pictures", on_choose = add_picture },
    { heading = true, text = "Item" },
    { text = "Edit\u{2026}", line = "compose", hint = "Return", disabled = true },
    { text = "Add Note\u{2026}", line = "comment", disabled = none, on_choose = add_note },
    { text = "Add Picture\u{2026}", line = "pictures", disabled = true },
    { text = "Show in Tracker", line = "open", on_choose = show_in_tracker },
    { text = "Withdraw", line = "close", disabled = (none or closed(e)) or nil, on_choose = withdraw },
    { text = "Move to Trash", line = "trash", hint = "Delete", disabled = none, on_choose = to_trash },
    { heading = true, text = "View" },
    { text = "Sidebar", line = "sidebar", hint = "Ctrl B", mark = side_shown, on_choose = toggle_side },
    { text = "Sort by Date", line = "datetime", mark = sort == "date", on_choose = function() set_sort("date") end },
    { text = "Sort by How Soon", line = "sort", mark = sort == "soon", on_choose = function() set_sort("soon") end },
    ui.shortcuts_foot(),
  }
end

side = ui.sidebar{ x = 0, y = L.head + 8, w = SIDE - 1, h = H - L.head - 8, items = {}, selected = choice,
                   filled = true, on_select = function(_, id) set_choice(id) end }

side.items = side_items()
toggle.on_click = toggle_side
new_item.on_click = function() open_sheet() end

list.on_select = function(_, e)
  if e then choose(e.number) end
end

function search:on_change()
  query = self.text
  list.top = 1
  refresh()
  said_filter(("search %q"):format(query))
end

--
-- Over the sheet: Escape is Cancel, Control-Return adds, and so does a
-- Return nothing else took; the window's own keys do nothing behind it.
-- Otherwise Control N a new item, Control B the sidebar, Control F the
-- search, Delete the chosen item.
--
function win:on_key(c)
  local k = ui.keyparts(c)
  local own = c == 2 or c == 6 or c == 14 or k == ui.DELETE or c == 127

  if marking then
    marking:key(c)
    return true
  end

  if noting then
    if c == 27 then close_note() print("backlog: note cancelled") return true end
    return own
  end

  if confirm then
    if c == 27 or k == 13 or k == 10 then keep_editing() return true end
    return own
  end

  if sheet then
    if c == 27 then cancel() return true end
    if k == 13 or k == 10 then add() return true end
    return own
  end

  if c == 14 then open_sheet() return true end
  if c == 2 then toggle_side() return true end
  if c == 6 then win:focus_on(search) return true end
  if k == ui.DELETE or c == 127 then to_trash() return true end
  return false
end

-- A picture pasted, or dropped from Tracker, goes into the sheet.
function win:on_edit(kind)
  return sheet ~= nil and kind == "paste" and paste_picture()
end

function win:on_drop(kind, payload)
  if not sheet or kind ~= "files" then return false end

  local took = false

  for path in tostring(payload):gmatch("[^\n]+") do
    if is_picture(path) then
      attach(path, "dropped")
      took = true
    end
  end

  return took
end

-- Closing the window with something in the sheet asks first; Save adds it.
win:ask_before_closing{
  changed = function() return sheet ~= nil and typed() end,
  name = function() return "the new item" end,
  save = function(after) add(after) end,
}

function win:on_resize(w, h)
  W, H = w, h
  lay_out()
end

-- Where the sidebar's rows and the search are, once drawn, for the display suite.
local placed = false

function win:on_frame()
  if placed or loading then return false end

  placed = true

  local spots = {}

  for _, id in ipairs({ "open", "waiting", "done", "all", "kind:bug" }) do
    local y, h = side:row_of(id)
    if y then spots[#spots + 1] = ("%s %d,%d"):format(id, side.x + side.w // 2, side.y + y + h // 2) end
  end

  print(("backlog: places %s search %d,%d list %d,%d rows %d"):format(table.concat(spots, " "),
        header.x + search.x + search.w // 2, header.y + search.y + search.h // 2, list.x, list.y + 2, ROW))
  return false
end

for _, v in ipairs({ side_ground, side, header, cols, list, pane, foot }) do win:add(v) end

lay_out()
win:focus_on(list)

ask(START, nil, function(got, why)
  if not got then
    print("backlog: the folder could not be read: " .. tostring(why))
    loading = false
    refresh()
    return
  end

  looked, today, sort = got.looked or "", got.now or "", got.sort or "date"

  if new_picture then take_picture(new_picture) end

  read_heads(got.numbers, 1, function()
    loading = false
    refresh()
    print(("backlog: %d items in %d ms, first rows painted at %d read"):format(count,
          (sys.ticks() - started) * 1000 // counter_hz, painted_at or 0))
    said_counts()

    if wanted then show_item(wanted) end

    local ok, no = win:watch_folder(FOLDER, folder_changed)

    if not ok then print("backlog: the folder will not say when it changes: " .. tostring(no)) end
  end)
end, "start")

win:run()
