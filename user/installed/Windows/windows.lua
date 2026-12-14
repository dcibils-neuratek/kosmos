-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon sandboxes
-- kosmos: name Windows
-- kosmos: section System
-- kosmos: about Windows programs by Wine, in a Linux sandbox
-- kosmos: depends alpine
-- **Windows programs in a Kosmos window** (`docs/windows.md`,
-- `docs/windows.html`): Wine in a Linux sandbox of its own, its desktop
-- shown here. The sandbox, its setup and its screen are Linux's and
-- Android's (`sandboxsetup`, `sandboxscreen`); this file is the window.
--
--   windows                 Wine's desktop, 1024 by 768
--   windows 1280x800        at that size (a width a multiple of 16)
--   windows --memory MB     with that much memory (2048)
--   windows --processors N  with that many processors (4)
--   windows --tell          and say what it does, for a test to see

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local sandboxscreen = use("/Kosmos/Libraries/sandboxscreen.lua")
local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")
local sandboxsetup = use("/Kosmos/Libraries/sandboxsetup.lua")
local L = ui.layout

local ARGS = tostring(args or "")
local TELL = ARGS:find("--tell", 1, true) ~= nil

-- `--name value`.
local function option(name)
  return ARGS:match("%-%-" .. name .. "%s+(%S+)")
end

local SW, SH = 1024, 768

do
  local w, h = ARGS:match("(%d+)x(%d+)")

  if w then SW, SH = math.tointeger(tonumber(w)), math.tointeger(tonumber(h)) end
end

local MEMORY = math.tointeger(tonumber(option("memory") or "")) or 2048
local PROCESSORS = math.tointeger(tonumber(option("processors") or "")) or 4
local FOLDER = "/Home/Apps/Windows"
local PACKAGES = "alpine-base eudev seatd cage wlr-randr dbus mesa-dri-gallium "
                 .. "font-dejavu xwayland wine"
local REPO = "http://dl-cdn.alpinelinux.org/alpine/v3.24"
local DISK = sandboxes.disk_path("windows")

local function tell(text)
  if TELL then print("windows: " .. text) end
end

local W, H = SW, L.head + SH

-- The largest the picture may become: the desktop's own size.
local MOST_W, MOST_H

do
  local display = fs.read("/Devices/screen") or {}

  MOST_W = math.max(SW, ((display.width or 1920) + 15) // 16 * 16)
  MOST_H = math.max(SH, display.height or 1080)
end

-- One Windows: a second opened brings the first forward and goes.
do
  local open = wmproto.windows()

  for _, w in ipairs(open and open.windows or {}) do
    if w.title == "Windows" and w.handle
       and not tostring(w.program or ""):find("launchfail", 1, true) then
      fs.send("/Running/wm", { type = "raise", window = w.handle })
      tell("already open; brought forward")
      return
    end
  end
end

local win = ui.window{ title = "Windows", w = W, h = H, x = 80, y = 60,
                       direct = true, header = true, resizable = true }

local screen = sandboxscreen.new{ w = SW, h = SH, top = L.head, most_w = MOST_W, most_h = MOST_H,
                                  name = "windows", tell = TELL }

if not win or not win:surface() then
  print("windows: no window")
  return
end

local state = "Starting..."
local say

local life = sandboxsetup.new{
  name = "windows", title = "Windows", disk = DISK, disk_mb = 8192,
  image = "/Home/Sandboxes/Images/alpine",
  memory = MEMORY, processors = PROCESSORS,
  repo = REPO, packages = PACKAGES, app = "sh /kosmos/windows/windows.sh",
  running = "Running", installs = "Install Linux and Wine",
  folders = { FOLDER .. ":/kosmos/windows:ro" },
  screen = screen, most = ("%dx%d"):format(MOST_W, MOST_H), tell = TELL,
  on_say = function(text) say(text) end,
  on_line = function(line)
    if line:find("windows: making C:", 1, true) then say("Making drive C:")
    elseif line:find("windows: desktop", 1, true) then say("Running") end
  end,
}

-- The dots, at the header's right, left of the three (`hig.md` 4).
local dots = { icon = "more", w = 26, h = 26 }

local function draw_all()
  local surface = win:surface()
  local three = (win.lights and win.lights.w) or 68

  dots.x, dots.y = W - L.lights_in - three - L.head_edge - 26, (L.head - 1 - 26) // 2
  pk.header(surface, 0, 0, W, "Windows", state, dots.x - 8)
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

-- The dots: Stop or Start, and Downloads in Tracker (`docs/windows.html`).
local function dots_menu()
  local items = {
    { heading = true, text = "Windows" },
    { text = life.id and "Stop Windows" or "Start Windows",
      disabled = not life.id and not (life.stage ~= "disk" and fs.getattr(life.ready)),
      on_choose = function()
        if life.id then
          life:stop()
          say("Stopped")
        elseif life:run() then
          say("Starting...")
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

  if began then say(began == "run" and "Starting..." or "Setting up Windows") end
end

wmproto.track(win.handle, true)

while win.running do
  life:tick()
  screen:tick()
  screen:show(win, draw_all)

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
    else
      screen:event(ev)
    end
  end
end

life:stop()
