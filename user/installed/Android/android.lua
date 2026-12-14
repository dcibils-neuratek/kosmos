-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon sandboxes
-- kosmos: name Android on Kosmos
-- kosmos: section System
-- kosmos: about LineageOS 20 by Waydroid, in a Linux sandbox
-- kosmos: depends alpine
-- kosmos: opens apk
-- **Android on Kosmos** (`docs/androidapp.md`, `docs/androidapp.html`):
-- Android's screen in a canvas window, Back, Home and Recent Applications
-- in its header, and APKs installed by a drop or Install APK. Waydroid runs
-- in a Linux sandbox started by the setup kit, and its screen is drawn by
-- the screen kit; requests reach Android through the Android library.
--
--   android                  Android, 1280 by 800
--   android 800x600          at that size (a width a multiple of 16)
--   android PATH.apk         asks whether to install that APK
--   android --install PATH   the same
--   android --open PACKAGE   that application in front once Android is up
--   android --tell           and say what it does, for a test to see
--   android --processors N, --memory MB, --disk MB, --repo URL, --app COMMAND

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
local android = use("/Kosmos/Libraries/android.lua")
local files = use("/Kosmos/Libraries/files.lua")
local startup = use("/Kosmos/Libraries/startup.lua")
local opts = use("/Kosmos/Libraries/prefs.lua").open("android", { memory = 3072, source = "fdroid" })
local clock = use("/Kosmos/Libraries/clock.lua")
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

-- **One Android**: a second opened brings the first forward and goes,
-- asking it to open the application named, which the agent does once
-- Android is up.
local OPEN = option("open")

-- An APK handed to it, as Tracker hands a file it opens, or by --install.
local APK = option("install") or ARGS:match('^%s*"([^"]+%.[Aa][Pp][Kk])"')
            or ARGS:match("^%s*(%S+%.[Aa][Pp][Kk])")

do
  local open = wmproto.windows()

  for _, w in ipairs(open and open.windows or {}) do
    -- The window saying it did not start has this title too, and is not it.
    if w.title == "Android on Kosmos" and w.handle
       and not tostring(w.program or ""):find("launchfail", 1, true) then
      if OPEN then android.open(OPEN) end
      if APK then android.hand_over(APK) end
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
local draw_all, draw_sheet, choosing

local life = sandboxsetup.new{
  name = "android", title = "Android", disk = android.DISK, disk_mb = 16384,
  image = "/Home/Sandboxes/Images/alpine",
  memory = math.tointeger(tonumber(option("memory") or "")) or math.tointeger(opts.memory) or 3072,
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
    tell(("tools back %d,%d home %d,%d recent %d,%d dots %d,%d"):format(
         win.origin_x + back.x + 13, win.origin_y + back.y + 13, win.origin_x + home.x + 13,
         win.origin_y + home.y + 13, win.origin_x + recent.x + 13, win.origin_y + recent.y + 13,
         win.origin_x + dots.x + 13, win.origin_y + dots.y + 13))
  end

  -- The rule between the three and Install APK (`hig.md` 3.3).
  surface:fill(get.x - 8, y + 4, 1, 18, ui.theme.line_soft)

  surface:fill(0, L.head, W, H - L.head, 0xff101114)
  screen:blit(surface)

  if life:setting_up() and not choosing then life:panel(surface, 0, L.head, W, H - L.head) end
  draw_sheet(surface)

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

--------------------------------------------------------------------------
-- **Installing an APK** (`docs/androidapp.md` 2.4): through the Android
-- library, its answer asked a pass at a time. One asked for before Android
-- is up waits for it.
--------------------------------------------------------------------------

local up, waiting, asked = false, {}, {}
local offer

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
  notify.post{ title = "Installing " .. (name == "fdroid.apk" and "F-Droid" or name),
               body = "Android installs it in a few seconds." }
  tell("installing " .. name)
  return true
end

-- The answers to what was asked: each said once, and forgotten.
local function answers()
  for n, name in pairs(asked) do
    local said = android.answer(n)

    if said then
      asked[n] = nil

      if said == "ok" and name == "fdroid.apk" then
        opts:set("fdroid", true)
        notify.post{ title = "F-Droid installed", body = "Android's applications can be found and installed from it." }
        tell("installed " .. name)
      elseif said == "ok" then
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
    on_choose = function(path) offer(path) end,
  }

  if chooser then chooser:run() end
end

-- Android's first word that something is in front: it is up.
life.on_line = function(line)
  if not up and line:match("^kosmos%-android: front ") then
    up = true
    say("Running")
    if OPEN then android.open(OPEN) end
    -- F-Droid, carried beside Android's images, installed once: removed
    -- after that, it stays removed.
    if not opts.fdroid and fs.getattr(FOLDER .. "/fdroid.apk") then install(FOLDER .. "/fdroid.apk") end
    for _, path in ipairs(waiting) do install(path) end
    waiting = {}
  end
end

--------------------------------------------------------------------------
-- **Applications...** (`docs/androidapp.html`): every Android application
-- with its icon, version and size; Open brings it to the front, Remove takes
-- it out, and Android's own have no Remove. Android's picture waits behind
-- it, dimmed, while it is open.
--------------------------------------------------------------------------

local sheet, confirm, settings = nil, nil, nil
local ROW, ICON = 52, 32

local function open_apps()
  sheet = { apps = android.apps(), top = 0, busy = {}, pictures = {} }
  draw_all()
end

local function close_apps()
  sheet = nil
  screen:redraw()
  draw_all()
end

-- An application's icon at 32 pixels, read once.
local function picture_of(app)
  local p = sheet.pictures[app.package]

  if p == nil then
    local bytes = app.icon and fs.read(app.icon)
    local ok, made = false, nil

    if type(bytes) == "string" then ok, made = pcall(gfx.png, bytes) end
    p = ok and made or false
    sheet.pictures[app.package] = p
  end

  return p or nil
end

-- How many rows fit the window.
local function rows_shown()
  return math.max(1, math.min(#sheet.apps, (H - L.head - 200) // ROW))
end

local draw_confirm, draw_settings, draw_setup

function draw_sheet(s)
  if confirm then return draw_confirm(s) end
  if settings then return draw_settings(s) end
  if choosing then return draw_setup(s) end
  if not sheet then return end

  local theme = ui.theme
  local list, shown = sheet.apps, rows_shown()
  local cw = math.min(620, W - 40)
  local ch = 72 + math.max(1, shown) * ROW + 64
  local cx, cy = (W - cw) // 2, L.head + 20
  local total = 0

  for _, app in ipairs(list) do total = total + app.size end

  s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)
  s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
  s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
  s:text(cx + 22, cy + 16, "Applications", theme.text, nil, "title")
  s:text(cx + 22, cy + 42, #list == 0 and "Android has not listed its applications yet"
         or ("%d installed · %s"):format(#list, files.size(total)), theme.text_dim, nil, "ui")

  sheet.rows = {}

  for i = sheet.top + 1, math.min(#list, sheet.top + shown) do
    local app = list[i]
    local y = cy + 72 + (i - sheet.top - 1) * ROW
    local p = picture_of(app)
    local busy = sheet.busy[app.package]
    local b = { x = 0, y = y + (ROW - 28) // 2, h = 28,
                text = busy and "Removing..." or (app.removable and "Remove" or "Open"),
                disabled = busy ~= nil }

    s:fill(cx + 22, y, cw - 44, 1, theme.line_soft)

    if p then
      local pw, ph = p:size()

      s:stretch(p, 0, 0, pw, ph, cx + 22, y + (ROW - ICON) // 2, ICON, ICON, 255, true)
    end

    s:text(cx + 66, y + 8, ui.fitted(app.name, cw - 360, "label"), theme.text, nil, "label")
    s:text(cx + 66, y + 28, ui.fitted(app.package, cw - 360, "ui"), theme.text_dim, nil, "ui")

    b.w = pk.button_width(b.text)
    b.x = cx + cw - 22 - b.w
    s:text(b.x - 16 - 76 - gfx.measure(app.version), y + 18, app.version, theme.text_dim, nil, "ui")

    local size = app.size > 0 and files.size(app.size) or ""

    s:text(b.x - 16 - gfx.measure(size), y + 18, size, theme.text_dim, nil, "ui")
    pk.button(s, b)
    sheet.rows[#sheet.rows + 1] = { app = app, b = b }

    if TELL and sheet.told ~= sheet.top then
      tell(("row %s %s at %d,%d"):format(app.package, b.text, win.origin_x + b.x + b.w // 2,
                                         win.origin_y + b.y + b.h // 2))
    end
  end

  local done = { text = "Done", go = true, y = cy + ch - 46, h = 30 }

  done.w = pk.button_width(done.text)
  done.x = cx + cw - 22 - done.w
  s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)
  pk.button(s, done)
  sheet.done = done

  if TELL and sheet.told ~= sheet.top then
    sheet.told = sheet.top
    tell(("sheet %d applications; Done at %d,%d"):format(#list, win.origin_x + done.x + done.w // 2,
                                                         win.origin_y + done.y + done.h // 2))
  end
end

-- A remove's answers: the row gone once Android has taken it out.
local function removals()
  for package, n in pairs(sheet.busy) do
    local said = android.answer(n)

    if said then
      sheet.busy[package] = nil

      if said == "ok" then
        for i, app in ipairs(sheet.apps) do
          if app.package == package then table.remove(sheet.apps, i) break end
        end
        tell("removed " .. package)
      else
        notify.post{ title = "Couldn't remove " .. package, body = said:gsub("^failed%s*", "") }
      end

      draw_all()
    end
  end
end

-- An event while the sheet is open: it takes them all. Escape and Done put
-- it away, and the wheel scrolls its rows.
local function sheet_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    close_apps()
  elseif ev.type == "wheel" then
    sheet.top = math.max(0, math.min(#sheet.apps - rows_shown(), sheet.top - (ev.n or 0)))
    draw_all()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu then
    if sheet.done and pk.inside(sheet.done, ev.x, ev.y) then
      close_apps()
      return
    end

    for _, row in ipairs(sheet.rows or {}) do
      if not row.b.disabled and pk.inside(row.b, ev.x, ev.y) then
        if row.app.removable then
          sheet.busy[row.app.package] = android.remove(row.app.package)
          tell("removing " .. row.app.package)
          draw_all()
        else
          android.open(row.app.package)
          tell("opening " .. row.app.package)
          close_apps()
        end
        return
      end
    end
  end
end

--------------------------------------------------------------------------
-- **Installing an APK, asked first** (`docs/androidapp.html`): its icon,
-- name, version and size, where it came from and what it needs, read before
-- anything is installed. One this machine cannot run says why, with Install
-- dimmed. Several dropped at once are asked in turn.
--------------------------------------------------------------------------

local queue = {}

-- The next APK in the queue, read; one that cannot be read is said and
-- skipped.
local function next_confirm()
  confirm = nil

  while not confirm and #queue > 0 do
    local path = table.remove(queue, 1)
    local facts, why = android.peek(path)

    if facts then
      local ok, picture = false, nil

      if facts.icon then ok, picture = pcall(gfx.picture, facts.icon) end
      confirm = { path = path, facts = facts, picture = ok and picture or nil }
    else
      notify.post{ title = "Couldn't read " .. (path:match("([^/]+)$") or path), body = tostring(why) }
    end
  end

  screen:redraw()
  draw_all()
end

-- Asks whether to install the APK at `path`. Returns false for a file that
-- is not one.
function offer(path)
  if not path or not path:lower():match("%.apk$") then return false end

  queue[#queue + 1] = path
  if not confirm then next_confirm() end
  return true
end

function draw_confirm(s)
  local theme, f = ui.theme, confirm.facts
  local cw = math.min(500, W - 40)
  local ch = f.runs and 236 or 262
  local cx, cy = (W - cw) // 2, L.head + 20
  local inner = cw - 44

  s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)
  s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
  s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
  s:text(cx + 22, cy + 16, "Install This Application?", theme.text, nil, "title")

  if confirm.picture then
    local pw, ph = confirm.picture:size()

    s:stretch(confirm.picture, 0, 0, pw, ph, cx + 22, cy + 54, 48, 48, 255, true)
  end

  local facts = ("%s · version %s · %s"):format(f.package, f.version ~= "" and f.version or "unknown",
                                               files.size(f.size))
  local needs = ("For %s%s"):format(f.needs ~= "" and f.needs or "any processor",
                                    f.android and (", Android " .. f.android .. " and later") or "")

  s:text(cx + 84, cy + 58, ui.fitted(f.name, inner - 62, "label"), theme.text, nil, "label")
  s:text(cx + 84, cy + 80, ui.fitted(facts, inner - 62, "ui"), theme.text_dim, nil, "ui")
  s:text(cx + 22, cy + 120, ui.fitted("From " .. confirm.path, inner, "ui"), theme.text_dim, nil, "ui")
  s:text(cx + 22, cy + 142, ui.fitted(needs, inner, "ui"), theme.text_dim, nil, "ui")

  if not f.runs then
    s:text(cx + 22, cy + 168, ui.fitted("Built only for " .. f.needs .. ", which this machine can't run.",
                                        inner, "ui"), theme.bad, nil, "ui")
  end

  local go = { text = "Install", go = true, disabled = not f.runs, y = cy + ch - 46, h = 30 }
  local no = { text = "Cancel", y = go.y, h = 30 }

  go.w, no.w = pk.button_width(go.text), pk.button_width(no.text)
  go.x = cx + cw - 22 - go.w
  no.x = go.x - 10 - no.w
  s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)
  pk.button(s, no)
  pk.button(s, go)
  confirm.go, confirm.no = go, no

  if TELL and not confirm.told then
    confirm.told = true
    tell(("install sheet %s %s runs %s; Install at %d,%d; Cancel at %d,%d"):format(
         f.package, f.version, f.runs and "yes" or "no", win.origin_x + go.x + go.w // 2,
         win.origin_y + go.y + 15, win.origin_x + no.x + no.w // 2, win.origin_y + no.y + 15))
  end
end

-- An event while it asks: Install, Cancel or Escape, and nothing else.
local function confirm_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    next_confirm()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu then
    if confirm.go and not confirm.go.disabled and pk.inside(confirm.go, ev.x, ev.y) then
      install(confirm.path)
      next_confirm()
    elseif confirm.no and pk.inside(confirm.no, ev.x, ev.y) then
      next_confirm()
    end
  end
end

--------------------------------------------------------------------------
-- **Setting it up, the first time** (`docs/androidapp.html` 2): where its
-- applications come from and how much room it gets, then Set Up. Nothing
-- is made until Set Up is pressed. `--disk MB` sets the room instead.
--------------------------------------------------------------------------

local ROOMS = { 16, 32, 64 }
local DISK_MB = math.tointeger(tonumber(option("disk") or ""))
local GAPPS = fs.getattr(FOLDER .. "/gapps") ~= nil

choosing = life.stage == "disk" and not fs.getattr(android.DISK) and { room = 1 } or nil

-- The room chosen, in MB.
local function room_mb()
  return DISK_MB or ROOMS[choosing.room] * 1024
end

function draw_setup(s)
  local theme = ui.theme
  local cw, ch = math.min(520, W - 40), 292
  local cx, cy = (W - cw) // 2, L.head + 20
  local lx, vx = cx + 22, cx + 170
  local drive = android.DISK:match("^(/[^/]+)") or "/Home"
  local free = android.free()
  local fits = not free or free >= room_mb() * 1024 * 1024

  s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)
  s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
  s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
  s:text(lx, cy + 16, "Set Up Android", theme.text, nil, "title")
  s:text(lx, cy + 48, ui.fitted("Android runs in a sandbox of its own, on a disk in " .. drive .. ".",
                                cw - 44, "ui"), theme.text_dim, nil, "ui")

  local from = { x = vx, y = cy + 82, w = cw - 192, chosen = opts.source == "play" and GAPPS and 2 or 1,
                 items = { { text = "F-Droid" }, { text = "F-Droid and Google Play" } } }

  s:text(lx, from.y + 6, "Applications from", theme.text, nil, "ui")
  pk.segments(s, from)
  if not GAPPS then
    s:text(vx, from.y + 34, ui.fitted("Google Play's images are not in this package.", cw - 192, "ui"),
           theme.text_dim, nil, "ui")
  end

  local room = { x = vx, y = cy + 146, w = 210, chosen = choosing.room,
                 items = { { text = "16 GB" }, { text = "32 GB" }, { text = "64 GB" } } }
  local said = "Taken from " .. drive .. " when it is made."

  if free then said = said .. " " .. files.size(free) .. " free." end
  if DISK_MB then said = ("%d MB, as asked."):format(DISK_MB) end
  s:text(lx, room.y + 6, "Room", theme.text, nil, "ui")
  pk.segments(s, room)
  s:text(vx, room.y + 34, ui.fitted(fits and said or ("Not enough room on " .. drive .. ": "
                                                      .. files.size(free or 0) .. " free."), cw - 192, "ui"),
         fits and theme.text_dim or theme.bad, nil, "ui")

  local go = { text = "Set Up", go = true, disabled = not fits, y = cy + ch - 46, h = 30 }
  local no = { text = "Cancel", y = go.y, h = 30 }

  go.w, no.w = pk.button_width(go.text), pk.button_width(no.text)
  go.x = cx + cw - 22 - go.w
  no.x = go.x - 10 - no.w
  s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)
  pk.button(s, no)
  pk.button(s, go)
  choosing.from, choosing.rooms, choosing.go, choosing.no = from, room, go, no

  if TELL and not choosing.told then
    choosing.told = true
    tell(("setup sheet %d MB fits %s; Set Up at %d,%d; Cancel at %d,%d"):format(
         room_mb(), fits and "yes" or "no", win.origin_x + go.x + go.w // 2, win.origin_y + go.y + 15,
         win.origin_x + no.x + no.w // 2, win.origin_y + no.y + 15))
  end
end

-- An event while it asks: a choice, Set Up, Cancel or Escape.
local function setup_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    win:close()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu then
    local from = pk.segment_at(choosing.from, ev.x, ev.y)
    local room = pk.segment_at(choosing.rooms, ev.x, ev.y)

    if from then
      if from == 1 or GAPPS then opts:set("source", from == 2 and "play" or "fdroid") end
    elseif room then
      choosing.room = room
    elseif not choosing.go.disabled and pk.inside(choosing.go, ev.x, ev.y) then
      -- A new disk is a new Android: F-Droid is installed on it again.
      opts:set("fdroid", false)
      life:resize(room_mb())
      choosing = nil
      tell("set up chosen")
      life:begin()
      say("Setting up Android")
    elseif pk.inside(choosing.no, ev.x, ev.y) then
      return win:close()
    else
      return
    end

    draw_all()
  end
end

--------------------------------------------------------------------------
-- **Android Settings** (`docs/androidapp.html` 6): its memory, used from
-- the next start, whether it starts with Kosmos, and its disk.
--------------------------------------------------------------------------

local MEMORY = { 2048, 3072, 4096 }

local function open_settings()
  settings = { startup = startup.has("android") }
  screen:redraw()
  draw_all()
end

local function close_settings()
  settings = nil
  screen:redraw()
  draw_all()
end

function draw_settings(s)
  local theme = ui.theme
  local cw, ch = math.min(460, W - 40), 236
  local cx, cy = (W - cw) // 2, L.head + 20
  local lx, vx = cx + 22, cx + 170
  local used, all = android.room()
  local disk = fs.getattr(android.DISK)
  local chosen = 2

  for i, mb in ipairs(MEMORY) do
    if mb == math.tointeger(opts.memory) then chosen = i end
  end

  s:fill_round(0, L.head, W, H - L.head, (0x48 << 24) | (theme.text & 0xffffff), 1)
  s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
  s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
  s:text(lx, cy + 16, "Android Settings", theme.text, nil, "title")

  local mem = { x = vx, y = cy + 54, w = 180, chosen = chosen,
                items = { { text = "2 GB" }, { text = "3 GB" }, { text = "4 GB" } } }

  s:text(lx, mem.y + 6, "Memory", theme.text, nil, "ui")
  pk.segments(s, mem)
  s:text(vx, mem.y + 34, "Used from the next start.", theme.text_dim, nil, "ui")

  local start = { x = vx, y = cy + 108, on = settings.startup }

  s:text(lx, start.y + 6, "Start with Kosmos", theme.text, nil, "ui")
  pk.switch(s, start)

  local room = disk and files.size(disk.size or 0) or "not made yet"

  if disk and used then room = room .. " · " .. files.size(used) .. " used" end
  s:text(lx, cy + 152, "Disk", theme.text, nil, "ui")
  s:text(vx, cy + 152, room, theme.text_dim, nil, "ui")

  local done = { text = "Done", go = true, y = cy + ch - 46, h = 30 }

  done.w = pk.button_width(done.text)
  done.x = cx + cw - 22 - done.w
  s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)
  pk.button(s, done)
  settings.mem, settings.start, settings.done = mem, start, done

  if TELL then
    local said = ("settings memory %d startup %s disk %s; 4 GB at %d,%d; switch at %d,%d; Done at %d,%d"):format(
      MEMORY[chosen], settings.startup and "on" or "off", room,
      win.origin_x + mem.x + mem.w * 5 // 6, win.origin_y + mem.y + 14,
      win.origin_x + start.x + 20, win.origin_y + start.y + start.h // 2,
      win.origin_x + done.x + done.w // 2, win.origin_y + done.y + 15)

    if said ~= settings.told then
      settings.told = said
      tell(said)
    end
  end
end

-- An event while Android Settings shows: a memory, the switch, Done or
-- Escape.
local function settings_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    close_settings()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu then
    local i = settings.mem and pk.segment_at(settings.mem, ev.x, ev.y)

    if i then
      opts:set("memory", MEMORY[i])
    elseif settings.start and pk.inside(settings.start, ev.x, ev.y) then
      settings.startup = not settings.startup
      startup.set("android", settings.startup)
    elseif settings.done and pk.inside(settings.done, ev.x, ev.y) then
      return close_settings()
    else
      return
    end

    draw_all()
  end
end

--------------------------------------------------------------------------
-- **The dots** (`docs/androidapp.html`): Android on Kosmos, Go, Files.
--------------------------------------------------------------------------

-- Android's screen as a PNG in /Home/Captures, announced by a banner that
-- opens it.
local function screenshot()
  if not (life.id and screen.picture) then return end

  local t = clock.now()
  local path = "/Home/Captures/android-" .. (t and clock.stamp(t) or tostring(sys.ticks())) .. ".png"
  local ok, png = pcall(gfx.encode_png, screen.picture)

  files.make_folder("/Home/Captures")
  if ok then ok, png = fs.write(path, png) end
  if not ok then
    notify.post{ title = "Couldn't save the screenshot", body = tostring(png) }
    return
  end

  tell("screenshot " .. path)
  notify.post{ title = "Screenshot saved", body = path:match("[^/]+$") .. " in Captures - press to open it",
               open = path }
end

local function dots_menu()
  local running = life.id ~= nil
  local items = {
    { heading = true, text = "Android on Kosmos" },
    { text = "Applications...", line = "all", on_choose = open_apps },
    { text = "Install APK...", line = "download", hint = "Ctrl O", on_choose = choose_apk },
    { text = "Screenshot", line = "camera", hint = "Ctrl Shift S", disabled = not running,
      on_choose = screenshot },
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
    { foot = "right", text = "Android Settings...", line = "settings", on_choose = open_settings },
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

-- Escape is Back; Control with O, H or R and Control Shift S are the menu's
-- shortcuts. True if the key was one of those, and was answered.
local CTRL = { [24] = choose_apk,                                    -- O
               [35] = function() press(KEY_HOMEPAGE) end,             -- H
               [19] = function() press(KEY_APPSELECT) end }           -- R
local ctrl, shift = false, false

local function own_key(ev)
  if ev.code == 29 or ev.code == 97 then ctrl = ev.down end
  if ev.code == 42 or ev.code == 54 then shift = ev.down end

  if ctrl and shift and ev.code == 31 then
    if ev.down then screenshot() end
    return true
  end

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

if choosing then
  state = "Not set up"
elseif not draw_all() then
  return
else
  local began = life:begin()

  if began == "setup" then say("Setting up Android") elseif began then say("Starting") end
end

draw_all()

wmproto.track(win.handle, true)

offer(APK)

-- The launchers in the menu kept in step with Android's applications,
-- looked at every ten seconds while it runs.
local PROGRAM = FOLDER .. "/android.lua"
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local looked, handed_at = 0, 0

while win.running do
  if not choosing then life:tick() end
  if sys.ticks() - handed_at > HZ then
    handed_at = sys.ticks()
    for _, path in ipairs(android.handed()) do offer(path) end
  end
  if up and sys.ticks() - looked > 10 * HZ then
    looked = sys.ticks()
    for _, line in ipairs(android.launchers(PROGRAM) or {}) do tell("launcher " .. line) end
  end
  screen:tick()
  if sheet then
    if next(sheet.busy) then removals() end
  elseif not confirm and not settings and not choosing then
    screen:show(win, draw_all)
  end
  if next(asked) then answers() end

  local reply = wmproto.poll(win.handle, (life.id or life.stage == "disk") and 1 or 25)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      -- a menu's own
    elseif confirm and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      confirm_event(ev)
    elseif settings and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      settings_event(ev)
    elseif choosing and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      setup_event(ev)
    elseif sheet and ev.type ~= "close" and ev.type ~= "resize" then
      sheet_event(ev)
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
          if offer(path) then n = n + 1 end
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
