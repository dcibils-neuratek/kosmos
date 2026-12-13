-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon sandboxes
-- kosmos: name Android on Kosmos
-- kosmos: section System
-- kosmos: about LineageOS 20 by Waydroid, in a Linux sandbox
-- kosmos: depends alpine
-- **Android on Kosmos** (`docs/androidapp.md`, `docs/androidapp.html`):
-- Android's screen in a canvas window, Back, Home and Recent Applications
-- in its header, and APKs installed by a drop or Install APK. Waydroid runs
-- in a Linux sandbox started by the setup kit, and its screen is drawn by
-- the screen kit; requests reach Android through the Android library.
--
--   android                  Android, 1280 by 800
--   android 800x600          at that size (a width a multiple of 16)
--   android --install PATH   that APK installed once Android is up
--   android --tell           and say what it does, for a test to see
--   android --processors N, --memory MB, --repo URL, --app COMMAND

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
local android = use("/Kosmos/Libraries/android.lua")
local files = use("/Kosmos/Libraries/files.lua")
local sandboxscreen = use("/Kosmos/Libraries/sandboxscreen.lua")
local sandboxsetup = use("/Kosmos/Libraries/sandboxsetup.lua")
local L = ui.layout

local ARGS = tostring(args or "")
local TELL = ARGS:find("--tell", 1, true) ~= nil
local KEYS = ARGS:find("--keys", 1, true) ~= nil

-- `--name value`, or `--name "a value with spaces"`.
local function option(name)
  local n = name:gsub("%-", "%%-")

  return ARGS:match("%-%-" .. n .. "%s+\"([^\"]*)\"") or ARGS:match("%-%-" .. n .. "%s+(%S+)")
end

local FOLDER = "/Home/Apps/Android"
local PACKAGES = "alpine-base eudev seatd cage wlr-randr dbus font-dejavu waydroid"
local SW, SH = 1280, 800

do
  local w, h = ARGS:match("(%d+)x(%d+)")

  if w then SW, SH = math.tointeger(tonumber(w)), math.tointeger(tonumber(h)) end
end

-- Android's keys, in evdev's numbering, which Android's own key layout maps
-- to Back, Home and Recent Applications.
local KEY_ESC, KEY_BACK, KEY_HOMEPAGE, KEY_APPSELECT = 1, 158, 172, 580

local function tell(text)
  if TELL then print("android: " .. text) end
end

-- **One Android**: a second opened brings the first forward and goes.
do
  local open = wmproto.windows()

  for _, w in ipairs(open and open.windows or {}) do
    if w.title == "Android on Kosmos" and w.handle then
      fs.send("/Running/wm", { type = "raise", window = w.handle })
      tell("already open; brought forward")
      return
    end
  end
end

local W, H = SW, L.head + SH
local MOST_W, MOST_H

do
  local display = fs.read("/Devices/screen") or {}

  MOST_W = math.max(SW, ((display.width or 1920) + 15) // 16 * 16)
  MOST_H = math.max(SH, display.height or 1080)
end

local win = ui.window{ title = "Android on Kosmos", w = W, h = H, x = 80, y = 60,
                       direct = true, header = true, resizable = true }

if not win or not win:surface() then
  print("android: no window")
  return
end

local screen = sandboxscreen.new{ w = SW, h = SH, top = L.head, most_w = MOST_W, most_h = MOST_H,
                                  touch = true, name = "android", tell = TELL, keys = KEYS }

-- The folder Kosmos asks Android through, made before it is shared.
files.make_folder(android.CONTROL)

local state = "Starting"
local draw_all

local life = sandboxsetup.new{
  name = "android", title = "Android", disk = android.DISK, disk_mb = 2048,
  image = "/Home/Sandboxes/Images/alpine",
  memory = math.tointeger(tonumber(option("memory") or "")) or 3072,
  processors = math.tointeger(tonumber(option("processors") or "")) or 1,
  touch = true, repo = option("repo") or "http://dl-cdn.alpinelinux.org/alpine/v3.24",
  packages = PACKAGES, app = option("app") or "dbus-run-session waydroid show-full-ui",
  running = "Starting", installs = "Install Linux and Waydroid",
  folders = { FOLDER .. ":/kosmos/android:ro", android.CONTROL .. ":/kosmos/control" },
  screen = screen, most = ("%dx%d"):format(MOST_W, MOST_H), tell = TELL,
  on_say = function(text)
    state = text
    tell(text)
    screen:redraw()
    draw_all()
  end,
}

local function say(text) life.on_say(text) end

--------------------------------------------------------------------------
-- The header: Back, Home and Recent Applications, Install APK, and the dots.
--------------------------------------------------------------------------

local back = { icon = "back", w = 26, h = 26 }
local home = { icon = "navhome", w = 26, h = 26 }
local recent = { icon = "navrecent", w = 26, h = 26 }
local get = { icon = "download", w = 26, h = 26 }
local dots = { icon = "more", w = 26, h = 26 }
local TOOLS = { back, home, recent, get, dots }
local told_tools = false

-- A key pressed and let go in Android, as a tap of the key would be.
local function press(code)
  screen:key(code, true)
  screen:key(code, false)
end

function draw_all()
  local surface = win:surface()
  local three = (win.lights and win.lights.w) or 68
  local x = W - L.lights_in - three - L.head_edge
  local y = (L.head - 1 - 26) // 2

  -- Right to left: the dots, Install APK, a gap, then the three.
  for i = #TOOLS, 1, -1 do
    local b = TOOLS[i]

    x = x - b.w
    b.x, b.y = x, y
    x = x - (b == get and 14 or 4)
  end

  -- Running and Stopped with a dot before the word (`hig.md` 11, rule 1).
  local dot = state == "Running" and 0xff2f9e5b or state == "Stopped" and 0xff9aa1ad or nil
  local after = pk.header(surface, 0, 0, W, "Android on Kosmos", dot and "" or state, back.x - 8)

  if dot then
    local cy = (L.head - 1) // 2

    surface:fill_round(after, cy - 3, 7, 7, dot, 3)
    surface:text(after + 12, (L.head - 1 - gfx.height()) // 2, state, ui.theme.text_dim, nil, "ui")
  end

  for _, b in ipairs(TOOLS) do
    b.disabled = b ~= dots and b ~= get and not life.id
    pk.iconbutton(surface, b)
  end

  if TELL and not told_tools then
    told_tools = true
    tell(("tools back %d,%d home %d,%d recent %d,%d"):format(
         win.origin_x + back.x + 13, win.origin_y + back.y + 13, win.origin_x + home.x + 13,
         win.origin_y + home.y + 13, win.origin_x + recent.x + 13, win.origin_y + recent.y + 13))
  end

  -- The rule between the three and Install APK (`hig.md` 3.3).
  surface:fill(get.x - 8, y + 4, 1, 18, ui.theme.line_soft)

  surface:fill(0, L.head, W, H - L.head, 0xff101114)
  screen:blit(surface)

  if life:setting_up() then life:panel(surface, 0, L.head, W, H - L.head) end

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

--------------------------------------------------------------------------
-- **Installing an APK** (`docs/androidapp.md` 2.4): through the Android
-- library, its answer asked a pass at a time. One asked for before Android
-- is up waits for it.
--------------------------------------------------------------------------

local up, waiting, asked = false, { option("install") }, {}

local function install(path)
  local name = path:match("([^/]+)$") or path

  if not name:lower():match("%.apk$") then return false end

  if not up then
    waiting[#waiting + 1] = path
    return true
  end

  local n, why = android.install(path)

  if not n then
    notify.post{ title = "Couldn't install " .. name, body = tostring(why) }
    return false
  end

  asked[n] = name
  notify.post{ title = "Installing " .. name, body = "Android installs it in a few seconds." }
  tell("installing " .. name)
  return true
end

-- The answers to what was asked: each said once, and forgotten.
local function answers()
  for n, name in pairs(asked) do
    local said = android.answer(n)

    if said then
      asked[n] = nil

      if said == "ok" then
        notify.post{ title = name .. " installed", body = "It is in Android's applications." }
        tell("installed " .. name)
      else
        notify.post{ title = "Couldn't install " .. name, body = said:gsub("^failed%s*", "") }
        tell("not installed " .. name)
      end
    end
  end
end

local function choose_apk()
  local chooser = panel.open{
    start = "/Home/Downloads", title = "Install APK",
    filter = function(name) return name:lower():match("%.apk$") ~= nil end,
    on_choose = function(path) install(path) end,
  }

  if chooser then chooser:run() end
end

-- Android's first word that something is in front: it is up.
life.on_line = function(line)
  if not up and line:match("^kosmos%-android: front ") then
    up = true
    say("Running")
    for _, path in ipairs(waiting) do install(path) end
    waiting = {}
  end
end

--------------------------------------------------------------------------
-- **The dots** (`docs/androidapp.html`): Android on Kosmos, Go, Files.
--------------------------------------------------------------------------

local function dots_menu()
  local running = life.id ~= nil
  local items = {
    { heading = true, text = "Android on Kosmos" },
    { text = "Install APK...", line = "download", hint = "Ctrl O", on_choose = choose_apk },
    { text = running and "Stop Android" or "Start Android", line = running and "stop" or "play",
      disabled = not running and life.stage == "disk",
      on_choose = function()
        if life.id then
          life:stop()
          up = false
          say("Stopped")
        elseif life:run() then
          say("Starting")
        end
      end },
    { heading = true, text = "Go" },
    { text = "Back", line = "back", hint = "Esc", disabled = not running,
      on_choose = function() press(KEY_BACK) end },
    { text = "Home", line = "navhome", hint = "Ctrl H", disabled = not running,
      on_choose = function() press(KEY_HOMEPAGE) end },
    { text = "Recent Applications", line = "navrecent", hint = "Ctrl R", disabled = not running,
      on_choose = function() press(KEY_APPSELECT) end },
    { heading = true, text = "Files" },
    { text = "Show Downloads", line = "folder", on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/tracker.lua",
                               args = "/Home/Downloads", wait = false })
    end },
    ui.shortcuts_foot(),
  }

  win:open_app_menu(dots, items)
end

-- The header's own tools; true if the press was on one.
local function header_press(x, y)
  if pk.inside(dots, x, y) then
    dots_menu()
  elseif pk.inside(get, x, y) then
    choose_apk()
  elseif life.id and pk.inside(back, x, y) then
    press(KEY_BACK)
  elseif life.id and pk.inside(home, x, y) then
    press(KEY_HOMEPAGE)
  elseif life.id and pk.inside(recent, x, y) then
    press(KEY_APPSELECT)
  else
    return false
  end

  return true
end

-- Escape is Back, and Control with O, H or R the menu's shortcuts. True if
-- the key was one of those, and was answered.
local CTRL = { [24] = choose_apk,                                    -- O
               [35] = function() press(KEY_HOMEPAGE) end,             -- H
               [19] = function() press(KEY_APPSELECT) end }           -- R
local ctrl = false

local function own_key(ev)
  if ev.code == 29 or ev.code == 97 then ctrl = ev.down end

  if ev.code == KEY_ESC then
    screen:key(KEY_BACK, ev.down)
    return true
  end

  local act = ctrl and CTRL[ev.code]

  if act then
    if ev.down then act() end
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- Started, and the window's loop.
--------------------------------------------------------------------------

if not draw_all() then return end

do
  local began = life:begin()

  if began == "setup" then say("Setting up Android") elseif began then say("Starting") end
end

wmproto.track(win.handle, true)

while win.running do
  life:tick()
  screen:tick()
  screen:show(win, draw_all)
  if next(asked) then answers() end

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
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and ev.y < L.head then
      if not header_press(ev.x, ev.y) then win:take_hold(ev.x, ev.y) end
    elseif ev.type == "drop" then
      local n = 0

      if ev.kind == "files" then
        for path in tostring(ev.payload or ""):gmatch("[^\n]+") do
          if install(path) then n = n + 1 end
        end
      end

      pcall(ui.dropped, win, n > 0, n)
    elseif ev.type == "rawkey" and ev.code and own_key(ev) then
      -- Back, or a shortcut
    else
      screen:event(ev)
    end
  end
end

life:stop()
