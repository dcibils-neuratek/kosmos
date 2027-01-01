-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon sandboxes
-- kosmos: name Linux
-- kosmos: section none
-- kosmos: about Alpine Linux in a sandbox, its screen in a Kosmos window
-- kosmos: folders Sandboxes/Images read, Sandboxes/linux, Sandboxes/linux.img, Sandboxes/linux.img.ready, Downloads
-- kosmos: needs sandboxes
-- Opened from its card in Sandboxes, or by name.
--
-- **Linux in a Kosmos window** (`docs/linux.md`, `docs/linux.html`): Alpine
-- in a sandbox, a web browser on it, its screen in this window.
--
-- Diego, 14 October 2026: "can we prioritize linux on kosmos so we can run
-- a web browser ?" - in `cage`, on a disk in `/Sandboxes`, 2 GB; and the
-- browser Epiphany rather than Chromium ("chrome is too big", "Your call").
--
-- **The screen** (L2): the guest draws through virtio-gpu, the sandbox's
-- monitor lays each flush into a region as Kosmos's own pixels
-- (`vmmscreen.h`), and this window wraps the region as a surface and blits
-- it when the monitor's count of frames moved - on the window's own clock,
-- never waited for. No pixel passes through this file.
--
-- **The keyboard and the pointer** (L3): each raw key and each move, press
-- and turn of the wheel over the picture, as Linux's own input events, into
-- the ring in the screen region's first page, which the monitor feeds to the
-- guest's virtio-input keyboard and tablet. Kosmos's own keys - Super and
-- its shortcuts - are the window manager's and never arrive here.
--
-- **Linux from its own disk** (L4): the first time, a disk made in
-- `/Sandboxes` and Alpine installed onto it, its progress in the header;
-- every time after, booted from it into `cage` and the browser. Its kernel's
-- modules come from the image's modloop, through a read-only share.
--
-- **Copy and paste** (`docs/clipboard.md` C10): text, between Linux and
-- Kosmos, with Linux's own keys and menus (`sandboxclip.lua`).
--
--   linux                  Linux and the browser, 1024 by 768
--   linux 1280x800         at that size (a width a multiple of 16)
--   linux --memory 512     with that much memory, in MB (2048)
--   linux --app foot       running that in `cage` rather than the browser
--   linux --packages "..." what the first run installs
--   linux --repo URL       the Alpine repository it installs from
--   linux --disk PATH      its disk (`/Sandboxes/linux.img`), --disk-mb N
--   linux --console        Linux's console on its screen, no disk (L2, L3)
--   linux --tell           and say what it does, for a test to see

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local sandboxscreen = use("/Kosmos/Libraries/sandboxscreen.lua")
local sandboxclip = use("/Kosmos/Libraries/sandboxclip.lua")
local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")
local sandboxsetup = use("/Kosmos/Libraries/sandboxsetup.lua")
local L = ui.layout

local ARGS = tostring(args or "")
local TELL = ARGS:find("--tell", 1, true) ~= nil
local CONSOLE = ARGS:find("--console", 1, true) ~= nil
-- Each key the window is given, said - for following a key from the
-- keyboard or a VNC viewer to Linux (`testing.md` 18.655).
local KEYS = ARGS:find("--keys", 1, true) ~= nil

-- `--name value`, or `--name "a value with spaces"`. The name's own `-`
-- escaped, since in a pattern it is a repetition: `disk-mb` was never found.
local function option(name)
  local n = name:gsub("%-", "%%-")

  return ARGS:match("%-%-" .. n .. "%s+\"([^\"]*)\"") or ARGS:match("%-%-" .. n .. "%s+(%S+)")
end

local SW, SH = 1024, 768

do
  local w, h = ARGS:match("(%d+)x(%d+)")

  if w then SW, SH = math.tointeger(tonumber(w)), math.tointeger(tonumber(h)) end
end

local MEMORY = math.tointeger(tonumber(option("memory") or "")) or 2048
-- `--processors N`: the guest's, one to eight. One by default: the browser
-- opened in 5.5 s with one on the M700 and 8 s with four (`testing.md` 18.1420).
local PROCESSORS = math.tointeger(tonumber(option("processors") or "")) or 1
-- Inside a D-Bus session of its own: Epiphany ends at once without one
-- ("Cannot autolaunch D-Bus without X11 $DISPLAY", the M700).
local APP = option("app") or "dbus-run-session epiphany"
-- `--pointer touch`: the pointer as a finger, for Android (`docs/android.md`).
local TOUCH = option("pointer") == "touch"
-- What the header says is running: the browser, unless `--app` names another.
local RUNNING = APP == "dbus-run-session epiphany" and "Web browser"
                or APP:match("(%S+)%s*$")
local PACKAGES = option("packages")
                 or "alpine-base eudev seatd cage wlr-randr dbus mesa-dri-gallium font-dejavu epiphany wl-clipboard"
local REPO = option("repo") or "http://dl-cdn.alpinelinux.org/alpine/v3.24"
local DISK_MB = math.tointeger(tonumber(option("disk-mb") or "")) or 4096
local IMAGE = "/Home/Sandboxes/Images/alpine"

-- Its disk: in `/Sandboxes`, its own drive, where the machine has one.
local DISK = option("disk") or sandboxes.disk_path("linux")

local function tell(text)
  if TELL then print("linux: " .. text) end
end

local W, H = SW, L.head + SH

-- The largest the picture may become: the desktop's own size, its width
-- rounded up to the 16 a screen's width is a multiple of (L5).
local MOST_W, MOST_H

do
  local display = fs.read("/Devices/screen") or {}

  MOST_W = math.max(SW, ((display.width or 1920) + 15) // 16 * 16)
  MOST_H = math.max(SH, display.height or 1080)
end

-- **One Linux**: a second opened brings the first forward and goes, rather
-- than starting a second sandbox of the same name beside it (the M700, 15
-- October 2026: three Linux windows, each redrawing at once).
do
  local open = wmproto.windows()

  for _, w in ipairs(open and open.windows or {}) do
    -- The window saying it did not start has this title too, and is not it.
    if w.title == "Linux" and w.handle
       and not tostring(w.program or ""):find("launchfail", 1, true) then
      fs.send("/Running/wm", { type = "raise", window = w.handle })
      tell("already open; brought forward")
      return
    end
  end
end

local win = ui.window{ title = "Linux", w = W, h = H, x = 80, y = 60,
                       direct = true, header = true, resizable = true }
win.takes_keys = true         -- Control-C and the rest are the guest's

-- Linux's screen in the window, and keys and the pointer into it.
local screen = sandboxscreen.new{ w = SW, h = SH, top = L.head, most_w = MOST_W, most_h = MOST_H,
                                  touch = TOUCH, name = "linux", tell = TELL, keys = KEYS }

local clip = sandboxclip.new{ screen = screen,
                              on_error = function(text) win:notice(text) end,
                              on_say = function(text) tell("clipboard: " .. text) end }

if not win or not win:surface() then
  print("linux: no window")
  return
end

--------------------------------------------------------------------------
-- What is running, and what it says.
--------------------------------------------------------------------------

local state = "Starting\u{2026}"
local say

-- Linux's life: its disk, its setup and Linux run from it (`sandboxsetup`).
local life = sandboxsetup.new{
  name = "linux", title = "Linux", disk = DISK, disk_mb = DISK_MB, image = IMAGE,
  memory = MEMORY, processors = PROCESSORS, touch = TOUCH, console = CONSOLE,
  repo = REPO, packages = PACKAGES, app = APP, running = RUNNING,
  installs = "Install Linux and browser",
  folders = {},
  screen = screen, most = ("%dx%d"):format(MOST_W, MOST_H), tell = TELL,
  on_say = function(text) say(text) end,
}

-- The meter is said with `--tell` and kept off the window
-- (`docs/uireview.md`, rule 8).
local function header_text()
  return state
end

-- The dots, at the header's right, left of the three (`hig.md` 4).
local dots = { icon = "more", w = 26, h = 26 }

local function draw_all()
  local surface = win:surface()
  local three = (win.lights and win.lights.w) or 68

  dots.x, dots.y = W - L.lights_in - three - L.head_edge - 26, (L.head - 1 - 26) // 2
  pk.header(surface, 0, 0, W, "Linux", header_text(), dots.x - 8)
  pk.iconbutton(surface, dots)

  surface:fill(0, L.head, W, H - L.head, 0xff101114)

  screen:blit(surface)

  if life:setting_up() then life:panel(surface, 0, L.head, W, H - L.head) end

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

-- What it is doing now, in the header.
function say(text)
  state = text
  tell(text)
  screen:redraw()
  draw_all()
end

--
-- **The dots** (`hig.md` 4; `docs/linux.html`, redrawn 4 December 2026):
-- Linux - Stop while it runs, Start once it is set up and stopped; Files -
-- Kosmos's Downloads in Tracker, where what Linux's browser saves lands;
-- Shortcuts at the foot. It had a menu bar drawn and nothing built.
--
local function dots_menu()
  local items = {
    { heading = true, text = "Linux" },
    { text = life.id and "Stop" or "Start",
      disabled = not life.id and not (life.stage ~= "disk" and fs.getattr(life.ready)),
      on_choose = function()
        if life.id then
          life:stop()
          say("Linux stopped")
          tell("stopped")
        elseif life:run() then
          say(RUNNING)
        end
      end },
    { heading = true, text = "Files" },
    { text = "Show Downloads", on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/tracker.lua",
                               args = "/Home/Downloads", wait = false })
    end },
    ui.shortcuts_foot(),
  }

  win:open_app_menu(dots, items)
end


if not draw_all() then return end

do
  local began = life:begin()

  if began then say(began == "console" and "Console" or began == "run" and RUNNING or "Setting up Linux") end
end

-- Moves with no button held too: Linux draws its own pointer's hover.
wmproto.track(win.handle, true)

while win.running do
  life:tick()
  screen:tick()
  clip:tick()
  screen:show(win, draw_all)

  -- Resting when there is nothing to watch: Linux stopped, or failed.
  local reply = wmproto.poll(win.handle, (life.id or life.stage == "disk") and 1 or 25)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      -- a menu's own
    elseif ev.type == "close" then
      win:close()
    elseif ev.type == "resize" and ev.w and ev.h then
      W, H = ev.w, ev.h
      screen:follow(ev.w, ev.h)
      draw_all()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and pk.inside(dots, ev.x, ev.y) then
      dots_menu()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and ev.y < L.head then
      win:take_hold(ev.x, ev.y)
    elseif ev.type == "drop" then
      pcall(ui.dropped, win, false, 0)
    else
      clip:event(ev)
    end
  end
end

life:stop()
