-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon rocket
-- kosmos: name Welcome
-- kosmos: section System
-- kosmos: about Kosmos introduced, and what changed in each version.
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
-- - **What's new**: the changes library (`changes.lua`), newest first, a
--   dot beside each version not yet seen; opening the page counts them
--   seen (`prefs.open("welcome").seen`).
--
-- It holds nothing a person typed. Show at Startup is `startup` in the
-- same settings, which Preferences' Startup page shows too.
--

local ui = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local changes = use("/Kosmos/Libraries/changes.lua")
local menu = use("/Kosmos/Libraries/deskbarmenu.lua")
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
local settings = prefs.open("welcome", { startup = true, seen = "" })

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

-- What's new: every version, the ones after `seen` marked.
local function read_whatsnew()
  local out = { versions = changes.all(), seen = settings.seen }

  for _, v in ipairs(out.versions) do
    -- Nothing is new to a person who has seen nothing yet: no dots then.
    v.unseen = settings.seen ~= "" and changes.compare(v.version, settings.seen) > 0
  end

  return out
end

local function unseen_count()
  if settings.seen == "" then return 0 end
  return #changes.since(settings.seen)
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
local function lay_out(self)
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

  if s.versions then
    for _, v in ipairs(s.versions) do
      add{ kind = "version", y = y, version = v.version, unseen = v.unseen,
           seen_here = v.version == s.seen }
      y = y + gfx.height("label") + 8

      for _, line in ipairs(v.lines) do
        local what, rest = changes.split(line)
        local text_x = 150

        rest = tostring(rest or ""):gsub("^%l", string.upper)
        local lines = wrapped(rest, w - text_x, "ui")

        add{ kind = "change", y = y, what = what or "", lines = lines }
        y = y + #lines * (gfx.height("ui") + 3) + 6
      end
      y = y + 16
    end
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
  return nil
end

function view:draw(g)
  if not self.items or self.laid_w ~= self.w then
    lay_out(self)
    self.laid_w = self.w
  end

  g:fill(0, 0, self.w, self.h, theme.window)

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
      local right_w = words and gfx.measure(words, key and "mono" or "ui") or 0
      local tx = x + ICON_BOX + 12
      local room = left + rw - 14 - (right_w > 0 and right_w + 16 or 0) - tx
      local th, uh = gfx.height("label"), gfx.height("ui")
      local ty = y + (ROW_H - th - (r.words ~= "" and uh + 1 or 0)) // 2

      g:text(tx, ty, ui.fitted(r.title, room, "label"), theme.text, nil, "label")
      if r.words ~= "" then
        g:text(tx, ty + th + 1, ui.fitted(r.words, room, "ui"), theme.text_dim, nil, "ui")
      end

      if words then
        local rx = left + rw - 14 - right_w

        g:text(rx, y + (ROW_H - uh) // 2, words, key and theme.text_dim or theme.accent, nil,
               key and "mono" or "ui")
      end

      if r.right and r.right.kind ~= "key" then
        self.hits[#self.hits + 1] = { x = left, y = y, w = rw, h = ROW_H, row = r }
      end
    elseif it.kind == "version" then
      local x = PAD_X

      if it.unseen then
        g:fill_round(x, y + (gfx.height("label") - 8) // 2, 8, 8, theme.accent, 4)
      end
      g:text(x + 16, y, it.version, theme.text, nil, "label")
      if it.seen_here then
        g:text(x + 16 + gfx.measure(it.version, "label") + 10, y + 2, "seen", theme.text_dim, nil, "ui")
      end
    elseif it.kind == "change" then
      g:text(PAD_X + 16, y, ui.fitted(it.what, 120, "label"), theme.text, nil, "label")

      for n, line in ipairs(it.lines) do
        g:text(PAD_X + 150, y + (n - 1) * (gfx.height("ui") + 3), line, theme.text_dim, nil, "ui")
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
      act(h.row.right)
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
    header.sub = (shape.seen ~= "" and #changes.since(shape.seen) > 0) and ("since " .. shape.seen) or nil
  else
    shape = read_page(id)
    header.sub = nil
  end

  header.title = p.title
  if id == "welcome" then header.sub = "Kosmos " .. version end

  view:show(shape)

  -- What's new seen: counted from now, and the sidebar's count gone.
  if id == "whatsnew" then
    local newest = changes.newest()

    if newest and newest ~= settings.seen then
      settings:set("seen", newest)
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

  print(("welcome: page %s, %d groups%s%s"):format(id, #(shape.groups or {}),
        shape.versions and (", " .. #shape.versions .. " versions") or "", described))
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
win:add(foot)

choose_page(page)
win:focus_on(view)
print(("welcome: open on %s, Kosmos %s%s"):format(page, version, by_itself and ", by itself" or ""))

-- **Met once** (W4): opened by itself on a new /Home, on its first page,
-- it counts this version seen - so it opens by itself again only after an
-- update, on What's new, at what came since. What's new counts its own.
if by_itself and page == "welcome" then
  local newest = changes.newest()

  if newest and newest ~= settings.seen then
    settings:set("seen", newest)
    print("welcome: seen up to " .. newest)
  end
end
win:run()
