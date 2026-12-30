-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon deskbar
-- kosmos: name Deskbar
-- kosmos: needs screen network vpn bluetooth
-- The Deskbar: the strip across the top, and everything you reach from it.
--
--   wm                  starts this by itself
--   wm deskbar          the same, said out loud
--
-- The Kosmos menu at the left, a button per running window across the
-- middle, and what the machine is doing at the right. **One bar**: there
-- used to be this in the top-right corner and a separate `topbar` with five
-- hard-coded shortcuts, which was a menu that could not be edited sitting
-- next to a menu that could.
--
-- BeOS put its Deskbar in the corner and that is the one thing here taken
-- from Windows instead, deliberately: a corner tile is charming, and a
-- person hunting for a window wants one place that is always the same
-- shape.
--
-- **`network` is for the indicators, and it is a change of position worth
-- naming.** This used to declare `needs screen` and nothing
-- else, and the paragraph below said why - launching goes through the
-- window manager so that reaching the Deskbar is not reaching everything.
-- That is still true of *power*: Restart and Shut Down are a request this
-- sends, because `processes` stays with the window manager. What changed is
-- that the bar is where a person now manages the machine from, and a bar
-- that cannot see the volume cannot show it. Reading state is not holding
-- power, and the two are kept apart on purpose.
--
-- It does not widen what this can reach on a machine that lacks the
-- hardware: `init.lua` grants `network` only when there is a card. The
-- volume is read from `/Devices/audio` as any client reads it; this
-- declared `needs audio` for it too while that word was the sound device,
-- and since it became the audio band (`roadmap.md` 4i) there is nothing
-- here that makes sound to want it.
--
--------------------------------------------------------------------------
-- Where the two lists come from, and why neither is a list this program
-- keeps.
--
-- **What is running** is the window manager's own list of windows, not
-- `/Running`. The registry holds applications that *registered*, which means
-- the ones that used `ui.window`; a program that opens a window by talking
-- to the desktop directly has a window on screen and no registration
-- anywhere, and the first two demonstrations here do exactly that because
-- they were written before there was a kit.
--
-- What belongs in a list of what is running is what is on the screen, and
-- the desktop is the only thing that knows that. It also means an
-- application that died leaves the list by itself, because its window went
-- with it.
--
-- **What can be run** is `/Home/Deskbar`: a folder per section, holding
-- launcher files. A thing is in the menu because somebody made a launcher
-- for it, and moving, renaming or giving one arguments is moving, renaming
-- or setting an attribute on a file - Tracker's job, not this program's.
--
-- It was `/bin` filtered by an attribute, with each program's header saying
-- which section it belonged to. That made the menu read-only: `/bin` is an
-- array the build puts in the binary, so moving an item meant editing
-- source and rebuilding, and an item could carry no arguments at all. The
-- header's `kosmos: section` is now only the default a program is filed
-- under the first time the tree is made.
--
-- Launching goes through the window manager rather than happening here,
-- because starting a windowed program means handing the new process an
-- endpoint to the desktop, and this program does not hold that endpoint.
-- The same argument keeps `processes` there: the authority to end every
-- process at once lives in one place, and what this menu sends is a request
-- rather than a right.
--------------------------------------------------------------------------

local ui = use("/Kosmos/Libraries/ui.lua")
local menudata = use("/Kosmos/Libraries/deskbarmenu.lua")
local files = use("/Kosmos/Libraries/files.lua")
local packages = use("/Kosmos/Libraries/packages.lua")
local filetypes = use("/Kosmos/Libraries/filetypes.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
-- The *kit's* palette, not a copy of it.
--
-- `use` runs the chunk again and hands back a different table, and only the
-- one `ui.lua` holds is the one it mutates when the desktop changes theme.
-- An application that loaded its own kept the colours it started with while
-- every widget around it changed - which is exactly what Monitor, Processes,
-- Photo and the Terminal did.
local theme = ui.theme

local screen = gfx.screen()
local sw, sh = 1024, 768

if screen then sw, sh = screen:size() end


--------------------------------------------------------------------------
-- What can be started, and where the menu comes from.
--
-- **The Deskbar is a menu of launchers, and a thing appears in it because a
-- launcher file exists.** `/Home/Deskbar` holds a folder per section, each
-- holding launchers; a folder inside one of those is a submenu. Moving an
-- item between sections is moving the file, renaming it is renaming the
-- file, and giving it arguments - Doom at a different size - is an
-- attribute on it. All of that is Tracker's job already, and none of it is
-- this program's.
--
-- **That is BeOS's answer, and this is the second time round to it.** The
-- Be menu sorted by *directory* - /boot/apps, /boot/demos,
-- /boot/preferences - and you moved a program between menus by moving the
-- file. Kosmos collapsed that to one `/bin` with the section written into
-- each program's own header, which read as a simplification and was a
-- mistake: `/bin` is an array the build puts in the binary, so a menu built
-- from it is read-only by construction. Moving 3dcube out of Demos meant
-- editing its source and rebuilding the image, and a menu item could carry
-- no arguments at all, because a header line is a fact about the *program*
-- and arguments are a choice about a *use* of it.
--
-- **And it is two trees** (`roadmap.md` 6zd): `/Kosmos/Deskbar` is the menu
-- as it ships, laid out from each application's `kosmos: section` and
-- `kosmos: icon` by the store that serves them, and `/Home/Deskbar` holds
-- only what the person made - their launchers, their folders, Doom with
-- their own arguments. Shown merged (`deskbarmenu.lua`). It used to be one:
-- the shipped menu was copied into every home, where it went stale, went to
-- other machines with the home, and could not be told from the person's.
--
-- **No launcher, no entry.** There is deliberately no fallback that lists a
-- program with no launcher, and no ledger of programs seen before: both
-- were considered and both exist only to patch a fallback. A program built
-- later is invisible until somebody makes a launcher for it, which is the
-- rule working rather than a gap in it - `/bin` is in the namespace, so
-- Tracker can open it and a launcher can be made from there.
--------------------------------------------------------------------------

local DESKBAR = menudata.HOME

--
-- What `/Kosmos/Apps` can start, which is a different question from what
-- the menu lists and is still worth asking (`deskbarmenu.programs`).
--
-- Startup items name a *program*, and are checked against this rather than
-- against the menu: "open this at login" and "show this in the menu" are
-- two choices, and an item can reasonably be one without the other.
--
local programs = menudata.programs(fs)

--
-- And read back, once.
--
-- `deskbarmenu.lua` is the part with the decisions in it - what counts as
-- an item, what order things come in - and is tested on the build machine
-- without a boot; this is the part that draws.
--
-- **Once at startup, and again when something says so.** Reading the tree
-- is about fifty messages to the disk server - a listing per folder and a
-- `getattr` per file - and doing that on every click to catch a change
-- somebody made deliberately is paying for ever to avoid asking. The menu
-- is opened far more often than it is edited.
--
-- Asking is `menu`, which is published below and written the way anything
-- running is written to:
--
--   setprop /Running/Deskbar/menu reload
--
-- No new mechanism and no new program: `ui.window` registers this window
-- with `/Running` and answers for its properties, and `setprop` is the general
-- four-line program that writes one. The editor sends the same thing after
-- it changes a launcher, so the menu is right without anybody being told to
-- do anything.
--
local sections = {}

--
-- Three layers: the menu that ships, the applications installed in
-- `/Home/Apps` (`docs/elf.md` step 5) beside it, and the person's own on
-- top - `deskbarmenu.layers`, which the launcher pad reads too. A launcher
-- to a program that is gone is not shown: `programs` is what `/Kosmos/Apps`
-- declared at the start, and a path outside it is somebody's own and
-- trusted. `/bin/<name>.lua` is how a launcher made before 27 September
-- says the same (`ns.program` starts it from its new place).
--
local function read_sections()
  sections = use("/Kosmos/Libraries/kosmosmenu.lua").sections(programs)
end

-- Somewhere for the person's own, which a menu that only ships would never
-- make: a folder that exists once you think to make one is one nobody
-- makes, as Tracker says of `/Home/Desktop`.
if not fs.getattr(DESKBAR) then fs.send(DESKBAR, { type = "mkdir" }) end

read_sections()

--------------------------------------------------------------------------
-- The strip across the top, which is the whole of the Deskbar now.
--
-- **One bar, not two.** There was a Deskbar in the top-right corner - a
-- button and a list of what was running - and a separate top bar with five
-- shortcuts and a clock. Two pieces of always-present chrome, one of which
-- duplicated the other's job badly: the shortcuts were a fixed list of five
-- names in `topbar.lua`, which is a menu that cannot be edited, next to a
-- Deskbar whose menu could.
--
-- So: the Kosmos menu at the left, a button per running window across the
-- middle, and what the machine is doing at the right. That is the Windows
-- taskbar's arrangement rather than BeOS's corner, chosen deliberately -
-- a corner tile is charming and a person hunting for a window wants one
-- place that is always the same shape.
--
-- **32 pixels, with 24-pixel icons, and not a setting** (`theme.metrics`,
-- `roadmap.md` 5v). An icon large enough to recognise is what makes a row
-- of buttons scannable rather than a row of words. It was 36 with the
-- icons at 32, because 32 was the only size the image carried and nothing
-- scaled one; then 36, 44 or 52, chosen in Appearance. Diego, 22 September,
-- on the ThinkPad: "Taskbar size should not be changeable let's make it
-- fixed at 32". A 32-pixel icon in a 32-pixel bar touches both edges, so
-- the icons are 24, averaged down from the 64-pixel ones (`gc:icon`),
-- with four pixels above and below.
--
-- Drawn as one view rather than as widgets, which is `topbar.lua`'s
-- decision and its reasoning holds: a button is a bevel, a label and a
-- focus ring, and none of those belong on a bar. What this wants is
-- something you can click, which is a fill and a picture.
--------------------------------------------------------------------------


--------------------------------------------------------------------------
-- What the machine is doing, and what the bar last heard of it.
--
-- `indicators.lua` asks - the sound, the network, the battery, the ports,
-- the processor and memory, the clock and the notifications' newest - on
-- the bar's own second, and a repaint draws what was heard. It was here,
-- and went into a library when Pewter's menu bar wanted the same
-- (`docs/pewter.md` P3), which is where it stays.
--------------------------------------------------------------------------

local indicators = use("/Kosmos/Libraries/indicators.lua").new("deskbar")
local heard = indicators.heard
local listen, news, open_history = indicators.listen, indicators.news, indicators.open_history

--
-- **Wi-Fi's arcs** (`docs/wifi.html`, *In the Deskbar*; `docs/wifi.md`
-- W9a): while the station has a radio, the network's picture is the arcs
-- filled to the joined network's signal - `heard.network` "wifi-3" to
-- "wifi-0" - dashed while it joins ("wifi-joining"), and struck through
-- with nothing joined and no cable ("wifi-off"). A cable carrying with
-- nothing joined stays the port. Asked on the bar's own second with the
-- rest, after them, and never from the draw; a machine whose station says
-- it has no radio keeps the picture `indicators.lua` chose.
--
local have_wifi, wifi = pcall(use, "/Kosmos/Libraries/wifi.lua")
local wifiarcs = use("/Kosmos/Libraries/wifiarcs.lua")
local listen_rest = listen

-- An open network may have a sign-in page, as a cafe's does. `signin` looks
-- for one, once each time such a network is joined.
local function look_for_signin(s)
  local ssid = s.state == "connected" and s.joined and s.joined.security == "open"
               and s.joined.ssid or nil

  if ssid and ssid ~= heard.open_wifi then
    fs.send("/Running/wm", { type = "launch", program = "signin", wait = false })
  end

  heard.open_wifi = ssid
end

listen = function()
  listen_rest()

  if not have_wifi then return end

  local ok, s = pcall(wifi.state)

  heard.wifi = nil

  if not ok or type(s) ~= "table" or s.radio == "none" then return end

  look_for_signin(s)

  local word = "wifi-off"

  if s.state == "connected" and s.joined then
    word = "wifi-" .. wifi.bars(s.joined.rssi)
  elseif wifi.JOINING[s.state] and s.joined then
    word = "wifi-joining"
  end

  -- With a cable carrying, the port stays and the arcs go beside it.
  if heard.network == "wired" then
    heard.wifi = word
  else
    heard.network = word
  end
end

-- The network's picture at `x, y`: the arcs drawn for Wi-Fi, the line
-- icon for the port and for offline.
local function draw_network(g, x, y, net, ink, size)
  if net:sub(1, 5) ~= "wifi-" then
    g:line_icon(x, y, net, ink, size)
    return
  end

  if net == "wifi-joining" then
    wifiarcs.draw(g, x, y, size, 3, 0xfff2c46d, nil, "joining")
  elseif net == "wifi-off" then
    wifiarcs.draw(g, x, y, size, 0, ink, nil, "off")
  else
    wifiarcs.draw(g, x, y, size, tonumber(net:sub(6)) or 0, ink,
                  (ink & 0x00ffffff) | 0x58000000)
  end
end

-- A click on the arcs lists the networks around, under them (question
-- 4): quick settings' Wi-Fi list, a program of its own, so a slow station
-- holds its panel and not this bar. The port still opens quick settings.
-- `from`, the one bar's tray's anchor in words (`dock.from_words`), opens
-- the list from the bar's edge.
local function network_click(net, from)
  if net and net:sub(1, 5) == "wifi-" then
    return function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/quick.lua",
                               args = from and ("wifi " .. from) or "wifi" })
      print("deskbar: the Wi-Fi list asked for")
    end
  end
end


local H = theme.metrics.deskbar
local ICON = 24

-- The indicators' line glyphs (`docs/statusicons.html`): 19 of the sizes
-- `tools/lineicons.py` renders, in the 32-pixel bar.
local LINE = 19

--
-- **Who is reaching this machine** (`roadmap.md`, the status icons; Diego,
-- 8 October: "when vnc is sharing the screen on kosmos, can we add a screen
-- sharing status symbol near the notifications bell? so we can tell is
-- actively sharing the screen with a vnc client"). The screen while VNC
-- runs and a terminal while Telnet does: dim with nobody connected, the
-- accent while somebody is, and not there at all while the server is not
-- running. Beside the bell on the dock's strip and beside the network on
-- the bar - both layouts, one drawing. A press on either opens Servers.
--
-- Said in the log when it changes, for a harness, as the network is - by
-- whichever bar draws them, `self` remembering what it last said.
local function say_reach(self)
  local now = ("%s %s"):format(tostring(heard.vnc), tostring(heard.telnet))

  if self.reach_said ~= now then
    self.reach_said = now
    print(("deskbar: the screen %s, the command line %s"):format(
      heard.vnc == nil and "not shared" or heard.vnc == 0 and "shared with nobody yet"
        or ("shared with %d viewer%s"):format(heard.vnc, heard.vnc == 1 and "" or "s"),
      heard.telnet == nil and "not served" or heard.telnet == 0 and "with nobody yet"
        or ("with %d session%s"):format(heard.telnet, heard.telnet == 1 and "" or "s")))
  end
end

-- Drawn leftwards from `x`, `gap` before each; the new `x`.
local function draw_reach(self, g, x, ly, gap, ink)
  self.vnc_x, self.telnet_x = nil, nil

  local function one(count, icon)
    if not count then return nil end

    x = x - gap - LINE
    g:line_icon(x, ly, icon, count > 0 and theme.accent or ((ink & 0x00ffffff) | 0x80000000), LINE)
    return x
  end

  self.vnc_x = one(heard.vnc, "screenshare")
  self.telnet_x = one(heard.telnet, "terminal")
  say_reach(self)

  return x
end

-- Whether a press at `x` is on one of them: Servers opened.
-- The sharing indicators under `x`: their key and what a click on them
-- does - Servers, where the sharing is - or nil.
local function open_servers()
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/servers.lua" })
end

local function reach_at(self, x)
  local function on(at_) return at_ and x >= at_ - 6 and x < at_ + LINE + 6 end

  if on(self.vnc_x) or on(self.telnet_x) then return "reach", open_servers end

  return nil
end
local W = sw

--
-- **Where the bar is** (`roadmap.md`, a dock at the bottom; Diego, 3
-- October: "an appearance setting to place the taskbar on the bottom
-- center"): across the top, as it has been, or a dock at the foot of the
-- screen with a strip across the top for the time and the indicators -
-- Appearance's `bar`, the dock the whole width unless `dock` says
-- floating. `--bar dock` or `--bar top` says so for one start, as a test asks.
--
local prefs = use("/Kosmos/Libraries/prefs.lua")
local appearance = prefs.read("appearance")

-- **Which device plays, as it was chosen** (`docs/usbaudio.md` U4): the
-- audio server starts knowing no choice and has no namespace to keep one
-- in, so the one Mixer kept is sent again here, once, by the one program
-- every session has. With none kept, a speaker plugged in plays.
pcall(function() use("/Kosmos/Libraries/audio.lua").restore() end)

local asked_bar = tostring(args or ""):match("%-%-bar%s+(%a+)")

-- **And the machine's own default**, from its command line -
-- `opt/kosmos/bar=top`, which the test harness gives every guest, its suites
-- having been written against the bar at the top, the default until 12
-- October. Beneath what Appearance saved: a choice a person made wins.
local boot_bar = sys.boot and sys.boot("opt/kosmos/bar") or nil

if boot_bar == "" then boot_bar = nil end
local asked_dock = tostring(args or ""):match("%-%-dock%s+(%a+)")
local asked_size = tostring(args or ""):match("%-%-size%s+(%a+)")
local DOCK_SIZE = asked_size or appearance.dock_size or "medium"
-- **At the bottom and floating unless said** (Diego, 12 October 2026: "by
-- default the bottom bar should be in the bottom setting"; and floating
-- since 29 November: "bottom centred bar and floating dock"), as
-- `settings.lua` declares them.
local BAR_IS = asked_bar or appearance.bar or boot_bar or "dock"

--
-- **Or the one bar** (Diego, 6 December 2026: "if i wanted just 1 dock and
-- no status bar, how would that look if we integrate all docks icons and
-- launchers with status bar icons and dattime like windows does?", and
-- then "all as recommended, and build the one bar too"; the last section of
-- `docs/dockposition.html`): Appearance's Bar at `one`. The dock the whole
-- length of its edge with the strip's tray at its far end - the
-- indicators, and the time over the date - and no strip at the top. It is
-- the dock's code, with its own size (`dock.ONE`), always the whole length
-- and never magnified; `KEPT_FLOATING` is the dock's own Style, kept for
-- when the bar is a dock again, as the top bar keeps it.
--
local ONEBAR = BAR_IS == "one"
local DOCKED = BAR_IS == "dock" or ONEBAR
local KEPT_FLOATING = (asked_dock or appearance.dock or "floating") == "floating"
local FLOATING = KEPT_FLOATING and not ONEBAR

-- The words a Deskbar started again is given for where the bar is and the
-- dock's Style: what this one has, whatever it draws.
local function bar_word() return ONEBAR and "one" or DOCKED and "dock" or "top" end
local function style_word() return KEPT_FLOATING and "floating" or "whole" end

--
-- **Which edge, and how it lines up** (Diego, 6 December 2026: "like
-- macos, we could have the dock position on to the side of the screen?",
-- and the whole width "alighed to the left of the screen like windows
-- does"; `docs/dockposition.html`). Appearance's `dock_edge` - bottom, left
-- or right - and `dock_align`, centre or start, which only a dock the whole
-- length hears (`dock.offset`). `--edge` and `--align` say so for one
-- start, as the others do. On a side the dock stands upright: what runs
-- along a bottom dock's width runs down its height.
--
local asked_edge = tostring(args or ""):match("%-%-edge%s+(%a+)")
local asked_align = tostring(args or ""):match("%-%-align%s+(%a+)")
local docklib = use("/Kosmos/Libraries/dock.lua")
local EDGE = docklib.edge(asked_edge or appearance.dock_edge)
local ALIGN = docklib.align(asked_align or appearance.dock_align)
local UPRIGHT = EDGE ~= "bottom"

-- The Kosmos button a square cell, the rocket and no word: upright, and in
-- the one bar along the foot too, as the drawing has it.
local SQUARE = UPRIGHT or ONEBAR

--
-- **How much of what is behind shows through the dock**: Appearance's
-- Transparency (`docs/astra.md` A4), carried in the palette as
-- `theme.transparency` - off, tinted, wallpaper glass or glass - with the
-- glass worked out by the window manager. It replaced, on 5 December
-- 2026, the dock's own slider (Diego, 4 October: "a slider from 100% to
-- 0% for the dock bar", 25% unless said) and its glass switch (1
-- December), as A4 agreed: `tinted` is the slider's 25. Only the pill,
-- its fill and its edge, is drawn at it; what is on the pill is drawn at
-- its own.
--
local TINTED = 25

-- **How much the icon under the pointer grows** (Diego, 8 November: "a
-- setting in preferences that allow to magnify between off and large (a
-- slider)"): Appearance's `dock_magnify`, a percentage - 0 none, 100 twice
-- its size; half unless said.
local DOCK_MAGNIFY = 50

local function magnify_of(v)
  v = math.floor(tonumber(v) or DOCK_MAGNIFY)

  return math.max(0, math.min(100, v))
end

local magnify = ONEBAR and 0 or magnify_of(appearance.dock_magnify)
local dock = ONEBAR and docklib.one_bar() or DOCKED and docklib.sized(DOCK_SIZE) or nil
local topstrip = nil              -- the dock's strip across the top
local kosmos_at = nil             -- where the dock drew its Kosmos button, in it
local dock_menu                   -- a menu opened from the dock (below)

--
-- **The launcher**, `launchpad`, which the dock's Kosmos button opens as a
-- grid above it (`roadmap.md`, a dock at the bottom, step 4). Open while
-- the window manager lists it; asked for at the press, so the button lights
-- then rather than when the grid arrives (`ui.md`, instant feedback).
--
local launcher_open = false
local dock_open_launcher = nil    -- the dock's Kosmos button, pressed (with the dock)
local launcher_handle = nil       -- its window, while it is open
local launcher_asked = nil        -- the counter when the button was pressed

local function is_launcher(program)
  local p = tostring(program or "")

  return p == "launchpad" or p:match("/launchpad%.lua$") ~= nil
end

if DOCKED then H = dock.H end

-- The one bar down a side is as wide as the drawing's column.
if ONEBAR and UPRIGHT then H = dock.SIDE end

local win, err

if ONEBAR then
  --
  -- **The one bar**: the whole length of its edge and nothing at the top -
  -- the whole width along the foot, or the whole height down a side, where
  -- the window manager hangs it from the top of the screen once no strip
  -- is there (`docks.place_side`).
  --
  win, err = ui.window{ title = "Deskbar", w = UPRIGHT and H or W, h = UPRIGHT and select(2, ui.screen()) or H,
                        strip = EDGE, blend = true }

  print(("deskbar: one bar, %s%s"):format(
        UPRIGHT and ("upright on the " .. EDGE .. " edge") or "along the foot",
        ALIGN == "start" and ", from its start" or ", centred"))
elseif DOCKED and UPRIGHT then
  --
  -- **Upright, down a side**: as tall as what is in it once that is known,
  -- or the whole height under the strip - which opens first here, so the
  -- window manager has the strip's room before it places the dock below it.
  --
  topstrip = ui.window{ title = "Deskbar strip", w = W, h = dock.STRIP_H,
                        strip = "top", blend = true }
  win, err = ui.window{ title = "Deskbar", w = H, h = FLOATING and 400 or (select(2, ui.screen()) - dock.STRIP_H),
                        strip = EDGE, floating = FLOATING or nil, blend = true }

  if not win and topstrip then topstrip:close() end

  print(("deskbar: a dock, %s, on the %s edge"):format(
        FLOATING and "floating" or "the whole height", EDGE))
elseif DOCKED then
  -- The dock: as wide as what is in it once that is known (`dock_frame`),
  -- or the whole width; blended, so its corners and the gap round it are
  -- the screen.
  win, err = ui.window{ title = "Deskbar", w = FLOATING and 400 or W, h = H,
                        strip = "bottom", floating = FLOATING or nil, blend = true }

  if win then
    topstrip = ui.window{ title = "Deskbar strip", w = W, h = dock.STRIP_H,
                          strip = "top", blend = true }
  end

  print(("deskbar: a dock, %s%s"):format(FLOATING and "floating" or "the whole width",
        (not FLOATING and ALIGN == "start") and ", from the left" or ""))
else
  win, err = ui.window{ title = "Deskbar", w = W, h = H, strip = "top" }
end

if not win then
  print("deskbar: " .. tostring(err))
  return
end

--
-- `setprop /Running/Deskbar/menu reload` - the menu, read again.
--
-- Reading it costs about fifty messages to the disk server, so it happens
-- when somebody says the tree changed rather than on every click. Anything
-- that edits a launcher sends this afterwards; a person who moved one in
-- Tracker uses Reload Menus on the Kosmos button, and reading it back says
-- how many items are there now, which is how you tell a menu that did not
-- notice from a launcher that was not made. `Deskbar` with the capital is
-- the window's title, which is the name `ui.window` registers it under.
--
--
-- **And what is in it**: each section's rows by name, a folder with a
-- slash after it and the person's own with a star (`roadmap.md` 6zd) - an
-- item of theirs in `/Home/Deskbar` rather than the menu as it ships. Which
-- is how a menu that did not merge would be told from one that did.
--
win:publish("menu",
  function()
    local n, said = 0, {}

    for _, section in ipairs(sections) do
      local rows = {}

      n = n + #section.items

      for _, item in ipairs(section.items) do
        rows[#rows + 1] = item.name .. (item.folder and "/" or "")
          .. ((tostring(item.path or ""):sub(1, #DESKBAR + 1) == DESKBAR .. "/")
              and "*" or "")
      end

      said[#said + 1] = section.name .. ": " .. table.concat(rows, ", ")
    end

    return ("%d sections, %d items; %s"):format(#sections, n,
                                                table.concat(said, "; "))
  end,
  function()
    read_sections()
    win.dirty = true
  end)

--
-- **Another place for the bar**, told by Preferences as the setting changes
-- (`roadmap.md`, a dock at the bottom): a Deskbar started again with the
-- new words, and this one closed once the window manager has said yes - as
-- Groove starts itself again at another size. The words go on its command
-- line rather than through the file, because Preferences applies a setting
-- before it writes it.
--
--
-- **Asked for, then done from the loop**: the setter only notes the words,
-- so the write that asked is answered by a Deskbar still there to answer
-- it - closing from inside the setter left `setprop` holding an error from
-- a process that had gone. The login items are not opened again: the
-- window manager opens them, once (`docs/pewter.md` P1).
--
local leaving = nil         -- { bar, dock, size, edge } once a new place has been asked for

local function again(bar_is, dock_is, size_is, edge_is)
  size_is = size_is or DOCK_SIZE
  edge_is = edge_is or EDGE

  -- The name first: a new Deskbar that opened before this one had closed
  -- would be "Deskbar2", and Preferences would not find it.
  win:give_name()

  -- The alignment goes with it as it is now: it is heard live (`align`,
  -- below), and a Deskbar started again must not forget a change it heard.
  local reply = fs.send("/Running/wm", { type = "launch", program = "deskbar",
                                         args = ("--bar %s --dock %s --size %s --edge %s --align %s")
                                                :format(bar_is, dock_is, size_is, edge_is, ALIGN) })

  if reply and reply.ok then
    print(("deskbar: again, the bar %s and the dock %s"):format(bar_is, dock_is)
          .. (size_is ~= DOCK_SIZE and (", " .. size_is) or "")
          .. (edge_is ~= EDGE and (", on the " .. edge_is .. " edge") or ""))
    if topstrip then topstrip:close() end
    win:close()
  else
    print("deskbar: could not start again: " .. tostring(reply and reply.error))
    win:take_name("Deskbar")
  end
end

-- The place it already has asks for nothing: Preferences applying the
-- setting it shows is not a reason for the bar to blink. Nor does the
-- dock's width while the bar is at the top - it is kept for when it moves.
--
-- The one bar keeps the dock's Style the same way: it is always the whole
-- length, and the Style is for when the bar is a dock again.
--
local function move_to(bar_is, dock_is)
  if (bar_is == "top" and not DOCKED) or (bar_is == "one" and ONEBAR) then
    KEPT_FLOATING = dock_is ~= "whole"
    if not DOCKED then FLOATING = KEPT_FLOATING end
    return
  end

  if bar_is == "dock" and DOCKED and not ONEBAR and (dock_is ~= "whole") == FLOATING then return end

  leaving = { bar_is, dock_is, nil, EDGE }
end

win:publish("bar",
  function() return bar_word() end,
  function(v)
    v = tostring(v)
    move_to((v == "dock" or v == "one") and v or "top", style_word())
  end)

win:publish("dock",
  function() return style_word() end,
  function(v)
    move_to(bar_word(), tostring(v) == "whole" and "whole" or "floating")
  end)

-- The dock's size (Appearance's `dock_size`): started again at it, as for
-- where the bar is - its height is the window's, which the window manager
-- makes room for. The size it has already asks for nothing.
win:publish("size",
  function() return DOCK_SIZE end,
  function(v)
    v = tostring(v)

    if not use("/Kosmos/Libraries/dock.lua").SIZES[v] or v == DOCK_SIZE then return end

    -- At the top it is kept for when the bar is a dock, as the dock's
    -- width is: a bar that is not a dock has nothing to resize - and nor
    -- has the one bar, whose size is its own (`dock.ONE`).
    if not DOCKED or ONEBAR then
      DOCK_SIZE = v
      return
    end

    leaving = { "dock", style_word(), v, EDGE }
  end)

--
-- **The dock's edge** (Appearance's `dock_edge`): started again there, as
-- for its size - a dock on a side is another kind of strip to the window
-- manager, which makes room for it at that side. Kept for later while the
-- bar is at the top, and the edge it has already asks for nothing.
--
win:publish("edge",
  function() return EDGE end,
  function(v)
    v = tostring(v)

    if not docklib.EDGES[v] or v == EDGE then return end

    if not DOCKED then
      EDGE = v
      UPRIGHT = EDGE ~= "bottom"
      return
    end

    leaving = { bar_word(), style_word(), DOCK_SIZE, v }
  end)

--
-- **And how it lines up** (Appearance's `dock_align`): heard at once, and
-- drawn on the next pass - the cells move, the window does not. A floating
-- dock is as long as its cells and is centred whichever it is.
--
win:publish("align",
  function() return ALIGN end,
  function(v)
    v = tostring(v)

    if not docklib.ALIGNS[v] or v == ALIGN then return end

    ALIGN = v
    print(("deskbar: the dock lined up %s"):format(ALIGN == "start" and "from its start" or "in the middle"))
    win.dirty = true
  end)

-- And its magnification, as Appearance's slider moves.
-- The one bar's icons do not grow, as a taskbar's do not: the slider is
-- kept for the dock (`settings.lua`), and heard here as nothing.
win:publish("magnify",
  function() return tostring(magnify) end,
  function(v)
    if ONEBAR then return end

    magnify = magnify_of(v)
    print(("deskbar: the dock magnifies %d%%"):format(magnify))
  end)

--------------------------------------------------------------------------
-- What is running, told by the window manager when it changes.
--
-- The window manager's list of windows, not `/Running`: the registry holds
-- applications that *registered*, and a program that opens a window by
-- talking to the desktop directly has a window on screen and no
-- registration anywhere. What belongs on a taskbar is what is on the
-- screen, and the desktop is the only thing that knows that.
--
-- **Told, not asked on a clock.** This asked on its tick, which is once a
-- second, so a focus that moved anywhere but here - a click on a window,
-- Alt+Tab, a window opening - reached the bar up to a second late:
-- 290 to 1029 ms measured under QEMU, about 600 on average, and "like half
-- a second" on the ThinkPad. Every request for the list now says `watch`,
-- and the window manager posts a `windows` event whenever its answer would
-- be different (`tell_watchers` in `wm.lua`). The event says only that; the
-- list is asked for again, so the reply stays the one place it is written.
--
-- Sorted by handle, which is the order the windows opened in and never
-- changes. The reply comes back in *stacking* order, and stacking order
-- moves every time anything is raised - including by the click about to
-- land on this bar. `procs` learned the same thing the same way: "you aim
-- at one and end another".
--------------------------------------------------------------------------

local running = {}          -- { handle, title, icon, focused, hidden }

--
-- **The update at login** (`docs/updating.md`), as the window manager
-- hands it on in `windows`: by program, what each application's icon
-- wears - a fraction, `waiting` or `stale` - and the words a row says
-- beside it; and how far the whole update has come. `update_banner` is
-- whether a banner is showing it, asked once a second while it runs: when
-- none is - Do Not Disturb, or its cross pressed - the strip carries a
-- ring with the percentage.
--
local updating, updating_key = {}, ""
local update_progress, update_banner = nil, false

--
-- **What the one bar's tray has open** (`docs/dockposition.html`): quick
-- settings over its indicators, the notifications over its clock - each
-- lit while the window manager lists its window, and from the press that
-- asked for it (`lit`, `lit_at`, the counter then), so the tray answers at
-- the click rather than when the panel arrives (`ui.md`, instant feedback).
--
local tray_open = { quick = false, clock = false, lit = nil, lit_at = 0 }

--
-- **And what is starting** (`docs/launching.html`; Diego: "I like to try the
-- app breathing launcher indicator"). The window manager lists a program
-- from the request until its first window (`starting` in `wm.lua`), and the
-- bar gives it a button at the end of the row, its picture breathing and
-- its name dimmed, until the window's own button takes its place - so a
-- program that is slow to start is plainly on its way, and a second click
-- has nothing to ask for. A failure is said on the button for the three
-- seconds the window manager keeps it. Entries have `starting` set and no
-- `handle`; a click on one does nothing.
--
local BREATH = 1.2                          -- seconds, in and out
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local tick_hz = (sys.info() or {}).tick_hz or 100

-- The name a starting program is shown by: an installed application's
-- folder - `/Home/Apps/Doom/doom.lua` is Doom - or its file's name.
local function title_of(program)
  local folder = tostring(program):match("/Apps/([^/]+)/[^/]+%.lua$")

  if folder then return folder end

  local name = tostring(program):match("([^/]+)%.lua$") or tostring(program)

  return name:sub(1, 1):upper() .. name:sub(2)
end

local function any_starting()
  for _, w_ in ipairs(running) do
    if w_.starting and not w_.failed then return true end
  end

  return false
end

-- How much of a starting program's picture shows now: 35 to 100 per cent,
-- a breath every `BREATH` seconds, the mockup's.
local function breath()
  local t = (sys.ticks() / counter_hz) % BREATH / BREATH

  return math.floor(255 * (0.35 + 0.65 * (0.5 + 0.5 * math.cos(2 * math.pi * t))))
end

-- Woken twelve times a second while something breathes, and not otherwise:
-- a bar that animates for nothing is a bar that keeps the machine awake.
local lens_live = false      -- the dock's icons magnified (`lens`): passes at 60 a second
local dock_drew_icons = true  -- the dock's last paint drew its icons, not the lens

local function pace_breathing()
  win.poll_wait_ticks = lens_live and math.max(1, tick_hz // 60)
                        or any_starting() and math.max(1, tick_hz // 12) or nil
end

--
-- **Pressed in means the window you are in, and a minimised window is not
-- one.** The window manager's `focused` is the top of its stack, and a
-- window put away by its own minimise box stays at the top - so the bar drew
-- a minimised window as the selected one. The click already knew better:
-- a second click minimises only a window that is focused *and* showing.
-- One predicate for both, so the picture and the gesture cannot disagree.
--
local function selected(w_)
  return w_.focused and not w_.hidden
end

--
-- What picture a window gets, by what was started to make it.
--
-- The window manager reports the *program* - a path - and `/bin` reports
-- what each program's header declares. Asked once per program and
-- remembered, because a header cannot change while the machine is running
-- and asking on every pass would be a message per window per half second
-- for an answer that never moves.
--
local icon_of = {}

local function picture(program)
  if not program then return "app" end

  if icon_of[program] == nil then
    local attrs = fs.getattr(program)

    -- Not here yet, and being brought: its package's picture (P6). Kept
    -- only once the program is there, whose own may differ.
    if not attrs then
      local p = packages.for_program(program)

      if p and p.icon ~= "" then return p.icon end
    end

    -- A program the image serves has its header read for it (`binfs`);
    -- one on a disk - JetSki, Doom - is a plain file there, so its header
    -- is read here, as the menu reads it (`filetypes.declared`). Without
    -- that a running JetSki drew as "app" in the dock and as itself in the
    -- menu (Diego, 1 December 2026).
    local icon = attrs and attrs.icon

    if attrs and (icon == nil or icon == "") then
      icon = filetypes.declared(fs.read(program), "icon")
    end

    icon_of[program] = (icon ~= nil and icon ~= "") and icon or "app"
    print(("deskbar: %s draws as %s"):format(program, icon_of[program]))
  end

  return icon_of[program]
end

--
-- **What is playing** (`docs/player.md` P9): previous, pause and next, and
-- the song's words, for the window that said it plays something
-- (`window:now_playing`). A button goes to that window as a media key does,
-- and the words bring it to the front.
--
local tune = { STEP = 26, WORDS = 220, glyph = use("/Kosmos/Libraries/miniplayer.lua").glyph }

-- The window whose music it is: one that plays before one that is paused.
function tune.choose(rows)
  local pick

  for _, w_ in ipairs(rows) do
    if w_.playing and (not pick or (pick.paused and not w_.paused)) then pick = w_ end
  end

  local now = pick and { handle = pick.handle, words = pick.playing, paused = pick.paused } or nil
  local was = tune.now
  local changed = (now and now.handle) ~= (was and was.handle) or (now and now.words) ~= (was and was.words)
                  or (now and now.paused) ~= (was and was.paused)

  if changed then tune.now = now end
  return changed
end

-- How wide it is, and nought when nothing plays.
function tune.width()
  if not tune.now then return 0 end

  tune.shown = ui.fitted(tune.now.words, tune.WORDS)
  return 3 * tune.STEP + 4 + gfx.measure(tune.shown)
end

-- Drawn from `x`, in a line whose middle is `mid`; `words` writes the text.
function tune.draw(g, x, mid, ink, words)
  for i, name in ipairs({ "prev", tune.now.paused and "play" or "pause", "next" }) do
    tune.glyph(g, name, x + (i - 1) * tune.STEP + 9, mid, 13, ink)
  end

  words(g, x + 3 * tune.STEP + 4, mid - gfx.font.h // 2, tune.shown, ink)

  local said = ("%s, %s at %d"):format(tune.now.words, tune.now.paused and "paused" or "playing", x)

  if tune.said ~= said then
    tune.said = said
    print("deskbar: " .. said)
  end
end

-- What a click `dx` in from its left does: a key and the function.
function tune.target(dx)
  local at = tune.now

  if not at then return nil end

  local n = dx // tune.STEP

  if n > 2 then
    return "tune:words", function() fs.send("/Running/wm", { type = "raise", window = at.handle }) end
  end

  return "tune:" .. n, function()
    -- The picture changes on the click; the window's own word follows.
    if n == 1 then at.paused = not at.paused or nil end

    fs.send("/Running/wm", { type = "media", window = at.handle,
                             action = ({ [0] = "previous", "play", "next" })[n] })
  end
end

--
-- The list, asked for again, and whether anything the bar draws from it
-- changed - which is what a caller hands back to the kit, so an answer that
-- moved nothing repaints nothing.
--
-- `watch` on every request rather than on the first, because it costs a
-- field and the line that asks then says what it is asking for.
--
local function refresh()
  local reply = use("/Kosmos/Libraries/wmproto.lua").windows(win.handle)
  local list = {}

  --
  -- Chrome is not something that is running. The desktop and this bar are
  -- windows, because everything here is, but neither is an application you
  -- started or one you can switch to. The window manager marks them.
  --
  --
  -- **Nor is the launcher**: a panel that comes and goes, which lights the
  -- Kosmos button while it is open rather than taking a place of its own.
  --
  local launcher = false
  local quick_up, history_up = false, false

  heard.bluetooth_open = false
  launcher_handle = nil

  for _, w_ in ipairs(reply and reply.windows or {}) do
    if w_.title == "Quick Settings" then quick_up = true end
    if w_.title == "Notification history" then history_up = true end
    if w_.title == "Bluetooth" then heard.bluetooth_open = true end

    if is_launcher(w_.program) then
      launcher = true
      launcher_handle = w_.handle
    elseif not w_.chrome then
      list[#list + 1] = w_
    end
  end

  table.sort(list, function(a, b) return a.handle < b.handle end)

  local rows = {}

  for i, w_ in ipairs(list) do
    rows[i] = { handle = w_.handle, title = w_.title,
                icon = picture(w_.program), program = w_.program,
                focused = w_.focused, hidden = w_.hidden, badge = w_.badge }
  end

  -- How each application stands in the update at login.
  local up, key = {}, {}

  for _, r in ipairs(reply and reply.updating or {}) do
    up[r.program] = { mark = r.mark, words = r.words }
    key[#key + 1] = r.program .. "=" .. (type(r.mark) == "number" and math.floor(r.mark * 100)
                                         or tostring(r.mark))
  end

  local progress = reply and reply.update_progress or nil

  key = table.concat(key, ",") .. ";" .. tostring(progress and math.floor(progress * 100))

  local update_changed = (key ~= updating_key)

  if update_changed then
    if (progress ~= nil) ~= (update_progress ~= nil) then
      print(("deskbar: the update at login %s"):format(progress and "under way" or "over"))
    end

    updating, updating_key, update_progress = up, key, progress
    if not progress then update_banner = false end
  end

  -- What is starting, after what is running: where its window's button
  -- will be when it opens, so nothing jumps.
  for _, s in ipairs(reply and reply.starting or {}) do
    if is_launcher(s.program) then
      launcher = true
      goto next_starting
    end

    rows[#rows + 1] = { starting = true, program = s.program,
                        title = title_of(s.program), icon = picture(s.program),
                        failed = s.failed,
                        -- Brought from the package server before it starts,
                        -- this far (`docs/packages.md` P6).
                        installing = s.installing }

    if s.failed then
      print(("deskbar: %s did not start: %s"):format(title_of(s.program),
            tostring(s.failed)))
    end

    ::next_starting::
  end

  local changed = (#rows ~= #running) or update_changed

  if tune.choose(list) then changed = true end

  if quick_up ~= tray_open.quick or history_up ~= tray_open.clock then
    tray_open.quick, tray_open.clock = quick_up, history_up
    changed = true
  end

  if launcher ~= launcher_open then
    launcher_open = launcher
    changed = true

    if launcher then launcher_asked = nil end
  end

  for i, row in ipairs(rows) do
    local was = running[i]

    if not was or was.handle ~= row.handle or was.title ~= row.title
       or was.focused ~= row.focused or was.hidden ~= row.hidden
       or was.program ~= row.program or was.failed ~= row.failed
       or was.installing ~= row.installing then
      changed = true

      if row.starting and not row.failed then
        print(("deskbar: %s is starting"):format(row.title))
      end
    end

    running[i] = row
  end

  for i = #running, #rows + 1, -1 do running[i] = nil end

  pace_breathing()

  return changed
end

--
-- **The clock and the meters, which is all the tick is for now.**
--
-- Having a `tick` is what puts a window on the kit's once-a-second repaint
-- (`window:add` in `ui.lua`), and that repaint is what moves the clock, the
-- processor and memory meters, and the Kosmos end after its menu closes.
-- The tick used to ask for the list of windows too, and that is what made
-- the bar a second late.
--
-- **It is where the bar listens** (`heard`, above): the indicators' servers
-- are asked here, once a second, and never from the draw. It was empty, and
-- the whole bar is still repainted every second whether or not the minute
-- or a meter moved.
--
local function open_bluetooth()
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/bluetooth.lua" })
  print("deskbar: Bluetooth asked for")
end

local clockwork = ui.view{ x = 0, y = 0, w = 0, h = 0 }

--
-- A keyboard being added somewhere other than the Bluetooth window, by a
-- script or `bt pair`, asks for digits: the window is opened to show them.
--
local function show_passkey()
  local b = heard.bluetooth
  local asks = b and b.pairing == "passkey" and b.pair_address or nil

  if asks and asks ~= heard.passkey_for and not heard.bluetooth_open then
    print("deskbar: digits to type on " .. asks)
    open_bluetooth()
  end

  heard.passkey_for = asks
end

function clockwork:tick()
  listen()
  show_passkey()
  pace_breathing()

  -- Whether a banner shows the update: when none does, the strip's ring.
  if update_progress then
    local shown = fs.read("/Running/Notifications/progress") == "1"

    if shown ~= update_banner then
      update_banner = shown
      print(("deskbar: the update %s"):format(shown and "is in a banner" or "is in the strip"))
    end
  end
end

win:add(clockwork)

refresh()


--
-- What the Deskbar has to say, which is now the log.
--
-- There was a status label along the bottom of the old window. A bar across
-- the top of the screen has nowhere to put a line of text, and finding it a
-- corner would be a status bar on a status bar. `log deskbar` at the prompt
-- reads these, and `logview` is one of the things this menu starts.
--
local function say(text)
  print("deskbar: " .. tostring(text))
end

--
-- Right-click a row: edit the launcher behind it.
--
-- The kit closes the menu and says which item; `item.path` is the file,
-- which `launcher` below puts there precisely so this can find it. A
-- section or a submenu has no file to edit and says so rather than opening
-- a window about nothing.
--
-- Started through the window manager like everything else here, so it is
-- handed the desktop's endpoint and this program still holds no authority
-- it did not have. `launcheredit` writes the attributes and tells this
-- Deskbar to read its tree again, which is why nothing below has to.
--
function win:on_menu_context(item)
  if not item.path or item.folder then
    say((item.text or "that") .. " is not a launcher")
    return
  end

  local ok, why = fs.send("/Running/wm", { type = "launch",
                                       program = "launcheredit",
                                       args = files.quote(item.path) })

  say(ok and ("editing " .. item.text)
      or ("could not open it: " .. tostring(why)))
end



--
-- A launcher's row and a folder's rows, and the menu they make, are
-- `kosmosmenu.lua`'s. What is the
-- Deskbar's is the button it puts up as a launcher is chosen, from what
-- the row already knows - its name and its picture - before the window
-- manager has answered (`docs/launching.html`).
--
local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")

local function launching(item)
  for _, w_ in ipairs(running) do
    if w_.starting and w_.program == item.program then return end
  end

  running[#running + 1] = { starting = true, program = item.program,
                            title = menudata.shown(item),
                            icon = item.icon or picture(item.program) }
  pace_breathing()
  win.dirty = true
end

-- And how an application stands in the update at login, for its row.
local HOW = { say = say, launching = launching,
              mark = function(program) return updating[program] end }

--
-- The Kosmos menu, opened from the left end of the bar.
--
-- A function rather than a button's handler, because the bar is one view
-- and not a row of widgets - see the strip below. `bar:mouse` calls this
-- when a press lands left of `kosmos_w()`.
--
--
-- **A menu from the dock**, at `at` along it: opening upwards from above it
-- at the bottom, and beside it on a side - to its right on the left edge,
-- to its left on the right, its top level with the cell. A menu's width is
-- the kit's to know, so the right edge's is reckoned from its longest
-- words; the window manager pulls a menu back onto the screen in any case.
--
function dock_menu(at, items)
  if EDGE == "bottom" then
    return win:open_menu(win.origin_x + at, win.origin_y - 6, items, true)
  end

  if EDGE == "left" then
    return win:open_menu(win.origin_x + win.w + 6, win.origin_y + at, items)
  end

  local widest = 0

  for _, it in ipairs(items) do
    if type(it) == "table" and it.text then widest = math.max(widest, gfx.measure(it.text)) end
  end

  return win:open_menu(win.origin_x - 6 - widest - 56, win.origin_y + at, items)
end

local function open_kosmos_menu()
    local items = kosmosmenu.items(sections, HOW)

    if DOCKED then
      -- Upwards, from above the dock's Kosmos button - where it was drawn,
      -- which along the whole width is the middle of the bar rather than its
      -- end (Diego's photograph, 3 October: "the apps menu appears way off
      -- the kosmos button") - or beside it, on a side.
      dock_menu(kosmos_at or dock.PAD, items)
    else
      win:open_menu(win.origin_x, win.origin_y + H, items)
    end
end

--
-- **Opening the menu from somewhere else.**
--
-- The window manager binds the Windows key - Command on an Apple keyboard -
-- and it cannot reach into this process to open a menu, so it posts an
-- event and this opens it.
--
-- **Posted, never called.** The first attempt had the compositor `send` to
-- this process and the second had it `write` a property. Both are
-- synchronous: they wait for a reply, and a reply from the compositor's key
-- path is one the compositor is not running to receive. A single press of
-- the key stopped the whole desktop reading the keyboard, with no error and
-- no crash - just a machine that ignored you. `post` appends to this
-- window's queue and returns, which is what every mouse press already does.
--
win.on_event = function(_, ev)
  if ev.type == "menu" then
    -- With the bar a dock, the Windows key opens what its Kosmos button
    -- does - the launcher - as Googlebook's launcher key does.
    if dock_open_launcher then
      dock_open_launcher()
    else
      open_kosmos_menu()
    end

    return true
  end

  --
  -- The window manager saying its list of windows changed, which it posts
  -- because `refresh` asks with `watch`. Repainted only when something the
  -- bar draws from the list moved - a press on the bar has usually painted
  -- the answer already, and then this finds nothing to do.
  --
  if ev.type == "windows" then
    return refresh()
  end

  return false
end


--
-- Right-click the Kosmos button: what the menu *is*, rather than what is in
-- it.
--
-- Two items, and the second is the important one. The menu being a folder
-- of launchers is the whole design, and nothing on the screen said so -
-- somebody would have had to be told that `/Home/Deskbar` exists before
-- they could move anything. Opening it puts the answer one right-click from
-- the thing it is about, which is where a person looks.
--
-- Reloading is here for the same reason it is a property rather than a
-- per-click read: the tree is read once, so something has to say when it
-- changed, and `setprop /Running/Deskbar/menu reload` at a prompt is a poor
-- answer for somebody who just dragged a file in a window.
--
local function kosmos_context_menu()
  win:open_menu(win.origin_x, win.origin_y + H,
                {
                  {
                    text = "Reload Menus",
                    icon = "preferences",
                    on_choose = function()
                      read_sections()

                      local n = 0

                      for _, s in ipairs(sections) do n = n + #s.items end

                      say(("%d sections, %d items"):format(
                          #sections, n))
                      win.dirty = true
                    end,
                  },
                  {
                    text = "Open Deskbar Folder",
                    icon = "folder",
                    on_choose = function()
                      local ok, why = fs.send("/Running/wm",
                                              { type = "launch",
                                                program = "tracker",
                                                args = files.quote(DESKBAR) })

                      say(ok and ("opened " .. DESKBAR)
                          or tostring(why))
                    end,
                  },
                })
end


--------------------------------------------------------------------------
-- The bar itself.
--------------------------------------------------------------------------

--
-- A gradient, lighter at the top, which is `topbar.lua`'s and is kept for
-- its reason: there is no gradient primitive and there should not be one,
-- but a bar is thirty-six rows, so thirty-six fills *is* the gradient, and
-- that is a bargain the one piece of chrome always on screen can have.
--
--
-- `k` per cent toward white, and **negative is toward black**.
--
-- The second half is what a pressed button on this bar is made of. It was
-- the kit's `sunken` face, which is a grey - correct for a dialog, and on a
-- yellow strip it reads as a hole rather than as the same surface pushed
-- in. A button on a coloured bar should be that colour, darker; anything
-- else looks like a different material.
--
-- Halfway between two colours: a name dimmed toward the face it sits on,
-- which reads as "not yet" in every look.
local function halfway(a, b) return theme.mix(a, b, 500) end

local function lit(colour, k)
  local a = colour & 0xff000000
  local r = (colour >> 16) & 0xff
  local g_ = (colour >> 8) & 0xff
  local b = colour & 0xff

  if k >= 0 then
    r = r + ((255 - r) * k) // 100
    g_ = g_ + ((255 - g_) * k) // 100
    b = b + ((255 - b) * k) // 100
  else
    r = r + (r * k) // 100
    g_ = g_ + (g_ * k) // 100
    b = b + (b * k) // 100
  end

  return a | (r << 16) | (g_ << 8) | b
end

--
-- **Measured when it is used, not when this file loads.**
--
-- It was a constant, computed at load: 12, the icon, 8, the width of the
-- word and 12. At that moment this process has never opened a window, so it
-- has never been told what the desktop's faces are - `ui.window` brings them
-- back in its reply and a theme change sends them again. The word was
-- therefore measured in the *kit's* default face and drawn in the
-- desktop's, and the two agreed only as long as they were the same face.
--
-- They stopped agreeing the day IBM Plex became the default (`roadmap.md`
-- 5): every button on the bar sat a few pixels from where the bar thought
-- it was, and a press near an edge found the wrong one. `gfx.measure` is a
-- call into C over a face the process already has, so asking each time
-- costs nothing worth naming.
--
local function kosmos_w()
  return 12 + ICON + 8 + gfx.measure("Kosmos") + 12
end
local TASK_W = 190              -- a button per window, at most this wide
local GAP = 4
local TASK_TITLE_W = 60          -- narrower than this, the icon alone

--
-- The three shades the bar is made of, as a ladder rather than three
-- numbers scattered through the drawing.
--
--   the strip      theme.tab - the look's accent, as its windows' tabs
--                  are (`roadmap.md` 5y) - with the gradient over it
--   a button       a touch lighter than the strip
--   pressed        a shade darker *than the button*
--
-- The last one is the point: pressed has to be darker than the thing it is
-- a pressed version of, or the row of buttons stops looking like one set of
-- objects. Measuring it from the strip instead gave a pressed button that
-- was darker than the bar and lighter than its neighbours, which is how it
-- ended up looking like a hole.
--
--
-- **The face has to differ from the strip enough to have an edge.**
--
-- This was 14 per cent toward white, and on a saturated yellow that is
-- nearly the same colour: the button had no visible outline, so its corners -
-- rounded, then - were invisible too, and the whole row read as words printed on the
-- bar rather than as things you press. The corner was blamed first and the
-- corner was correct.
--
local FACE = 24
local PRESSED = -20

--
-- **A button on the bar is a plain rectangle.**
--
-- It was rounded - four pixels off each corner, "what Mac OS X put on a
-- menu-bar highlight" - and the strip's own top two corners were cut to
-- follow a Mac display's curve. Diego, 24 September, with every window now
-- rounded and framed: "i want to remove the rounded borders in the top bar
-- in the deskbar, just remove the rounded borders as i dont see it a good
-- idea anymore". The windows carry the curve now; the bar is the edge of
-- the screen, and a straight edge is what says so.
--
-- One `fill` a button, which is also the cheapest a button has ever been:
-- the rounded one was five (`roadmap.md` 5zz).
--

local bar = ui.view{ x = 0, y = 0, w = win.w, h = win.h }

-- As wide as the screen in points, which a new scale changes (`roadmap.md`
-- 5z): the bar is told its new size and follows it.
function win:on_resize(w, h)
  bar.w, bar.h = w, h
end

--
-- Where the indicators start, worked out while drawing and remembered so
-- that `mouse` can test against the same numbers. Laid out from the right
-- edge inward, so the clock does not move when a one-digit hour becomes
-- two - the thing that makes a menu-bar clock look unsteady.
--
local right_x = win.w

--
-- How wide a window's button is, and how many fit.
--
-- Everything between the Kosmos button and the indicators, shared out. A
-- taskbar that lets buttons run under the clock is one where the last
-- application you opened is the one you cannot reach.
--
--
-- **Every window gets a button, however many there are.**
--
-- They share what is between the Kosmos end and the indicators, capped at
-- `TASK_W` so that two windows do not each get half the screen. Past about
-- eight they start shrinking; past about thirty-four there is no room for a
-- title and they become the icon alone; past that they are slivers.
--
-- A sliver is ugly and it is *reachable*, which is the property that
-- matters. This first had a floor and a `break`: buttons stopped shrinking
-- at icon width and any window that did not fit got no button. That is a
-- taskbar which silently hides the thing you are looking for, and the one
-- promise it makes is that everything running is on it.
--
-- **A button an application, as the dock's cell is** (`astra.md` decision
-- 7, agreed 17 November 2026; the Astra review, `hig.md` 16): an
-- application with one window is that window, as before; one with several
-- is one button with its name and how many, in the place its first window
-- started. A click raises the one in front or the first, and puts away the
-- one you are in - the dock's own rule (`dock.action`). With thirty windows
-- open the bar was thirty buttons cut to "..." each.
--
local named = {}
local grouped = {}          -- each application's count as last said

-- An application's name for a person (`kosmos: name`), or its file's.
local function app_title(program, rows)
  if not program then return tostring(rows[1].title or "") end

  if named[program] == nil then
    local attrs = fs.getattr(program) or {}

    named[program] = (attrs.title and attrs.title ~= "") and attrs.title or title_of(program)
  end

  return named[program]
end

local function groups()
  local by, order = {}, {}

  for _, row in ipairs(running) do
    local key = row.program or ("window:" .. tostring(row.handle))

    if not by[key] then
      by[key] = {}
      order[#order + 1] = key
    end

    local list = by[key]

    list[#list + 1] = row
  end

  local out = {}

  for _, key in ipairs(order) do
    local rows = by[key]

    if #rows == 1 then
      out[#out + 1] = rows[1]
    else
      local g = { group = key, windows = rows, count = #rows, icon = rows[1].icon,
                  title = app_title(rows[1].program, rows), hidden = true, starting = true }

      for _, row in ipairs(rows) do
        if row.focused and not row.hidden then g.focused = true end
        if not row.hidden then g.hidden = nil end
        if not row.starting then g.starting = nil end
        g.badge = g.badge or row.badge
      end

      out[#out + 1] = g
    end

    -- Said when an application's count changes, which the suite reads.
    if grouped[key] ~= #rows then
      grouped[key] = #rows
      if #rows > 1 then
        print(("deskbar: %s, %d windows, one button"):format(app_title(rows[1].program, rows), #rows))
      end
    end
  end

  return out
end

local function task_spans()
  local out = {}
  local room = right_x - kosmos_w() - GAP * 2
  local list = groups()
  local n = #list

  if n == 0 or room < n then return out end

  local each = math.min(TASK_W, room // n - GAP)

  if each < 1 then each = 1 end

  local x = kosmos_w() + GAP

  for _, w_ in ipairs(list) do
    out[#out + 1] = { w_ = w_, x = x, w = each }
    x = x + each + GAP
  end

  return out
end

-- The battery's line glyph (`indicators.lua`). The
-- bar and the dock's strip both draw it.
local battery_glyph = indicators.battery_glyph

function bar:draw(g)
  for row = 0, self.h - 1 do
    local k = (38 * (self.h - 1 - row)) // (self.h - 1)

    -- Two rows at a time, the second drawn over by the next: at a scale
    -- each covers what rounding would leave between them.
    g:fill(0, row, self.w, 2, lit(theme.strip or theme.tab, k))
  end

  local ty = (self.h - gfx.font.h) // 2
  local iy = (self.h - ICON) // 2

  --
  -- The Kosmos button, at the left because that is where a person looks for
  -- the thing that starts other things, and lit while its menu is open so
  -- the bar says where the menu came from.
  --
  --
  -- Lit while its menu is open, and **derived rather than remembered.**
  --
  -- This tested `self.menu_open`, which nothing ever set - so the Kosmos end
  -- never lit at all, however long the menu was up. The window already knows
  -- what menus it has open, and both of the bar's menus hang off this end,
  -- so the answer is `#win.menus` and there is no second copy of it to fall
  -- out of step.
  --
  local menu_up = #win.menus > 0

  --
  -- **On a plate of its own** where the look's bar is not its tab
  -- (`theme.strip`, the Starlight look's): its amber `tab`, with a slanted
  -- edge (`docs/astra.html`'s `.kplate`) - the one piece of the bar in the
  -- look's flare.
  --
  local plated = theme.strip and theme.strip ~= theme.tab

  if plated then
    local pw, ph = kosmos_w() + 14, self.h

    g:polygon({ 0, 0, pw - 5, 0, pw - 2.82, 0.31, pw - 1.27, 1.25, pw - 0.36, 2.81,
                pw - 0.08, 5, pw - 15.94, ph - 4, pw - 16.21, ph - 2.25,
                pw - 16.98, ph - 1, pw - 18.25, ph - 0.25, pw - 20, ph, 0, ph },
              menu_up and lit(theme.tab, PRESSED) or theme.tab)
  elseif menu_up then
    g:fill(2, 2, kosmos_w() - 4, self.h - 4,
           lit(lit(theme.tab, FACE), PRESSED))
  end

  g:icon(12, iy, "deskbar.png", ICON)

  g:text(12 + ICON + 8, ty, "Kosmos",
         plated and theme.tab_text or (theme.strip_text or theme.tab_text))

  --
  -- The right-hand end: the clock, the date, the volume and the network,
  -- laid out from the edge inward.
  --
  --------------------------------------------------------------------
  -- The right-hand end, laid out from the edge inward.
  --
  -- **One gap between things, and it is generous.** This was eight pixels
  -- between the icons and twelve around the clock, with a question mark
  -- floating between two of them, and it read as clutter - which is what
  -- an indicator area must not be, because the whole job of one is to be
  -- glanced at rather than read.
  --
  -- Inward from the right so the clock does not move when a one-digit hour
  -- becomes two, which is the thing that makes a menu-bar clock look
  -- unsteady.
  --
  -- The date sits close to the time because they are one thing - a moment -
  -- and everything else is `PAD` from its neighbour.
  --------------------------------------------------------------------
  local PAD = 16
  local KERN = 10             -- inside a group: the date and its time

  local time = heard.now and clock.time_string(heard.now) or ""
  local date = heard.now and clock.date_string(heard.now) or ""

  local x = self.w - PAD - gfx.measure(time)

  g:text(x, ty, time, (theme.strip_text or theme.tab_text))

  x = x - KERN - gfx.measure(date)
  g:text(x, ty, date, (theme.strip_text or theme.tab_text))

  -- Something said since the history was last opened.
  if news() then
    x = x - 6 - 6
    g:fill_round(x, (self.h - 6) // 2, 6, 6, theme.accent, 3)
  end

  --
  -- The volume, and **nothing is drawn when the machine cannot answer.**
  --
  -- `topbar.lua` refused to draw indicators for subsystems that did not
  -- exist, on the grounds that a picture which lies about what the system
  -- knows is worse than a gap. What decides it now is the audio server
  -- rather than this file: on a board with no sound card it answers that
  -- there is none, and `audio.stats()` says so. The rule is the same one;
  -- it is answered instead of remembered. (This said `needs audio` decided
  -- it, which it never did - `/Devices/audio` reaches every program.)
  --
  --
  -- **Line glyphs, in the bar's own words' colour** (`roadmap.md` 6zl,
  -- `docs/statusicons.html`, agreed 27 September): Lucide's, 19 pixels in
  -- the 32-pixel bar, where the coloured pictures were 24. A muted
  -- speaker is crossed, which the picture could not say.
  --
  local ly = (self.h - LINE) // 2
  local level, muted = heard.level, heard.muted

  --
  -- **The update at login, when no banner shows it** (`docs/updating.md`,
  -- step 5): under Do Not Disturb, or with its banner closed, a ring the
  -- accent fills from the top and the percentage beside it, as the one
  -- bar's tray draws it. Pressing it opens quick settings, whose row has
  -- the rest.
  --
  if update_progress and not update_banner then
    local label = ("%d%%"):format(math.floor(update_progress * 100 + 0.5))
    local lw = gfx.measure(label)

    x = x - PAD - LINE - 4 - lw

    local cx, cy, r = x + LINE / 2, ly + LINE / 2, LINE / 2 - 2
    local track, done = {}, {}

    for i = 0, 32 do
      local a = -math.pi / 2 + 2 * math.pi * i / 32
      local px, py = cx + r * math.cos(a), cy + r * math.sin(a)

      track[#track + 1], track[#track + 2] = px, py
      if i / 32 <= update_progress then done[#done + 1], done[#done + 2] = px, py end
    end

    g:polyline(track, 2.5, (theme.accent & 0x00ffffff) | 0x4c000000)
    if #done >= 4 then g:polyline(done, 2.5, theme.accent) end
    g:text(x + LINE + 4, ty, label, theme.accent)

    if self.update_x ~= x then print(("deskbar: the update ring at %d"):format(x)) end
    self.update_x = x
  else
    self.update_x = nil
  end

  if level then
    x = x - PAD - LINE
    g:line_icon(x, ly, muted and "muted" or "sound", (theme.strip_text or theme.tab_text), LINE)
    self.volume_x = x

    -- Said when it moves, as the strip's is, so a suite can press it.
    if self.speaker_said ~= x then
      self.speaker_said = x
      print(("deskbar: the speaker at %d"):format(x))
    end
  else
    self.volume_x = nil
  end

  --
  -- **The network is always said, offline too** - Diego's 3: the picture
  -- used to be left out with no card, and a gap says nothing where crossed
  -- arcs say the machine is not on a network. The Ethernet port for a card,
  -- since every card Kosmos drives is wired; Wi-Fi's arcs when there is a
  -- driver for one.
  --
  local net = heard.network

  --
  -- **The VPN's key, beside the network's** (`docs/vpn.md` V5), and only
  -- while one is on: filled, hollow, or struck through (`indicators.lua`).
  --
  if heard.vpn then
    x = x - PAD - LINE
    g:line_icon(x, ly, heard.vpn, (theme.strip_text or theme.tab_text), LINE)
    self.vpn_x = x
  else
    self.vpn_x = nil
  end

  -- What was drawn, not what was heard, so a suite reading it reads the bar.
  local drawn = self.vpn_x and heard.vpn

  if self.vpn_said ~= drawn then
    print("deskbar: vpn " .. tostring(drawn or "off"))
    self.vpn_said = drawn
  end

  if net then
    x = x - PAD - LINE
    draw_network(g, x, ly, net, (theme.strip_text or theme.tab_text), LINE)
    self.network_x = x

    -- Where, when it moves, so a suite can press the arcs.
    if self.network_at_said ~= x then
      self.network_at_said = x
      print(("deskbar: the network at %d"):format(x))
    end

    -- Said in the log when it changes, as the battery is, for a harness.
    if self.network_said ~= net then
      print("deskbar: network " .. net)
      self.network_said = net
    end
  else
    self.network_x = nil
  end

  -- Wi-Fi beside the port while a cable carries, so a network can be joined.
  if heard.wifi then
    x = x - PAD - LINE
    draw_network(g, x, ly, heard.wifi, (theme.strip_text or theme.tab_text), LINE)
    self.wifi_x = x

    if self.wifi_said ~= heard.wifi then
      print(("deskbar: wifi %s at %d"):format(heard.wifi, x))
      self.wifi_said = heard.wifi
    end
  else
    self.wifi_x = nil
  end

  --
  -- **The USB ports**: the plug and how many devices are on them, which a
  -- click opens This Machine on (5q). Said in the log when it changes.
  --
  local u = heard.usb

  if u then
    local label = tostring(u.count)

    x = x - PAD - LINE - 3 - gfx.measure(label)
    g:line_icon(x, ly, "usb", (theme.strip_text or theme.tab_text), LINE)
    g:text(x + LINE + 3, ty, label, (theme.strip_text or theme.tab_text))
    self.usb_x = x

    local said = ("%d on the USB ports, %d driven"):format(u.count, u.driven)

    if self.usb_said ~= said then
      print("deskbar: " .. said)
      self.usb_said = said
    end
  else
    self.usb_x = nil
  end

  if heard.bluetooth and heard.bluetooth.on then
    x = x - PAD - LINE
    g:line_icon(x, ly, "bluetooth", (theme.strip_text or theme.tab_text), LINE)

    -- Said when it moves, so a suite can press it.
    if self.bluetooth_x ~= x then print(("deskbar: Bluetooth on at %d"):format(x)) end
    self.bluetooth_x = x
  else
    self.bluetooth_x = nil
  end

  x = draw_reach(self, g, x, ly, PAD, (theme.strip_text or theme.tab_text))

  --
  -- The battery: its charge, and "charging" while it is.
  --
  -- **Diego, 19 September: "The battery indicator is a must", "As I now
  -- don't know what battery is left".** It used to be the picture and a
  -- question mark, drawn before anything could read one, so the reading
  -- would replace the query and nothing else would move - and that is what
  -- it does. The ThinkPad's embedded controller is read by the kernel every
  -- thirty seconds (`hal/pc/ec.c`) and `/Devices/battery` is that reading.
  --
  -- **Nothing is drawn where there is nothing to read**, by the volume's
  -- rule above: a charge on a machine that cannot measure one would be
  -- indistinguishable from one that works. At ten per cent and falling, or
  -- when the controller calls it critical, the number turns red.
  --
  -- Said in the log when the words change, which is how a harness knows
  -- what the bar is showing without reading pixels as text.
  --
  local bat = heard.battery

  if bat then
    --
    -- The glyph says how full, or the bolt that it is charging - which the
    -- word "charging" used to (Diego's 2) - and the number beside it is
    -- what a person looks for. Low, glyph and number both in the look's red.
    --
    local charging = bat.state == "charging"
    local label = ("%d%%"):format(bat.percent)
    local low = bat.critical == 1
                or (bat.state == "discharging" and bat.percent <= 10)
    local ink = low and (theme.bad) or (theme.strip_text or theme.tab_text)
    local glyph = battery_glyph(bat)
    local lw = gfx.measure(label)

    x = x - PAD - LINE - 4 - lw
    self.battery_x = x

    g:line_icon(x, ly, glyph, ink, LINE)
    g:text(x + LINE + 4, ty, label, ink)

    -- The log says the state in words, as it did, for whoever reads it.
    local said = label .. (charging and " charging" or "")

    if self.battery_said ~= said then
      print("deskbar: battery " .. said)
      self.battery_said = said
    end
  else
    self.battery_x = nil
  end

  --
  -- How busy the machine is, and how much of its memory is spoken for.
  --
  -- Two small meters rather than numbers: at this size a figure is four
  -- characters somebody has to read, and a bar is a thing you notice out of
  -- the corner of an eye - which is the whole job of an indicator. System
  -- Monitor is where the numbers live, and clicking these opens its
  -- Overview.
  --
  -- Drawn only once there is something to say. Busy is a difference between
  -- two readings, so on the first pass there is nothing here, and a gap is
  -- the honest shape of "not yet".
  --
  local busy = heard.busy
  local used, total = heard.used, heard.total

  if busy or used then
    local mw = 28

    x = x - PAD - mw

    -- Where they are, once each time they move: a suite clicks them.
    if self.meters_x ~= x then print(("deskbar: the meters at %d"):format(x)) end

    self.meters_x = x

    local top = (self.h - 19) // 2

    if busy then
      g:fill(x, top, mw, 8, theme.sunken)
      g:fill(x, top, (mw * busy) // 100, 8, theme.accent)
    end

    if used and total and total > 0 then
      g:fill(x, top + 11, mw, 8, theme.sunken)
      g:fill(x, top + 11, (mw * used) // total, 8, theme.accent)
    end
  else
    self.meters_x = nil
  end

  self.tune_x = nil

  -- Only where the windows' buttons keep room of their own.
  if tune.now and x - tune.width() - kosmos_w() > 400 then
    x = x - PAD - tune.width()
    self.tune_x = x
    tune.draw(g, x, self.h // 2, (theme.strip_text or theme.tab_text),
              function(on, tx, y, text, ink) on:text(tx, y, text, ink) end)
  end

  right_x = x - PAD

  --
  -- And a button per window, with the application's own picture on it.
  --
  -- Sunken while its window has the focus, which is the kit's own sentence
  -- for "this one is pressed in" - `ui.md` 16.8b - and dimmed while it is
  -- minimised, because a window that is put away is still a thing you have
  -- rather than a thing on the screen.
  --
  for _, s in ipairs(task_spans()) do
    local w_ = s.w_

    --
    -- The bar's own colour, darker when this window has the focus and a
    -- touch lighter when it does not. The edges do the rest: sunken for the
    -- one you are in, nothing for the others.
    --
    -- Not the kit's grey faces. A grey rectangle on a yellow strip is a
    -- different material, which reads as a hole rather than as this surface
    -- pressed in - and the one thing a taskbar button has to say is "this
    -- is the window you are in".
    --
    local face = lit(theme.strip or theme.tab, FACE)

    --
    -- No bevel, and no rounding (above `bar`). The shade says which one
    -- you are in; the bar's own colour, lighter or darker, says it is part
    -- of the bar.
    --
    if selected(w_) then
      g:fill(s.x, 2, s.w, self.h - 4, lit(face, PRESSED))
    elseif not w_.hidden then
      g:fill(s.x, 2, s.w, self.h - 4, face)
    end

    --
    -- The picture, and then the title in whatever is left of the button.
    --
    -- Both are skipped when there is no room rather than drawn over the
    -- edge: `g:icon` clips to the view and would otherwise spill a picture
    -- across the next button, and a title with two pixels to live in is
    -- noise. What is left is a coloured block you can still click, which is
    -- the promise.
    --
    if s.w >= ICON + 8 then
      -- Breathing while it starts; half there once it has failed.
      local fade = w_.failed and 128 or (w_.starting and breath()) or nil

      g:icon(s.x + 4, iy, w_.icon .. ".png", ICON, fade)

      if w_.installing and not w_.failed then g:install_mark(s.x + 4, iy, ICON, w_.installing) end
      if w_.badge then g:badge_mark(s.x + 4, iy, ICON, w_.badge) end
      if w_.failed then g:fill_round(s.x + ICON - 4, iy + ICON - 8, 9, 9, theme.bad, 4) end
    end

    --
    -- The title, cut to what is left (`ui.fitted`) - and none at all on a
    -- button narrower than `TASK_TITLE_W`, which is the icon alone with
    -- the title in its tip (`strip_tip`). A failure or an install is the
    -- icon's mark and the tip's words, never the button's.
    --
    local room = s.w - ICON - 12
    local text = tostring(w_.title or "")
    local ink = (theme.strip_text or theme.tab_text)

    if w_.failed then
      ink = theme.bad
    elseif w_.installing or w_.starting then
      ink = halfway((theme.strip_text or theme.tab_text), face)
    end

    -- How many, for an application with several windows, at the end.
    local count = w_.count and tostring(w_.count) or nil

    if count and s.w >= TASK_TITLE_W then
      local cw = gfx.measure(count)

      room = room - cw - 8
      g:text(s.x + s.w - 6 - cw, ty, count, halfway(ink, face))
    end

    if s.w >= TASK_TITLE_W and room >= gfx.font.w then
      local fitted = ui.fitted(text, room)

      if fitted ~= "" then g:text(s.x + ICON + 8, ty, fitted, ink) end
    end
  end
end

--------------------------------------------------------------------------
-- What a click on the bar does.
--------------------------------------------------------------------------

--
-- **What is under `x` on the bar, and what a click there does** - `key, act`,
-- or nil. A click is a press and a release (Diego, 9 October: "that is in
-- all kosmos"), so `bar:mouse` holds the key on the press and does `act` on
-- the release over the same thing (`ui.click`); only the Kosmos menu opens
-- on the press, as a menu does.
--
local bar_task

--
-- **System Monitor on its Overview** (`docs/sysmonitor.md` S3, inventory
-- row 103): the meters say how busy the machine is from the corner of an
-- eye, and a click on them opens the page that says the rest of it - the
-- whole machine at once - rather than the processors alone, which is what
-- Monitor was.
--
local function open_overview()
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/sysmon.lua", args = "overview" })
  print("deskbar: System Monitor asked for, the Overview")
end

-- Quick settings (`docs/quicksettings.md`), under the strip's indicators:
-- a program of its own, so a slow server holds its panel and not this bar.
-- From the one bar's tray, `from` says where (`dock.from_words`).
local function open_quick(from)
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/quick.lua", args = from })
  print("deskbar: quick settings asked for" .. (from and ", from the tray" or ""))
end

-- This Machine, showing the devices on the USB ports alone.
local function open_usb()
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/machine.lua", args = "usb" })
  print("deskbar: This Machine asked for, the USB devices")
end

--
-- The VPN key's menu (`indicators.vpn_items`): every VPN kept, a choice
-- turning one on or off, and Network's VPN page - opened under the key.
--
local function vpn_rows()
  return indicators.vpn_items(function(program, args_)
    fs.send("/Running/wm", { type = "launch", program = program, args = args_ })
  end)
end

local function vpn_menu(at_x)
  win:open_menu(win.origin_x + (at_x or 0) - 160, win.origin_y + win.h, vpn_rows())
end

local function bar_target(self, x)
  if self.tune_x and x >= self.tune_x and x < self.tune_x + tune.width() then
    return tune.target(x - self.tune_x)
  end

  if self.volume_x and x >= self.volume_x - 4 and x < self.volume_x + LINE + 4 then
    return "volume", open_quick
  end

  if self.network_x and x >= self.network_x - 4 and x < self.network_x + LINE + 4 then
    return "network", network_click(heard.network) or open_quick
  end

  if self.wifi_x and x >= self.wifi_x - 4 and x < self.wifi_x + LINE + 4 then
    return "wifi", network_click(heard.wifi)
  end

  if self.vpn_x and x >= self.vpn_x - 4 and x < self.vpn_x + LINE + 4 then
    return "vpn", function() vpn_menu(self.vpn_x) end
  end

  if self.bluetooth_x and x >= self.bluetooth_x - 4 and x < self.bluetooth_x + LINE + 4 then
    return "bluetooth", open_bluetooth
  end

  if self.usb_x and x >= self.usb_x - 4 and x < self.usb_x + LINE + 18 then
    return "usb", open_usb
  end

  if self.battery_x and x >= self.battery_x - 4 and x < self.battery_x + LINE + 4 then
    return "battery", open_quick
  end

  if self.update_x and x >= self.update_x - 4 and x < self.update_x + LINE + 40 then
    return "update", open_quick
  end

  local reach, reach_act = reach_at(self, x)

  if reach then return reach, reach_act end

  if self.meters_x and x >= self.meters_x and x < self.meters_x + 26 then
    return "meters", open_overview
  end

  if x >= right_x then
    -- The clock and the date open what has been said, as macOS's and
    -- Googlebook's do (`docs/notifications.html`); the date and time
    -- themselves are set in Preferences, Date & Time.
    return "clock", open_history
  end

  for _, s in ipairs(task_spans()) do
    if x >= s.x and x < s.x + s.w then
      local handle = s.w_.group or s.w_.handle

      -- Found again by its window at the release: the press focused the
      -- bar, and the list of windows it was found in may have been read
      -- again since - a button acting on the old list's entry raised the
      -- window and drew nothing (the gate, 9 October).
      return "task:" .. tostring(handle), function()
        for _, now in ipairs(task_spans()) do
          if (now.w_.group or now.w_.handle) == handle then bar_task(now) return end
        end
      end
    end
  end

  return nil
end

function bar:mouse(action, x, y)
  if action == "press" and x < kosmos_w() then
    -- Lit by the repaint this press causes: returning true is what repaints,
    -- and by then the menu is open and `#win.menus` says so. See "Instant
    -- feedback" in `ui.md` §16.13.
    open_kosmos_menu()
    return true
  end

  return ui.click(self, action, x, y, function(px) return bar_target(self, px) end)
end

-- A task's button, clicked.
bar_task = function(s)
  --
  -- **A second click on the window you are already in puts it away.**
  --
  -- Which is what every taskbar does and is the only gesture on this
  -- bar that is not obvious from looking at it. The alternative - a
  -- click always raises - makes the button under a focused window do
  -- nothing at all, and a control that does nothing is worse than one
  -- that does something you have to learn once.
  --
  -- `focused` and `hidden` both come from the window manager rather
  -- than from anything remembered here: a second memory of one fact is
  -- a second thing to be wrong.
  --
  local w_ = s.w_

  -- Still starting: there is no window to raise, and it is on its way.
  if w_.starting then return end

  -- An application's button: the window it acts on, as the dock chooses
  -- - the one you are in to put away, else the first on the screen, else
  -- the first put away.
  if w_.group then
    local pick = nil

    for _, row in ipairs(w_.windows) do
      if selected(row) then pick = row break end
    end

    for _, row in ipairs(w_.windows) do
      if not pick and not row.hidden and not row.starting then pick = row end
    end

    for _, row in ipairs(w_.windows) do
      if not pick and not row.starting then pick = row end
    end

    if not pick then return end
    print(("deskbar: %s, %d windows, acts on %s"):format(w_.title, w_.count, tostring(pick.title)))
    w_ = pick
  end

  local what = selected(w_) and "minimise" or "raise"

  --
  -- **The button changes on this click, not when somebody says so.**
  --
  -- It is the control you press when you cannot find a window, so it has
  -- to answer at once or you press it again. So the bar draws what it is
  -- about to ask for, out of what it already knows, and the repaint that
  -- returning true causes shows it. The `windows` event the request
  -- causes arrives after and finds nothing to change.
  --
  -- One answer is waited for first, the request's own, which is a pass
  -- of the window manager. Painting before asking would put the bar's
  -- frame ahead of the raise in the window manager's queue and bring the
  -- window up later by the same few milliseconds, and the window coming
  -- up is the larger part of what a person is watching. Measured under
  -- QEMU with `trace` on: about a tenth of a second from the window
  -- manager moving the focus to the bar's finished frame, on this path
  -- and on a window's tab alike.
  --
  -- Not a second memory of the focus: the window manager's list still
  -- wins. A refused request - the window closed in between - asks for
  -- the list again at once, so the guess does not stick.
  --
  for _, other in ipairs(running) do other.focused = nil end

  if what == "raise" then
    w_.focused = true
    w_.hidden = nil
  else
    w_.hidden = true
  end

  local ok = fs.send("/Running/wm", { type = what, window = w_.handle })

  if not ok then
    refresh()
  end
end

--
-- Right-click the Kosmos end of the bar: what the menu *is*, rather than
-- what is in it. Anywhere else on the bar has nothing to say yet.
--
function bar:on_context(x, _)
  if x < kosmos_w() then
    kosmos_context_menu()
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- **The dock** (`roadmap.md`, a dock at the bottom; `docs/dock.html`): the
-- same bar's Kosmos button and what runs, and what is pinned, drawn as
-- Googlebook's dock - an application a cell, its picture, a mark under it
-- while it runs - and a strip across the top for the time and the
-- indicators. What is where is `dock.lua`'s arithmetic; this draws it.
--------------------------------------------------------------------------

local dock_frame = nil        -- the dock's own work each pass, below
local dock_places = nil       -- the dock's buttons, for `send_places`
local dock_tip_hide = nil     -- the name over an icon, taken away
local dock_lens_frame = nil   -- the magnified icons' pass

if DOCKED then
  local wmproto = use("/Kosmos/Libraries/wmproto.lua")
  local dock_prefs = prefs.open("dock", { pins = dock.PINS })
  local pins = type(dock_prefs.pins) == "table" and dock_prefs.pins or dock.PINS
  local items = {}
  local wanted_w = nil            -- the dock's width once its cells are known
  local drag = nil                -- an icon pressed and maybe dragged (`bar:mouse`)
  local act, save_pins, show_tip_text, paint_cell, paint_ground, lens_drawing, lens_redraw, hit_at

  --
  -- **Along the dock and into it, on every edge** (`dock.along`,
  -- `dock.away`): a point in this window as a place along the row and a
  -- distance in from its inner edge, so what the bottom dock does with `x`
  -- and `y` a dock on a side does with `y` and `x`. And the length of the
  -- dock along its row, and where it begins on the screen along it.
  --
  local function along(x, y) return dock.along(EDGE, x, y) end
  local function away(x, y) return dock.away(EDGE, x, y, bar.w, bar.h) end
  local function length()
    -- The one bar's cells have up to its tray (`dock.tray_room`).
    if ONEBAR and bar.tray then return dock.tray_room(bar.tray) end

    return UPRIGHT and bar.h or bar.w
  end
  local function on_screen(a) return (UPRIGHT and win.origin_y or win.origin_x) + a end

  -- A pin the package server offers and this machine does not have, by
  -- name: its package's facts (`docs/packages.md` P6) - asked with
  -- `absent`, below, on the dock's clock.
  local offered_pin = {}

  --
  -- **An installed application's pin draws as itself.** `programs` holds
  -- what `/Kosmos/Apps` serves as files; Music and JetSki are folders there,
  -- installed on the disk, so their pins had no picture and drew as "app"
  -- (Diego, 1 December 2026: "why does some apps in the desktop on m700
  -- dont have an icon?"). Such a pin's program is found as a launch finds
  -- it, and its header read by `picture`, which remembers it.
  --
  local found = {}                -- name -> true once it was
  local pin_icon = {}               -- name -> an installed pin's picture

  local function pinned_icon(name)
    local attrs = programs[name]
    local p = offered_pin[name]

    if attrs and attrs.icon then return attrs.icon end
    if pin_icon[name] then return pin_icon[name] end

    -- Asked once the dock has found the pin there (`look_for_pins`), so a
    -- missing program is not asked after on every pass.
    if found[name] then
      local ok, path = pcall(fs.program, name)
      local icon = ok and type(path) == "string" and picture(path) or "app"

      pin_icon[name] = icon

      if icon ~= "app" then return icon end
    end

    return (p and p.icon ~= "" and p.icon) or nil
  end

  --
  -- **A pin whose program is not there** - one kept from a program since
  -- renamed or removed, or an application not installed yet. Diego's dock
  -- on the M700 kept `browser` from before JetSki, and every press of it
  -- said "did not start: no such program" in the log and nothing on the
  -- screen. It is drawn faded, its tip says so, and a press says so too
  -- rather than asking for a launch that cannot happen.
  --
  -- Asked on the dock's own clock (`dock_frame`), never in a draw or a
  -- press: a found program is remembered, a missing one asked again every
  -- few seconds, since `install` can bring it at any time. Kept, not
  -- dropped: the pin may be to something on a stick not in yet.
  --
  local absent = {}               -- name -> true while its program is not there
  local absent_asked = nil        -- when the pins were last looked for

  local function look_for_pins()
    local changed = false

    for _, name in ipairs(pins) do
      if not found[name] then
        local ok, path = pcall(fs.program, name)
        local there = ok and path and fs.getattr(path) ~= nil

        -- Found is a picture to look up again: an installed pin's own
        -- (`pinned_icon`) once it is known to be there.
        if there then found[name] = true; changed = true end

        -- **Not here, and offered** (P6): drawn with its arrow, and a
        -- press installs it - the window manager does, from a launch.
        local p = not there and packages.for_program(name) or nil

        if (p ~= nil) ~= (offered_pin[name] ~= nil) then
          offered_pin[name] = p
          changed = true
        end

        if (not there) ~= (absent[name] == true) then
          absent[name] = (not there) or nil
          changed = true
          print(("deskbar: the dock's %s %s"):format(name,
                there and "is installed" or "names no program there is"))
        end
      end
    end

    absent_asked = sys.ticks()
    return changed
  end

  look_for_pins()

  -- The cells and their places, from what runs now; and the width the dock
  -- should be, which `on_frame` asks for outside the draw.
  local function lay_out()
    items = dock.items(pins, running, pinned_icon)

    -- The update at login's marks, by the application's name.
    local update_by = {}

    for program, u in pairs(updating) do
      local name = dock.name(program)
      if name then update_by[name] = u end
    end

    for _, it in ipairs(items) do
      if it.kind == "app" then
        it.absent = (absent[it.name] and not it.running and not it.starting) or nil
        it.offered = (it.absent and offered_pin[it.name]) or nil
        if it.offered then it.title = it.offered.title or it.title end
        it.update = update_by[it.name] and update_by[it.name].mark or nil
        it.update_words = update_by[it.name] and update_by[it.name].words or nil
      end
    end

    local width = dock.layout(items, gfx.measure("Kosmos"), SQUARE)

    -- Not while an icon is dragged: the dock would grow or shrink and move
    -- under the pointer. Upright, it is the dock's height that follows its
    -- cells (`dock_frame`).
    wanted_w = (FLOATING and not (drag and drag.at)) and width or nil
  end

  -- Each window's cell, for the window manager's minimise outline.
  function dock_places(list)
    for _, it in ipairs(items) do
      if it.kind == "app" and it.x then
        for _, row in ipairs(it.windows or {}) do
          if row.handle then
            list[#list + 1] = UPRIGHT and { row.handle, 0, (bar.offset or 0) + it.x, bar.w, it.w }
                              or { row.handle, (bar.offset or 0) + it.x, 0, it.w, bar.h }
          end
        end
      end
    end
  end

  --
  -- **The pins, written where they are read** - `/Home/Preferences/dock`,
  -- beside whatever else is kept there - and the dock laid out again.
  --
  function save_pins(new, what, name)
    pins = new

    -- Through the settings kit, which keeps whatever else is in the file.
    local ok, why = dock_prefs:set("pins", new)

    print(("deskbar: %s %s - the dock is %s%s"):format(what, name, table.concat(new, ","),
          ok and "" or (", not kept: " .. tostring(why))))
    lay_out()
    win.dirty = true
  end

  -- A colour at an opacity: the dock's surface is the look's window, a
  -- little see-through, as the drawing's is.
  local function at(c, a) return (c & 0x00ffffff) | (a << 24) end

  --
  -- **The indicators, as pieces both layouts draw** (`docs/dockposition.html`,
  -- *What it costs*: "the strip's drawing and its clicks become a piece
  -- both layouts share"). What `heard` says is showing, in the order the
  -- strip draws them from its right end and the one bar's tray from its
  -- left: the battery, the sound, the VPN while a tunnel is up, the
  -- network - the port, or Wi-Fi's arcs (`draw_network`) - USB, the bell,
  -- and the screen and the command line while their servers run. Each
  -- `{ key, glyph or network, label, gap, dot, count, w }`; `labels` false
  -- leaves the percentage and the count off, for a column with no room.
  --
  -- Bluetooth's is there while it is on, with how many devices are
  -- connected.
  --
  local function indicator_pieces(labels)
    local out = {}
    local bat = heard.battery

    if bat then
      out[#out + 1] = { key = "battery", glyph = battery_glyph(bat), gap = 4,
                        label = labels and ("%d%%"):format(bat.percent) or nil }
    end

    if heard.level then
      out[#out + 1] = { key = "volume", glyph = heard.muted and "muted" or "sound" }
    end

    if heard.bluetooth and heard.bluetooth.on then
      out[#out + 1] = { key = "bluetooth", glyph = "bluetooth", gap = 3,
                        label = labels and #heard.bluetooth.names > 0
                                and tostring(#heard.bluetooth.names) or nil }
    end

    if heard.vpn then out[#out + 1] = { key = "vpn", glyph = heard.vpn } end
    if heard.network then out[#out + 1] = { key = "network", network = heard.network } end
    if heard.wifi then out[#out + 1] = { key = "wifi", network = heard.wifi } end

    if heard.usb then
      out[#out + 1] = { key = "usb", glyph = "usb", gap = 3,
                        label = labels and tostring(heard.usb.count) or nil }
    end

    out[#out + 1] = { key = "bell", glyph = "bell", dot = news() }

    if heard.vnc then out[#out + 1] = { key = "vnc", glyph = "screenshare", count = heard.vnc } end
    if heard.telnet then out[#out + 1] = { key = "telnet", glyph = "terminal", count = heard.telnet } end

    -- The update at login, when no banner shows it (`docs/updating.html`):
    -- a ring filled that far, and the percentage.
    if update_progress and not update_banner then
      out[#out + 1] = { key = "update", ring = update_progress, gap = 5,
                        label = labels and ("%d%%"):format(math.floor(update_progress * 100)) or nil }
    end

    for _, p in ipairs(out) do
      p.w = LINE + (p.label and (p.gap + gfx.measure(p.label)) or 0)
    end

    if labels and tune.now then out[#out + 1] = { key = "tune", w = tune.width() } end

    return out
  end

  --
  -- One piece at `x`, its glyph's top at `ly` and any words' at `ty`, in
  -- `ink` - the screen and the command line dim with nobody connected and
  -- the accent while somebody is - its words through `words`: shadowed
  -- over the wallpaper on the strip, plain on the one bar's ground.
  --
  local function draw_piece(g, p, x, ly, ty, ink, words)
    if p.key == "tune" then
      tune.draw(g, x, ly + LINE // 2, ink, words)
    elseif p.network then
      draw_network(g, x, ly, p.network, ink, LINE)
    elseif p.ring then
      -- A ring, as the drawing's: its track the accent faint, filled
      -- from the top clockwise.
      local cx, cy, r = x + LINE / 2, ly + LINE / 2, LINE / 2 - 2
      local track, done = {}, {}

      for i = 0, 32 do
        local a = -math.pi / 2 + 2 * math.pi * i / 32
        local px, py = cx + r * math.cos(a), cy + r * math.sin(a)

        track[#track + 1], track[#track + 2] = px, py
        if i / 32 <= p.ring then done[#done + 1], done[#done + 2] = px, py end
      end

      g:polyline(track, 2.5, at(theme.accent, 0x4c))
      if #done >= 4 then g:polyline(done, 2.5, theme.accent) end
    else
      local colour = ink

      if p.count then colour = p.count > 0 and theme.accent or ((ink & 0x00ffffff) | 0x80000000) end

      g:line_icon(x, ly, p.glyph, colour, LINE)
    end

    if p.dot then g:fill_round(x + LINE - 5, ly - 1, 7, 7, theme.accent, 3) end
    if p.label then words(g, x + LINE + p.gap, ty, p.label, p.ring and theme.accent or ink) end
  end

  -- Every piece's key, whose place on the strip is `<key>_x`; and the three
  -- the strip says when they move, by the names its log has always used.
  local PIECE_KEYS = { "battery", "volume", "vpn", "network", "bluetooth", "usb", "bell", "vnc", "telnet",
                       "update", "tune" }
  local SAID_AT = { volume = "speaker", network = "network", bluetooth = "Bluetooth", bell = "bell", update = "update ring" }

  --
  -- **The one bar's tray** (`docs/dockposition.html`, *One bar and no
  -- strip*): the pieces above and the clock at the bar's far end - in a
  -- row, the time over the date beside it, along the foot; in two columns
  -- over the clock, upright - where `dock.tray` says. Laid out at the
  -- start of a paint, so the cells know the room it leaves (`length`), and
  -- drawn at its end, from what was last heard: it asks nothing itself.
  --
  local function tray_lay_out(self)
    local pieces = indicator_pieces(not UPRIGHT)
    local widths = {}

    for i, p in ipairs(pieces) do widths[i] = UPRIGHT and LINE or p.w end

    local now = heard.now
    local time = now and clock.time_string(now) or ""
    local date = now and clock.figures(now) or ""

    -- A column 76 wide may have no room for the year in the face in force.
    if UPRIGHT and gfx.measure(date) > self.w - 2 * dock.TRAY.CLOCK_X then
      date = now and clock.figures(now, false) or ""
    end

    local t = dock.tray(EDGE, self.w, self.h, widths,
                        math.max(gfx.measure(time), gfx.measure(date)), gfx.font.h, LINE)

    t.list, t.time, t.date = pieces, time, date
    self.tray = t
  end

  local function plain(g, x, y, text, ink) g:text(x, y, text, ink) end

  local function tray_paint(g, self)
    local t = self.tray

    if not t then return end

    local ink, fh, c = theme.text, gfx.font.h, t.clock
    local lit = (sys.ticks() - tray_open.lit_at < 2 * counter_hz) and tray_open.lit or nil
    local hot = at(theme.text, 0x1a)

    -- What it has open, lit behind what opened it (the drawing's `hot`).
    if t.icons and (tray_open.quick or lit == "icons") then
      g:fill_round(t.icons.x, t.icons.y, t.icons.w, t.icons.h, hot, theme.radius.control)
    end

    if tray_open.clock or lit == "clock" then g:fill_round(c.x, c.y, c.w, c.h, hot, theme.radius.control) end

    for i, p in ipairs(t.list) do
      local b = t.pieces[i]

      draw_piece(g, p, b.x, b.y, b.y + (LINE - fh) // 2, ink, plain)
    end

    -- The time over the date: to the right along the foot, as Windows'
    -- tray has them, and centred in a column.
    for row, text in ipairs({ t.time, t.date }) do
      local tw = gfx.measure(text)
      local tx = UPRIGHT and (c.x + (c.w - tw) // 2) or (c.x + c.w - dock.TRAY.CLOCK_X - tw)

      g:text(tx, c.y + dock.TRAY.CLOCK_Y + (row - 1) * fh, text, ink)
    end

    say_reach(self)

    -- Where it is on the screen, said when it moves, for a suite to press:
    -- the indicators' box, the clock's, and each indicator's middle.
    local ox, oy, i_ = win.origin_x, win.origin_y, t.icons or c
    local each = {}

    for i, p in ipairs(t.list) do
      local b = t.pieces[i]

      each[i] = ("%s %d,%d"):format(p.key, ox + b.x + LINE // 2, oy + b.y + LINE // 2)
    end

    local where = ("%d,%d %dx%d, the clock at %d,%d %dx%d; %s"):format(
      ox + i_.x, oy + i_.y, i_.w, i_.h, ox + c.x, oy + c.y, c.w, c.h, table.concat(each, ", "))

    if self.tray_said ~= where then
      self.tray_said = where
      print("deskbar: the tray at " .. where)
    end
  end

  --
  -- **What a click on the tray does** (*What a click does*): what each one
  -- does on the strip, opened from the bar's edge. The battery, the sound
  -- and the port open quick settings, and Wi-Fi's arcs its list of
  -- networks; the time and the bell the notifications; the VPN key its
  -- menu, beside it; USB This Machine; the screen and the command line
  -- Servers. `key, act` for `ui.click`, or nil; acted on at the release.
  --
  local tray_held = {}

  local function tray_lit(which)
    tray_open.lit, tray_open.lit_at = which, sys.ticks()
  end

  local function tray_target(px, py)
    local t = bar.tray
    local hit = t and dock.tray_hit(t, px, py)

    if not hit then return nil end

    local from = dock.from_words(EDGE, dock.tray_anchor(EDGE, win.origin_x, win.origin_y,
                                                        win.w, win.h))
    local key = hit == "clock" and "clock" or t.list[hit].key

    if key == "clock" or key == "bell" then
      return key, function() tray_lit("clock") open_history(from) end
    end

    if key == "tune" then return tune.target(px - t.pieces[hit].x) end
    if key == "usb" then return key, open_usb end
    if key == "bluetooth" then return key, open_bluetooth end
    if key == "vnc" or key == "telnet" then return key, open_servers end

    if key == "vpn" then
      local b = t.pieces[hit]

      return key, function() dock_menu(UPRIGHT and b.y or b.x, vpn_rows()) end
    end

    local wifi = key == "network" and network_click(heard.network, from)
                 or key == "wifi" and network_click(heard.wifi, from) or nil

    return key, function()
      tray_lit("icons")
      if wifi then wifi() else open_quick(from) end
    end
  end

  --
  -- Where the tray's panels open, for one opened some other way - Super
  -- and a key opening quick settings - to open there too: `--from edge,x,y`
  -- with the one bar, and nothing without it (`quick.lua`,
  -- `notifications.lua`).
  --
  win:publish("tray", function()
    if not ONEBAR then return "" end

    return dock.from_words(EDGE, dock.tray_anchor(EDGE, win.origin_x, win.origin_y, win.w, win.h))
  end)

  --
  -- **One cell, upright** (`docs/dockposition.html`): at `a` down the dock,
  -- its middle across at `cx`. The Kosmos button a round pill with the
  -- rocket and no word; a picture grown outwards from the screen's edge,
  -- its foot where it was; the running mark beside the picture on the
  -- edge's side, a short upright line, as the bottom dock's is under it.
  --
  --
  -- The Kosmos button as a round button, the rocket and no word, with its
  -- top left at `left, top`: upright, and the one bar's along the foot.
  -- Lit while its menu or the launcher is open, or was just asked for.
  --
  local function kosmos_round(g, left, top)
    local open = #win.menus > 0 or launcher_open
                 or (launcher_asked ~= nil
                     and sys.ticks() - launcher_asked < 2 * counter_hz)
    local bh = dock.KOSMOS_H

    g:fill_round(left, top, bh, bh, open and theme.accent or theme.raised, bh // 2)
    g:icon(left + (bh - dock.MARK) // 2, top + (bh - dock.MARK) // 2, "rocket.png", dock.MARK)
  end

  --
  -- In the one bar the picture sits in the middle of the column and the
  -- running mark against the screen's edge, 3 in, as its drawing has it;
  -- it never grows, so it has no foot to keep.
  --
  local function paint_upright(g, it, a, cx, size)
    local inward = EDGE == "left" and 1 or -1

    if it.kind == "kosmos" then
      kosmos_round(g, cx - dock.KOSMOS_H // 2, a + (it.w - dock.KOSMOS_H) // 2)
    elseif it.kind == "separator" then
      g:fill(cx - 15, a + it.w // 2, 30, 1, at(theme.text_dim, 0x70))
    else
      -- The picture's foot, on the screen's edge side: 3 in from where a
      -- picture at rest would end.
      local foot = cx - inward * (dock.ICON // 2 - 3)
      local ix = inward > 0 and foot or (foot - size)
      local iy = a + (it.w - size) // 2

      if ONEBAR then ix = cx - size // 2 end

      g:icon(ix, iy, it.icon .. ".png", size,
             (it.offered or it.update == "waiting") and ui.OFFERED_FADE or it.absent and 96 or nil)

      -- On its way, waiting its turn in the update, offered, or made for
      -- another Kosmos (P6, `docs/updating.md`).
      if it.installing then
        g:install_mark(ix, iy, size, it.installing)
      elseif it.update then
        g:install_mark(ix, iy, size, it.update)
      elseif it.offered then
        g:install_mark(ix, iy, size, "offered")
      end

      if it.running then
        local mh = it.front and 16 or 6
        local mx = inward > 0 and (foot - 3 - 4) or (foot + 3)

        if ONEBAR then mx = inward > 0 and 3 or (2 * cx - 3 - 4) end

        g:fill_round(mx, a + (it.w - mh) // 2, 4, mh,
                     it.front and theme.accent or theme.text_dim, 2)
      end
    end
  end

  --
  -- **One cell, drawn** at `x` in `g` with the dock's middle at `cy`, its
  -- picture `size` across - the dock's own, or the lens's grown one. On a
  -- side, `x` is the place down the dock and `cy` the middle across it.
  --
  function paint_cell(g, it, x, cy, size)
    if UPRIGHT then return paint_upright(g, it, x, cy, size) end

    if it.kind == "kosmos" and ONEBAR then
      kosmos_round(g, x + (it.w - dock.KOSMOS_H) // 2, cy - dock.KOSMOS_H // 2)
    elseif it.kind == "kosmos" then
      local open = #win.menus > 0 or launcher_open
                   or (launcher_asked ~= nil
                       and sys.ticks() - launcher_asked < 2 * counter_hz)
      local bh = dock.KOSMOS_H

      g:fill_round(x, cy - bh // 2, it.w, bh, open and theme.accent or theme.raised, bh // 2)
      -- The rocket (`rocket` in `tools/icons.py`), as `docs/sandboxes.html` drew the
      -- dock; Diego, 11 October: "can we use the rocket icon for the
      -- kosmos button in the dock?"
      g:icon(x + dock.KOSMOS_IN, cy - dock.MARK // 2, "rocket.png", dock.MARK)
      g:text(x + dock.KOSMOS_IN + dock.MARK + 8, cy - gfx.font.h // 2, "Kosmos",
             open and theme.text_on or theme.text)
    elseif it.kind == "separator" then
      g:fill(x + it.w // 2, cy - 15, 1, 30, at(theme.text_dim, 0x70))
    else
      -- Grown upwards from where its foot is: the row's dots stay put.
      -- Faded when its program is not there.
      local ix, iy = x + (it.w - size) // 2, cy + dock.ICON // 2 - 3 - size

      g:icon(ix, iy, it.icon .. ".png", size,
             (it.offered or it.update == "waiting") and ui.OFFERED_FADE or it.absent and 96 or nil)

      -- On its way, waiting its turn in the update, offered, or made for
      -- another Kosmos (P6, `docs/updating.md`).
      if it.installing then
        g:install_mark(ix, iy, size, it.installing)
      elseif it.update then
        g:install_mark(ix, iy, size, it.update)
      elseif it.offered then
        g:install_mark(ix, iy, size, "offered")
      end

      -- Open, and in front: a dot, or a line, 3 under the picture - it
      -- was 9 off the dock's bottom edge, which left it nearer the edge
      -- than the icon it belongs to (Diego, 7 October: "put the active
      -- and open indicator dot and line below closer to the icon").
      if it.running then
        local mw = it.front and 16 or 6

        -- The one bar's 3 off its bottom edge, as its drawing has it.
        g:fill_round(x + (it.w - mw) // 2, ONEBAR and (2 * cy - 3 - 4) or (cy - 3 + dock.ICON // 2 + 3),
                     mw, 4, it.front and theme.accent or theme.text_dim, 2)
      end
    end
  end

  function paint_ground(g, x, y, w, h, into)
    local clear = theme.transparency == "off" and 0 or TINTED
    local fill = (255 * (100 - clear) + 50) // 100
    local edge = (0x18 * (100 - clear) + 50) // 100
    local ground = theme.window

    --
    -- **Under glass** (Liquid Glass LG4, and every look's wallpaper glass
    -- since A4) the dock is the tint - its colour, and its own alpha - and
    -- the window manager frosts what is behind it with the wallpaper's
    -- glass: the pill is frosted glass, its hairline the rim.
    --
    if theme.glassy() then
      ground = theme.glass_tint
      fill = theme.glass_tint >> 24
      edge = 0x60
    end

    if FLOATING then
      g:fill_round(x, y, w, h, at(0xffffffff, edge), dock.RADIUS)
      g:fill_round(x + 1, y + 1, w - 2, h - 2, at(ground, fill), dock.RADIUS - 1)

      --
      -- **Frosted, and not bent** (Diego, 1 December 2026: "the theme look
      -- night has a glass effect in the sidebar in preferences app which i
      -- like but the dock glass effect is horrible. i wanted that same
      -- effect on the dock"). The pill said its shape as a glass window's
      -- rim (LG4), and on a pill sixty points tall Night's bevel, its
      -- refraction, colour split and highlight bent most of it. A panel in
      -- a glass look is the tint over the frost, nothing more, and so is
      -- the dock now: no rim said, which the window manager frosts under
      -- as it does the dock's glass in every other look.
      --
      if into and theme.glassy() then into:rim() end
    else
      g:fill(x, y, w, h, at(ground, fill))

      -- The hairline along its inner edge: the top at the bottom, the side
      -- that faces the windows on a side.
      if EDGE == "left" then
        g:fill(x + w - 1, y, 1, h, at(0xffffffff, edge))
      elseif EDGE == "right" then
        g:fill(x, y, 1, h, at(0xffffffff, edge))
      else
        g:fill(x, y, w, 1, at(0xffffffff, edge))
      end

      -- A strip's glass is square: a shape with no rim to bend (S3),
      -- which still draws Starlight's horizon along its top.
      if into and theme.glassy() then into:rim(x, y, w, h, 0) end
    end
  end

  function bar:draw(g)
    lay_out()

    if ONEBAR then tray_lay_out(self) end

    -- What the dock draws, the lens draws over it: the Kosmos button lit
    -- with its menu open, a mark that came or went.
    if lens_drawing() then lens_redraw() end

    --
    -- **While an icon is dragged**, the cells as they would be if it were
    -- let go here (`dock.drop`): the others making room, the dragged one
    -- drawn faded under the pointer - or gone, held well above the dock,
    -- where letting go takes it out. The real cells stay `items`: the drop
    -- is worked out against them.
    --
    local shown, dragged = items, nil

    if drag and drag.at then
      local preview = dock.drop(pins, items, drag.name, drag.at.x, drag.at.y)

      shown = dock.items(preview, running, pinned_icon)
      dock.layout(shown, gfx.measure("Kosmos"), SQUARE)
      dragged = drag.name
    end

    g:fill(0, 0, self.w, self.h, 0x00000000)

    -- A hairline of white at a twelfth round the surface, as the drawing
    -- has (`--d-line`): what tells a dark dock from a dark window under it.
    -- The fill replaces rather than blends, so the inner shape leaves a
    -- ring of the outer one.
    --
    -- At Appearance's Transparency (`TINTED`, above): opaque when it is
    -- off, the tint's own alpha under glass, and a quarter clear tinted.
    --
    -- Floating and magnified, the lens draws the pill as wide as the grown
    -- row (`lens`, below), as a dock widens under the pointer; the whole
    -- width has room for it, and keeps its own.
    if not (FLOATING and lens_drawing()) then paint_ground(g, 0, 0, self.w, self.h, win) end

    -- Centred in the whole width, as the floating dock is on the screen - or
    -- from its start, as Appearance's Alignment says (`dock.offset`).
    local off = dock.offset(ALIGN, length(),
                            dock.layout(items, gfx.measure("Kosmos"), SQUARE), FLOATING)
    local cy = UPRIGHT and self.w // 2 or self.h // 2

    -- While the icons are magnified, the lens above draws them all
    -- (`lens`, below), and the dock only its ground. Which of the two
    -- this paint was is kept, for the lens to say as it closes.
    dock_drew_icons = not lens_drawing()

    for _, it in ipairs(lens_drawing() and {} or shown) do
      local x = it.x + off

      if it.kind == "app" and it.name == dragged then
        goto next_cell                    -- drawn under the pointer, below
      end

      paint_cell(g, it, x, cy, dock.ICON)

      ::next_cell::
    end

    if dragged and drag.at.y >= -dock.REMOVE_ABOVE then
      if UPRIGHT then
        g:icon(cy - dock.ICON // 2, drag.at.x + off - dock.ICON // 2,
               drag.icon .. ".png", dock.ICON, 150)
      else
        g:icon(drag.at.x + off - dock.ICON // 2, cy - dock.ICON // 2 - 3,
               drag.icon .. ".png", dock.ICON, 150)
      end
    end

    if ONEBAR then tray_paint(g, self) end

    self.offset = off
    kosmos_at = items[1] and items[1].x + off or nil
  end

  function dock_open_launcher()
    -- Open already - the Windows key a second time - and so closed: a press
    -- on the button never gets here then, since the window manager closes a
    -- popup on a press outside it and goes no further.
    if launcher_open and launcher_handle then
      fs.send("/Running/wm", { type = "close", window = launcher_handle })
      print("deskbar: the launcher closed")
      return
    end

    launcher_asked = sys.ticks()
    fs.send("/Running/wm", { type = "launch", program = "launchpad" })
    print("deskbar: the launcher asked for")
    win.dirty = true
  end

  --
  -- **A press on an icon is held until it is let go** (`roadmap.md`, the
  -- dock arranged by hand): moved more than a few pixels it is a drag, and
  -- let go it is dropped (`dock.drop`) - moved, kept, taken out, let go of;
  -- let go where it was pressed it is a click, and does what a click does.
  -- So a click acts on the release, which is what lets a press become a
  -- drag without opening what it pressed on.
  --
  local DRAG_FROM = 6
  local kosmos_held = nil

  --
  -- On a side, `x` and `y` arrive as they are and are turned here into a
  -- place along the dock and a distance into it (`along`, `away`), so the
  -- drag and the drop below are the bottom dock's own.
  --
  function bar:mouse(action, px, py)
    -- The one bar's tray first: a click, held from the press to the
    -- release, as the strip's indicators are.
    if ONEBAR and not drag and (tray_held.click_key ~= nil
                                or (action == "press" and tray_target(px, py))) then
      return ui.click(tray_held, action, px, py, tray_target)
    end

    local x, y = along(px, py), away(px, py)

    if action == "move" and drag then
      if not drag.at and math.abs(x - drag.px) <= DRAG_FROM and math.abs(y - drag.py) <= DRAG_FROM then
        return false
      end

      if not drag.at then print("deskbar: dragging " .. drag.name) end

      drag.at = { x = x - (self.offset or 0), y = y }

      -- Held above the dock: what letting go there does, said over it.
      if drag.at.y < -dock.REMOVE_ABOVE and drag.pinned then
        show_tip_text("Remove from Dock", on_screen(x))
      elseif dock_tip_hide then
        dock_tip_hide()
      end

      return true
    end

    -- The Kosmos button: the launcher, on the release over it.
    if action == "release" and kosmos_held then
      kosmos_held = nil

      local it = hit_at(x)

      if it and it.kind == "kosmos" and y >= 0 and y < (UPRIGHT and self.w or self.h) then
        dock_open_launcher()
      end

      return true
    end

    if action == "release" and drag then
      local d = drag

      drag = nil

      if dock_tip_hide then dock_tip_hide() end

      if d.at then
        local new, what = dock.drop(pins, items, d.name, d.at.x, d.at.y)

        if what then save_pins(new, what, d.name) end

        return true
      end

      act(d.item)
      return true
    end

    if action ~= "press" then return false end

    if dock_tip_hide then dock_tip_hide() end

    local it = hit_at(x)

    if not it then return false end

    --
    -- **The Kosmos button opens the launcher** - every application, as a
    -- grid with its search, above the dock (`launchpad`, which reads where
    -- from `anchor` below). A press while it is open never arrives here:
    -- the window manager closes a popup on a press outside it and stops
    -- there, so a second press closes it. The menu it used to open is the
    -- right button's (`on_context`).
    --
    if it.kind == "kosmos" then
      kosmos_held = true
      return true
    end

    drag = { item = it, name = it.name, icon = it.icon, pinned = it.pinned,
             px = x, py = y }
    return true
  end

  -- What a click on an application's icon does (`dock.action`).
  function act(it)
    local what, arg = dock.action(it)

    if what == "launch" and it.offered then
      -- Offered by the package server: the window manager brings it and
      -- opens it, and the dock shows it coming (`docs/packages.md` P6).
      fs.send("/Running/wm", { type = "launch", program = arg, wait = false })
      print(("deskbar: the dock's %s is offered, so installed and launched"):format(arg))
    elseif what == "launch" and it.absent then
      -- Nothing to start: said where the press was, and nothing asked.
      local attrs = programs[it.name]
      local title = (attrs and attrs.title) or tostring(it.title or it.name)

      show_tip_text(title:sub(1, 1):upper() .. title:sub(2) .. " is not installed",
                    on_screen((bar.offset or 0) + it.x + it.w // 2))
      print("deskbar: the dock's " .. arg .. " is not installed, so not launched")
    elseif what == "launch" then
      -- Without waiting for it to start, as the bar's own launch does: a
      -- click on the dock waited for the application until 0.11.
      fs.send("/Running/wm", { type = "launch", program = arg, wait = false })
      print("deskbar: the dock launched " .. arg)
    elseif what == "raise" or what == "minimise" then
      -- Drawn on this press from what is known, as the bar's buttons are.
      for _, other in ipairs(running) do
        if other.handle == arg then
          other.focused = (what == "raise") or nil
          other.hidden = (what == "minimise") or nil
        elseif what == "raise" then
          other.focused = nil
        end
      end

      if not fs.send("/Running/wm", { type = what, window = arg }) then refresh() end
    end

    return true
  end

  -- The right button on the Kosmos button: the Deskbar's menu, with
  -- Restart and Shut Down, until quick settings hold those (step 5).
  function bar:on_context(px, py)
    -- The tray has no menu of its own; nor is it the dock's between icons.
    if ONEBAR and bar.tray and dock.tray_hit(bar.tray, px, py or 0) then return false end

    local it = hit_at(along(px, py or 0))

    if it and it.kind == "kosmos" then
      open_kosmos_menu()
      return true
    end

    --
    -- **An application's own menu**, as macOS's dock has: Open, or Show
    -- when it runs; Keep in Dock or Remove from Dock; Quit when it runs.
    --
    if it and it.kind == "app" then
      local rows = {}

      rows[#rows + 1] = it.running
        and { text = "Show", on_choose = function()
                local what, arg = dock.action(it)

                if what == "minimise" then what = "raise" end
                if what == "raise" then fs.send("/Running/wm", { type = "raise", window = arg }) end
              end }
        or { text = "Open", on_choose = function()
               fs.send("/Running/wm", { type = "launch", program = it.name })
             end }

      rows[#rows + 1] = it.pinned
        and { text = "Remove from Dock", on_choose = function()
                save_pins(dock.unpin(pins, it.name), "removed", it.name)
              end }
        or { text = "Keep in Dock", on_choose = function()
               save_pins(dock.pin(pins, it.name), "kept", it.name)
             end }

      if it.running then
        rows[#rows + 1] = { text = "Quit", on_choose = function()
          for _, w_ in ipairs(it.windows or {}) do
            if w_.handle then fs.send("/Running/wm", { type = "close", window = w_.handle }) end
          end
        end }
      end

      dock_menu((self.offset or 0) + it.x, rows)
      print(("deskbar: the menu of %s, %d rows"):format(it.name, #rows))
      return true
    end

    --
    -- **The dock's own menu**, on the dock between its icons, as macOS's
    -- has (Diego, 6 December 2026, with a picture of it; `docs/
    -- dockposition.html`): Position on Screen, and the rest of its
    -- settings in Appearance. A position chosen here is kept where
    -- Appearance keeps it, and the Deskbar starts again there.
    --
    if not it then
      local here = along(px, py or 0)
      local function to(edge)
        return function()
          local ok, why = prefs.open("appearance", { dock_edge = "bottom" }):set("dock_edge", edge)

          print(("deskbar: the dock's menu put it on the %s edge%s"):format(edge,
                ok and "" or (", not kept: " .. tostring(why))))
          if edge ~= EDGE then leaving = { bar_word(), style_word(), DOCK_SIZE, edge } end
        end
      end

      local rows = {
        { text = "Position on Screen", submenu = {
            { text = "Left", mark = EDGE == "left", on_choose = to("left") },
            { text = "Bottom", mark = EDGE == "bottom", on_choose = to("bottom") },
            { text = "Right", mark = EDGE == "right", on_choose = to("right") } } },
        { separator = true },
        { text = "Dock Settings…", on_choose = function()
            fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/preferences.lua",
                                     args = "appearance" })
          end },
      }

      dock_menu(here, rows)
      print(("deskbar: the dock's menu, on the %s edge: Position on Screen, Dock Settings…"):format(EDGE))
      return true
    end

    return false
  end

  --
  -- **Where the launcher goes**: the middle of the dock's top edge, on the
  -- screen, which `launchpad` centres its grid over - the Kosmos button,
  -- Super and Space, and anything else that opens it alike. On a side, the
  -- top of its inner edge, which the grid opens beside (`launchgrid.panel`).
  --
  win:publish("anchor", function()
    if EDGE == "left" then return ("%d,%d"):format(win.origin_x + win.w, win.origin_y) end
    if EDGE == "right" then return ("%d,%d"):format(win.origin_x, win.origin_y) end

    return ("%d,%d"):format(win.origin_x + win.w // 2, win.origin_y)
  end)

  --
  -- **A name over the icon under the pointer** (Diego, 3 October: "hovering
  -- over the icons in the dock app icons should tell the name of the app",
  -- and a picture of macOS's): a dark pill with the name in white, centred
  -- over the icon, a small arrow down to it - a *tip* window, which the
  -- window manager shows and nothing else. The application's own name
  -- (`kosmos: name`), not its window's title. The window manager tells the
  -- dock where the pointer is while it is over it, and -1 when it leaves.
  --
  local tip, tip_for = nil, nil
  local TIP_H, TIP_ARROW, TIP_IN = 26, 6, 12

  local function tip_name(it)
    local attrs = programs[it.name]

    if attrs and attrs.title and attrs.title ~= "" then return attrs.title end

    local name = tostring(it.title or it.name)

    return name:sub(1, 1):upper() .. name:sub(2)
  end

  local function hide_tip()
    if tip then
      tip:close()
      tip, tip_for = nil, nil
    end
  end

  local show_tip_at

  local function show_tip(it)
    if tip and tip_for == it then return end

    local name = tip_name(it)

    if it.offered then
      name = ("Install %s (%s)"):format(name,
             menudata.size_of(packages.to_bring(it.offered)))
    elseif it.absent then
      name = name .. " is not installed"
    elseif it.update == "waiting" then
      name = name .. " - waiting to update"
    elseif it.update == "stale" then
      name = name .. " - not updated; click to try again"
    elseif type(it.update) == "number" then
      name = ("%s - updating, %s"):format(name, tostring(it.update_words or ""))
    end
    show_tip_at(name, on_screen((bar.offset or 0) + it.x + it.w // 2), it)
  end

  -- Any words over the dock, centred on `centre` - "Remove from Dock" over
  -- an icon held above it.
  function show_tip_text(text, centre)
    if tip and tip_for == text then return end

    show_tip_at(text, centre, text)
  end

  --
  -- `centre` is a place on the screen along the dock: over the icon at the
  -- bottom, and beside it on a side - the arrow pointing at the dock, and
  -- clear of the tallest a magnified icon grows.
  --
  function show_tip_at(name, centre, what)
    hide_tip()

    local lift = 4 + (magnify > 0 and math.ceil(dock.ICON * magnify / 100) or 0)
    local pill = gfx.measure(name) + 2 * TIP_IN
    local w, h, x, y

    if EDGE == "bottom" then
      w, h = pill, TIP_H + TIP_ARROW
      x, y = centre - w // 2, win.origin_y - h - lift
    else
      w, h = pill + TIP_ARROW, TIP_H
      x = EDGE == "left" and (win.origin_x + win.w + lift) or (win.origin_x - w - lift)
      y = centre - h // 2
    end

    tip = ui.window{ title = "Deskbar tip", w = w, h = h, x = x, y = y, tip = true }

    if not tip then return end

    tip_for = what

    local face = ui.view{ x = 0, y = 0, w = w, h = h }

    function face:draw(g)
      g:fill(0, 0, self.w, self.h, 0x00000000)

      local back = theme.overlay
      -- The pill's own place in the tip: the arrow takes the side that
      -- faces the dock.
      local px = (EDGE == "left") and TIP_ARROW or 0
      local pw = (EDGE == "bottom") and self.w or (self.w - TIP_ARROW)

      -- A hairline round it, as the dock has, for a dark window behind.
      g:fill_round(px, 0, pw, TIP_H, 0x30ffffff, TIP_H // 2)
      g:fill_round(px + 1, 1, pw - 2, TIP_H - 2, back, TIP_H // 2 - 1)

      if EDGE == "left" then
        g:triangle(TIP_ARROW, TIP_H // 2 - TIP_ARROW, TIP_ARROW, TIP_H // 2 + TIP_ARROW,
                   0, TIP_H // 2, back)
      elseif EDGE == "right" then
        g:triangle(pw, TIP_H // 2 - TIP_ARROW, pw, TIP_H // 2 + TIP_ARROW,
                   self.w, TIP_H // 2, back)
      else
        g:triangle(self.w // 2 - TIP_ARROW, TIP_H, self.w // 2 + TIP_ARROW, TIP_H,
                   self.w // 2, TIP_H + TIP_ARROW, back)
      end

      g:text(px + TIP_IN, (TIP_H - gfx.font.h) // 2, name, theme.overlay_text, back)
    end

    tip:add(face)
    tip:paint()
    print("deskbar: tip " .. name)
  end

  --
  -- **The icons magnified under the pointer** (`dock.magnify`; Diego, 8
  -- November: "the magnification animation of icons on the bottom bar when
  -- moving the mouse over the icons"). The grown icons stand taller than
  -- the dock, and a window draws only inside itself, so they are drawn by a
  -- *lens*: a tip window - shown and nothing else, every press going
  -- through it to what is under it - over the dock and the room above it,
  -- wide enough for the row grown at both ends. While it is up the dock
  -- draws its ground and nothing on it, and a press on the dock is matched
  -- against the cells as the lens draws them, so what is pressed is what
  -- is seen under the pointer.
  --
  -- It grows over about a tenth of a second as the pointer arrives and
  -- settles back as it leaves, and then closes, the dock drawing its icons
  -- again first. Only the lens is drawn while the pointer moves, a few
  -- hundred pixels by a hundred and some: the dock and everything behind
  -- it stay as they are.
  --
  local lens, lens_px, lens_cells = nil, nil, nil
  local lens_amount, lens_want = 0, 0       -- how grown now, and going to
  local lens_last, lens_peak_said = nil, nil
  local lens_closing = false
  local LENS_TIME = counter_hz // 10        -- nought to all of it

  local function lens_peak() return 1 + magnify / 100 end

  function lens_drawing() return lens ~= nil and lens.painted == true end

  function lens_redraw() if lens then lens.dirty_px = true end end

  -- The cells a press matches: the grown ones while the lens shows them.
  function hit_at(x)
    if lens_drawing() and lens_cells then
      local it = dock.hit(lens_cells, x - (bar.offset or 0))

      return it and it.orig or nil
    end

    return dock.hit(items, x - (bar.offset or 0))
  end

  -- Where the lens is on the screen, and its size: the dock's top less the
  -- tallest a grown icon stands over it, and the dock's width and a margin
  -- for the row's growth either side, onto the screen.
  --
  -- On a side the same, turned: beside the dock on its inner side, as wide
  -- as the dock and the lift, as tall as the dock and its growth either end.
  --
  local function lens_box()
    local lift = math.ceil(dock.ICON * (lens_peak() - 1)) + 6
    local spare = math.ceil((lens_peak() - 1) * (dock.CELL + dock.GAP) * dock.REACH)

    if UPRIGHT then
      local y0 = math.max(0, win.origin_y - spare)
      local y1 = math.min(sh * 100 // (win.pct or 100), win.origin_y + win.h + spare)
      local x0 = EDGE == "left" and win.origin_x or (win.origin_x - lift)

      return x0, y0, win.w + lift, y1 - y0, lift
    end

    local x0 = math.max(0, win.origin_x - spare)
    local x1 = math.min(W * 100 // (win.pct or 100), win.origin_x + win.w + spare)

    return x0, win.origin_y - lift, x1 - x0, H + lift, lift
  end

  -- **Said as the lens closes: whether the dock's last paint drew its
  -- icons.** If it did not, the dock is left empty on the screen until
  -- something repaints it - which on a quiet desktop is the pointer coming
  -- back (Diego, 20 November; `testing.md` 18.939). Said rather than
  -- looked for in a picture, since the bar's once-a-second repaint comes
  -- whenever its loop wakes, and a test's own traffic wakes it.
  local function close_lens()
    if lens then
      lens:close()
      if lens.pct == win.pct then
        print("deskbar: the icons settled, the dock drawn "
              .. (dock_drew_icons and "with them" or "without them"))
      end
    end

    lens, lens_cells, lens_px, lens_amount, lens_want = nil, nil, nil, 0, 0
    lens_closing, lens_peak_said = false, nil
    lens_live = false
    pace_breathing()
  end

  -- The lens and the tip were placed for the scale they opened at. True when
  -- a new one has just put them away.
  local function outgrown()
    local old = false

    if tip and tip.pct ~= win.pct then hide_tip() old = true end
    if lens and lens.pct ~= win.pct then
      close_lens()
      print("deskbar: a new scale, the lens put away")
      old = true
    end

    return old
  end

  local function open_lens()
    local lx, ly, lw, lh, lift = lens_box()

    lens = ui.window{ title = "Deskbar lens", w = lw, h = lh, x = lx, y = ly, tip = true }

    if not lens then return end

    local face = ui.view{ x = 0, y = 0, w = lw, h = lh }

    function face:draw(g)
      g:fill(0, 0, self.w, self.h, 0x00000000)

      local cells = lens_px and dock.magnify(items, lens_px, 1 + (lens_peak() - 1) * lens_amount)
                    or items

      lens_cells = cells

      -- The dock's coordinates in the lens's: where its row starts along
      -- it, and its middle across it. On a side the row runs down the lens,
      -- and the dock is at the lens's left edge on the left, past the lift
      -- on the right.
      local start = UPRIGHT and (win.origin_y - ly) or (win.origin_x - lx)
      local ox = start + (bar.offset or 0)
      local cy = UPRIGHT and ((win.origin_x - lx) + win.w // 2) or (lift + H // 2)
      local long = UPRIGHT and win.h or win.w

      -- Floating, the pill under the grown row: never narrower than the
      -- dock, and wider by what the row grew at either end.
      if FLOATING and #cells > 0 then
        local last = cells[#cells]
        local left = math.min(ox + cells[1].x - dock.PAD, start)
        local right = math.max(ox + last.x + last.w + dock.PAD, start + long)

        left, right = math.max(0, left), math.min(UPRIGHT and self.h or self.w, right)

        if UPRIGHT then
          paint_ground(g, win.origin_x - lx, left, win.w, right - left, lens)
        else
          paint_ground(g, left, lift, right - left, H, lens)
        end
      end

      for _, it in ipairs(cells) do
        paint_cell(g, it, ox + it.x, cy, it.size or dock.ICON)
      end
    end

    lens:add(face)
    lens.face = face

    -- Passes come at the frame's rate while it lives, so it grows, follows
    -- and settles without waiting for the next thing to happen.
    lens_live = true
    pace_breathing()
    print(("deskbar: a lens over the dock at %d,%d %dx%d"):format(lx, ly, lw, lh))
  end

  -- A pass of it, from the dock's frame (`dock_frame`): grown or settled a
  -- step, drawn, and closed once settled. True while it still moves.
  local function lens_frame()
    if outgrown() then return true end

    -- Closed, and true: the pass that closes the lens repaints the dock,
    -- with nothing over it now - a close from `lens_hover` (magnifying
    -- turned off, a drag begun) included.
    if lens_closing then
      close_lens()
      return true
    end

    if not lens then return false end

    wmproto.poll(lens.handle, 0)

    local now = sys.ticks()
    local step = lens_last and (now - lens_last) / LENS_TIME or 0

    lens_last = now

    if lens_amount < lens_want then
      lens_amount = math.min(lens_want, lens_amount + step)
    elseif lens_amount > lens_want then
      lens_amount = math.max(lens_want, lens_amount - step)
    end

    if lens.dirty_px or lens_amount ~= lens.drawn_amount then
      lens.dirty_px = false
      lens.drawn_amount = lens_amount
      lens:paint()

      if not lens.painted then
        lens.painted = true
        win.dirty = true                  -- the dock without its icons now
      end
    end

    -- Said once it has grown, for what is under the pointer.
    if lens_amount >= 1 and lens_cells and lens_px then
      local under = dock.hit(lens_cells, lens_px)

      if under and under.kind == "app" and lens_peak_said ~= under.name then
        lens_peak_said = under.name
        print(("deskbar: magnified %s to %d px"):format(under.name, under.size or 0))
      end
    end

    -- **The dock its icons again first, and the lens gone the pass after.**
    -- Not painted any more, so the repaint this pass asks for (true) draws
    -- the dock's ground and icons under the lens, which shows the same row
    -- at rest - and the lens closes on the next pass, with no frame that
    -- shows neither. This said `win.dirty = true`, which the kit never
    -- reads, and left `painted` set: the repaint drew the dock empty, the
    -- lens closed over nothing, and the dock was gone until the pointer
    -- came back over it (Diego, 20 November; `testing.md` 18.939).
    if lens_amount <= 0 and lens_want <= 0 then
      lens.painted = false
      lens_closing = true
      return true
    end

    return lens_amount ~= lens_want
  end

  -- The pointer over the dock at `x`, or away (-1).
  local function lens_hover(x)
    if magnify <= 0 or (drag and drag.at) then
      if lens then
        win.dirty = true
        lens_closing = true
      end

      return
    end

    if x >= 0 then
      if not lens then
        lens_last = nil
        open_lens()
      end

      lens_closing = false
      lens_px = x - (bar.offset or 0)
      lens_want = 1
      if lens then lens.dirty_px = true end
    else
      lens_want = 0
    end
  end

  win.on_hover = function(_, px, py)
    -- Away is -1, -1 on every edge; along the row otherwise.
    local x = (px or -1) < 0 and -1 or along(px, py or 0)

    if outgrown() then win.dirty = true end
    lens_hover(x)

    local it = (x >= 0) and hit_at(x) or nil

    if it and it.kind == "app" then
      show_tip(it)
    else
      hide_tip()
    end

    return false
  end

  -- The magnified cells, to read: `name x w size` each, in the dock's
  -- coordinates, or nothing while there is no lens.
  win:publish("magnified", function()
    if not (lens_drawing() and lens_cells) then return "" end

    local out = {}

    for _, it in ipairs(lens_cells) do
      if it.kind == "app" then
        out[#out + 1] = ("%s %d %d %d"):format(it.name, it.x + (bar.offset or 0), it.w, it.size or 0)
      end
    end

    return table.concat(out, "; ")
  end)

  dock_lens_frame = lens_frame

  wmproto.track(win.handle, true)
  dock_tip_hide = hide_tip

  --
  -- **What is pinned, and where each cell is**, to read - and `pin` to add
  -- one at the end: the launcher grid's Add to Dock, and `setprop
  -- /Running/Deskbar/pin music` by hand.
  --
  win:publish("pins", function() return table.concat(pins, ",") end)

  win:publish("pin", function() return "" end, function(v)
    local name = tostring(v)

    if name ~= "" then save_pins(dock.pin(pins, name), "kept", name) end
  end)

  -- And `unpin` to take one out, as dragging it off the dock does.
  win:publish("unpin", function() return "" end, function(v)
    local name = tostring(v)

    if name ~= "" then save_pins(dock.unpin(pins, name), "removed", name) end
  end)

  win:publish("cells", function()
    local out = {}

    for _, it in ipairs(items) do
      out[#out + 1] = ("%s %d %d"):format(it.kind == "app" and it.name or it.kind,
                                          it.x + (bar.offset or 0), it.w)
    end

    return table.concat(out, "; ")
  end)

  --
  -- **The strip across the top**: the time and the date at the left, the
  -- indicators at the right, in the desktop's own words' colour over the
  -- wallpaper - a shadow under each so they read on a light picture too.
  --
  local strip = ui.view{ x = 0, y = 0, w = topstrip and topstrip.w or W, h = dock.STRIP_H }

  local function shadowed(g, x, y, text, ink)
    g:text(x + 1, y + 1, text, 0x80000000)
    g:text(x, y, text, ink)
  end

  function strip:draw(g)
    g:fill(0, 0, self.w, self.h, 0x00000000)

    local ink = theme.desktop_text or 0xffffffff
    local ty = (self.h - gfx.font.h) // 2
    local ly = (self.h - LINE) // 2
    local time = heard.now and clock.time_string(heard.now) or ""
    local date = heard.now and clock.date_string(heard.now) or ""

    shadowed(g, 18, ty, time, ink)
    shadowed(g, 18 + gfx.measure(time) + 10, ty, date, ink)
    self.clock_w = 18 + gfx.measure(time) + 10 + gfx.measure(date)

    --
    -- The indicators, from the strip's right end leftwards, 14 between
    -- each (`indicator_pieces`): the battery and its percentage, the sound,
    -- the VPN, the network, USB and its count, the bell - a dot on it while
    -- something said has not been looked at (Diego, 8 October: "put the
    -- notification status symbol to the right beside the network icons and
    -- else") - and who is reaching this machine. Each one's place is kept
    -- for `strip_target`, and three are said when they move, so a suite
    -- can press them.
    --
    local x = self.w - 18

    for _, key in ipairs(PIECE_KEYS) do self[key .. "_x"] = nil end

    for _, p in ipairs(indicator_pieces(true)) do
      x = x - p.w
      draw_piece(g, p, x, ly, ty, ink, shadowed)
      self[p.key .. "_x"] = x

      local name = SAID_AT[p.key]

      if name and self[p.key .. "_said"] ~= x then
        self[p.key .. "_said"] = x
        print(("deskbar: the %s at %d"):format(name, x))
      end

      x = x - 14
    end

    say_reach(self)
  end

  -- What is under `x` on the strip and what a click there opens, as the
  -- bar's indicators do: `key, act`, or nil. Done on the release over it.
  local function strip_target(x)
    local function near(at_) return at_ and x >= at_ - 6 and x < at_ + LINE + 6 end

    if near(strip.bell_x) then return "bell", open_history end
    if strip.tune_x and x >= strip.tune_x and x < strip.tune_x + tune.width() then
      return tune.target(x - strip.tune_x)
    end

    local reach, reach_act = reach_at(strip, x)

    if reach then return reach, reach_act end
    if near(strip.volume_x) then return "volume", open_quick end
    if near(strip.network_x) then return "network", network_click(heard.network) or open_quick end
    if near(strip.wifi_x) then return "wifi", network_click(heard.wifi) end
    if near(strip.bluetooth_x) then return "bluetooth", open_bluetooth end
    if near(strip.vpn_x) then return "vpn", function() vpn_menu(strip.vpn_x) end end
    if strip.usb_x and x >= strip.usb_x - 6 and x < strip.usb_x + LINE + 20 then return "usb", open_usb end
    if near(strip.battery_x) then return "battery", open_quick end
    if strip.update_x and x >= strip.update_x - 6 and x < strip.update_x + LINE + 40 then
      return "update", open_quick
    end
    if x < (strip.clock_w or 0) + 16 then return "clock", open_history end

    return nil
  end

  local strip_held = {}

  if topstrip then
    topstrip:add(strip)
    topstrip:paint()
  end

  --
  -- **The strip is served from the dock's loop** - one process, two windows,
  -- and the kit's loop polls one: its presses asked for without waiting, and
  -- it is painted again when what it shows has changed. And the dock asks
  -- for the width its cells want, outside its own draw.
  --
  local strip_said = {}   -- what the strip last showed, field by field

  function dock_frame(self)
    if tip then wmproto.poll(tip.handle, 0) end

    -- The pins looked for again, every five seconds (`look_for_pins`).
    if sys.ticks() - (absent_asked or 0) > 5 * counter_hz and look_for_pins() then
      lay_out()
      win.dirty = true
    end

    local lens_moving = dock_lens_frame and dock_lens_frame() or false

    if topstrip then
      local reply = wmproto.poll(topstrip.handle, 0)

      if reply and reply.events then
        for _, ev in ipairs(reply.events) do
          if ev.type == "mouse" and (ev.action == "press" or ev.action == "release") then
            ui.click(strip_held, ev.action, ev.x or 0, ev.y or 0, strip_target)
          end
        end
      end

      --
      -- Whether anything the strip shows has changed, field by field
      -- against what it last showed. This was the seven of them joined
      -- into a fresh string, twelve times a second while a program
      -- breathes, only to be compared (`cleanup.md` finding 83).
      --
      local S = strip_said
      local time = heard.now and clock.time_string(heard.now) or ""
      local count = news()
      local percent = heard.battery and heard.battery.percent or ""
      local blue = heard.bluetooth and heard.bluetooth.on and #heard.bluetooth.names
      local ports = heard.usb and heard.usb.count

      if time ~= S[1] or count ~= S[2] or heard.level ~= S[3]
         or heard.muted ~= S[4] or heard.network ~= S[5] or percent ~= S[6]
         or theme.desktop_text ~= S[7] or update_progress ~= S[8]
         or update_banner ~= S[9] or heard.wifi ~= S[10] or tune.now ~= S[11]
         or (tune.now and tune.now.paused) ~= S[12]
         or blue ~= S[13] or ports ~= S[14] then
        S[1], S[2], S[3], S[4] = time, count, heard.level, heard.muted
        S[5], S[6], S[7] = heard.network, percent, theme.desktop_text
        S[8], S[9], S[10] = update_progress, update_banner, heard.wifi
        S[11], S[12] = tune.now, tune.now and tune.now.paused
        S[13], S[14] = blue, ports
        topstrip:paint()
      end
    end

    if wanted_w and wanted_w ~= (UPRIGHT and self.h or self.w) then
      local w = wanted_w

      wanted_w = nil

      -- Upright, its height follows its cells and its width is the dock's.
      if UPRIGHT then self:resize(H, w) else self:resize(w, H) end
      return true
    end

    return lens_moving
  end
end

win:add(bar)

--------------------------------------------------------------------------
-- Startup items are the window manager's now (`docs/pewter.md` P1): it
-- opens what Preferences' Startup page ticked, and `maild` and `autod`,
-- once this window is up - as this file did - or, when the desktop was
-- started at boot, once its programs have arrived, and the loader lists
-- them as they start.
--------------------------------------------------------------------------

-- **A task button's tip**, on the bar without a dock: the window's title
-- when the button is too narrow for it, and what went wrong or how far an
-- install has come, which the button shows only as a mark.
if not DOCKED then
  local wmproto = use("/Kosmos/Libraries/wmproto.lua")
  local tip, tip_text = nil, nil
  local TIP_H, TIP_IN = 24, 10

  local function hide()
    if tip then tip:close() end
    tip, tip_text = nil, nil
  end

  local function words(s)
    local w_ = s.w_
    local title = tostring(w_.title or "")

    if w_.count then return ("%s, %d windows"):format(title, w_.count) end
    if w_.failed then return title .. " did not start" end
    if w_.installing then
      return ("Installing %s, %d%%"):format(title, math.floor(w_.installing * 100))
    end
    if s.w < TASK_TITLE_W or ui.fitted(title, s.w - ICON - 12) ~= title then return title end
    return nil
  end

  local function show(text, centre)
    if tip and tip_text == text then return end
    hide()

    local w = gfx.measure(text) + 2 * TIP_IN
    local y = (win.origin_y > 0) and (win.origin_y - TIP_H - 4) or (win.origin_y + win.h + 4)

    tip = ui.window{ title = "Deskbar tip", w = w, h = TIP_H, x = centre - w // 2, y = y, tip = true }
    if not tip then return end
    tip_text = text

    local face = ui.view{ x = 0, y = 0, w = w, h = TIP_H }

    function face:draw(g)
      g:fill_round(0, 0, self.w, self.h, theme.overlay, 6)
      g:text(TIP_IN, (TIP_H - gfx.font.h) // 2, text, theme.overlay_text, theme.overlay)
    end

    tip:add(face)
    tip:paint()
  end

  win.on_hover = function(_, x, _)
    if x >= 0 then
      for _, s in ipairs(task_spans()) do
        if x >= s.x and x < s.x + s.w then
          local text = words(s)

          if text then show(text, win.origin_x + s.x + s.w // 2) else hide() end
          return false
        end
      end
    end

    hide()
    return false
  end

  wmproto.track(win.handle, true)

  function dock_frame()
    if tip then wmproto.poll(tip.handle, 0) end
    return false
  end
end

-- Repainted every pass while a program breathes on the bar - the passes
-- themselves come twelve times a second then (`pace_breathing`) - and on
-- its own reasons otherwise.
--
-- And the dock's own work (`dock_frame`, above), and a new place for the bar
-- once the write that asked for it has been answered.
--
--
-- **Where each window's button is, told to the window manager** - which
-- draws the minimise outline into it (`docs/astra.md` A5, `wm/motion.lua`)
-- and has no other way to know. `handle x y w h` in this window, a comma
-- between buttons - text, so forty of them fit a message - sent when it
-- changes and not otherwise.
--
local places_sent = nil

local function send_places()
  local list = {}

  if dock_places then
    dock_places(list)
  else
    for _, s in ipairs(task_spans()) do
      for _, row in ipairs(s.w_.group and s.w_.windows or { s.w_ }) do
        if row.handle then list[#list + 1] = { row.handle, s.x, 0, s.w, bar.h } end
      end
    end
  end

  while #list > 48 do list[#list] = nil end

  local said = {}

  for i, e in ipairs(list) do said[i] = table.concat(e, " ") end

  local key = table.concat(said, ",")

  if key == places_sent then return end

  places_sent = key
  fs.send("/Running/wm", { type = "places", window = win.handle, list = key })
end

win.on_frame = function(self)
  send_places()

  if leaving then
    local to = leaving

    leaving = nil
    again(to[1], to[2], to[3], to[4])
    return false
  end

  local more = dock_frame and dock_frame(self) or false

  return any_starting() or more
end

--
-- **A speaker plugged in or pulled out, said** (`docs/usbaudio.md` U5, as
-- `docs/usbaudio.html` draws it). The audio server pulses this window when
-- its list of devices changes; the list is asked for then, set against the
-- one before, and a device that came or went is a notification - with
-- where the sound is playing now, since that is what a person wants to
-- know. Here because the Deskbar is the one program every session has, as
-- for `audio.restore()` above: Mixer need not be open for it to be said.
-- The list at the start is taken as it is, unsaid.
--
do
  local audio = use("/Kosmos/Libraries/audio.lua")
  local notify = use("/Kosmos/Libraries/notify.lua")
  local before = {}

  local function present()
    local out, playing = {}, nil

    for _, d in ipairs(audio.devices() or {}) do
      if d.kind == "usb" then out[d.name] = true end
      if d.playing then playing = d.name end
    end

    return out, playing
  end

  local function told()
    local now, playing = present()
    local where = playing or "nothing"

    for name in pairs(now) do
      if not before[name] then
        notify.post{ title = name,
                     body = playing == name and "Plugged in. Sound is playing here."
                            or ("Plugged in. Sound stays on " .. where .. ".") }
        print("deskbar: told that " .. name .. " was plugged in; playing on " .. where)
      end
    end

    for name in pairs(before) do
      if not now[name] then
        notify.post{ title = name .. " unplugged", body = "Sound is playing on " .. where .. "." }
        print("deskbar: told that " .. name .. " was unplugged; playing on " .. where)
      end
    end

    before = now
  end

  local ok, why = pcall(function()
    local code, door = win:watch_code(told)

    if not code then error(door) end

    local watched, no = audio.watch(code, door)

    pcall(sys.release, door)
    if not watched then win:drop_code(code) error(no) end
    before = present()
    print("deskbar: told of sound devices")
  end)

  if not ok then print("deskbar: not told of sound devices: " .. tostring(why)) end
end

-- The first second at once, after the first picture (`heard`, above): a
-- pass a tick from now rather than a second, which `pace_breathing` puts
-- back when the tick has listened.
win.poll_wait_ticks = 1

win:run()
