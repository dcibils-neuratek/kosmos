-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon rocket
-- kosmos: name Welcome
-- kosmos: section System
-- kosmos: about Kosmos introduced, and what changed in each version.
-- kosmos: folders Preferences/welcome, Preferences/clock, Preferences/keyboard, Preferences/timesync, Apps read, Deskbar read, System/offered.txt read
--
-- Welcome: Kosmos introduced to the person using it, and what changed in
-- each update (`docs/welcome.md`, drawn as `docs/welcome.html`).
--
--   wm welcome               open on the Welcome page
--   wm welcome:whatsnew      open on one page: welcome, desktop, apps,
--                            ideas, whatsnew
--
-- A browser window (`hig.md` 2.1): the five pages down a sidebar with its
-- own head, the page on the right, the header the page's name and the
-- version, ⋮ last, and a foot with Help, which opens the book, and
-- Shortcuts.
--
-- What each page is made of, none of it Welcome's own:
--
-- - **Welcome, The desktop, How Kosmos works**: files in
--   `/Kosmos/Documentation/welcome/`, so their words change without
--   touching this one (decision 3). A line each: `lead` and its words, a
--   `group` and its name, and `row icon | title | words | right`, where
--   the right is `key Super`, `open tracker` or `book using/files`.
-- - **Applications**: the Kosmos menu's own launchers (`deskbarmenu.lua`),
--   so the page lists exactly what the menu has, each with its icon, its
--   section, and its one line from its own `-- kosmos: about` (decision 4).
-- - **What's new**: the changes library (`changes.lua`, `changes.grouped`),
--   drawn as `docs/welcome.html`'s *What's New, after an update*: what
--   came since the last look as one group at the top - a new application
--   a card of its own, every other application a row of headlines that a
--   press opens to the longer words, Under the hood folded - and the
--   earlier updates below, a line a day. What this window shows as new
--   stays new until the page is left; the newest version is written as
--   seen (`prefs.open("welcome").seen`) when the page opens, so a window
--   that is killed does not show it again.
--
-- **Set up this machine**, on the first page of a machine where Welcome was
-- never met: the keyboard's layout, the time zone and the password, as they
-- are, each changed there and then. It goes when that page is left or the
-- window closed; Preferences has the same three.
--
-- It holds nothing a person typed. Show at Startup is `startup` in the
-- same settings, which Preferences' Startup page shows too.
--

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local changes = use("/Kosmos/Libraries/changes.lua")
local menu = use("/Kosmos/Libraries/deskbarmenu.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local keyboard = use("/Kosmos/Libraries/keyboard.lua")
local zonelist = use("/Kosmos/Libraries/zonelist.lua")
local theme = ui.theme
local L = ui.layout

local W, H = 1100, 700
local SIDE = 230
local FOOT = 26
local PAGES_DIR = "/Kosmos/Documentation/welcome"

local PAGES = {
  { id = "welcome", name = "Welcome", icon = "home", title = "Welcome" },
  { id = "desktop", name = "The desktop", icon = "display", title = "The Desktop" },
  { id = "apps", name = "Applications", icon = "menu", title = "Applications" },
  { id = "ideas", name = "How Kosmos works", icon = "system", title = "How Kosmos Works" },
  { id = "whatsnew", name = "What's new", icon = "star", title = "What's New" },
}

local build = sys.build() or {}
local version = tostring(build.version or ""):match("^(%d+%.%d+%.%d+)") or "0.0.0"
local settings = prefs.open("welcome", { startup = true, seen = "", seen_at = 0,
                                         hood = false, versions = false })

-- What this window shows as new: everything after the version last looked
-- at, as it was when the window opened. It moves on when What's new is
-- left, so nothing on the page changes while it is being read.
local since, since_at = settings.seen, settings.seen_at

local page = "welcome"

-- `wm welcome:whatsnew`, a page by its id; and `startup` after it when the
-- window manager opened this by itself at the desktop's start (W4).
local asked, by_itself = tostring(args or ""):match("^%s*(%S*)%s*(%S*)")

for _, p in ipairs(PAGES) do
  if asked == p.id then page = p.id end
end

by_itself = (by_itself == "startup")

local win, err = ui.window{ title = "Welcome", w = W, h = H, header = true }

if not win then
  print("welcome: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- What a page holds: a lead, then groups of rows.
--   { lead = "...", groups = { { name = "...", rows = { { icon, title,
--     words, right = { kind = "key"|"open"|"book", what = "..." } } } } } }
--------------------------------------------------------------------------

-- A page's file, read into that shape. A line it does not know is left
-- out, so a newer file read by an older Welcome shows what it can.
local function page_from(text)
  local out, group = { groups = {} }, nil

  for line in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
    line = line:gsub("\r$", "")

    local kind, rest = line:match("^(%a+)%s+(.*)$")

    if kind == "lead" then
      out.lead = (out.lead and (out.lead .. " ") or "") .. rest
    elseif kind == "group" then
      group = { name = rest, rows = {} }
      out.groups[#out.groups + 1] = group
    elseif kind == "row" then
      local f = {}

      for part in (rest .. "|"):gmatch("([^|]*)|") do f[#f + 1] = part:match("^%s*(.-)%s*$") end

      if not group then
        group = { rows = {} }
        out.groups[#out.groups + 1] = group
      end

      local rk, rw = tostring(f[4] or ""):match("^(%a+)%s+(.+)$")

      group.rows[#group.rows + 1] = { icon = f[1], title = f[2] or "", words = f[3] or "",
                                      right = rk and { kind = rk, what = rw } or nil }
    end
  end

  return out
end

local function read_page(id)
  local text = sys.asset("tutorial/welcome/" .. id .. ".txt") or fs.read(PAGES_DIR .. "/" .. id .. ".txt")

  if type(text) ~= "string" then
    return { lead = "This page is not in this build.", groups = {} }
  end

  return page_from(text)
end

-- The applications, as the menu has them, by section.
local function read_apps()
  local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
  local sections = menu.layers(fs, kosmosmenu.installed(),
                               menu.present(menu.programs(fs), fs.program),
                               kosmosmenu.offered()) or {}
  local out = { groups = {} }
  local count = 0
  local about_of = {}

  local function about(program)
    if about_of[program] == nil then
      local attrs = fs.getattr(program) or {}

      about_of[program] = { about = attrs.about, icon = attrs.icon }
    end

    return about_of[program]
  end

  local function walk(items, rows)
    for _, it in ipairs(items or {}) do
      if it.folder then
        walk(it.items, rows)
      elseif not it.hidden and it.program and it.program ~= "" and not it.offered then
        local a = about(it.program)

        rows[#rows + 1] = { picture = (it.icon and it.icon ~= "" and it.icon) or a.icon or "app",
                            title = menu.shown(it), words = it.about or a.about or "",
                            right = { kind = "open", what = it.program, args = it.args } }
        count = count + 1
      end
    end
  end

  for _, s in ipairs(sections) do
    local rows = {}

    walk(s.items, rows)
    if #rows > 0 then out.groups[#out.groups + 1] = { name = s.name, rows = rows } end
  end

  out.count, out.columns = count, 2
  return out
end

-- Today, as a day number (`changes.day_number`), or nil with no clock.
local function today()
  local now = clock.now()

  if not now then return nil end
  return changes.day_number(now.year, now.month, now.day)
end

-- What's new, grouped: the new since `since`, then the earlier days.
local function read_whatsnew()
  local g = changes.grouped(since, { today = today(), hood = settings.hood })

  g.whatsnew, g.since, g.since_at = true, since, since_at
  return g
end

--------------------------------------------------------------------------
-- Set up this machine: three rows whose controls are the kit's.
--------------------------------------------------------------------------

local setup = { on = settings.seen == "", hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000,
                read_at = 0, said = "" }

-- A sheet of the window manager's, over everything: the password's.
local function password_sheet()
  local r = fs.send("/Running/wm", { type = "lock_sheet",
                                     what = setup.state == "none" and "set" or "change" })

  print("welcome: the password sheet " .. ((type(r) == "table" and r.ok) and "asked for" or "refused"))
end

setup.try = ui.field{ w = 76, h = 22, name = "Try the keyboard" }

setup.layout = ui.dropdown{ choices = keyboard.OFFERED, value = keyboard.chosen(), name = "Keyboard",
                            on_change = function(self, name)
                              local r = fs.send("/Running/wm", { type = "keyboard", layout = name })
                              local ok = type(r) == "table" and r.ok

                              if not ok then self.value = keyboard.chosen() end
                              print(("welcome: keyboard %s %s"):format(name, ok and "chosen" or "refused"))
                            end }

setup.zone = ui.dropdown{ choices = { { "", "Choose City" } }, value = "", name = "Time zone" }

function setup.zone:open()
  local sheet = ui.sheet{ title = "Time Zone", w = 420,
                          on_close = function() setup.sheet = nil end }

  local function choose(name)
    if not name then return end

    local ok, why = zonelist.keep(name)

    print("welcome: time zone " .. name .. (ok and "" or (" not kept: " .. tostring(why))))
    if not ok then win:notice("Couldn't save the time zone: " .. tostring(why)) end
    sheet:close()
    setup.read()
  end

  local cities = zonelist.view{ w = 384, rows = 8, on_open = choose }

  sheet:line(cities)
  sheet:foot{ { "Choose", function() choose(cities:chosen()) end, true },
              { "Cancel", function() sheet:close() end } }
  setup.sheet = sheet
  win:add(sheet)
  win:focus_on(cities.field)
  print("welcome: the cities")
  return true
end

-- The three as they are now. The page is drawn again when one changed.
function setup.read()
  local now, zone = clock.now(), clock.zone()
  local lock = fs.send("/Running/wm", { type = "lock_state" })
  local time = now and ("It is %02d:%02d there."):format(now.hour, now.min) or ""
  local z, p = setup.zone_row, setup.password_row

  setup.read_at = sys.ticks()
  setup.state = type(lock) == "table" and lock.ok and lock.state or nil

  if zone then
    z.words = (zonelist.from_network() and "Found from your network. " or "") .. time
  else
    z.words = "Not found from your network."
  end

  setup.zone.choices = { { zone or "", zone and zonelist.words(zone) or "Choose City" } }
  setup.zone.value = zone or ""
  setup.zone:fit()

  p.words = setup.state == "none" and "None, so anyone at this computer can use it."
            or setup.state and "This computer has a password." or "The keyring did not answer."
  p.right = setup.state and { kind = "password",
                              what = setup.state == "none" and "Set Password\u{2026}"
                                     or "Change Password\u{2026}" } or nil

  local said = ("%s, %s, password %s"):format(zone or "no zone",
               zonelist.from_network() and "from the network" or "chosen", tostring(setup.state))

  if said ~= setup.said then print("welcome: set up: " .. said) end
  if said .. z.words ~= setup.drawn then win.dirty = true end
  setup.said, setup.drawn = said, said .. z.words
end

setup.zone_row = { icon = "datetime", title = "Time zone", words = "", control = setup.zone }
setup.password_row = { icon = "check", title = "Password", words = "" }
setup.group = { name = "Set up this machine", rows = {
  { icon = "keyboard", title = "Keyboard", words = "Type here to try it:", control = setup.layout,
    after = setup.try },
  setup.zone_row, setup.password_row } }

local new_count = changes.grouped(since).new.count

local function unseen_count()
  return new_count
end

--------------------------------------------------------------------------
-- Doing what a row's right side says.
--------------------------------------------------------------------------

local function launch(program, a)
  fs.send("/Running/wm", { type = "launch", program = program, args = a, wait = false })
end

local function act(right)
  if not right then return end

  if right.kind == "open" then
    launch(right.what, right.args)
    print("welcome: opened " .. tostring(right.what))
  elseif right.kind == "book" then
    launch("book", right.what)
    print("welcome: the book at " .. tostring(right.what))
  elseif right.kind == "password" then
    password_sheet()
  end
end

--------------------------------------------------------------------------
-- The page: drawn here, from the shape above; rows a press opens.
--------------------------------------------------------------------------

local PAD_X, PAD_Y = 26, 22
local ROW_H = 54
local ICON_BOX = 30

local view = ui.view{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head - FOOT,
                      follow = { "left", "right", "top", "bottom" } }
view.focusable = true
view.top = 0
view.shape = nil
view.hits = {}

local function wrapped(text, w, role)
  return ui.wrapped(tostring(text or ""), w, role or "ui")
end

-- Laid out once a page and a width: every line and row with its place.
local lay_out_whatsnew

local function lay_out(self)
  if self.shape and self.shape.whatsnew then return lay_out_whatsnew(self) end

  local items, y = {}, PAD_Y
  local w = self.w - 2 * PAD_X
  local s = self.shape or {}

  local function add(it) items[#items + 1] = it end

  if s.lead then
    for _, line in ipairs(wrapped(s.lead, math.min(w, 620), "ui")) do
      add{ kind = "lead", y = y, text = line }
      y = y + gfx.height("ui") + 4
    end
    y = y + 14
  end

  for _, g in ipairs(s.groups or {}) do
    if g.name and g.name ~= "" then
      add{ kind = "group", y = y, text = g.name }
      y = y + gfx.height("ui") + 8
    end

    local top = y

    -- Applications in two columns, a card each, as the drawing has them.
    if s.columns == 2 then
      local half = (w - 20) // 2

      for i, r in ipairs(g.rows) do
        local col = (i - 1) % 2

        add{ kind = "row", y = top + ((i - 1) // 2) * ROW_H, x = col * (half + 20), w = half,
             row = r, first = i <= 2 }
      end

      local rows = (#g.rows + 1) // 2

      y = top + rows * ROW_H
      add{ kind = "card", y = top, h = rows * ROW_H, x = 0, w = half }
      if #g.rows > 1 then
        add{ kind = "card", y = top, h = (#g.rows // 2) * ROW_H, x = half + 20, w = half }
      end
    else
      for i, r in ipairs(g.rows) do
        add{ kind = "row", y = y, row = r, first = i == 1 }
        y = y + ROW_H
      end

      add{ kind = "card", y = top, h = y - top }
    end

    y = y + 20
  end

  self.items, self.content_h = items, y + PAD_Y
end

--------------------------------------------------------------------------
-- What's new (`docs/welcome.md`, *What's New, redesigned*), as
-- `docs/welcome.html` draws it: laid out into items with their heights,
-- drawn from them, and pressed through the hits the drawing leaves.
--------------------------------------------------------------------------

local WN = {
  icon = 34, big = 52, small = 22,     -- an application's icon, in a row, on a card, in a day
  row_min = 52, row_pad = 9, row_in = 14,
  button_h = 31, chev = 16,
  day_h = 40, cmp_h = 30, cmp_most = 6,
  more_w = 520,                        -- the longer words, at most this wide
}

-- What a row's open state and an earlier day's are kept in, by name.
local opened_rows, opened_days, all_shown = {}, {}, {}
local first_day_opened = false

local WEEKDAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

-- The applications the Kosmos menu has, by name and by program, so a
-- change about "Mail" shows Mail's icon and opens it.
local apps_by
local function app_of(name, open)
  if not apps_by then
    apps_by = { name = {}, program = {} }

    for _, g in ipairs(read_apps().groups) do
      for _, r in ipairs(g.rows) do
        local a = { program = r.right.what, args = r.right.args, picture = r.picture }
        local base = tostring(r.right.what or ""):match("([^/]+)$") or ""

        apps_by.name[r.title:lower()] = a
        apps_by.program[(base:gsub("%.lua$", "")):lower()] = a
      end
    end
  end

  -- "IDE" is the menu's "Kosmos IDE", and a program's own name answers too.
  local lower = tostring(name or ""):lower()
  local found = apps_by.name[lower] or apps_by.name["kosmos " .. lower]
                or apps_by.program[(lower:gsub("%s+", ""))]

  if open then
    local program, a = open:match("^([^:]+):?(.*)$")
    local known = apps_by.program[program:lower()] or {}

    return { program = program, args = a ~= "" and a or nil, picture = known.picture or (found and found.picture) }
  end

  return found
end

-- A part of the desktop with no application of its own: a line icon.
local LINE_OF = {
  ["appearance"] = "appearance", ["wi-fi"] = "wifi", ["network"] = "network",
  ["deskbar"] = "menu", ["clipboard"] = "paste", ["keyboard"] = "keyboard",
  ["displays"] = "display", ["notifications"] = "bell", ["banners"] = "bell",
  ["quick settings"] = "settings", ["kosmos menu"] = "menu", ["desktop"] = "home",
  ["preferences"] = "settings", ["every window"] = "display", ["every look"] = "appearance",
}

local function draw_app_icon(g, x, y, size, name, open)
  local a = app_of(name, open)

  if a and a.picture then
    g:icon(x, y, a.picture .. ".png", size)
    return
  end

  local line = LINE_OF[tostring(name or ""):lower()] or "star"
  local ls = size >= 52 and 30 or size >= 34 and 19 or 15

  g:fill_round(x, y, size, size, theme.accent, size >= 52 and 13 or size >= 34 and 9 or 6)
  g:line_icon(x + (size - ls) // 2, y + (size - ls) // 2, line, theme.text_on, ls)
end

-- A day as Earlier names it: Today, Yesterday, Saturday 5 December, or
-- November 2026 for a month.
local function day_name(group, now, has_new)
  if not group.year then return "Before" end
  if group.by_month then return clock.FULL_MONTHS[group.month_of] .. " " .. group.year end

  if now and group.day_number == now then return has_new and "Earlier today" or "Today" end
  if now and group.day_number == now - 1 then return "Yesterday" end

  local name = WEEKDAYS[(group.day_number + 4) % 7 + 1] .. " " .. group.day .. " "
               .. clock.FULL_MONTHS[group.month_of]

  if now and now - group.day_number > 300 then name = name .. " " .. group.year end
  return name
end

-- The new group's day: Today, Yesterday or the date.
local function new_day(new, now)
  local y, m, d = changes.date_parts(new.date)
  local n = changes.day_number(y, m, d)

  if not n then return "" end
  if now and n == now then return "Today" end
  if now and n == now - 1 then return "Yesterday" end
  return WEEKDAYS[(n + 4) % 7 + 1] .. " " .. d .. " " .. clock.FULL_MONTHS[m]
end

-- "Mail, Weather, IDE and 3 more", as much as fits in `room`.
local function names_in(rows, room)
  local names = {}

  for _, r in ipairs(rows) do names[#names + 1] = r.about or r.entries[1].headline end

  for shown = #names, 1, -1 do
    local text = table.concat(names, ", ", 1, shown)

    if shown < #names then
      text = text .. " and " .. (#names - shown) .. " more"
    elseif shown > 1 then
      text = table.concat(names, ", ", 1, shown - 1) .. " and " .. names[shown]
    end

    if gfx.measure(text, "ui") <= room then return text end
  end

  return ui.fitted(names[1] or "", room, "ui")
end

-- `forecast` in the longer words reads as forecast: the backticks are for
-- the file, and a person sees the word. The dots, which the interface face
-- has no glyph for, read as the menu they open.
local function plain(words)
  return (tostring(words or ""):gsub("`([^`]+)`", "%1"):gsub("⋮ menu", "menu"):gsub("⋮", "the menu"))
end

local function headline_of(e)
  return plain(e.headline)
end

lay_out_whatsnew = function(self)
  local s = self.shape
  local items, y = {}, PAD_Y
  local w = self.w - 2 * PAD_X
  local uh, lh, hh = gfx.height("ui"), gfx.height("label"), gfx.height("heading")
  local now = today()
  local new = s.new
  local has_new = new.count + new.hood_count > 0

  local function add(it) items[#items + 1] = it; return it end

  -- A row's text room: the icon, the Open button and the chevron off it.
  local open_w = ui.button_size("Open")
  local text_x = WN.row_in + WN.icon + 14
  local text_room = w - text_x - 14 - open_w - 14 - WN.chev - WN.row_in

  -- One row of the improved card, its height from its headlines and, when
  -- open, its longer words.
  local function row_item(r, hood)
    local key = (hood and "hood:" or "") .. (r.about or r.entries[1].headline)
    local open = opened_rows[key]
    local lines = {}

    for _, e in ipairs(r.entries) do
      local h = headline_of(e)

      for i, line in ipairs(ui.wrapped(h, text_room, "ui")) do
        lines[#lines + 1] = { text = line, version = (i == 1) and e.version or nil }
      end
    end

    local more = {}

    if open then
      for _, e in ipairs(r.entries) do
        if e.words then
          for _, line in ipairs(ui.wrapped(plain(e.words), math.min(text_room, WN.more_w), "ui")) do
            more[#more + 1] = line
          end
          more[#more + 1] = false          -- a gap between two changes' words
        end
      end
      if more[#more] == false then more[#more] = nil end
    end

    local versions = {}

    for _, e in ipairs(r.entries) do
      if versions[#versions] ~= e.version then versions[#versions + 1] = e.version end
    end

    local h = WN.row_pad * 2 + lh + #lines * (uh + 2)

    if open then h = h + (#more > 0 and 6 + #more * (uh + 2) or 0) + 6 + uh end
    h = math.max(WN.row_min, h)

    local a = (not hood) and app_of(r.about, r.open) or nil

    return { kind = "wrow", h = h, row = r, key = key, open = open, lines = lines, more = more,
             versions = versions, hood = hood, can_open = a ~= nil and a.program ~= nil, app = a }
  end

  -- The new group, or the card that says there is nothing new.
  if has_new then
    add{ kind = "wsect", y = y, text = "New since you last looked", dot = true,
         sub = new_day(new, now) .. (settings.versions and new.oldest
               and ("  ·  Kosmos " .. (new.oldest == new.newest and new.newest
                    or (new.oldest .. " to " .. new.newest))) or "") }
    y = y + hh + 10

    if #new.fresh > 0 then
      add{ kind = "wkind", y = y, text = #new.fresh > 1 and "New applications" or "New application" }
      y = y + uh + 6

      for _, r in ipairs(new.fresh) do
        local go_w = ui.button_size("Open")
        local room = w - 18 - WN.big - 16 - 16 - go_w - 18
        local lines = ui.wrapped(plain(r.entries[1].headline), room, "ui")
        local h = math.max(WN.big + 32, 32 + hh + 2 + #lines * (uh + 2))
        local a = app_of(r.about, r.open)

        add{ kind = "whero", y = y, h = h, row = r, lines = lines, app = a }
        y = y + h + 14
      end
    end

    local rows = {}

    for _, r in ipairs(new.rows) do rows[#rows + 1] = row_item(r, r.entries[1].kind == "inside") end

    if #new.hood > 0 then
      local hood = { about = "Under the hood", entries = {}, hood_rows = new.hood }
      local names = {}

      for _, r in ipairs(new.hood) do names[#names + 1] = r end
      local n = new.hood_count
      local summary = ("%d %s you won't see yet: %s."):format(n, n == 1 and "change" or "changes",
                                                              names_in(names, 10000))

      hood.entries[1] = { headline = summary, version = nil }
      local it = row_item(hood, true)

      -- Opened, it lists each one's headline under the summary.
      if it.open then
        it.more = {}
        for _, r in ipairs(new.hood) do
          for _, e in ipairs(r.entries) do
            for _, line in ipairs(ui.wrapped((r.about and (r.about .. ": ") or "") .. e.headline,
                                             text_room, "ui")) do
              it.more[#it.more + 1] = line
            end
          end
        end
        it.versions = {}
        it.h = math.max(WN.row_min, WN.row_pad * 2 + lh + #it.lines * (uh + 2)
                        + 6 + #it.more * (uh + 2))
      end

      it.summary = true
      rows[#rows + 1] = it
    end

    if #rows > 0 then
      if #new.fresh > 0 or #new.rows > 0 then
        add{ kind = "wkind", y = y, text = "Improved" }
        y = y + uh + 6
      end

      local top = y

      for i, it in ipairs(rows) do
        it.y, it.first = y, i == 1
        add(it)
        y = y + it.h
      end

      table.insert(items, #items - #rows + 1, { kind = "wcard", y = top, h = y - top })
    end
  else
    add{ kind = "wuptodate", y = y, h = 64 }
    y = y + 64
  end

  -- Earlier: a line a day, the first opened until a press closes it.
  if #s.earlier > 0 then
    y = y + 26
    add{ kind = "wsect", y = y, text = "Earlier" }
    y = y + hh + 10

    local top = y
    local first_index = #items + 1

    for i, gr in ipairs(s.earlier) do
      if #gr.rows > 0 then
        local key = gr.key

        if not first_day_opened then
          opened_days[key] = true
          first_day_opened = true
        end

        add{ kind = "wday", y = y, h = WN.day_h, group = gr, key = key, first = (y == top),
             name = day_name(gr, now, has_new), open = opened_days[key] }
        y = y + WN.day_h

        if opened_days[key] then
          local most = all_shown[key] and #gr.rows or math.min(#gr.rows, WN.cmp_most)

          for n = 1, most do
            add{ kind = "wcmp", y = y, h = WN.cmp_h, row = gr.rows[n] }
            y = y + WN.cmp_h
          end

          if most < #gr.rows then
            add{ kind = "wshowmore", y = y, h = 24, key = key, n = #gr.rows - most }
            y = y + 24
          end
          y = y + 8
        end
      end
    end

    table.insert(items, first_index, { kind = "wcard", y = top, h = y - top })
  end

  self.items, self.content_h = items, y + PAD_Y

  -- Where the first row of the new group is, for a suite to press it.
  for _, it in ipairs(items) do
    if it.kind == "wrow" and not it.summary then
      if self.said_first ~= it.key then
        print(("welcome: first row %s at %d"):format(it.key, L.head + it.y))
        self.said_first = it.key
      end
      break
    end
  end
end

-- Pressing a row opens or closes it; Open, at its right, starts it.
local function toggle(set, key)
  set[key] = not set[key] or nil
  view.laid_w = nil
  win.dirty = true
end

local function open_app(a, name)
  if not (a and a.program) then return end
  launch(a.program, a.args)
  print("welcome: opened " .. tostring(a.program) .. " from what's new, " .. tostring(name))
end

local function chevron(g, x, y, down)
  if down then
    g:triangle(x, y + 2, x + 8, y + 2, x + 4, y + 7, theme.text_dim)
  else
    g:triangle(x + 2, y, x + 2, y + 8, x + 7, y + 4, theme.text_dim)
  end
end

local function draw_whatsnew(self, g)
  local w = self.w - 2 * PAD_X
  local oy = -self.top
  local uh, lh, hh = gfx.height("ui"), gfx.height("label"), gfx.height("heading")
  local s = self.shape

  self.hits = {}

  local function hit(x, y, hw, h, run) self.hits[#self.hits + 1] = { x = x, y = y, w = hw, h = h, run = run } end

  for _, it in ipairs(self.items) do
    local y = it.y + oy
    local x = PAD_X

    if y > self.h or y + (it.h or 40) < 0 then goto next end

    if it.kind == "wsect" then
      local tx = x

      if it.dot then
        g:fill_round(x, y + (hh - 8) // 2, 8, 8, theme.accent, 4)
        tx = x + 18
      end
      g:text(tx, y, it.text, theme.text, nil, "heading")
      if it.sub and it.sub ~= "" then
        g:text(tx + gfx.measure(it.text, "heading") + 10, y + (hh - uh) // 2 + 1, it.sub,
               theme.text_dim, nil, "ui")
      end
    elseif it.kind == "wkind" then
      g:text(x, y, it.text, theme.text_dim, nil, "label")
    elseif it.kind == "wcard" then
      g:fill_round(x, y, w, it.h, theme.raised, theme.radius.card)
      g:frame_round(x, y, w, it.h, theme.line_soft, theme.radius.card)
    elseif it.kind == "whero" then
      local r = it.row

      g:fill_round(x, y, w, it.h, theme.raised, theme.radius.card)
      g:frame_round(x, y, w, it.h, theme.line_soft, theme.radius.card)
      draw_app_icon(g, x + 18, y + (it.h - WN.big) // 2, WN.big, r.about, r.open)

      local tx = x + 18 + WN.big + 16
      local body = hh + 2 + #it.lines * (uh + 2)
      local ty = y + (it.h - body) // 2
      local name = r.about or ""

      g:text(tx, ty, name, theme.text, nil, "heading")

      -- The "New" pill beside the name.
      local px = tx + gfx.measure(name, "heading") + 10
      local pw = gfx.measure("New", "ui") + 16
      local tint = theme.mix(theme.raised, theme.accent, 150)

      g:fill_round(px, ty + (hh - uh - 4) // 2, pw, uh + 4, tint, (uh + 4) // 2)
      g:text(px + 8, ty + (hh - uh - 4) // 2 + 2, "New", theme.accent, tint, "ui")

      for n, line in ipairs(it.lines) do
        g:text(tx, ty + hh + 2 + (n - 1) * (uh + 2), line, theme.text, nil, "ui")
      end

      if it.app and it.app.program then
        local bw = ui.button_size("Open")
        local bx, by = x + w - 18 - bw, y + (it.h - WN.button_h) // 2

        g:button(bx, by, "Open", { go = true })
        hit(bx, by, bw, WN.button_h, function() open_app(it.app, r.about) end)
      end
    elseif it.kind == "wrow" then
      local r = it.row
      local ix = x + WN.row_in

      if not it.first then g:fill(x + 1, y, w - 2, 1, theme.line_soft) end
      if it.open then
        g:fill(x + 1, y + (it.first and 1 or 1), w - 2, it.h - 1, theme.mix(theme.raised, theme.window, 400))
      end

      local top = it.open and (y + WN.row_pad + 2) or (y + (it.h - WN.icon) // 2)

      if it.hood then
        g:fill_round(ix, top, WN.icon, WN.icon, theme.mix(theme.raised, theme.text_dim, 120), theme.radius.card)
        g:line_icon(ix + (WN.icon - 19) // 2, top + (WN.icon - 19) // 2, "settings", theme.text_dim, 19)
      else
        draw_app_icon(g, ix, top, WN.icon, r.about, r.open)
      end

      local tx = ix + WN.icon + 14
      local body = lh + #it.lines * (uh + 2)
      local ty = it.open and (y + WN.row_pad) or (y + (it.h - body) // 2)

      g:text(tx, ty, r.about or "", theme.text, nil, "label")

      for n, line in ipairs(it.lines) do
        local ly = ty + lh + (n - 1) * (uh + 2)

        g:text(tx, ly, line.text, it.hood and theme.text_dim or theme.text, nil, "ui")
        if settings.versions and line.version then
          g:text(tx + gfx.measure(line.text, "ui") + 10, ly, line.version, theme.text_dim, nil, "ui")
        end
      end

      if it.open then
        local my = ty + lh + #it.lines * (uh + 2) + 6

        for _, line in ipairs(it.more) do
          if line then g:text(tx, my, line, theme.text_dim, nil, "ui") end
          my = my + uh + 2
        end

        if #it.versions > 0 then
          g:text(tx, my + 4, "Kosmos " .. table.concat(it.versions, ", "), theme.text_dim, nil, "ui")
        end
      end

      local cy = it.open and (y + WN.row_pad + 2 + (WN.icon - 8) // 2) or (y + (it.h - 8) // 2)

      chevron(g, x + w - WN.row_in - 10, cy, it.open)

      local bw = ui.button_size("Open")
      local bx = x + w - WN.row_in - WN.chev - 14 - bw
      local by = it.open and (y + WN.row_pad + 2 + (WN.icon - WN.button_h) // 2)
                 or (y + (it.h - WN.button_h) // 2)

      if it.can_open then
        g:button(bx, by, "Open")
        hit(bx, by, bw, WN.button_h, function() open_app(it.app, r.about) end)
      end

      local key = it.key
      hit(x, y, w, it.h, function()
        toggle(opened_rows, key)
        print("welcome: row " .. key .. (opened_rows[key] and " opened" or " closed"))
      end)
    elseif it.kind == "wuptodate" then
      g:fill_round(x, y, w, it.h, theme.raised, theme.radius.card)
      g:frame_round(x, y, w, it.h, theme.line_soft, theme.radius.card)

      local ix = x + 16

      g:fill_round(ix, y + (it.h - WN.icon) // 2, WN.icon, WN.icon, theme.good, theme.radius.card)
      g:line_icon(ix + (WN.icon - 19) // 2, y + (it.h - 19) // 2, "check", theme.text_on, 19)

      local tx = ix + WN.icon + 14
      local ty = y + (it.h - lh - uh - 2) // 2
      local when = ""
      local nowt = clock.now()

      if s.since_at and s.since_at > 0 and nowt then
        local t = clock.at(s.since_at)
        when = (", %s at %02d:%02d"):format(clock.day_word(s.since_at, nowt.epoch), t.hour, t.min)
      end

      g:text(tx, ty, s.since == "" and "Here is what changed in each update" or "You're up to date",
             theme.text, nil, "label")
      g:text(tx, ty + lh + 2, s.since == "" and "The newest first."
             or ("Nothing has changed since you last looked" .. when .. "."), theme.text_dim, nil, "ui")
    elseif it.kind == "wday" then
      if not it.first then g:fill(x + 1, y, w - 2, 1, theme.line_soft) end

      local name_w = gfx.measure(it.name, "label")

      g:text(x + WN.row_in, y + (it.h - lh) // 2, it.name, theme.text, nil, "label")

      local room = w - WN.row_in * 2 - name_w - 24 - WN.chev - 12
      local who = names_in(it.group.rows, room)

      g:text(x + w - WN.row_in - WN.chev - 12 - gfx.measure(who, "ui"), y + (it.h - uh) // 2, who,
             theme.text_dim, nil, "ui")
      chevron(g, x + w - WN.row_in - 10, y + (it.h - 8) // 2, it.open)

      local key = it.key
      hit(x, y, w, it.h, function()
        toggle(opened_days, key)
        print("welcome: day " .. key .. (opened_days[key] and " opened" or " closed"))
      end)
    elseif it.kind == "wcmp" then
      local r = it.row
      local ix = x + 28

      if r.entries[1].kind == "inside" then
        g:fill_round(ix, y + (it.h - WN.small) // 2, WN.small, WN.small,
                     theme.mix(theme.raised, theme.text_dim, 120), 6)
        g:line_icon(ix + 4, y + (it.h - 15) // 2 + 1, "settings", theme.text_dim, 15)
      else
        draw_app_icon(g, ix, y + (it.h - WN.small) // 2, WN.small, r.about, r.open)
      end

      local nx = ix + WN.small + 10
      local hx = nx + 120
      local e = r.entries[1]
      local text = (e.kind == "new" and "New: " or "") .. plain(e.headline)

      if settings.versions then text = text .. "   " .. e.version end

      g:text(nx, y + (it.h - lh) // 2, ui.fitted(r.about or "", 112, "label"), theme.text, nil, "label")
      g:text(hx, y + (it.h - uh) // 2, ui.fitted(text, x + w - WN.row_in - hx, "ui"), theme.text_dim,
             nil, "ui")
    elseif it.kind == "wshowmore" then
      local text = ("Show %d more"):format(it.n)
      local tx = x + 28 + WN.small + 10

      g:text(tx, y + 2, text, theme.accent, nil, "ui")

      local key = it.key
      hit(tx, y, gfx.measure(text, "ui"), it.h, function()
        all_shown[key] = true
        view.laid_w = nil
        win.dirty = true
      end)
    end

    ::next::
  end
end

function view:show(shape)
  self.shape, self.top = shape, 0
  lay_out(self)
  win.dirty = true
end

local function right_words(right)
  if not right then return nil end
  if right.kind == "key" then return right.what, true end
  if right.kind == "open" then return "Open", false end
  if right.kind == "book" then return "Read", false end
  if right.kind == "password" then return right.what, false end
  return nil
end

function view:draw(g)
  if not self.items or self.laid_w ~= self.w then
    lay_out(self)
    self.laid_w = self.w
  end

  g:fill(0, 0, self.w, self.h, theme.window)

  if self.shape and self.shape.whatsnew then return draw_whatsnew(self, g) end

  local w = self.w - 2 * PAD_X
  local oy = -self.top

  self.hits = {}

  -- Cards first, so rows draw over them.
  for _, it in ipairs(self.items) do
    if it.kind == "card" then
      g:fill_round(PAD_X + (it.x or 0), it.y + oy, it.w or w, it.h, theme.raised, theme.radius.card)
    end
  end

  for _, it in ipairs(self.items) do
    local y = it.y + oy

    if y > self.h or y < -ROW_H * 3 then goto next end

    if it.kind == "lead" then
      g:text(PAD_X, y, it.text, theme.text, nil, "ui")
    elseif it.kind == "group" then
      g:text(PAD_X + 2, y, it.text, theme.text_dim, nil, "ui")
    elseif it.kind == "row" then
      local r = it.row
      local left, rw = PAD_X + (it.x or 0), it.w or w
      local x = left + 14

      if not it.first then g:fill(left + 1, y, rw - 2, 1, theme.line_soft) end

      if r.picture then
        g:icon(x, y + (ROW_H - ICON_BOX) // 2, r.picture .. ".png", ICON_BOX)
      elseif r.icon and r.icon ~= "" then
        g:fill_round(x, y + (ROW_H - ICON_BOX) // 2, ICON_BOX, ICON_BOX, theme.mix(theme.raised, theme.accent, 140), theme.radius.control)
        g:line_icon(x + (ICON_BOX - 15) // 2, y + (ROW_H - 15) // 2, r.icon, theme.accent, 15)
      end

      local words, key = right_words(r.right)
      local right_w = r.control and r.control.w or words and gfx.measure(words, key and "mono" or "ui") or 0
      local tx = x + ICON_BOX + 12
      local room = left + rw - 14 - (right_w > 0 and right_w + 16 or 0) - tx
      local th, uh = gfx.height("label"), gfx.height("ui")
      local ty = y + (ROW_H - th - (r.words ~= "" and uh + 1 or 0)) // 2

      g:text(tx, ty, ui.fitted(r.title, room, "label"), theme.text, nil, "label")
      if r.words ~= "" then
        g:text(tx, ty + th + 1, ui.fitted(r.words, room, "ui"), theme.text_dim, nil, "ui")
      end

      -- The row's own controls stand where the page has scrolled them to.
      if r.control then
        r.control.x, r.control.y = left + rw - 14 - r.control.w, y + (ROW_H - r.control.h) // 2
      end

      if r.after then
        r.after.x = tx + gfx.measure(r.words, "ui") + 8
        r.after.y = ty + th + 1 + (uh - r.after.h) // 2
      end

      if words then
        local rx = left + rw - 14 - right_w

        g:text(rx, y + (ROW_H - uh) // 2, words, key and theme.text_dim or theme.accent, nil,
               key and "mono" or "ui")
      end

      -- Where the setup rows' controls are, in the window's points, for a harness.
      if r == setup.password_row then
        local function at(c) return SIDE + c.x + c.w // 2, L.head + c.y + c.h // 2 end
        local kx, ky = at(setup.layout)
        local tx2, ty2 = at(setup.try)
        local zx, zy = at(setup.zone)
        local said = ("keyboard %d,%d; try %d,%d; zone %d,%d; password %d,%d"):format(kx, ky, tx2, ty2,
                     zx, zy, SIDE + left + rw - 40, L.head + y + ROW_H // 2)

        if said ~= setup.places then print("welcome: set up at " .. said) end
        setup.places = said
      end

      if r.right and r.right.kind ~= "key" then
        self.hits[#self.hits + 1] = { x = left, y = y, w = rw, h = ROW_H, row = r }
      end
    end

    ::next::
  end
end

local function hold_top(self)
  local most = math.max(0, (self.content_h or 0) - self.h)

  self.top = math.max(0, math.min(self.top, most))
end

function view:wheel(n)
  self.top = self.top - n * ui.WHEEL_ROWS * gfx.height("ui")
  hold_top(self)
  win.dirty = true
  return true
end

function view:key(c)
  local k = ui.keyparts(c)
  local step = gfx.height("ui") * 3

  if k == ui.UP then self.top = self.top - step
  elseif k == ui.DOWN then self.top = self.top + step
  elseif k == ui.PAGEUP then self.top = self.top - (self.h - step)
  elseif k == ui.PAGEDOWN then self.top = self.top + (self.h - step)
  else return false end

  hold_top(self)
  win.dirty = true
  return true
end

function view:mouse(action, x, y)
  if action ~= "press" then return false end

  for _, h in ipairs(self.hits) do
    if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h then
      if h.run then h.run() else act(h.row.right) end
      return true
    end
  end

  return false
end

--------------------------------------------------------------------------
-- The window: the sidebar with its head, the header, the page, the foot.
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H, follow = { "left", "top", "bottom" } }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Welcome", theme.text, nil, "title")
end

local side
local choose_page

local function side_items()
  local items = {}
  local n = unseen_count()

  for _, p in ipairs(PAGES) do
    items[#items + 1] = { id = p.id, name = p.name, icon = p.icon,
                          note = (p.id == "whatsnew" and n > 0) and tostring(n) or nil }
  end

  return items
end

local dots_items
local dots = ui.dots(function() return dots_items() end)
local header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "Welcome", title_bar = true,
                          right = { dots } }

local foot = ui.view{ x = SIDE, y = H - FOOT, w = W - SIDE, h = FOOT,
                      follow = { "left", "right", "bottom" } }
foot.hits = {}

function foot:draw(g)
  local uh = gfx.height("ui")
  local y = (self.h - uh) // 2

  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local help_w = gfx.measure("Help", "ui")
  local short_w = gfx.measure("Shortcuts", "ui")

  g:line_icon(14, (self.h - 15) // 2, "document", theme.text_dim, 15)
  g:text(14 + 21, y, "Help", theme.text, nil, "ui")
  g:line_icon(self.w - 14 - short_w - 21, (self.h - 15) // 2, "keyboard", theme.text_dim, 15)
  g:text(self.w - 14 - short_w, y, "Shortcuts", theme.text, nil, "ui")

  self.hits = { { x = 0, w = 14 + 19 + help_w + 8, what = "help" },
                { x = self.w - 14 - short_w - 27, w = short_w + 27 + 14, what = "shortcuts" } }
end

local function open_help()
  launch("book")
  print("welcome: help, the book")
end

local function open_shortcuts()
  launch("shortcuts")
  print("welcome: shortcuts")
end

function foot:mouse(action, x)
  if action ~= "press" then return false end

  for _, h in ipairs(self.hits) do
    if x >= h.x and x < h.x + h.w then
      if h.what == "help" then open_help() else open_shortcuts() end
      return true
    end
  end

  return false
end

choose_page = function(id)
  if id ~= "welcome" then setup.on = false end

  -- Leaving What's new: what it showed as new is seen now, and the next
  -- look starts from there.
  if page == "whatsnew" and id ~= "whatsnew" then
    since, since_at = settings.seen, settings.seen_at
    new_count = 0
  end

  page = id

  local p

  for _, each in ipairs(PAGES) do
    if each.id == id then p = each end
  end

  local shape

  if id == "apps" then
    shape = read_apps()
    header.sub = tostring(shape.count)
  elseif id == "whatsnew" then
    shape = read_whatsnew()
    new_count = shape.new.count

    local n = shape.new.count

    header.sub = n > 0 and ("%d %s since you last looked"):format(n, n == 1 and "change" or "changes")
                 or ("Kosmos " .. version)
  else
    shape = read_page(id)
    header.sub = nil
    if id == "welcome" and setup.on then
      table.insert(shape.groups, 1, setup.group)
      setup.read()
    end
  end

  header.title = p.title
  if id == "welcome" then header.sub = "Kosmos " .. version end

  for _, c in ipairs{ setup.layout, setup.try, setup.zone } do c.hidden = not setup.on end
  view:show(shape)

  -- What's new seen: counted from now, and the sidebar's count gone.
  if id == "whatsnew" then
    local newest = changes.newest()

    if newest and newest ~= settings.seen then
      settings:set("seen", newest)
      settings:set("seen_at", (clock.now() or {}).epoch or 0)
      print("welcome: seen up to " .. newest)
    end
  end

  side.items = side_items()
  side.selected = id
  win.dirty = true

  local described = ""

  -- Applications: how many rows there are, and how many say what they
  -- are from their own `kosmos: about` (W3).
  if shape.count then
    local said = 0

    for _, g in ipairs(shape.groups or {}) do
      for _, r in ipairs(g.rows or {}) do
        if r.words ~= "" then said = said + 1 end
      end
    end

    described = (", %d applications, %d described"):format(shape.count, said)
  end

  -- What's new: how many versions it read, and what it shows of them.
  if shape.whatsnew then
    local versions = #shape.new.versions

    for _, gr in ipairs(shape.earlier) do versions = versions + #gr.versions end

    described = (", %d versions, %d new in %d versions, %d applications, %d new applications, "
                 .. "%d under the hood, %d earlier groups"):format(versions, shape.new.count,
                 #shape.new.versions, #shape.new.rows + #shape.new.fresh, #shape.new.fresh,
                 shape.new.hood_count, #shape.earlier)
  end

  print(("welcome: page %s, %d groups%s"):format(id, #(shape.groups or {}), described))
end

side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2 - FOOT,
                   items = side_items(), selected = page, name = "Pages",
                   follow = { "left", "top", "bottom" },
                   on_select = function(_, id) choose_page(id) end }

dots_items = function()
  local go = { { heading = "Go" } }

  for i, p in ipairs(PAGES) do
    go[#go + 1] = { text = p.title, mark = page == p.id, hint = "Ctrl " .. i,
                    on_choose = function() choose_page(p.id) end }
  end

  local items = go

  items[#items + 1] = { separator = true }
  items[#items + 1] = { heading = "What's New" }

  -- Both ticks are Welcome's settings, and the page is laid out again.
  local function tick(name, words)
    items[#items + 1] = { text = words, mark = settings[name] == true,
                          on_choose = function()
                            settings:set(name, settings[name] ~= true)
                            print(("welcome: %s %s"):format(name, tostring(settings[name])))
                            if page == "whatsnew" then
                              view.shape = read_whatsnew()
                              view.laid_w = nil
                              win.dirty = true
                            end
                          end }
  end

  tick("hood", "Show Under the Hood")
  tick("versions", "Show Version Numbers")

  items[#items + 1] = { separator = true }
  items[#items + 1] = { heading = "Welcome" }
  items[#items + 1] = { text = "Show at Startup", mark = settings.startup ~= false,
                        on_choose = function()
                          settings:set("startup", settings.startup == false)
                          print("welcome: show at startup " .. tostring(settings.startup))
                        end }
  items[#items + 1] = { text = "Open the Book", on_choose = open_help }
  items[#items + 1] = { foot = "left", text = "Help", line = "document", on_choose = open_help }
  items[#items + 1] = ui.shortcuts_foot()

  return items
end

function win:on_key(c)
  local k, mods = ui.keyparts(c)

  if k == 27 and setup.sheet then
    setup.sheet:close()
    return true
  end

  -- Ctrl 1 to Ctrl 5, the pages in order.
  if mods and (mods & ui.CTRL) ~= 0 then
    if type(k) == "number" and k >= 49 and k <= 53 then
      choose_page(PAGES[k - 48].id)
      return true
    end
  end

  return false
end

win:add(side_ground)
win:add(side)
win:add(header)
win:add(view)
view:add(setup.layout)
view:add(setup.try)
view:add(setup.zone)

-- Once a second while the group shows: the zone arrives from the network
-- seconds after the desktop, and a password sheet closes by itself.
local ticker = ui.view{ x = 0, y = 0, w = 0, h = 0 }

function ticker:tick()
  if setup.on and sys.ticks() - setup.read_at >= setup.hz then setup.read() end
end

win:add(ticker)
win:add(foot)

choose_page(page)
win:focus_on(view)
print(("welcome: open on %s, Kosmos %s%s"):format(page, version, by_itself and ", by itself" or ""))

-- **Met once** (W4): opened on a new /Home, on its first page,
-- it counts this version seen - so it opens by itself again only after an
-- update, on What's new, at what came since. What's new counts its own.
if page == "welcome" and (by_itself or settings.seen == "") then
  local newest = changes.newest()

  if newest and newest ~= settings.seen then
    settings:set("seen", newest)
    settings:set("seen_at", (clock.now() or {}).epoch or 0)
    print("welcome: seen up to " .. newest)
  end
end
win:run()
