-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon backlog
-- kosmos: name Kosmos Backlog
-- kosmos: section Development
-- kosmos: about Bugs, fixes and ideas for Kosmos, written down while using it
--
-- Kosmos Backlog's window (`docs/backlog.md` B3, drawn in `docs/backlog.html`).
-- The sidebar chooses what the list shows, the list holds the items, and
-- the pane on the right shows the chosen one with its pictures, facts and
-- conversation. Every file is read on the window's worker, and the folder's
-- watch says when one changed.
--
--   backlog            the window, on Open
--   backlog 12         the window at item 12 (or a path to 12.md)

local ui = use("/Kosmos/Libraries/ui.lua")
local backlog = use("/Kosmos/Libraries/backlog.lua")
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

local win, err = ui.window{ title = "Backlog", w = W, h = H, x = 100, y = 60, header = true }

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
-- New Item opens the sheet, which arrives with B4.
local new_item = ui.button{ text = "New Item", icon = "plus", go = true, disabled = true }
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

-- The conversation: each note with who wrote it, when, and its state.
local function draw_talk(g, t, x, y, w)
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

  card(g, x, y, w, h + 4)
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

  return y + h + 4
end

function pane:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  self.spots = {}

  if not loading and count == 0 then
    ui.empty(g, 0, 0, self.w, self.h, "No items yet")
    return
  end

  g:fill(0, 0, 1, self.h, theme.line_soft)

  local e = chosen and items[chosen]

  if not e then return end

  local x, w = 22, self.w - 44
  local y = draw_top(g, e, x, 18 - self.scroll, w) + 12

  if full and full.number == e.number then
    y = draw_writing(g, full, x, y, w)
    y = draw_facts(g, full, x, y + 12, w)
    y = draw_talk(g, full, x, y + 12, w)
  end

  self.extent = y + 18 + self.scroll
end

function pane:wheel(n)
  self.scroll = math.max(0, math.min(self.scroll - n * 40, self.extent - self.h))
  win.dirty = true
  return true
end

-- A thumbnail opens in Photo Viewer, the log in Text Editor.
function pane:mouse(action, x, y)
  if action ~= "press" then return true end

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

local function choose(n)
  if n == chosen then return end

  chosen, full, pane.scroll = n, nil, 0
  win.dirty = true
  if not n then return end

  ask(READ, { number = n }, function(t)
    if chosen ~= n or not t then return end

    t.number = n
    full = t
    print(("backlog: showing #%d, %d in the conversation"):format(n, #conversation(t)))
    win.dirty = true
  end, "read #" .. n)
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
      if not here[n] then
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

--
-- The three dots: every command. New Item, Edit, Add Note and Add Picture
-- are dimmed until the sheets that do them arrive (B4, B7).
--
function dots_items()
  local e = chosen and items[chosen]
  local none = (e == nil) or nil

  return {
    { tile = true, text = "New Item", line = "plus", disabled = true },
    { tile = true, text = "Add Picture", line = "pictures", disabled = true },
    { heading = true, text = "Item" },
    { text = "Edit\u{2026}", line = "compose", hint = "Return", disabled = true },
    { text = "Add Note\u{2026}", line = "comment", disabled = true },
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

list.on_select = function(_, e)
  if e then choose(e.number) end
end

function search:on_change()
  query = self.text
  list.top = 1
  refresh()
  said_filter(("search %q"):format(query))
end

-- Control B the sidebar, Control F the search, Delete the chosen item.
function win:on_key(c)
  local k = ui.keyparts(c)

  if c == 2 then toggle_side() return true end
  if c == 6 then win:focus_on(search) return true end
  if k == ui.DELETE or c == 127 then to_trash() return true end
  return false
end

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

  read_heads(got.numbers, 1, function()
    loading = false
    refresh()
    print(("backlog: %d items in %d ms, first rows painted at %d read"):format(count,
          (sys.ticks() - started) * 1000 // counter_hz, painted_at or 0))
    said_counts()

    if wanted and items[wanted] then
      set_choice("all")
      choose(wanted)
      refresh()
    end

    local ok, no = win:watch_folder(FOLDER, folder_changed)

    if not ok then print("backlog: the folder will not say when it changes: " .. tostring(no)) end
  end)
end, "start")

win:run()
