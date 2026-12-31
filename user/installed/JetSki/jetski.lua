-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon jetski
-- kosmos: name JetSki
-- kosmos: section Internet
-- kosmos: needs network
-- kosmos: about WebKit on Kosmos: the web as Safari draws it
-- kosmos: image webkit
-- kosmos: depends webkit
-- kosmos: opens html htm mhtml mht favorite
-- kosmos: folders neighbours, Downloads, Favorites, Desktop/Trash, Settings/JetSki, Settings/Filters, Settings/Site Icons, Settings/POSIX read, Preferences/filterlists
--
--   wm jetski                              the start page
--   wm jetski:https://en.wikipedia.org/    that page
--   wm jetski:/Home/page.html              a page from the disk
--   wm jetski:--private                    a private window (`docs/private.md`)
--   wm "jetski:--private https://..."      a private window on that page
--
--   Control-L    type an address; what it may be is offered under it,
--                Up and Down to choose, Return to go (`suggest.lua`)
--   Escape       the suggestions away, then the address as it was
--   Control-T    a new tab           Super-1..9  that tab
--   Alt-Left     back                Alt-Right   forward
--   Control-O    an HTML file from the disk, by the Open window;
--                one dropped on the window opens as well
--   Control-Alt-I  Web Inspector, docked to the right, and away again
--
-- A tab closes by its close, by Control-W and by Super+W.
--
-- The page takes the pointer, the wheel and keys once it is clicked, and
-- after an address is typed.
--
-- **The browser, W7c's first slice** (`docs/w7.md`): WebKit's three
-- processes - this image as the UI process, and again as each page's web
-- process and as the network process - and this file, the window around
-- them. Kosmos's own application, kept on the disk because it is too big
-- for the image (Diego, 15 November 2026: "/Home/System, seen as /Kosmos"):
-- this file in `/Home/System/Apps/JetSki`, which every program sees, read
-- only, as `/Kosmos/Apps/JetSki`; the system's image carries none of it.
-- **The image it runs in is Kosmos's WebKit** (Diego, 15 November 2026:
-- "One WebKit image", in "/Kosmos/WebKit"), which Mail is to run in too
-- (`docs/mailweb.md`): `webkit.elf` in `/Kosmos/WebKit`, named by
-- `-- kosmos: image webkit`.
--
-- **A window that draws its own pixels** (`gfx.md` 19.4), as Maps and Write
-- do: the kit's widgets - back, forward, reload and the address
-- field - painted into the surface with `ui.paint_view`, and the page
-- below them painted by WebKit (`jetski.paint`) straight into the same
-- surface, so a page's pixels never pass through Lua.
--
-- **The loop is the window's**, and WebKit's runs inside it a slice at a
-- time (`jetski.pump`): a few milliseconds on each pass, ended early when
-- the page has a picture, which is painted then. So the window still
-- answers the desktop between slices - and waits a slice at most for it,
-- which is the first thing to take away (`roadmap.md`, W7c): one wait on
-- both the window manager and WebKit's processes.

local ui    = use("/Kosmos/Libraries/ui.lua")
local keys  = use("/Kosmos/Libraries/keys.lua")
local files = use("/Kosmos/Libraries/files.lua")
local prefs = use("/Kosmos/Libraries/browserprefs.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local theme = ui.theme

local have, webkit = pcall(use, "/Kosmos/Kits/webkit")

if not have or type(webkit) ~= "table" then
  print("jetski: " .. tostring(webkit))
  return
end

--
-- **A private window** (`docs/private.md` P1; Diego, 27 November 2026:
-- "a private mode for safe and anonymouse browsing"), `--private` first
-- among the words: this whole process is the window's. The kit is told
-- before the first view - WebKit's data in memory, its network process
-- handed no `/Home` - and this file writes nothing a page leaves behind:
-- no history, no tabs to reopen, no month's tally. What a person keeps on
-- purpose - a favorite, a page saved, a download, a setting - is kept.
-- It is the one part kept by care rather than by construction, so it is
-- the part `x86-private` reads the disk for.
--
local PRIVATE = { on = false, words = files.words(args),
                  -- A private window, always a JetSki of its own (P2).
                  link = use("/Kosmos/Libraries/weblink.lua") }
if PRIVATE.words[1] == "--private" then
  table.remove(PRIVATE.words, 1)
  PRIVATE.on = webkit.private()
  if not PRIVATE.on then
    print("jetski: couldn't make this JetSki private")
    return
  end
  print("jetski: a private window")
end

--
-- **JetSki's tabs, over the WebKit Kit's views** (`docs/mailweb.md` W2).
-- The kit makes views - a page each, painted into this window's surface -
-- and knows nothing of tabs; a tab is a view, and which one is shown is
-- JetSki's to say. `web` is the tab shown, and the tabs, in the words the
-- window below was written in when the kit was JetSki's own door: one
-- page, with tabs inside it. (The pointer's, the wheel's and the keys' are
-- written `web.key = function`, so `x86-jetski`'s deaf controls change only
-- the calls.)
--
local web = {}
local views = {}                     -- a view's id -> the view
local shown                          -- the view in the window
local targeting = false              -- input to Web Inspector's page
local size_w, size_h = 1, 1          -- every view's size: the page's
local events = {}                    -- `webkit.pump` fills it

local function show(v)
  if shown == v then return end
  if shown then shown:show(false) end
  shown = v
  v:show(true)
  v:target(targeting)
end

function web.open(w, h)
  size_w, size_h = w, h
  local v, why = webkit.view(w, h)
  if not v then return nil, why end
  views[v:id()] = v
  show(v)
  v:focus(true)
  return true
end

-- A tab: its id, or nil. Dark until `tab_select`.
function web.tab_new()
  local v = webkit.view(size_w, size_h)
  if not v then return nil end
  views[v:id()] = v
  return v:id()
end

function web.tab_select(id)
  if not views[id] then return false end
  show(views[id])
  return true
end

-- A tab closed - never the last, which is the window's to close - and the
-- one after it shown in its place, or the one before when it was last.
local order = {}
function web.tab_close(id)
  local v = views[id]
  local n = webkit.views(order)
  if not v or n < 2 then return false end
  local after
  for i = 1, n do
    if order[i].id == id then after = order[i + 1] or order[i - 1] break end
  end
  v:close()
  views[id] = nil
  if v == shown then
    shown = nil
    show(views[after.id])
  end
  return true
end

function web.tabs(list) return webkit.views(list) end

function web.resize(w, h)
  size_w, size_h = w, h
  for _, v in pairs(views) do v:resize(w, h) end
end

-- WebKit for a while, then the tab shown's news into `st`: `tab` is which
-- one, `opened` a tab a page opened - shown, as a browser shows it -
-- `closing` one whose page asked to close, and `tabs` that a tab not shown
-- began, finished or ended.
function web.pump(ms, st)
  webkit.pump(ms, events)
  -- What the kit wrote - the trace's lines - into the log, a line a print.
  local said = webkit.said()
  if said ~= "" then
    for line in said:gmatch("[^\n]+") do print(line) end
  end
  if events.opened ~= 0 then
    local v = webkit.adopt(events.opened)
    views[events.opened] = v
    show(v)
  end
  shown:state(st)
  st.tab, st.opened, st.closing, st.tabs = shown:id(), events.opened, events.closing,
                                           events.others
  st.downloads, st.downloading = events.downloads, events.downloading
  return st
end

function web.downloads(list) return webkit.downloads(list) end
function web.download_cancel(id) return webkit.download_cancel(id) end
function web.download_forget(id) webkit.download_forget(id) end

function web.crash(id) return views[id] and views[id]:crash() end
function web.target(on) targeting = on shown:target(on) end
function web.shown_id() return shown and shown:id() end
function web.load(address) shown:load(address) end
function web.back() shown:back() end
function web.forward() shown:forward() end
-- A page's source in a tab of its own, `{ title, address }` by the tab's
-- id. It was handed to WebKit, so there is nothing to load again.
web.sources = {}
function web.reload() if not web.sources[shown:id()] then shown:reload() end end
function web.source(to) shown:source(views[to]) end
web.icons = use("/Kosmos/Libraries/siteicons.lua")
function web.icon_page() return shown:icon_page() end
function web.icon(path) shown:icon(path) end
function web.stop() shown:stop() end
function web.focus(on) shown:focus(on) end
-- The page is drawn in the screen's pixels: `web.pct` of them a hundred
-- points, the zoom a person chose times that, and the pointer's place in it.
web.pct = 100
function web.zoom(percent) webkit.zoom((percent * web.pct + 50) // 100) end
web.mouse = function(action, button, x, y)
  shown:mouse(action, button, x * web.pct // 100, y * web.pct // 100)
end
web.wheel = function(x, y, n) shown:wheel(x * web.pct // 100, y * web.pct // 100, n) end
web.key = function(...) return shown:key(...) end
function web.paint(...) shown:paint(...) end
function web.damage() if shown then return shown:damage() end end
function web.shown(...) if shown then return shown:shown(...) end end
function web.paint_inspector(...) shown:paint_inspector(...) end
function web.inspect(on) shown:inspect(on) end
function web.inspecting() return shown:inspecting() end
function web.security() return shown:security() end
function web.certificate(n) return shown:certificate(n) end
function web.ask_cookies() return shown:ask_cookies() end
function web.cookies() return shown:cookies() end
function web.anyway() return shown:anyway() end
function web.kept(n) return shown:kept(n) end
function web.under() return shown:under() end
function web.edit(...) if shown then shown:edit(...) end end
function web.find(...) if shown then shown:find(...) end end
function web.found() if shown then return shown:found() end return 0, 0 end
function web.save(...) if shown then shown:save(...) end end
function web.print(...) if shown then shown:print(...) end end
function web.printed() if shown then return shown:printed() end return nil, "no page" end
function web.saved() if shown then return shown:saved() end return nil, "no page" end
-- An address downloaded as the page shown would fetch it (`v:download`).
function web.download(address) return shown ~= nil and shown:download(address) end
-- A tab's back, forward and pages kept, as WebKit's bytes; and given back.
function web.session(id) return views[id] and views[id]:session() end
function web.restore(id, bytes) return views[id] ~= nil and views[id]:restore(bytes) end
web.frame, web.developer = webkit.frame, webkit.developer
web.inspector_files, web.inspector_size = webkit.inspector_files, webkit.inspector_size

--
-- **JetSki's Settings** (`docs/webkit.html`, *Settings*; `roadmap.md`,
-- S1): its own file beside the cookies, read for what this JetSki knows
-- (`browserprefs.lua`), opening on its own home page. The tabs it had are read before any tab is made, which
-- would write over them.
--
local SETTINGS = "/Home/Settings/JetSki/settings"
local TABS_FILE = "/Home/Settings/JetSki/tabs"
local setting = prefs.read(SETTINGS)
local had, had_shown = prefs.tabs(TABS_FILE)
-- Each one's session, kept beside it (`prefs.sessions`); `bytes` a tab
-- made for one that waits to be shown, by its id.
had.sessions, had.bytes = prefs.sessions(#had), {}
local HOME = setting.home

-- The window's size, which a person changes with its grip: every other
-- size here is worked out from these two in `layout`.
local W, H = 1200, 800
local TABS = 38                      -- the tabs, the window's top row
local BAR = ui.layout.head           -- back, forward, reload and the address
local HEAD = TABS + BAR
local STAT = 26                      -- what the page is doing, along the bottom
local VIEW_Y = HEAD
local VIEW_H = H - HEAD - STAT

local X, Y = 70, 50

-- **Developer features** (`docs/webkit.html`, *Developer mode*): Web
-- Inspector, its toolbar button and its right-click item. On by default
-- in a development build and off in a stable one, by Settings' *Show
-- developer features* - and JetSki has no Settings yet, and every build
-- is a development one until Diego renames it, so on.
local DEVELOPER = true
-- Web Inspector's width, docked against the page's right edge as the
-- drawing has it; never more than half the window.
local INSPECTOR_W = 548
--
-- **The tabs are the window's top row** (`docs/webkit.html`, agreed 11
-- November 2026): a window with a header of its own, so the kit draws no
-- band above it, and the window manager's three sit at the strip's right
-- end - where the look has no title bars; where it has, they stay above.
--
local win, why = ui.window{ title = PRIVATE.on and "JetSki - Private" or "JetSki",
                            badge = PRIVATE.on and "private" or nil, w = W, h = H, x = X, y = Y, direct = true,
                            header = true, resizable = true, sharp = true }

if not win then
  print("jetski: " .. tostring(why))
  return
end

if not win:surface() then
  print("jetski: this window did not get a shared surface")
  return
end

web.pct = win.pct or 100

local made, refused = web.open(win:px(W), win:px(VIEW_Y + VIEW_H) - win:px(VIEW_Y))

if not made then
  print("jetski: " .. tostring(refused))
  win:close()
  return
end

-- What a page's `window.screenX` and `outerWidth` answer: the window, frame
-- and all. Left at nought, a site's robot check reads it as no window.
web.frame(X, Y, W, H)

-- Web Inspector's pages, WebKit's own, in its folder (`tools/inspector.py`).
local WEBKIT = "/Kosmos/WebKit"
web.inspector_files(WEBKIT .. "/Inspector")
web.developer(DEVELOPER)

-- What Settings says of every page, from the first one.
webkit.settings{ scripts = setting.javascript, images = setting.images }
web.zoom(setting.zoom)

-- **A page's load, traced in the log** (`webkit.cpp`, *A page's load,
-- traced*): every request as it ends, and what a page still waits on, for
-- measuring JetSki's speed. On while `/Home/Settings/JetSki/trace` exists -
-- `touch` it, and open JetSki again; `log webkit` reads what it said.
local tracing = fs.getattr("/Home/Settings/JetSki/trace") ~= nil
webkit.trace(tracing)

-- And the window's commits while traced (`testing.md` 18.853): how long
-- `win:commit()` took, said with the kit's `webkit: frames` line - once a
-- second has passed with none.
local COUNTER_HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local commits = { n = 0, sum = 0, most = 0, last = 0 }

-- And the whole frame, split: the chrome JetSki paints, the page the kit
-- draws, the commit - each summed over the second's frames.
local frames = { n = 0, chrome = 0, page = 0, whole = 0, most = 0, part = 0, part_px = 0, inset = 0, woken = 0 }
local frame_t0, frame_page = 0, 0

local function frame_mark(what)
  if not tracing then return end
  local now = sys.ticks()
  if what == "start" then
    frame_t0, frame_page = now, 0
  elseif what == "page" then
    frame_page = now
  elseif what == "paged" then
    frame_page = now - frame_page
  end
end

local function commit_timed(win, damage)
  if not tracing then return win:commit(damage) end
  local t0 = sys.ticks()
  win:commit(damage)
  local now = sys.ticks()
  local ms = (now - t0) * 1000 / COUNTER_HZ
  local whole = (now - frame_t0) * 1000 / COUNTER_HZ
  local page_ms = frame_page * 1000 / COUNTER_HZ
  frames.n = frames.n + 1
  frames.whole, frames.page = frames.whole + whole, frames.page + page_ms
  frames.chrome = frames.chrome + (whole - page_ms - ms)
  if whole > frames.most then frames.most = whole end
  commits.n, commits.sum = commits.n + 1, commits.sum + ms
  if ms > commits.most then commits.most = ms end
  commits.last = now
end

local function commits_said()
  if (commits.n == 0 and frames.inset == 0) or (sys.ticks() - commits.last) < COUNTER_HZ then
    return
  end
  if commits.n > 0 then
    print(("jetski: frames committed %d, %.1f ms, most %.1f"):format(
      commits.n, commits.sum / commits.n, commits.most))
  end
  if frames.n > 0 or frames.inset > 0 then
    if frames.n > 0 then
      print(("jetski: frames whole %d, %.1f ms, most %.1f - chrome %.1f, page %.1f"):format(
        frames.n, frames.whole / frames.n, frames.most, frames.chrome / frames.n, frames.page / frames.n))
    end
    print(("jetski: frames of the page's changes only %d, %.3f Mpx each"):format(
      frames.part, frames.part > 0 and frames.part_px / frames.part / 1e6 or 0))
    print(("jetski: the page shown as an inset %d times"):format(frames.inset))
    print(("jetski: woken by WebKit %d times"):format(frames.woken))
  end
  commits.n, commits.sum, commits.most = 0, 0, 0
  frames = { n = 0, chrome = 0, page = 0, whole = 0, most = 0, part = 0, part_px = 0, inset = 0, woken = 0 }
end

--------------------------------------------------------------------------
-- The header: the kit's widgets, in this window's own pixels.
--

local header = ui.view{ x = 0, y = TABS, w = W, h = BAR }

function header:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  g:fill(0, self.h - 1, self.w, 1, theme.line)
end

local back    = ui.iconbutton{ icon = "back" }
local forward = ui.iconbutton{ icon = "forward" }
local reload  = ui.iconbutton{ icon = "reload" }
local field   = ui.field{ text = HOME, hint = "Search, or type an address" }
-- Web Inspector's, at the bar's right end, while the developer features are on.
local inspect = ui.iconbutton{ icon = "debug", hidden = not DEVELOPER }
-- The menu, at the end as the drawing's three dots are: Settings in it.
local more    = ui.iconbutton{ icon = "more" }

do
  local gap, edge = ui.layout.head_gap, ui.layout.head_edge
  local x = edge

  for _, b in ipairs({ back, forward, reload }) do
    b.x, b.y = x, (BAR - 1 - b.h) // 2
    x = x + b.w + gap
    header:add(b)
  end

  field.x = x + 4
  field.y = (BAR - 1 - field.h) // 2
  header:add(field)
  inspect.y = (BAR - 1 - inspect.h) // 2
  header:add(inspect)
  more.y = (BAR - 1 - more.h) // 2
  header:add(more)
end

-- **The shield** (`docs/padlock.html`, `adblock.md` B4): what Privacy and
-- Ad Blocking kept out of this page, its count beside it, and pressed, its
-- panel (below). Off for this site, it is the shield struck through.
local shield = ui.view{ w = 30, h = 26 }
shield.count, shield.off = 0, false
function shield:draw(g)
  local icon = self.off and "unshielded" or "shield"
  local ink = self.off and theme.text_dim or (self.count > 0 and theme.accent or theme.text_dim)
  local words = self.count > 0 and tostring(self.count) or ""
  local x = (self.w - 15 - (words ~= "" and gfx.measure(words, "label") + 3 or 0)) // 2
  g:line_icon(x, (self.h - 15) // 2, icon, ink)
  if words ~= "" then
    g:text(x + 18, (self.h - gfx.height("label")) // 2, words, ink, nil, "label")
  end
end
shield.y = (BAR - 1 - shield.h) // 2
header:add(shield)

-- **Downloads** (`docs/webkit.html`, *Downloads*): the button, with a thin
-- bar under it while one runs - how far all of them have got - and
-- pressed, or Control-Shift-J, the list (below).
local dlbutton = ui.view{ w = 30, h = 26 }
local DL                             -- the list (`downloads.lua`), below
dlbutton.part = nil                  -- 0 to 1 while one runs; nil when none
function dlbutton:draw(g)
  local ink = self.part and theme.accent or theme.text_dim
  g:line_icon((self.w - 15) // 2, (self.h - 15) // 2 - (self.part and 2 or 0), "downloads", ink)
  if self.part then
    local w = self.w - 8
    g:fill_round(4, self.h - 5, w, 3, theme.line_soft, 1)
    g:fill_round(4, self.h - 5, math.max(2, math.floor(w * self.part)), 3, theme.accent, 1)
  end
end
function dlbutton:mouse(action)
  if action == "press" then DL.toggle() end
  return true
end
dlbutton.y = (BAR - 1 - dlbutton.h) // 2
header:add(dlbutton)

-- **The star** (`docs/webkit.html`, *Typing in the address field*): lit
-- while the page shown is a favorite - a file in `/Home/Favorites`, as
-- Tracker shows them (`favorites.lua`) - and pressed, or Control-D, the
-- page made one or no longer one (`FAV.toggle`, below).
-- One table rather than a local each, since the file is at Lua's 200.
local FAV = { lib = use("/Kosmos/Libraries/favorites.lua"),
              known = {} }           -- every favorite's address: its file
FAV.star = ui.view{ w = 30, h = 26 }
FAV.star.lit = false                     -- set by `FAV.follows`, below the page
function FAV.star:draw(g)
  g:line_icon((self.w - 15) // 2, (self.h - 15) // 2, self.lit and "starred" or "star",
              self.lit and theme.accent or theme.text_dim)
end
function FAV.star:mouse(action)
  if action == "press" then FAV.toggle() end
  return true
end
FAV.star.y = (BAR - 1 - FAV.star.h) // 2
header:add(FAV.star)

win:add(header)

--------------------------------------------------------------------------
-- **The strip**: a tab for each page, the shown one joined to the bar
-- below it, a close on each, and + after the last. Its empty band moves
-- the window, so the tabs and the + are views of their own on it.
--

local strip = ui.view{ x = 0, y = 0, w = W, h = TABS, moves_window = true }
local new_tab, select_tab, close_tab     -- below, once the page's state is
local tabs = {}                      -- `web.tabs` fills it: id, shown, loading, title
local TAB_W, TAB_MIN, CLOSE = 210, 90, 22

-- The strip's ground, between the window and its rules as the mockup's
-- `#eef0f4` is, so it is right in every look (`theme.mix`).
-- A private window's is a deep violet, light and dark alike, with the
-- mask and the word at its right (`docs/private.html`).
local function strip_ground()
  if PRIVATE.on then return 0xff3b2a63 end
  return theme.mix(theme.window, theme.line_soft, 500)
end
PRIVATE.ink, PRIVATE.ink_dim = 0xfff1ecfb, 0xffb9aedb
local LIGHTS_ROOM = 84               -- the three, where they sit on the strip

function strip:draw(g)
  g:fill(0, 0, self.w, self.h, strip_ground())
  g:fill(0, self.h - 1, self.w, 1, theme.line)
  if PRIVATE.on then
    local word = "Private"
    local x = self.w - LIGHTS_ROOM - gfx.measure(word) - 15 - 22
    g:line_icon(x, (self.h - 15) // 2, "private", PRIVATE.ink)
    g:text(x + 21, (self.h - gfx.height()) // 2, word, PRIVATE.ink, strip_ground())
  end
  if win.headed and win.lights then
    win:place_lights(self, self.w - ui.layout.lights_in - win.lights.w,
                     (self.h - win.lights.h) // 2)
  end
end

local function tab_view(i)
  local v = ui.view{ h = TABS - 6, y = 6 }

  function v:draw(g)
    local t = tabs[i]
    if not t then return end
    local fill = t.shown and theme.window or strip_ground()
    g:fill_round(0, 0, self.w, self.h + 8, fill, theme.radius.control)
    if not t.shown then g:fill(self.w - 1, 7, 1, self.h - 14, theme.line) end
    -- On a private window's violet, what is not the shown tab is light.
    local dim = (PRIVATE.on and not t.shown) and PRIVATE.ink_dim or theme.text_dim
    local site = t.address or ""
    if not t.loading and site:match("^https?://") then
      web.icons.draw(g, 7, (self.h - 16) // 2, 16, site, 4, ui.type("small"))
    else
      g:fill_round(10, (self.h - 8) // 2, 8, 8, t.loading and theme.accent or dim, 4)
    end
    local title = t.title ~= "" and t.title or "New tab"
    g:text(26, (self.h - gfx.height()) // 2,
           ui.fitted(title, self.w - 26 - CLOSE - 6),
           t.shown and theme.text or dim, fill)
    g:line_icon(self.w - CLOSE - 2, (self.h - 15) // 2, "close", dim)
  end

  function v:mouse(action, x)
    local t = tabs[i]
    if action ~= "press" or not t then return false end
    if x >= self.w - CLOSE - 6 then
      close_tab(t.id)
    else
      select_tab(t.id)
    end
    return true
  end

  return v
end

local plus = ui.view{ w = 30, h = TABS - 8, y = 4 }

function plus:draw(g)
  g:line_icon((self.w - 15) // 2, (self.h - 15) // 2, "plus", PRIVATE.on and PRIVATE.ink_dim or theme.text_dim)
end

function plus:mouse(action)
  if action == "press" then new_tab() end
  return true
end

local tab_views = {}

-- The tabs laid along the strip: as wide as `TAB_W`, narrower as they
-- crowd, and never under `TAB_MIN`.
local function lay_tabs()
  local room = W - 12 - plus.w - LIGHTS_ROOM - (PRIVATE.on and 100 or 0)
  local each = math.max(TAB_MIN, math.min(TAB_W, room // math.max(1, #tabs)))

  for i = #tab_views + 1, #tabs do
    tab_views[i] = tab_view(i)
    strip:add(tab_views[i])
  end
  for i = #tabs + 1, #tab_views do
    strip:remove(tab_views[i])
    tab_views[i] = nil
  end

  local x = 8
  for i = 1, #tabs do
    tab_views[i].x, tab_views[i].w = x, each
    x = x + each
  end
  plus.x = x + 4
end

strip:add(plus)
win:add(strip)

--------------------------------------------------------------------------
-- **The page's place**, a view the kit routes the pointer, the wheel and
-- keys to like any other (W7c) - but drawn by WebKit, so it draws nothing
-- itself. Positions are handed on in the page's own pixels.
--

local view = ui.view{ x = 0, y = VIEW_Y, w = W, h = VIEW_H }
local STOP                           -- a tab whose page stopped (`stopped.lua`), below
local refused_page                   -- a tab whose certificate was refused, below
local lock_close                     -- the padlock's panel put away, below
local shield_close                   -- the shield's, below
-- Find on the page's, below: `F.state` while the bar is open, `F.view`,
-- `F.H`, and `F.open`, `F.close`, `F.paint`, `F.frame`.
local F = { H = 0 }
local SET                            -- Settings, in a tab of its own (`settings.lua`), below
local MENU                           -- the menu and its doors (`menu.lua`), below
local open_settings, cover
local settings_tab                   -- the tab Settings is in, or nil
local pending = {}                   -- a tab's address, loaded when it is first shown

-- **The page and its inspector, side by side**: the page `PAGE_W` wide, a
-- rule, and the inspector after it. `inspecting` is WebKit's word - the
-- shown tab's inspector is docked - and `to_inspector` where the pointer
-- was pressed last, which is where keys go.
local PAGE_W, SPLIT_W = W, 0
local inspecting, to_inspector = false, false

-- **Every size from the window's**: the header and the address across it,
-- the page below it, and the status line along the bottom.
local function layout()
  -- The find bar, while it is open, between the header and the page.
  VIEW_Y = HEAD + (F.state and F.H or 0)
  VIEW_H = math.max(1, H - VIEW_Y - STAT)
  view.y = VIEW_Y
  if F.view then F.view.y, F.view.w = HEAD, W end
  strip.w, header.w = W, W
  lay_tabs()
  local right = W - ui.layout.head_edge
  more.x = right - more.w
  right = more.x - ui.layout.head_gap
  print(("jetski: the menu's button at %d,%d"):format(more.x + more.w // 2, TABS + more.y + more.h // 2))
  if not inspect.hidden then
    inspect.x = right - inspect.w
    right = inspect.x - ui.layout.head_gap
  end
  if shield then
    shield.x = right - shield.w
    right = shield.x - ui.layout.head_gap
  end
  if dlbutton then
    dlbutton.x = right - dlbutton.w
    right = dlbutton.x - ui.layout.head_gap
  end
  if FAV.star then
    local star = FAV.star
    star.x = right - star.w
    right = star.x - ui.layout.head_gap
    print(("jetski: the star at %d,%d %dx%d"):format(star.x, TABS + star.y, star.w, star.h))
  end
  field.w = right - field.x
  SPLIT_W = inspecting and math.min(INSPECTOR_W, W // 2) or 0
  PAGE_W = W - SPLIT_W
  view.w, view.h = W, VIEW_H
  if STOP then STOP.view.y, STOP.view.w, STOP.view.h = VIEW_Y, PAGE_W, VIEW_H end
  if refused_page then refused_page.y, refused_page.w, refused_page.h = VIEW_Y, PAGE_W, VIEW_H end
  if SET then SET.view.y, SET.view.w, SET.view.h = VIEW_Y, W, VIEW_H end
end

layout()

view.focusable = true
view.takes_tab = true                -- Tab is the page's, between its fields

function view:draw() end

-- Where the page is in the window's pixels: its top, its width and its
-- height; and the inspector's left edge and its width.
function web.box()
  local y, split = win:px(VIEW_Y), win:px(PAGE_W + 1)
  return y, win:px(PAGE_W), win:px(VIEW_Y + VIEW_H) - y, split, win:px(W) - split
end

-- WebKit told the page's size, and the inspector's beside it.
function web.sized()
  local _, w, h, _, split_w = web.box()
  web.resize(w, h)
  if inspecting then web.inspector_size(split_w, h) end
end

-- Which of the two a point is over, and the point in its coordinates: the
-- page left of the rule, the inspector right of it.
local function over(x, y)
  if inspecting and x >= PAGE_W then
    return true, math.max(0, x - PAGE_W - 1), y
  end
  return false, x, y
end

function view:mouse(action, x, y)
  if action == "press" then
    lock_close()
    shield_close()
    DL.close()
    local there, px, py = over(x, y)
    to_inspector = there
    web.target(there)
    web.focus(true)
    web.mouse("press", "left", px, py)
  else
    -- A drag stays with what was pressed, even across the rule.
    local px = to_inspector and math.max(0, x - PAGE_W - 1) or x
    if action == "release" then
      web.mouse("release", "left", px, y)
    else
      web.mouse("move", nil, px, y)
    end
  end

  return false                       -- WebKit says when there is a picture
end

function view:wheel(n, x, y)
  local there, px, py = over(x, y)
  web.target(there)
  web.wheel(px, py, n)
  web.target(to_inspector)
  -- Nothing of JetSki's own moved: WebKit says when there is a picture,
  -- and a frame drawn now is the one already on screen (`testing.md`
  -- 18.856; it was every wheel turn's first frame, the whole window).
  return false
end

-- Keys that are the window's, never the page's: Control-L, Control-T,
-- Control or Super with a comma, and Super with a digit.
local function inspector_key(c)
  local key, mods = keys.parts(c)
  return DEVELOPER and mods & keys.CTRL ~= 0 and mods & keys.ALT ~= 0
         and (key == 73 or key == 105)
end

-- **Control-Shift-J: the downloads.** Not Control-J, Chrome's: the board
-- sends Return as byte 10, Control-J's, so Control-J took every Return a
-- page was typed into from 0.11.462 until find on the page met it.
local function downloads_key(c)
  local key, mods = keys.parts(c)
  return (key == 106 or key == 74) and mods == (keys.CTRL | keys.SHIFT)
end

-- **Control-Shift-N: a private window** (`docs/private.md` P2), as Chrome
-- and Firefox have it - a JetSki of its own, whichever window asked.
function PRIVATE.key(c)
  local key, mods = keys.parts(c)
  return (key == 110 or key == 78) and mods == (keys.CTRL | keys.SHIFT)
end

function PRIVATE.open(address)
  local ok, why = PRIVATE.link.private(address)
  print(("jetski: a private window asked for%s%s"):format(address and (", " .. address) or "",
        ok and "" or (": " .. tostring(why))))
end

-- Control with plus (or equals, its key unshifted), minus or nought: 1, -1
-- or 0 for `MENU.zoom_step`, nil for anything else.
local function zoom_key(c)
  local key, mods = keys.parts(c)
  if mods & keys.CTRL == 0 or mods & (keys.ALT | keys.SUPER) ~= 0 then return nil end
  if key == 43 or key == 61 then return 1 end
  if key == 45 then return -1 end
  if key == 48 then return 0 end
  return nil
end

-- **The tab shown closed**: Super-W, as the Mac's Command-W, and Control-W.
local function close_key(c)
  local key, mods = keys.parts(c)
  return key == 119 and mods & keys.SUPER ~= 0 and mods & (keys.CTRL | keys.ALT) == 0
end

local function windows_key(c)
  if c == 4 or c == 6 or c == 12 or c == 15 or c == 16 or c == 19 or c == 20 or c == 21 or c == 25 then return true end
  if c == 23 or close_key(c) then return true end
  if inspector_key(c) or downloads_key(c) or zoom_key(c) or PRIVATE.key(c) then return true end
  local key, mods = keys.parts(c)
  if key == 44 and mods & (keys.CTRL | keys.SUPER) ~= 0 then return true end
  if mods == keys.ALT and (key == keys.LEFT or key == keys.RIGHT) then return true end
  return mods & keys.SUPER ~= 0 and key >= 49 and key <= 57
end

--
-- **A key goes to the page when it goes down, and again when it comes up.**
-- The character arrives first and the key that made it after, as a message of
-- its own, so a keyboard's character (`win.from_key`) waits in `typed` for its
-- key. Any other, such as a script's, is told as down and up at once, and so
-- is one whose key has not come in a second.
--
local MODIFIERS = { [29] = true, [42] = true, [54] = true, [56] = true, [58] = true,
                    [97] = true, [100] = true, [125] = true, [126] = true }
local typed, held = {}, {}          -- characters waiting; a key's code -> what it typed
local typed_at = 0

-- The first `n` characters waiting, told without their keys.
local function tap_typed(n)
  for _ = 1, n do web.key(table.remove(typed, 1)) end
end

local function flush_typed()
  if typed[1] and sys.ticks() - typed_at > COUNTER_HZ then tap_typed(#typed) end
end

function view:key(c)
  if windows_key(c) then return false end

  typed[#typed + 1] = c
  typed_at = sys.ticks()
  if not win.from_key then tap_typed(#typed) end
  return true
end

-- Which character waiting is the last that the key of `ev` typed: an accent
-- that does not join its letter types both. nil when none is.
local function typed_by(ev)
  local text = ev.text or ""
  local types = #text > 0 and text:byte() >= 32 and text:byte() ~= 127

  for i, c in ipairs(typed) do
    if types and keys.printable(c) then
      if text:sub(-#keys.text(c)) == keys.text(c) then return i end
    elseif not types and not keys.printable(c) then
      return i
    end
  end
end

-- Copy, cut, paste and select all, in the page. Which of them can act is the
-- page's to say, so none is greyed. What a page copies comes back to
-- `win.on_frame`.
function view:can_edit() return true end

function view:edit(kind)
  local text = nil

  if kind == "paste" then
    text = use("/Kosmos/Libraries/wmproto.lua").paste()
    if not text then return false end
  end

  web.edit(kind, text)
  return true
end

function view:keyup(ev)
  local was = held[ev.code]

  held[ev.code] = nil
  -- Its tab may have been closed while the key was held.
  if was then pcall(was.page.key, was.page, was.key, "up", ev.code, ev.mods & 1 ~= 0) end
  return false
end

function view:keydown(ev)
  local n = not MODIFIERS[ev.code] and typed_by(ev)

  if n then
    tap_typed(n - 1)

    local c = table.remove(typed, 1)

    web.key(c, ev.again and "again" or "down", ev.code, ev.mods & 1 ~= 0)
    held[ev.code] = { page = shown, key = c }
  end

  return false
end

win:add(view)

--------------------------------------------------------------------------
-- **JetSki's files** (`roadmap.md`, 18 November 2026): the stopped page,
-- Settings, the downloads, find on the page and the menu are files of
-- their own beside this one - a function each, handed `J`, the window's
-- things by name, and giving back what the window calls. A file reads
-- `J` as it runs, so a name handed later is there by the time it is
-- asked for; a name never handed stops JetSki where it was asked, saying
-- which, rather than reading as nil. It was one file of 2,938 lines,
-- folding its names into tables to stay under Lua's 200 locals a chunk.
--
local HERE = tostring(sys.program or ""):match("^(.*)/[^/]+$") or "/Kosmos/Apps/JetSki"
local J = setmetatable({ ui = ui, keys = keys, files = files, prefs = prefs, theme = theme,
                         webkit = webkit, web = web, win = win, view = view, F = F, FAV = FAV,
                         HEAD = HEAD, WEBKIT = WEBKIT, DEVELOPER = DEVELOPER, more = more,
                         dlbutton = dlbutton, tabs = tabs, setting = setting,
                         PRIVATE = PRIVATE },
                       { __index = function(_, name)
                           error("jetski: J." .. tostring(name) .. " is missing for its files", 2)
                         end })

function J.width() return W end

-- A setting changed, and kept: Settings' and the zoom's one door.
function J.keep(key, value)
  setting[key] = value
  prefs.write(setting, SETTINGS)
end

local function part(name) return use(HERE .. "/" .. name .. ".lua")(J) end

local function host_of(address)
  return address:match("^%a[%w+.%-]*://([^/?#]+)") or address
end

STOP = part("stopped")

SET = part("settings")

-- The start page, `about:start` (`startpage.lua`): the favorites as tiles,
-- in a new tab, a new window and as the home page.
J.HP = part("startpage")

-- History's list, `about:history` (`histlist.lua`).
J.HL = part("histlist")

-- Manage cookies, a page of Settings' (`cookielist.lua`).
J.CK = part("cookielist")

-- True while none of JetSki's own pages is over the tab's.
function J.own_hidden()
  return SET.view.hidden and J.CK.view.hidden and J.HP.view.hidden and J.HL.view.hidden
         and not STOP.now()
end

-- The suggestions under the address field (`suggest.lua`).
J.field = field
J.S = part("suggest")

-- The pointer passing over, nothing held: links light up, and say so.
use("/Kosmos/Libraries/wmproto.lua").track(win.handle, true)

win.on_hover = function(_, x, y)
  -- Over the start page: its tile lit, and its address said below.
  if not J.HP.view.hidden then
    if y >= VIEW_Y and y < VIEW_Y + VIEW_H and J.HP.hover(x, y - VIEW_Y) then J.frame() end
    return false
  end
  if not J.HL.view.hidden then
    if J.HL.hover(x, y - VIEW_Y) then J.frame() end
    return false
  end
  if not J.CK.view.hidden then
    if J.CK.hover(x, y - VIEW_Y) then J.frame() end
    return false
  end
  if y >= VIEW_Y and y < VIEW_Y + VIEW_H then
    web.mouse("move", nil, x, y - VIEW_Y)
  end

  return false
end

--------------------------------------------------------------------------
-- The page, as WebKit says it is.
--

local st = {}                        -- `jetski.pump` fills it, every pass
local page = { title = "", address = HOME, said = "", loading = false, going = "",
               progress = 0, can_back = false, can_forward = false, crash_asks = 0,
               naming = false, under = { link = "", label = "", image = "", selected = "" } }

-- What happened, to the log; `shown`, the few words the foot shows, given
-- only when something went wrong - a success shows nothing.
local function say(text, shown)
  page.said = shown or ""
  print("jetski: " .. text)
end

--------------------------------------------------------------------------
-- **Favorites and history** (`docs/webkit.md`, *Bookmarks and history*;
-- the order agreed 17 November 2026). Both are libraries other programs
-- read: `favorites.lua`, files Tracker shows, and `history.lua`, a file a
-- day under `/Home/Settings/JetSki/History`.
--
FAV.history = use("/Kosmos/Libraries/history.lua")

-- A page worth keeping: one from the web or the disk, not Settings' tab or
-- an `about:` page.
function FAV.keepable(address)
  return type(address) == "string" and address:match("^%a[%w+.-]*://") ~= nil
         and not (settings_tab and web.shown_id() == settings_tab)
end

-- The star lit or not for the page shown; true when that changed.
function FAV.follows()
  local lit = FAV.keepable(page.address) and FAV.known[page.address] ~= nil
  if lit == FAV.star.lit then return false end
  FAV.star.lit = lit
  return true
end

-- Every favorite's address, read again: when JetSki starts, when one is
-- made or let go here, and as a page finishes - Tracker may have changed
-- the folder, and the star must not say what the folder no longer does.
function FAV.read()
  FAV.known = FAV.lib.all() or {}
  FAV.follows()
end

function FAV.toggle()
  local address = page.address
  if not FAV.keepable(address) then
    say("only a page can be a favorite", "This page can't be a favorite")
    return
  end
  if FAV.known[address] then
    local gone = FAV.lib.remove(address)
    say(("no longer a favorite, %s (%d files)"):format(address, gone or 0))
  else
    local path, why = FAV.lib.add(address, page.title ~= "" and page.title or address)
    if path then
      say(("a favorite, %s as %s"):format(address, path))
    else
      say(("couldn't add %s to the favorites: %s"):format(address, tostring(why)),
          "Couldn't add to Favorites")
    end
  end
  FAV.read()
end

-- A page shown, at the top of today's history - once it has finished, and
-- again when its title comes after, so the day keeps what it was called.
--
-- Only a page that was shown - committed, in WebKit's word, since its
-- load started: a download finishes as a page does, with the address it
-- came from and the title of the page that stayed (`file.bin` as "Kosmos
-- IDE tutorial", 0.11.503's suite), and never commits. And not the same
-- page and title twice in a row, a read and a write of the day for nothing.
function FAV.remember(address, title)
  if PRIVATE.on then return end
  if not FAV.keepable(address) or page.committed ~= address then return end
  local said = address .. "\n" .. tostring(title)
  if FAV.last == said then return end
  local now = clock.now()
  if now and FAV.history.record(address, title, now) then
    FAV.last = said
    print(("jetski: history %s, %s"):format(address, title ~= "" and title or "no title"))
  end
end

FAV.read()

-- The days Settings keeps (`history_days`) and no older, let go as JetSki
-- starts, and again when Settings' *Keep history for* is changed (S2). How
-- many went.
function FAV.prune()
  local now = not PRIVATE.on and clock.now()
  if not (now and now.epoch) then return 0 end
  local oldest = FAV.history.day_of(clock.at(now.epoch - (setting.history_days or 30) * 86400))
  local gone = FAV.history.prune(oldest)
  print(("jetski: forgot the history before %s, %d days"):format(oldest, gone))
  return gone
end

-- **Sites' icons** (`siteicons.lua`). One is kept as a site is visited, and
-- only while the site is in History or a favorite. A private window keeps
-- none.
J.icons = web.icons
J.icons_asked = {}

-- The page shown has an icon: fetched once a site, unless it is kept.
function J.icon_offered()
  local address = web.icon_page()
  local host = J.icons.host(address)
  local now = clock.now()
  local want = not PRIVATE.on and not J.icons_asked[host]
               and J.icons.wanted(address, now and now.epoch)

  if want then
    J.icons_asked[host] = true
    files.make_folder(J.icons.DIR)
  end
  web.icon(want and J.icons.path(address) or nil)
end

-- The icons of sites in neither History nor the favorites deleted.
function J.tidy_icons()
  if PRIVATE.on then return end

  local keep = {}
  for address in pairs(FAV.lib.all()) do keep[J.icons.host(address)] = true end
  for _, day in ipairs(FAV.history.days()) do
    for _, e in ipairs(FAV.history.day(day)) do keep[J.icons.host(e.address)] = true end
  end
  J.icons_asked = {}
  print(("jetski: forgot the icons of %d sites"):format(J.icons.tidy(keep)))
end

FAV.prune()
J.tidy_icons()

--------------------------------------------------------------------------
-- **The padlock: how the page came** (`docs/padlock.html`, agreed 16
-- November 2026). At the head of the address: a green padlock alone for a page whose
-- certificate checked out, as Safari and Chrome show it; Not encrypted for
-- plain HTTP; Not secure for one opened anyway, or one with something
-- plain in it; This machine for a file; JetSki for its own pages; and
-- Refused for a page JetSki would not open. `page.came` is the kit's
-- `security()` for the tab shown, asked again when its page changes.
--

local refusal = nil                  -- the tab shown's refused page, from `st`

local function how_came()
  if settings_tab and web.shown_id() == settings_tab then return "settings", "JetSki" end
  if J.HL.is_tab(web.shown_id()) then return "recent", "History" end
  if refusal then return "refused", "Refused" end
  local c = page.came and page.came.came
  if c == "secure" then return "secure", nil end
  if c == "plain" then return "plain", "Not encrypted" end
  if c == "mixed" or c == "anyway" then return "refused", "Not secure" end
  if c == "file" then return "drive", "This machine" end
  return nil
end

local function came_ink(kind)
  if kind == "secure" then return theme.good end
  if kind == "refused" then return theme.bad end
  return theme.text_dim
end

-- The address in two: the host, drawn dark, and the rest, dim. The scheme
-- goes, since the padlock has just said how the page came.
local function address_parts(text)
  local bare = tostring(text or ""):gsub("^%a[%w+.-]*://", "")
  local host = bare:match("^[^/]*") or ""
  return host, bare:sub(#host + 1)
end

-- The padlock's width at the head of the field, 0 when there is none.
local function badge_w(kind, words)
  if not kind then return 0 end
  if not words then return 4 + 15 + 6 end
  return 4 + 15 + 5 + gfx.measure(words, "label") + 7
end

do
  local field_draw = field.draw

  function field:draw(g)
    if self.focused then return field_draw(self, g) end

    local h = self.h
    g:fill_round(0, 0, self.w, h, theme.sunken, 7)
    g:frame_round(0, 0, self.w, h, theme.line_soft, 7)

    local x = 9
    local kind, words = how_came()
    if kind then
      local ink = came_ink(kind)
      local bw = badge_w(kind, words)
      if words then
        g:fill_round(4, 3, bw, h - 6, theme.mix(theme.sunken, ink, 140), 6)
        g:text(28, (h - gfx.height("label")) // 2, words, ink, nil, "label")
      end
      g:line_icon(8, (h - 15) // 2, kind, ink)
      x = 4 + bw + 6
    end

    local host, rest = address_parts(self.text)
    local room = self.w - x - 8
    local hw = gfx.measure(host, "label")
    if hw > room then
      host = ui.fitted(host, room, "label")
      hw, rest = gfx.measure(host, "label"), ""
    end
    g:text(x, (h - gfx.height("label")) // 2, host, theme.text, nil, "label")
    -- Shown as a person reads it - `%20` a space - and typed as it is.
    rest = rest:gsub("%%(%x%x)", function(hex)
      local b = tonumber(hex, 16)
      return (b >= 32 and b < 127) and string.char(b) or nil
    end)
    g:text(x + hw, (h - gfx.height()) // 2, ui.fitted(rest, room - hw), theme.text_dim)
  end
end

-- **Pressed: the connection and the certificate**, under the padlock
-- (`padlock.lua`). What the certificate says is what WebKit's network
-- process saw.
local lock = ui.view{ w = 1, h = 1 }  -- the padlock's place over the field

J.how_came, J.came_ink, J.refusal = how_came, came_ink, function() return refusal end
J.page, J.HEAD, J.host_of = page, HEAD, host_of
J.LOCK = part("padlock")
lock_close = J.LOCK.close

function lock:draw() end
header:add(lock)
function lock:mouse(action)
  if action ~= "press" then return true end
  if shield_close then shield_close() end
  if DL then DL.close() end
  if not lock_close() then J.LOCK.open() end
  return true
end

-- Laid over the badge's place, as wide as the badge is now.
local function lay_lock()
  local kind, words = how_came()
  lock.hidden = kind == nil or field.focused
  lock.x, lock.y = field.x + 4, field.y + 3
  lock.w, lock.h = math.max(1, badge_w(kind, words)), math.max(1, field.h - 6)
  -- Said when it changes, with where it is, for whoever drives the window
  -- from outside (`x86-padlock`).
  local now = tostring(kind) .. tostring(words)
  if now ~= lock.said then
    lock.said = now
    local x, y = lock:in_window()
    print(("jetski: padlock %s%s at %d,%d"):format(tostring(kind),
          words and (", " .. words) or "", x + lock.w // 2, y + lock.h // 2))
  end
end

--------------------------------------------------------------------------
-- **What was kept out** (`adblock.md` B4, `docs/padlock.html`; Diego, 16
-- November: "we need to show how many ads are blocked, and cookies, and
-- else somewhere in jetski", and "Let's do totals by month"). This page's
-- counts are the kit's; the month's are JetSki's, every tab's added as
-- they grow and kept in `/Home/Settings/Filters/kept`, a month a row, so
-- they outlive a restart and earlier months stay. The sites a person
-- allowed past blocking are `/Home/Settings/Filters/allowed`, handed to
-- the kit, which loads their pages with WebKit's content blockers off.
--

local KEPT_FILE = "/Home/Settings/Filters/kept"
local ALLOWED_FILE = "/Home/Settings/Filters/allowed"
local kept = fs.read(KEPT_FILE)
if type(kept) ~= "table" then kept = {} end
kept.months = type(kept.months) == "table" and kept.months or {}
local allowed = fs.read(ALLOWED_FILE)
if type(allowed) ~= "table" then allowed = {} end
local counted = { tab = nil, blocked = 0, cookies = 0 }
local kept_dirty = false

local function month_now()
  local t = clock.now()
  return t and ("%04d-%02d"):format(t.year, t.month) or "unknown"
end

local function month_of(key)
  local m = kept.months[key]
  if type(m) ~= "table" then
    m = { requests = 0, cookies = 0 }
    kept.months[key] = m
  end
  return m
end

-- Written when a page finishes or another tab is shown, and as JetSki
-- closes: a page's later blocks join the next write.
local function save_kept()
  if not kept_dirty or PRIVATE.on then return end
  kept_dirty = false
  files.make_folder("/Home/Settings/Filters")
  fs.write(KEPT_FILE, kept)
  local m = month_of(month_now())
  print(("jetski: kept this month %d requests, %d cookies"):format(m.requests, m.cookies))
end

-- The site a switch is for: the page's host, its port and a leading www.
-- left off, so the switch holds for the site and everything under it.
local function site_of(address)
  local host = host_of(address or ""):gsub(":%d+$", ""):lower()
  return (host:gsub("^www%.", ""))
end

local function site_allowed(site)
  for _, s in ipairs(allowed) do
    if s == site then return true end
  end
  return false
end

local function hand_allowed()
  if have then webkit.allow(table.concat(allowed, "\n")) end
end
hand_allowed()

-- **Sites allowed cross-site cookies** (`adblock.md` B3): every other page
-- is refused third parties' cookies, by the kit, in every window. The list
-- is the kit's file, one site a line, which the network process reads; a
-- private window allows none.
local COOKIES_FILE = "/Home/Settings/Filters/cookies-allowed"
local cookie_sites = {}
do
  local text = not PRIVATE.on and fs.read(COOKIES_FILE) or nil
  for line in (type(text) == "string" and text or ""):gmatch("[^\n]+") do
    local site = line:match("^%s*(.-)%s*$")
    if site ~= "" then cookie_sites[#cookie_sites + 1] = site:lower() end
  end
end

local function cookies_allowed(site)
  for _, s in ipairs(cookie_sites) do
    if s == site then return true end
  end
  return false
end

-- The filter lists and which are on (`filterlists.lua`).
local FL = use("/Kosmos/Libraries/filterlists.lua")

-- The lists in use, in a line, kept for the shield's panel to draw.
local lists_said = ""
local function list_names()
  local out = {}
  if not FL.blocking() then return "Off everywhere" end
  for _, l in ipairs(FL.all()) do
    if l.on and l.here then out[#out + 1] = l.title end
  end
  return #out > 0 and table.concat(out, ", ") or "no lists"
end

local function plural(n, one, many) return ("%d %s"):format(n, n == 1 and one or many) end

local function thousands(n)
  local s = tostring(n)
  while true do
    local done
    s, done = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
    if done == 0 then return s end
  end
end

local shieldpanel = ui.view{ w = 420, h = 10, hidden = true }
local blocking_switch = ui.switch{ on = true }
shieldpanel:add(blocking_switch)
local cookies_switch = ui.switch{ on = false }
shieldpanel:add(cookies_switch)
local SHIELD_LH = 22

local function shield_words()
  local site = site_of(page.address)
  local here = { requests = page.blocked or 0, cookies = page.cookies_blocked or 0 }
  local list, all = web.kept(2)
  local month = month_of(month_now())
  return site, here, list or {}, all or 0, month
end

-- How tall the panel is for what it says: the rows `draw` lays.
local function shield_height()
  local _, _, list, all = shield_words()
  local y = 66
  if shield.off then
    y = y + SHIELD_LH
  else
    y = y + SHIELD_LH + 6
    if #list > 0 then y = y + SHIELD_LH * (1 + #list + (all > #list and 1 or 0)) end
  end
  if PRIVATE.on then return y + 6 + 2 * SHIELD_LH + 8 + 2 * SHIELD_LH + 12 end
  return y + 6 + 2 * SHIELD_LH + 8 + blocking_switch.h + 8 + cookies_switch.h + 12
end

function shieldpanel:draw(g)
  local site, here, list, all, month = shield_words()
  g:fill_round(0, 0, self.w, self.h, theme.line, theme.radius.window)
  g:fill_round(1, 1, self.w - 2, self.h - 2, theme.window, theme.radius.window - 1)
  g:line_icon(14, 16, shield.off and "unshielded" or "shield", shield.off and theme.text_dim or theme.accent)
  g:text(38, 14, "Privacy and Ad Blocking", theme.text, nil, "ui")
  g:text(38, 36, ui.fitted(lists_said, self.w - 52), theme.text_dim)
  local y = 66
  g:fill(1, y - 8, self.w - 2, 1, theme.line_soft)
  if shield.off then
    g:text(14, y, ui.fitted(("Blocking is off on %s"):format(site), self.w - 28), theme.text)
    y = y + SHIELD_LH
  else
    g:text(14, y, ("%s kept out    %s refused"):format(plural(here.requests, "request", "requests"),
           plural(here.cookies, "cookie", "cookies")), theme.text)
    y = y + SHIELD_LH + 6
    if #list > 0 then
      g:text(14, y, "Most blocked on this page", theme.text_dim)
      y = y + SHIELD_LH
      local shown_n = 0
      for _, k in ipairs(list) do
        g:text(14, y, ui.fitted(k.host, self.w - 90), theme.text)
        local n = tostring(k.count)
        g:text(self.w - 14 - gfx.measure(n), y, n, theme.text)
        shown_n = shown_n + k.count
        y = y + SHIELD_LH
      end
      if all > #list then
        local rest = ("and %s"):format(plural(all - #list, "other site", "other sites"))
        g:text(14, y, rest, theme.text_dim)
        local n = tostring(here.requests - shown_n)
        g:text(self.w - 14 - gfx.measure(n), y, n, theme.text_dim)
        y = y + SHIELD_LH
      end
    end
  end
  y = y + 6
  g:fill(1, y - 6, self.w - 2, 1, theme.line_soft)
  g:text(14, y, "This month, every site", theme.text_dim)
  y = y + SHIELD_LH
  g:text(14, y, ("%s requests kept out    %s cookies refused"):format(thousands(month.requests),
         thousands(month.cookies)), theme.text)
  y = y + SHIELD_LH + 8
  g:fill(1, y - 6, self.w - 2, 1, theme.line_soft)
  -- A private window: every list on every page, and no site's cookies let
  -- through - so no switch to say otherwise (`docs/private.md` P3).
  blocking_switch.hidden, cookies_switch.hidden = PRIVATE.on, PRIVATE.on
  if PRIVATE.on then
    g:text(14, y, "In a private window every list is on,", theme.text)
    g:text(14, y + SHIELD_LH, "and it applies to every site.", theme.text_dim)
    if not self.said then
      self.said = true
      print("jetski: the shield's panel, private: every list on")
    end
    return
  end
  g:text(14, y + (blocking_switch.h - gfx.height()) // 2,
         ui.fitted(("Block adverts and trackers on %s"):format(site), self.w - 40 - blocking_switch.w),
         theme.text)
  blocking_switch.x, blocking_switch.y = self.w - 14 - blocking_switch.w, y
  y = y + blocking_switch.h + 8
  g:text(14, y + (cookies_switch.h - gfx.height()) // 2,
         ui.fitted(("Allow cross-site cookies on %s"):format(site), self.w - 40 - cookies_switch.w),
         theme.text)
  cookies_switch.x, cookies_switch.y = self.w - 14 - cookies_switch.w, y
  if not self.said then
    self.said = true
    local x, sy = blocking_switch:in_window()
    print(("jetski: blocking switch at %d,%d"):format(x + blocking_switch.w // 2,
                                                       sy + blocking_switch.h // 2))
    x, sy = cookies_switch:in_window()
    print(("jetski: cookies switch at %d,%d"):format(x + cookies_switch.w // 2,
                                                      sy + cookies_switch.h // 2))
  end
end

function shieldpanel:mouse() return true end

function shield_close()
  if shieldpanel.hidden then return false end
  shieldpanel.hidden = true
  return true
end

local function shield_open()
  local site, here, list, all, month = shield_words()
  blocking_switch.on = not site_allowed(site)
  cookies_switch.on = cookies_allowed(site)
  shieldpanel.said = false
  shieldpanel.x = math.max(8, shield.x + shield.w - shieldpanel.w)
  shieldpanel.y = HEAD + 2
  shieldpanel.hidden = false
  print(("jetski: the shield pressed: %d kept out, %d cookies refused; most blocked %s; this month %d, %d")
        :format(here.requests, here.cookies,
                list[1] and (list[1].host .. " " .. list[1].count) or "none",
                month.requests, month.cookies))
end

--
-- **The shield's lists, by one door** - its two switches, and Settings'
-- Privacy and Ad Blocking (`settings.lua`, S4), which shows the same lists
-- and takes a site off them. `block(site, on)`: blocking on or off for a
-- site; `cookies(site, on)`: its cross-site cookies allowed or refused.
-- Both kept, and handed to the kit for every tab; neither reloads a page.
--
J.privacy = { kept = kept, file = KEPT_FILE, month = function() return month_of(month_now()) end,
              allowed = function() return allowed end,
              cookie_sites = function() return cookie_sites end,
              lists = FL }

-- Which lists are off, handed to the kit, which reads the lists again.
-- A private window has every list on.
function J.privacy.hand_lists()
  if have then webkit.rule_lists(PRIVATE.on and "" or FL.off()) end
  lists_said = list_names()
end
J.privacy.hand_lists()

-- Lists fetched by `filters`, a process of its own, whose report `follow`
-- reads: true once, when it has ended. `failed` is what it could not do.
local fetching = nil
function J.privacy.fetch(what)
  if fetching or PRIVATE.on then return false end
  local report = ("/Temporary/filters-%d.txt"):format(sys.ticks() % 1000000007)
  fs.write(report, "")
  local reply = fs.send("/Running/wm", { type = "launch", program = "filters", wait = false,
                                         args = ("update %s --report %s"):format(what or "", report) })
  if not (reply and reply.ok) then return false end
  fetching = report
  J.privacy.failed = nil
  print("jetski: fetching the lists " .. (what or "all"))
  return true
end
-- The lists whose time has come, fetched a minute after JetSki opens and
-- looked at again every hour.
local due_at = sys.ticks() + 60 * COUNTER_HZ
function J.privacy.fetch_due()
  if sys.ticks() < due_at then return end
  due_at = sys.ticks() + 3600 * COUNTER_HZ
  if not PRIVATE.on and #FL.due() > 0 then J.privacy.fetch("--due") end
end
function J.privacy.fetching() return fetching ~= nil end
function J.privacy.follow()
  if not fetching then return false end
  local text = fs.read(fetching)
  if type(text) ~= "string" or not text:find("done %a+\n$") then return false end
  files.remove(fetching)
  fetching = nil
  for id, why in text:gmatch("([^\n:]+): ([^\n]+)") do
    if why ~= "fetched" and why ~= "not changed" then J.privacy.failed = id .. ": " .. why end
  end
  print("jetski: the lists fetched, " .. text:match("done %a+"))
  J.privacy.hand_lists()
  return true
end

function J.privacy.block(site, on)
  if site == "" then return end
  local list = {}
  for _, s in ipairs(allowed) do
    if s ~= site then list[#list + 1] = s end
  end
  if not on then list[#list + 1] = site end
  allowed = list
  files.make_folder("/Home/Settings/Filters")
  fs.write(ALLOWED_FILE, allowed)
  hand_allowed()
  print(("jetski: blocking %s for %s"):format(on and "on" or "off", site))
end

function J.privacy.cookies(site, on)
  if site == "" or PRIVATE.on then return end
  local list = {}
  for _, s in ipairs(cookie_sites) do
    if s ~= site then list[#list + 1] = s end
  end
  if on then list[#list + 1] = site end
  cookie_sites = list
  if have then webkit.allow_cookies(#list > 0 and table.concat(list, "\n") .. "\n" or "") end
  print(("jetski: cross-site cookies %s on %s"):format(on and "allowed" or "refused", site))
end

blocking_switch.on_change = function(_, on)
  local site = site_of(page.address)
  if site == "" then return end
  J.privacy.block(site, on)
  web.reload()
end

cookies_switch.on_change = function(_, on)
  local site = site_of(page.address)
  if site == "" or PRIVATE.on then return end
  J.privacy.cookies(site, on)
  web.reload()
end

function shield:mouse(action)
  if action ~= "press" then return true end
  lock_close()
  DL.close()
  if not shield_close() then shield_open() end
  return true
end

-- Where the shield is and what it says, said when that changes, for
-- whoever drives the window from outside (`x86-padlock`).
local function shield_said()
  local now = ("%d %s"):format(shield.count, tostring(shield.off))
  if now == shield.said_was then return end
  shield.said_was = now
  local x, y = shield:in_window()
  print(("jetski: shield %d%s at %d,%d"):format(shield.count, shield.off and ", off" or "",
        x + shield.w // 2, y + shield.h // 2))
end

-- The page's counts into the month's, as they grow: the tab shown's, from
-- the moment it is shown or begins a page.
local function count_kept()
  if st.tab ~= counted.tab or st.started then
    counted.tab, counted.blocked, counted.cookies = st.tab, st.blocked or 0, st.cookies_blocked or 0
    return
  end
  local more = (st.blocked or 0) - counted.blocked
  local cookies = (st.cookies_blocked or 0) - counted.cookies
  if more > 0 or cookies > 0 then
    local m = month_of(month_now())
    m.requests = m.requests + math.max(0, more)
    m.cookies = m.cookies + math.max(0, cookies)
    counted.blocked, counted.cookies = st.blocked or 0, st.cookies_blocked or 0
    kept_dirty = true
  end
end

-- **A certificate refused** (`docs/padlock.html`): a page of JetSki's own
-- in the site's place, the reason in this machine's words, and *Open
-- anyway* for this tab alone, remembered nowhere.
local REASONS = {
  [2]  = "nobody this machine trusts signed its certificate",
  [9]  = "its certificate is not valid yet",
  [10] = "its certificate has expired",
  [18] = "it signed its own certificate, and nobody this machine trusts vouches for it",
  [19] = "its certificate's chain ends in an authority this machine does not trust",
  [20] = "nobody this machine trusts signed its certificate",
  [21] = "nobody this machine trusts signed its certificate",
  [23] = "its issuer revoked its certificate",
  [62] = "its certificate is for another name",
}

local function refusal_why(code, words)
  return REASONS[code] or (words ~= "" and words) or "its certificate failed the check"
end

refused_page = ui.view{ x = 0, y = VIEW_Y, w = W, h = VIEW_H, hidden = true }

local refused_back = ui.button{ text = "Go Back", go = true, on_click = function()
  web.back()
end }
local refused_anyway = ui.button{ text = "Continue Anyway", on_click = function()
  if refusal then
    print("jetski: opened anyway: " .. refusal.address)
    web.anyway()
  end
end }
refused_page:add(refused_back)
refused_page:add(refused_anyway)

function refused_page:draw(g)
  g:fill(0, 0, self.w, self.h, theme.window)
  if not refusal then return end
  local mid = self.w // 2
  local y = math.max(20, (self.h - 200) // 2)
  local function centred(text, color, role, px, at)
    local tw = gfx.measure(text, role and px and ui.sized(role, px) or nil)
    g:text(mid - tw // 2, at, text, color, theme.window, role, px)
  end
  g:line_icon(mid - 7, y, "refused", theme.bad)
  y = y + 30
  centred(("JetSki did not open %s"):format(host_of(refusal.address)), theme.text, "ui", 18, y)
  y = y + 32
  centred(("JetSki can't check its certificate, so this may not be %s.")
          :format(host_of(refusal.address)), theme.text_dim, nil, nil, y)
  y = y + 30
  centred(refusal.why, theme.bad, nil, nil, y)
  y = y + 34
  local widths = refused_back.w + refused_anyway.w + 8
  refused_back.x, refused_back.y = mid - widths // 2, y
  refused_anyway.x, refused_anyway.y = refused_back.x + refused_back.w + 8, y
  if refusal.placed ~= refused_anyway.x * 65536 + y then
    refusal.placed = refused_anyway.x * 65536 + y
    local ax, ay = refused_anyway:in_window()
    print(("jetski: open anyway at %d,%d"):format(ax + refused_anyway.w // 2,
                                                  ay + refused_anyway.h // 2))
  end
end

win:add(refused_page)

-- An address as WebKit wants one: a scheme always, `https` when none was
-- typed; words are a search (`browserprefs.destination`).
local function visit(text)
  text = text:gsub("^%s*view%-source:", "")
  if text:match("^%s*" .. prefs.PAGE .. "%s*$") then
    open_settings()
    return
  end
  if text:match("^%s*(%S*)%s*$") == J.CK.PAGE then
    open_settings()
    J.open_cookies()
    return
  end

  -- **The start page** (`startpage.lua`), in the tab shown: JetSki's own,
  -- over a view that loads nothing for it. A private window's is its own
  -- page, which says what the window keeps (`start.lua`).
  if text:match("^%s*" .. J.HP.PAGE .. "%s*$") then
    if PRIVATE.start then
      text = PRIVATE.start.address()
    else
      local id = web.shown_id()
      if settings_tab == id then settings_tab = nil end
      J.HP.show(id)
      page.address, field.text = J.HP.PAGE, ""
      say("the start page")
      -- Its tab named when the next pass sees the title change.
      cover()
      return
    end
  end

  if text:match("^%s*" .. J.HL.PAGE .. "%s*$") then
    J.open_history()
    return
  end

  -- A path is a file of this machine's: `file:` and the path, which
  -- WebKit's network process reads from /Home with the files beside it.
  -- A path is never search words, though a name in it has spaces: they
  -- are encoded, since a saved page is named after its title.
  -- The private start page is a `data:` address of JetSki's own making,
  -- which `destination` would take for search words (`start.lua`).
  local where
  if PRIVATE.start and PRIVATE.start.is(text) then
    where = text
  elseif text:match("^%s*/") then
    local path = text:match("^%s*(.-)%s*$")

    -- One this program may not read: the Open window asks the person for it.
    if fs.confined and path:lower():match("^/home/") and not fs.reaches(fs.confined, path) then
      print("jetski: asking for " .. path)
      MENU.open_file(path:match("^(.*)/[^/]*$"))
      return
    end

    where = "file://" .. text:match("^%s*(.-)%s*$"):gsub(" ", "%%20")
  else
    where = prefs.destination(text, setting.search)
  end

  if not where then return end

  if not where:match("^%a[%w+.%-]*:") then where = "https://" .. where end

  -- An address typed in Settings' tab, or the start page's: the tab a
  -- page's again.
  if settings_tab and web.shown_id() == settings_tab then
    settings_tab = nil
    cover()
  end
  web.sources[web.shown_id()] = nil
  if J.HP.leave(web.shown_id()) or J.HL.leave(web.shown_id()) then cover() end

  page.address = where
  local start = PRIVATE.start and PRIVATE.start.is(where)
  field.text = start and "" or where
  say("loading " .. (start and "the private start page" or where))
  web.load(where)
end

field.on_enter = function(_, text)
  -- The page takes the keys; while a page of JetSki's own covers it - a
  -- refused or a stopped one - it cannot, and takes them when it is shown
  -- again (`cover`). Left in the field, the field stayed focused and drew
  -- no padlock (`x86-padlock`'s control found it).
  page.wants_keys = not win:focus_on(view)
  web.focus(true)
  visit(text)
end

--------------------------------------------------------------------------
-- **Tabs**: views, one shown (`web`, above). The strip is drawn from
-- `web.tabs`, asked again whenever a tab may have changed.
--

-- **The tabs kept as they change** (*When JetSki opens: The tabs it had*):
-- their addresses and which is shown, written only when that changed.
local kept_tabs
local function keep_tabs()
  local list, at, loading = {}, 1, {}
  for _, t in ipairs(tabs) do
    if t.address ~= "" and t.address ~= "about:blank" and not web.sources[t.id] then
      list[#list + 1] = t.address
      loading[#loading + 1] = t.loading and "loading" or "still"
      if t.shown then at = #list end
    end
  end
  -- Written again when a tab's load ends, not only when an address
  -- changes: an address changes as a load begins, and WebKit's session
  -- then holds the page still on its way as a page to load afresh - Back
  -- to a page reopened as a new page, with nothing ahead of it
  -- (`x86-jetski-session`'s first run).
  local now = table.concat(list, "\n") .. "\n" .. at .. "\n" .. table.concat(loading, " ")
  if now == kept_tabs or PRIVATE.on then return end
  kept_tabs = now
  prefs.save_tabs(list, at, TABS_FILE)
  -- Each tab's session beside it, in the same order: written as the
  -- addresses change, which is when a tab's back and forward do. One not
  -- shown yet keeps the bytes it is waiting with.
  local bytes = {}
  for _, t in ipairs(tabs) do
    if t.address ~= "" and t.address ~= "about:blank" and not web.sources[t.id] then
      bytes[#bytes + 1] = (t.id ~= settings_tab and not J.HP.is_tab(t.id) and not J.HL.is_tab(t.id))
                          and (had.bytes[t.id] or web.session(t.id)) or ""
    end
  end
  prefs.save_sessions(bytes)
end

local function tabs_changed()
  web.tabs(tabs)
  for _, t in ipairs(tabs) do
    if t.id == settings_tab then
      t.title, t.address, t.loading = "Settings", prefs.PAGE, false
    elseif J.HP.is_tab(t.id) then
      t.title, t.address, t.loading = "Start page", J.HP.PAGE, false
    elseif J.HL.is_tab(t.id) then
      t.title, t.address, t.loading = "History", J.HL.PAGE, false
    elseif web.sources[t.id] then
      t.title, t.address = web.sources[t.id].title, web.sources[t.id].address
    elseif pending[t.id] then
      t.title, t.address = pending[t.id], pending[t.id]
    end
  end
  lay_tabs()
  keep_tabs()
end

-- Which of the four is over the page's place: Settings, the start page, a
-- stopped page's account, or the page.
function cover()
  local id = web.shown_id()
  local here = settings_tab ~= nil and id == settings_tab
  local start = not here and J.HP.is_tab(id)
  local past = not here and J.HL.is_tab(id)
  SET.view.hidden = not here or J.CK.open
  J.CK.view.hidden = not (here and J.CK.open)
  if here then J.CK.ask() else J.CK.drop_sheet() end
  J.HP.view.hidden = not start
  J.HL.view.hidden = not past
  if J.HL.sheet and not past then J.HL.sheet:close() J.HL.sheet = nil end
  here = here or start or past
  STOP.view.hidden = here or STOP.now() == nil
  refused_page.hidden = here or STOP.now() ~= nil or refusal == nil
  view.hidden = here or STOP.now() ~= nil or refusal ~= nil
  if not SET.view.hidden then SET.fill() end
  if start then J.HP.fill() end
  if past then J.HL.fill() end
  if not J.CK.view.hidden then J.CK.place() end
  if page.wants_keys and not view.hidden then
    page.wants_keys = not win:focus_on(view)
  end
end

-- A tab made for an address and not shown yet - the tabs JetSki had - takes
-- it the first time it is shown, so opening loads one page, not all.
local function take_pending(id)
  local a = pending[id]
  if not a then return end
  pending[id] = nil
  local bytes = had.bytes[id]
  had.bytes[id] = nil
  if a == prefs.PAGE then
    settings_tab = id
  elseif a == J.HP.PAGE and not PRIVATE.on then
    J.HP.show(id)
    page.address, field.text = a, ""
  elseif a == J.HL.PAGE then
    J.HL.show(id)
    page.address, field.text = a, a
  elseif bytes and web.restore(id, bytes) then
    -- Its back and forward as they were, and the page they were on.
    page.address, field.text = a, a
    print(("jetski: restored a tab's session, %d bytes, at %s"):format(#bytes, a))
  else
    visit(a)
  end
end

-- The window's state forgotten, so the next pass takes the tab shown.
local function shown_changed()
  page.title, page.address = nil, ""
  cover()
  tabs_changed()

  for i, t in ipairs(tabs) do
    if t.shown then print(("jetski: tab %d of %d"):format(i, #tabs)) end
  end
end

function select_tab(id)
  if web.tab_select(id) then
    take_pending(id)
    shown_changed()
  end
end

-- Settings, in its tab if it has one, or a new one.
function open_settings()
  J.CK.leave()
  if settings_tab then
    select_tab(settings_tab)
    return
  end
  local id = web.tab_new()
  if not id then return end
  settings_tab = id
  web.tab_select(id)
  shown_changed()
  print("jetski: settings opened")
end

-- Settings' tab turned to Manage cookies, and back to Settings.
function J.open_cookies()
  J.CK.show()
  cover()
  web.focus(false)
  win:focus_on(J.CK.view)
  print("jetski: cookies opened")
end

function J.settings_again()
  cover()
  J.frame()
end

-- History, in its tab if it has one, or a new one.
function J.open_history()
  if J.HL.tab then
    select_tab(J.HL.tab)
  else
    local id = web.tab_new()
    if not id then return end
    J.HL.show(id)
    web.tab_select(id)
    shown_changed()
  end
  web.focus(false)
  win:focus_on(J.HL.view)
  print("jetski: history opened")
end

-- A new tab, shown, its address field waiting for something typed - on the
-- start page, or a private window's own.
function new_tab()
  local id = web.tab_new()
  if not id then return end
  web.tab_select(id)
  if not PRIVATE.start then J.HP.show(id) end
  shown_changed()
  if PRIVATE.start then visit(PRIVATE.start.address()) end
  field.text = ""
  web.focus(false)
  win:focus_on(field)
end

-- The last tab closed is the window closed, as Safari's is.
function close_tab(id)
  print(("jetski: closing tab %s of %d"):format(tostring(id), #tabs))
  if #tabs <= 1 then
    win:close()                      -- `win:run` ends with it
    return
  end
  if web.tab_close(id) then
    if id == settings_tab then settings_tab = nil end
    J.HP.leave(id)
    J.HL.leave(id)
    web.sources[id] = nil
    pending[id] = nil
    had.bytes[id] = nil
    shown_changed()
  end
end

back.on_click = function() web.back() end

-- **Web Inspector shown or put away**, for the tab shown. WebKit makes its
-- page and says so (`st.inspector`), and the split follows that rather
-- than this: what is docked is what WebKit says is.
local function toggle_inspector()
  if not DEVELOPER then return end
  print("jetski: " .. (inspecting and "hiding" or "showing") .. " Web Inspector")
  web.inspect(not inspecting)
end
inspect.on_click = toggle_inspector

-- The menu itself is below, beside the keys it names (`MENU.open`).

-- **The page's right-click** (`roadmap.md`, JetSki's features): what is
-- under the pointer first - a link, a picture, the words selected - as
-- WebKit's hit test and the page's own selection say, and then the
-- toolbar's three and Web Inspector while the developer features are on.
-- Download Linked File and Save Image go to the WebKit Kit's door for a
-- download by its address (`web.download`), and arrive in /Home/Downloads
-- and the downloads panel like any other.
local copy_text = use("/Kosmos/Libraries/wmproto.lua").copy

-- What a page copied, put on the clipboard.
function J.copied(text)
  if text and copy_text(text) then
    print(("jetski: a page copied %d bytes"):format(#text))
  end
end

-- A tab of its own for an address, shown, as Safari's Command-click is not.
local function in_new_tab(address)
  local id = web.tab_new()
  if not id then return end
  print("jetski: a new tab for " .. address)
  web.tab_select(id)
  shown_changed()
  visit(address)
end

-- Download Linked File, Save Image: `what` said, and the address handed to
-- WebKit, whose download is then the panel's like any other.
local function download_address(what, address)
  print(("jetski: %s, %s"):format(what, address))
  if not web.download(address) then say("could not download " .. address) end
end

local function quoted(words)
  words = words:gsub("%s+", " "):match("^%s*(.-)%s*$")
  if #words > 24 then words = words:sub(1, 23) .. "..." end
  return words
end

function view:on_context(x, y)
  local u = web.under()
  page.under = u
  local items = {}
  local function add(text, fn) items[#items + 1] = { text = text, on_choose = fn } end

  if u.link ~= "" then
    add("Open Link in New Tab", function() in_new_tab(u.link) end)
    add("Open Link in Private Window", function() PRIVATE.open(u.link) end)
    add("Download Linked File", function() download_address("Download Linked File", u.link) end)
    add("Copy Link", function() copy_text(u.link) say("copied " .. u.link) end)
  end
  if u.image ~= "" then
    add("Open Image in New Tab", function() in_new_tab(u.image) end)
    add("Save Image", function() download_address("Save Image", u.image) end)
    add("Copy Image Address", function() copy_text(u.image) say("copied " .. u.image) end)
  end
  if u.selected:match("%S") then
    add("Copy", function() view:edit("copy") end)
    add(('Search for "%s"'):format(quoted(u.selected)), function()
      local words = u.selected:gsub("%s+", " "):match("^%s*(.-)%s*$")
      in_new_tab((prefs.SEARCH[setting.search] or prefs.SEARCH.duckduckgo)
                 :format(prefs.form_encode(words)))
    end)
  end
  if u.editable then add("Paste", function() view:edit("paste") end) end
  if #items > 0 then items[#items + 1] = { separator = true } end

  items[#items + 1] = { text = "Back", disabled = not page.can_back, on_choose = function() web.back() end }
  items[#items + 1] = { text = "Forward", disabled = not page.can_forward, on_choose = function() web.forward() end }
  items[#items + 1] = { text = "Reload", on_choose = function() web.reload() end }
  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Save Page As\u{2026}", on_choose = function() MENU.save_page() end }
  items[#items + 1] = { text = "Print\u{2026}", on_choose = function() J.PRINT.open() end }
  items[#items + 1] = { text = "Page Source", on_choose = function() MENU.source() end }
  if DEVELOPER then
    items[#items + 1] = { text = inspecting and "Hide Web Inspector" or "Show Web Inspector",
                          on_choose = toggle_inspector }
  end
  local m = win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
  print(("jetski: the page's menu, %d items, link %s, image %s, selected %d, at %d,%d, rows of %d")
        :format(#items, u.link ~= "" and u.link or "none", u.image ~= "" and u.image or "none",
                #u.selected, m and m.x or 0, m and m.y or 0, m and m.row or 0))
  return true
end
forward.on_click = function() web.forward() end
-- Reload is Stop while a page is on its way, as in every browser.
reload.on_click = function()
  -- The start page read again: it has no page to load.
  if J.HP.is_tab(web.shown_id()) then
    J.HP.fill()
    J.frame()
    return
  end
  if page.loading then web.stop() else web.reload() end
end

local function status_text()
  -- Followed and not begun: where to, by its host, from the first frame.
  if page.loading and page.going ~= "" then
    return "Opening " .. (page.going:match("^%a[%w+.%-]*://([^/?#]+)") or page.going) .. "\u{2026}"
  end

  if page.loading then
    return ("Loading %d%%"):format(math.floor(page.progress * 100 + 0.5))
  end

  -- A link under the pointer: where it goes, as every browser's foot says.
  if page.under.link ~= "" then return page.under.link end

  return page.said
end

--------------------------------------------------------------------------
-- **What each of the window's two buffers has not drawn** (`testing.md`
-- 18.856): the window draws into one while the screen shows the other, so
-- a buffer drawn now holds what it held two frames ago, and the page's
-- changes since it was last drawn are what it owes - a rectangle in the
-- page's pixels, joined from everything WebKit said; true for everything,
-- false for nothing.
--

local owed = { [1] = true, [2] = true }
local status_drawn

-- What WebKit said changed since it was last asked, owed by every buffer.
local function take_damage()
  local x, y, w, h = web.damage()

  if not x then return end
  for slot, o in pairs(owed) do
    if o == false then
      owed[slot] = { x, y, w, h }
    elseif o ~= true then
      local x1, y1 = math.max(o[1] + o[3], x + w), math.max(o[2] + o[4], y + h)
      o[1], o[2] = math.min(o[1], x), math.min(o[2], y)
      o[3], o[4] = x1 - o[1], y1 - o[2]
    end
  end
end

--------------------------------------------------------------------------
-- **The page as an inset** (`webkit.md` *Fast* 1c, agreed 17 November
-- 2026): WebKit's own two buffers, in a region the window manager is
-- handed, shown over the window where the page is - so the page is never
-- copied into the window. Whenever something JetSki draws covers the page -
-- Settings, a crash, a refusal, the lock's or the shield's panel - or
-- WebKit's store is not in a region, there is no inset and the page is
-- painted into the window as before (`owed` above).
--
local inset = { gen = nil, view = nil }        -- gen nil: no inset shown

local function page_clear()
  return J.own_hidden() and not refusal
         and J.LOCK.panel.hidden and shieldpanel.hidden and DL.panel.hidden and J.S.view.hidden
         and not J.PRINT.sheet and not J.LOCK.sheet
end

local function inset_off()
  if inset.gen then
    win:inset(nil)
    inset.gen, inset.view = nil, nil
    owed[1], owed[2] = true, true
  end
end

-- The buffer WebKit just finished shown, a new store handed over first; true
-- while the page is an inset. Everything when the window manager has not
-- been shown this store, or this tab's.
local function inset_page()
  local id = web.shown_id()
  local fresh = inset.gen == nil or inset.view ~= id
  local buffer, x, y, w, h, gen, pw, ph, ro = web.shown(fresh and -1 or inset.gen, fresh)

  if not buffer then return not fresh end

  if ro then
    local ok, why = win:inset(ro, 0, VIEW_Y, pw, ph, buffer)

    sys.release(ro)
    if not ok then
      print("jetski: the page not shown as an inset: " .. tostring(why))
      inset.gen, inset.view = nil, nil
      return false
    end
    inset.gen, inset.view = gen, id
    if tracing then
      frames.part, frames.part_px = frames.part + 1, frames.part_px + pw * ph
      frames.inset, commits.last = frames.inset + 1, sys.ticks()
    end
  else
    win:inset_show(buffer, { x = x, y = y, w = w, h = h })
    if tracing then
      frames.part, frames.part_px = frames.part + 1, frames.part_px + w * h
      frames.inset, commits.last = frames.inset + 1, sys.ticks()
    end
  end

  return true
end

--------------------------------------------------------------------------
-- One frame: the header, the page, the status line. `page_only` is a frame
-- drawn whole because its buffer owed it all, nothing outside the page
-- having changed; any other has the other buffer owe everything too.
--

local function frame(page_only)
  local pixels = win:surface()

  if not pixels then return end

  -- The page's own pixels go in first and everything else over them.
  local s = win:canvas()

  frame_mark("start")
  take_damage()

  lay_lock()
  J.S.follow()
  shield_said()
  back.disabled = not page.can_back
  forward.disabled = not page.can_forward
  reload.icon = page.loading and "close" or "reload"

  -- JetSki's own pages first and the bars over them: a line of text
  -- scrolled half out of a page is drawn whole.
  local own_page = not SET.view.hidden and SET.view or not J.HP.view.hidden and J.HP.view
                   or not J.HL.view.hidden and J.HL.view or not J.CK.view.hidden and J.CK.view
  if own_page then ui.paint_view(own_page, s, 0, VIEW_Y) end

  ui.paint_view(strip, s, 0, 0)
  ui.paint_view(header, s, 0, TABS)
  if F.state then F.paint(s) end

  -- A page on its way, along the header's rule - a sliver of it from the
  -- moment a link is followed, before WebKit has a figure to give.
  if page.loading then
    s:fill(0, HEAD - 3, math.max(math.floor(W * page.progress), W // 16), 3, theme.accent)
  end

  if own_page then
    -- Painted above.
  elseif STOP.now() then
    ui.paint_view(STOP.view, s, 0, VIEW_Y)
  elseif refusal then
    ui.paint_view(refused_page, s, 0, VIEW_Y)
  elseif not (page_clear() and inset_page()) then
    inset_off()
    frame_mark("page")
    local y, w, h = web.box()
    web.paint(pixels, 0, y, w, h)
    frame_mark("paged")
  end

  if not page_clear() then inset_off() end

  if inspecting then
    s:fill(PAGE_W, VIEW_Y, 1, VIEW_H, theme.line)
    local y, _, h, x, w = web.box()
    web.paint_inspector(pixels, x, y, w, h)
  end

  if not J.LOCK.panel.hidden then ui.paint_view(J.LOCK.panel, s, J.LOCK.panel.x, J.LOCK.panel.y) end
  if not shieldpanel.hidden then
    shieldpanel.h = shield_height()
    ui.paint_view(shieldpanel, s, shieldpanel.x, shieldpanel.y)
  end
  if not DL.panel.hidden then ui.paint_view(DL.panel, s, DL.panel.x, DL.panel.y) end
  J.S.paint(s)

  s:fill(0, H - STAT, W, STAT, theme.window)
  s:fill(0, H - STAT, W, 1, theme.line)
  status_drawn = status_text()
  s:text(10, H - STAT + (STAT - gfx.height()) // 2, status_drawn, theme.text_dim)
  if J.HL.sheet then ui.paint_view(J.HL.sheet, s, 0, 0) end
  if J.CK.sheet then ui.paint_view(J.CK.sheet, s, 0, 0) end
  if J.PRINT.sheet then ui.paint_view(J.PRINT.sheet, s, 0, 0) end
  if J.LOCK.sheet then ui.paint_view(J.LOCK.sheet, s, 0, 0) end

  win:paint_canvas(s)

  local slot = win.region and win.region.draw_into
  for other in pairs(owed) do
    if other == slot then owed[other] = false elseif not page_only then owed[other] = true end
  end
  commit_timed(win)
end

--
-- **Only the page's changes** (`testing.md` 18.856): a pass in which
-- nothing but WebKit's picture moved - nothing over the page, the status
-- line as it was drawn - draws into this buffer only what it owes of the
-- page, and commits only that, from `on_frame` itself. A page that
-- repaints a corner twenty times a second was the whole window drawn and
-- committed each time. Anything else that pass - a key, the pointer -
-- still paints the whole window after it.
--
local function page_frame()
  -- The page an inset: the buffer WebKit finished shown, and nothing drawn.
  if inset.gen then
    web.damage()
    if not inset_page() then frame() end
    return
  end

  take_damage()

  local slot = win.region and win.region.draw_into
  local o = owed[slot]

  if o == nil or o == true then return frame(true) end
  if o == false then return end

  local s = win:surface()

  if not s then return end

  local x, y = math.max(0, o[1]), math.max(0, o[2])
  local top, page_w, page_h = web.box()
  local w, h = math.min(page_w, o[1] + o[3]) - x, math.min(page_h, o[2] + o[4]) - y

  owed[slot] = false
  if w <= 0 or h <= 0 then return end

  if tracing then frames.part, frames.part_px = frames.part + 1, frames.part_px + w * h end
  frame_mark("start")
  frame_mark("page")
  web.paint(s, 0, top, page_w, page_h, x, y, w, h)
  frame_mark("paged")
  commit_timed(win, { x = x, y = top + y, w = w, h = h, pixels = true })
end

win.on_paint = function() frame() end

-- Resized by its grip: everything laid out again, and WebKit told the
-- page's new size, which it lays out and paints at. A change of the
-- desktop's scale says the same size, in other pixels.
win.on_resize = function(_, w, h)
  local rescaled = win.pct ~= web.pct

  if w == W and h == H and not rescaled then return end

  W, H = w, h
  if rescaled then
    web.pct = win.pct
    web.zoom(setting.zoom)
    print(("jetski: drawn at %d%%"):format(web.pct))
  end
  layout()
  web.sized()
  web.frame(X, Y, W, H)
  if not SET.view.hidden then SET.fill() end
  if not J.HP.view.hidden then J.HP.fill() end
  if not J.HL.view.hidden then J.HL.place() end
  if not J.CK.view.hidden then J.CK.place() end
  print(("jetski: resized to %dx%d"):format(W, H))
  frame()
end

--
-- **WebKit, a slice a pass**: longer while a page is arriving, short when
-- it is still, and what it said taken into the page's state. A pass that
-- changed what is on screen says so, and the kit paints.
--
win.poll_wait_ticks = 1

-- **And woken when WebKit has news** (`testing.md` 18.855): a picture, a
-- page's answer, anything WebKit's processes send. The window manager's
-- code for this window and its door go to the kit, which pulses them once
-- a slice; the poll is answered then, rather than when its tick runs out.
do
  local r = fs.send("/Running/wm", { type = "watch_code", window = win.handle })

  if r and r.code and r.passed then
    webkit.wake(r.passed, r.code)

    -- The pulse arrives as a `changed` event with this code, which answers
    -- the poll and is otherwise nothing to do: the pass pumps anyway.
    -- Counted, so that a suite can see the wake is what answered it.
    local code, folder_changed = r.code, win.folder_changed

    function win:folder_changed(ev)
      if ev.code == code then
        frames.woken = frames.woken + 1
        return
      end
      return folder_changed(self, ev)
    end
  else
    print("jetski: no code from the window manager; WebKit waits for the tick")
  end
end

DL = part("downloads")
-- A private window's start page (`start.lua`): on its first tab and every
-- new one.
if PRIVATE.on then PRIVATE.start = part("start") end

win.on_frame = function()
  flush_typed()
  web.pump(page.loading and 12 or 4, st)
  if tracing then commits_said() end
  J.copied(webkit.copied())
  local downloads_changed = DL.frame()
  if F.frame() then downloads_changed = true end
  if MENU.save_frame() then downloads_changed = true end
  if J.HL.frame() then downloads_changed = true end
  if J.PRINT.frame() then downloads_changed = true end
  if J.CK.frame() then
    SET.cookies_changed()
    downloads_changed = true
  end
  SET.follow()
  J.privacy.fetch_due()

  -- Settings' tab is JetSki's: its name and address, whatever the view
  -- under it says.
  if settings_tab and st.tab == settings_tab then
    st.title, st.address = "Settings", J.CK.open and J.CK.PAGE or prefs.PAGE
  end
  -- The start page's too - until its view goes somewhere by itself, Back
  -- or Reload, when the tab is that page's again.
  if st.started and (J.HP.leave(st.tab) or J.HL.leave(st.tab)) then cover() end
  if J.HP.is_tab(st.tab) then
    st.title, st.address = "Start page", J.HP.PAGE
  elseif J.HL.is_tab(st.tab) then
    st.title, st.address = "History", J.HL.PAGE
  elseif web.sources[st.tab] then
    st.title, st.address = web.sources[st.tab].title, web.sources[st.tab].address
  end

  -- Anything here that changed is more than the picture, and draws the
  -- whole window; the picture alone may draw only the page's changes.
  local changed = downloads_changed

  -- Web Inspector docked or gone, for the tab shown - by a key, its
  -- button, its own close, or another tab shown: the page narrower or
  -- whole again, and laid out for it.
  if st.inspector or web.inspecting() ~= inspecting then
    local now = web.inspecting()
    if now ~= inspecting then
      inspecting = now
      if not now then to_inspector = false web.target(false) end
      layout()
      web.sized()
      print(("jetski: Web Inspector %s, the page %d wide"):format(now and "docked" or "away", PAGE_W))
    end
    changed = true
  end

  -- A page that opened a tab, `target=_blank`: shown already, by `web.pump`.
  if st.opened ~= 0 then
    print("jetski: a page opened a tab")
    shown_changed()
    changed = true
  end
  if st.closing ~= 0 then
    close_tab(st.closing)
    changed = true
  end
  if st.tabs or st.started or st.finished or st.failed or st.crashed or st.asked then
    tabs_changed()
    changed = true
  end

  if st.started then page.loading = true end
  if st.asked then
    print("jetski: following " .. st.going)
    changed = true
  end
  if st.committed then say("") end

  if st.failed then
    say(("could not load %s: error %d"):format(page.address, st.error),
        ("Can't reach %s"):format(host_of(page.address or "")))
    changed = true
  end

  -- A page refused for its certificate, or no longer: JetSki's own page
  -- in its place, or the page again.
  local was_refused = refusal and refusal.address
  if st.refused then
    if was_refused ~= st.refused_address then
      refusal = { address = st.refused_address, code = st.certificate_error,
                  why = refusal_why(st.certificate_error, st.refused_reason) }
      say(("refused %s: %s (curl's %d, OpenSSL's %d: %s)"):format(host_of(refusal.address),
          refusal.why, st.error, st.certificate_error, st.refused_reason),
          ("Can't reach %s"):format(host_of(refusal.address)))
    end
  else
    refusal = nil
  end
  if (refusal and refusal.address) ~= was_refused then
    lock_close()
    cover()
    changed = true
  end

  -- What blocking kept out: the shield's count, the month's, kept.
  if st.tab ~= counted.tab then save_kept() end
  count_kept()
  if st.finished then save_kept() end
  page.blocked, page.cookies_blocked = st.blocked or 0, st.cookies_blocked or 0
  if page.blocked ~= shield.count or (st.unblocked or false) ~= shield.off then
    shield.count, shield.off = page.blocked, st.unblocked or false
    changed = true
  end
  if not shieldpanel.hidden and st.picture then changed = true end
  if st.cookies_counted then frame() end
  if st.hover then
    local was = page.under.link
    page.under = web.under()
    if page.under.link ~= was then changed = true end
  end

  -- How the page came, asked again whenever it may have changed.
  if st.committed or st.finished or st.started or st.failed or st.tab ~= page.came_tab then
    local was = page.came and page.came.came
    page.came, page.came_tab = web.security(), st.tab
    local now = page.came and page.came.came
    if now ~= was then
      print(("jetski: came %s%s"):format(tostring(now),
            page.came and page.came.chain > 0 and (", certificate for " .. tostring(page.came.names)
                                                   .. " by " .. tostring(page.came.issuer)) or ""))
      changed = true
    end
  end

  if STOP.frame() then changed = true end

  -- The address that became the page shown (`FAV.remember`): a load
  -- finishing at another address - a download's - was never shown. A flag
  -- set at the commit and cleared at the start was not enough: a download's
  -- start need not be said, and the page before's commit stood for it.
  if st.committed then page.committed = st.address end
  if st.icon_offered then J.icon_offered() end
  if st.icon_kept then
    J.icons.forget(web.icon_page())
    lay_tabs()
    changed = true
  end

  if st.finished then
    -- The private start page by name: its address is the whole page.
    local start = PRIVATE.start and PRIVATE.start.is(st.address)
    say(("loaded %s"):format(start and "the private start page" or st.address))
    FAV.read()
    page.finished_at = st.address
    page.untitled = (st.title or "") == ""
    FAV.remember(st.address, st.title or "")
    changed = true
  end

  if st.loading ~= page.loading or st.progress ~= page.progress or st.going ~= page.going
     or st.can_back ~= page.can_back or st.can_forward ~= page.can_forward then
    changed = true
  end

  page.loading, page.progress, page.going = st.loading, st.progress, st.going
  if st.can_back ~= page.can_back or st.can_forward ~= page.can_forward then
    print(("jetski: back %s, forward %s"):format(st.can_back and "yes" or "no",
                                                 st.can_forward and "yes" or "no"))
  end
  page.can_back, page.can_forward = st.can_back, st.can_forward

  if st.title ~= page.title then
    page.title = st.title
    tabs_changed()
    -- The strip drawn again with it: a page whose address does not change
    -- after its title - the private start page - kept its address on its tab.
    changed = true
    local named = page.title ~= "" and page.title or "JetSki"
    win:retitle(PRIVATE.on and (named .. " - Private") or named)
    print("jetski: title " .. page.title)
    -- Its title kept once: a page that finished without one is written
    -- again when one comes, and never for a title it changes after - a page
    -- whose title ticks ("(3) Inbox", a clock) would write the day all day.
    if page.finished_at == st.address and not st.finished and page.untitled and page.title ~= "" then
      page.untitled = false
      FAV.remember(st.address, page.title)
    end
  end

  -- The address as WebKit has it - after a redirect, a link, Back - unless
  -- somebody is typing one.
  if st.address ~= "" and st.address ~= page.address and not field.focused then
    page.address = st.address
    field.text = ((PRIVATE.start and PRIVATE.start.is(st.address)) or J.HP.is(st.address))
                 and "" or st.address
    changed = true
  end
  if FAV.follows() then changed = true end

  if changed then return true end
  if st.picture then
    if J.own_hidden() and not refusal and not inspecting
       and J.LOCK.panel.hidden and shieldpanel.hidden and DL.panel.hidden and J.S.view.hidden
       and not J.PRINT.sheet and not J.LOCK.sheet and status_text() == status_drawn then
      page_frame()
    else
      return true
    end
  end
  return false
end

-- The page's size changed with the find bar: WebKit told, the window drawn.
function J.relaid()
  layout()
  if not J.HP.view.hidden then J.HP.fill() end
  if not J.HL.view.hidden then J.HL.place() end
  if not J.CK.view.hidden then J.CK.place() end
  web.sized()
  frame()
end

part("find")

MENU = part("menu")
J.PRINT = part("print")
more.on_click = function() MENU.open() end

win.on_key = function(_, c)
  if J.PRINT.key(c) then return true end
  if J.LOCK.key(c) then return true end
  if J.HL.key(c) or J.CK.key(c) then return true end

  -- Control-P: Print.
  if c == 16 then J.PRINT.open() return true end

  -- Control-Y: History, as Chrome has it.
  if c == 25 then J.open_history() return true end

  -- Control-U: the page's source.
  if c == 21 then MENU.source() return true end

  -- Control-F: find on the page, as every browser has it.
  if c == 6 then F.open() return true end

  -- Control-S: Save page as.
  if c == 19 then MENU.save_page() return true end

  -- Control-D: the page a favorite, or no longer one - the star's.
  if c == 4 then FAV.toggle() return true end

  if c == 12 then
    web.focus(false)
    win:focus_on(field)
    field:set_text(nil, true)
    return true
  end

  if c == 20 then new_tab() return true end

  -- Alt with the left or right arrow: Back and Forward, as every browser
  -- on a PC has them.
  do
    local key, mods = keys.parts(c)
    if mods == keys.ALT and (key == keys.LEFT or key == keys.RIGHT) then
      if key == keys.LEFT then web.back() else web.forward() end
      return true
    end
  end

  -- Super-W or Control-W: the tab shown closed, and the window
  -- with the last one (`close_key`).
  if c == 23 or close_key(c) then close_tab(web.shown_id()) return true end

  -- Control-Shift-J: the downloads, as Safari's Option-Command-L and
  -- Chrome's Control-J show them (`downloads_key`, above).
  if downloads_key(c) then DL.toggle() return true end
  if PRIVATE.key(c) then PRIVATE.open() return true end

  -- Control or Super with a comma: Settings, as Safari and Chrome have it.
  do
    local key, mods = keys.parts(c)
    if key == 44 and mods & (keys.CTRL | keys.SUPER) ~= 0 then
      open_settings()
      return true
    end
  end

  if inspector_key(c) then toggle_inspector() return true end

  -- Control-O: an HTML file, chosen in the system's Open window.
  if c == 15 then MENU.open_file() return true end

  -- Control and plus, minus or nought: the zoom, a step of Settings' four.
  local zk = zoom_key(c)
  if zk then MENU.zoom_step(zk) return true end

  -- Super with a digit: that tab, and 9 the last, as every browser has it.
  local key, mods = keys.parts(c)
  if mods & keys.SUPER ~= 0 and key >= 49 and key <= 57 then
    local t = (key == 57) and tabs[#tabs] or tabs[key - 48]
    if t then select_tab(t.id) end
    return true
  end

  return false
end

-- **A file dropped on the window** - from Tracker, a path a line - opens
-- in the tab shown, the first of them; a web page is one page.
function win:on_drop(kind, payload)
  if kind ~= "files" then return false end
  local first = payload:match("^[^\n]+")
  if not first or not (first:lower():match("%.html?$") or first:lower():match("%.mhtm?l?$")) then
    say("only a web page opens here - an .html or .mhtml file",
        "Only .html and .mhtml files open here")
    return first ~= nil
  end
  print("jetski: dropped " .. first)
  win:focus_on(view)
  web.focus(true)
  visit(first)
  return true
end

-- What JetSki's files ask for that is made after the first of them.
J.COUNTER_HZ = COUNTER_HZ
J.downloads, J.st, J.page, J.say, J.visit, J.frame = DL, st, page, say, visit, frame
J.select_tab = select_tab
J.new_tab, J.open_settings, J.toggle_inspector, J.cover = new_tab, open_settings, toggle_inspector, cover
J.close_tab, J.lock_close, J.shield_close, J.host_of = close_tab, lock_close, shield_close, host_of

-- A tab for an address behind the one shown, as a restored tab waits: it
-- loads when it is first shown (`take_pending`). The start page's
-- *Open in a new tab*.
function J.tab_behind(address)
  local id = web.tab_new()
  if not id then return end
  pending[id] = address
  tabs_changed()
end

win:add(J.LOCK.panel)                   -- over everything, while it is open
win:add(shieldpanel)
win:add(DL.panel)
win:add(J.S.view)                    -- the suggestions, over the page
tabs_changed()
win:focus_on(view)

-- **The one door to a page from another program** (`weblink.lua`;
-- `docs/mailweb.md`, decided 15 November 2026: "a new tab of the JetSki
-- that is open"): an address written to `/Running/JetSki/open` - a link in
-- Mail, a tutorial, the cheat sheet - opens in a tab of its own here.
-- Not a private window's: a link from Mail opens in an ordinary one.
if not PRIVATE.on then win:publish("open", function() return "" end, function(address)
  address = tostring(address or "")
  if address == "" then return end
  local id = web.tab_new()
  if not id then return end
  web.tab_select(id)
  shown_changed()
  visit(address)
  print("jetski: opened for another program: " .. address)
end) end

-- The top sites made favorites, the first time JetSki opens on a /Home
-- with no Favorites folder (`startpage.lua`, `HP.seed`).
J.HP.seed()

-- Before the first page: the last window's cookies, if it was never closed.
J.CK.let_go()

do
  local start = PRIVATE.words[1]
  -- A favorite, handed by Tracker, is the page it keeps (`favorites.lua`);
  -- the old browser opened them until 17 November 2026.
  if start and start:sub(1, 1) == "/" then
    start = use("/Kosmos/Libraries/favorites.lua").address_of(start) or start
  end
  if not start and setting.opens == "tabs" and #had > 0 and not PRIVATE.on then
    -- The tab `web.open` made is the first; the rest wait to be shown.
    local ids = { web.shown_id() }
    for i = 2, #had do ids[i] = web.tab_new() end
    for i, a in ipairs(had) do
      if ids[i] then pending[ids[i]], had.bytes[ids[i]] = a, had.sessions[i] or nil end
    end
    local first = ids[had_shown] or ids[1]
    web.tab_select(first)
    take_pending(first)
    shown_changed()
    print(("jetski: opened on the tabs it had, %d"):format(#had))
  else
    visit(start or (PRIVATE.start and PRIVATE.start.address()) or HOME)
  end
end
win:run()
save_kept()
J.CK.closing()
