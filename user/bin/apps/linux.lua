-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon sandboxes
-- kosmos: name Linux
-- kosmos: section System
-- kosmos: about Alpine Linux in a sandbox, its screen in a Kosmos window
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
--   linux                  Linux and the browser, 1024 by 768
--   linux 1280x800         at that size (a width a multiple of 16)
--   linux --memory 512     with that much memory, in MB (2048)
--   linux --app foot       running that in `cage` rather than the browser
--   linux --packages "..." what the first run installs
--   linux --repo URL       the Alpine repository it installs from
--   linux --disk PATH      its disk (`/Sandboxes/linux.img`), --disk-mb N
--   linux --android PATH   Android's images in that folder (`docs/android.md`)
--   linux --control PATH   that folder as `/kosmos/control`, read and write
--   linux --install PATH   an APK installed in Android once it is up
--   linux --console        Linux's console on its screen, no disk (L2, L3)
--   linux --tell           and say what it does, for a test to see

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local files = use("/Kosmos/Libraries/files.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local sandboxscreen = use("/Kosmos/Libraries/sandboxscreen.lua")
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
-- `--processors N`: the guest's, one to eight (`docs/android.md` A5).
local PROCESSORS = math.tointeger(tonumber(option("processors") or "")) or 1
-- Inside a D-Bus session of its own: Epiphany ends at once without one
-- ("Cannot autolaunch D-Bus without X11 $DISPLAY", the M700).
local APP = option("app") or "dbus-run-session epiphany"
-- `--pointer touch`: the pointer as a finger, for Android (`docs/android.md`).
local TOUCH = option("pointer") == "touch"
-- What the header says is running: the browser, unless `--app` names another.
local RUNNING = APP:find("waydroid", 1, true) and "Android"
                or APP == "dbus-run-session epiphany" and "Web browser"
                or APP:match("(%S+)%s*$")
local PACKAGES = option("packages")
                 or "alpine-base eudev seatd cage wlr-randr dbus mesa-dri-gallium font-dejavu epiphany"
local REPO = option("repo") or "http://dl-cdn.alpinelinux.org/alpine/v3.24"
local DISK_MB = math.tointeger(tonumber(option("disk-mb") or "")) or 4096
local IMAGE = "/Home/Sandboxes/Images/alpine"
-- The Android package's folder, shared with Linux as `/kosmos/android`.
local ANDROID = option("android")
local CONTROL = option("control")

-- Its disk: in `/Sandboxes`, its own drive, where the machine has one.
local DISK = option("disk")
             or (fs.getattr("/Sandboxes") and "/Sandboxes/linux.img"
                 or "/Home/Sandboxes/linux.img")
local READY = DISK .. ".ready"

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
    if w.title == "Linux" and w.handle then
      fs.send("/Running/wm", { type = "raise", window = w.handle })
      tell("already open; brought forward")
      return
    end
  end
end

local win = ui.window{ title = "Linux", w = W, h = H, x = 80, y = 60,
                       direct = true, header = true, resizable = true }

-- Linux's screen in the window, and keys and the pointer into it.
local screen = sandboxscreen.new{ w = SW, h = SH, top = L.head, most_w = MOST_W, most_h = MOST_H,
                                  touch = TOUCH, name = "linux", tell = TELL, keys = KEYS }

if not win or not win:surface() then
  print("linux: no window")
  return
end

--------------------------------------------------------------------------
-- What is running, and what it says.
--------------------------------------------------------------------------

local state = "Starting..."
local s, id = nil, nil
local stage = CONSOLE and "console" or (fs.getattr(READY) and "run" or "disk")
local made = 0                          -- MB of its disk made so far

-- **Setting Linux up, shown** (Diego, 14 October 2026: "a progress bar
-- showing the disk creation process", "a modal window", "from the linux
-- app", "to show the progress of the filesystem being created"): a panel
-- over the picture while it is set up, a step a row - its disk, its
-- filesystem, Linux and the browser - each with a bar, as the mockup's
-- setup page draws it (`docs/linux.html`).
-- Each step says what it is doing now, under its bar (Diego: "why dont the
-- setting up linux says what is doing in every step").
local steps = {
  { name = "Create disk", done = 0, of = 1, said = "",
    detail = ("Reserving %d MB on %s"):format(DISK_MB, DISK:match("^(/[^/]+)") or DISK) },
  { name = "Format disk", done = 0, of = 1, said = "",
    detail = "Waiting for the disk" },
  { name = "Install Linux and browser", done = 0, of = 100, said = "",
    detail = "Waiting" },
}

local function panel(surface)
  local pw, ph = math.min(480, W - 40), 64 + #steps * 74
  local px, py = (W - pw) // 2, L.head + math.max(20, (H - L.head - ph) // 2)
  local th = gfx.height()

  surface:fill_round(px - 1, py - 1, pw + 2, ph + 2, 0xff3a3f4a, ui.theme.radius.card + 1)
  surface:fill_round(px, py, pw, ph, 0xfff7f8fa, ui.theme.radius.card)
  surface:text(px + 22, py + 18, "Setting up Linux", 0xff1b1d22, 0xfff7f8fa, "heading")

  for i, step in ipairs(steps) do
    local y = py + 52 + (i - 1) * 74
    local whole = step.of > 0 and step.done >= step.of
    local share = step.of > 0 and math.min(1, step.done / step.of) or 0
    local ink = whole and 0xff2f9e5b or 0xff1b1d22

    surface:text(px + 22, y, step.name, ink, 0xfff7f8fa, "ui")

    if step.said ~= "" then
      local sw = gfx.measure(step.said)
      surface:text(px + pw - 22 - sw, y, step.said, 0xff6b7484, 0xfff7f8fa, "ui")
    end

    surface:fill_round(px + 22, y + th + 8, pw - 44, 8, 0xffdfe3ea, 4)

    if share > 0 then
      surface:fill_round(px + 22, y + th + 8, math.max(8, math.floor((pw - 44) * share)), 8,
                         whole and 0xff2f9e5b or 0xff3b82f6, 4)
    end

    -- What it is doing now, cut to the panel's width.
    local detail = tostring(step.detail or "")

    while #detail > 3 and gfx.measure(detail) > pw - 44 do
      detail = detail:sub(1, -5) .. "..."
    end

    surface:text(px + 22, y + th + 22, detail, 0xff6b7484, 0xfff7f8fa, "ui")
  end
end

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

  if stage == "disk" or stage == "setup" or (stage == "failed" and steps[1].done > 0) then
    panel(surface)
  end

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

local function say(text)
  state = text
  screen:redraw()
  tell(text)
  draw_all()
end

-- A sandbox for this stage: `console`, the disk's `setup`, or `run` from it.
local function start(how)
  -- The last one's screen given back: a new one is made for this.
  if s and s.screen_region then screen:release() end

  s = sandboxes.parse("", "linux")
  s.image, s.memory, s.processors = "alpine", MEMORY, PROCESSORS
  s.screen = ("%dx%d"):format(screen.sw, screen.sh)
  s.screen_most = ("%dx%d"):format(MOST_W, MOST_H)
  s.pointer = TOUCH and "touch" or nil
  s.words = {}

  if how == "console" then
    -- A shell on its screen's console - tty1 - for its prompt to be seen.
    s.kind = "shell"
    s.command = "setsid sh -c 'exec sh -l <>/dev/tty1 >&0 2>&0' & "
                .. "echo 'Alpine Linux in a Kosmos window' > /dev/tty1; wait"

    -- With `--tell`, the guest says its virtio interrupts on its serial line
    -- once a second, which this passes on (`tools/run_linuxwin.py`).
    if TELL then
      s.command = "(while sleep 1; do grep -i virtio /proc/interrupts | tr -s ' ' > /dev/console; done) & "
                  .. s.command
    end
  else
    s.kind = "shell"
    s.network = "outgoing"
    s.disk = DISK
    s.folders = { IMAGE .. ":/kosmos/image:ro" }
    if ANDROID then s.folders[#s.folders + 1] = ANDROID .. ":/kosmos/android:ro" end
    if CONTROL and how == "run" then s.folders[#s.folders + 1] = CONTROL .. ":/kosmos/control" end

    -- Kosmos's Downloads as Linux's own, read and write: what the browser
    -- saves is where Kosmos keeps what it saves (`docs/linux.md`).
    if how == "run" then
      if not fs.getattr("/Home/Downloads") then fs.send("/Home/Downloads", { type = "mkdir" }) end
      s.folders[#s.folders + 1] = "/Home/Downloads:/root/Downloads"
    end
    s.words[#s.words + 1] = "kosmos.modloop=" .. sandboxes.hex("/kosmos/image/modloop")

    if how == "setup" then
      s.words[#s.words + 1] = "kosmos.setup=" .. sandboxes.hex(REPO)
      s.words[#s.words + 1] = "kosmos.packages=" .. sandboxes.hex(PACKAGES)
    else
      s.words[#s.words + 1] = "kosmos.root=1"
      s.words[#s.words + 1] = "kosmos.app=" .. sandboxes.hex(APP)
    end
  end

  local got, why = sandboxes.start(s)

  if not got then
    say("Linux didn't start: " .. tostring(why))
    return false
  end

  id = got
  screen:attach(s.screen_region)
  return true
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
    { text = id and "Stop" or "Start",
      disabled = not id and not (stage ~= "disk" and fs.getattr(READY)),
      on_choose = function()
        if id then
          sandboxes.stop(s.name)
          id = nil
          screen:stopped()
          say("Linux stopped")
          tell("stopped")
        else
          stage = "run"
          if start("run") then say(RUNNING) end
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

--------------------------------------------------------------------------
-- The stages, a step each pass, so the window keeps drawing.
--------------------------------------------------------------------------

-- **Its disk made by `sandbox disk new`, in a process of its own**: a
-- drive that is writing zeroes answers nobody else until it is done, so a
-- window that made the disk itself waited, and dropped the pointer, a step
-- at a time (the M700, 14 October 2026). The program says how far it has
-- got in a file in `/Temporary`, which this reads a pass at a time.
local REPORT = "/Temporary/linux-disk.txt"
local launched, make_disk_at = false, nil
local hz = (sys.info() or {}).counter_hz or 62500000

local function make_disk()
  if not launched then
    launched = true
    fs.write(REPORT, "")
    steps[1].of = DISK_MB

    local reply, why = fs.send("/Running/wm", { type = "launch", program = "sandbox",
                                                args = ("disk new %s %d --report %s")
                                                       :format(DISK, DISK_MB, REPORT),
                                                wait = false })

    if not reply or not reply.ok then
      stage = "failed"
      say("Couldn't create the disk: " .. tostring(why or (reply and reply.error)))
    else
      say("Creating disk")
    end

    return
  end

  -- Four times a second is often enough to move a bar, and a read every
  -- pass made `/Temporary` the busiest drive on the machine.
  if sys.ticks() - (make_disk_at or 0) < hz // 4 then return end

  make_disk_at = sys.ticks()

  local text = fs.read(REPORT) or ""
  local failed = text:match("^failed (.*)")
  local done, of = text:match("^(%d+) (%d+)")

  if failed then
    stage = "failed"
    say("Couldn't create the disk: " .. failed)
    return
  end

  done = math.tointeger(tonumber(done or ""))

  if not done or done == made then return end

  made = done
  steps[1].done, steps[1].said = made, ("%d of %d MB"):format(made, DISK_MB)
  steps[1].detail = "Clearing the disk"
  say(("Creating disk, %d of %d MB"):format(made, DISK_MB))

  if made >= DISK_MB then
    stage = "setup"
    steps[1].detail = "Done"
    steps[2].said, steps[2].detail = "", "Starting Linux"
    if start("setup") then say("Setting up Linux") end
  end
end

-- What the setup says on its serial line, as the header's state.
-- **An APK into Android** (`docs/android.md`): copied into Downloads,
-- which Linux shares, where the guest's watcher finds and installs it and
-- says so on the serial line. Asked before Android is up, it waits, as
-- `--install`'s does.
local android_up, to_install = false, { option("install") }

local function install(path)
  local name = path:match("([^/]+)$") or path

  if not name:lower():match("%.apk$") then return false end

  if not android_up then
    to_install[#to_install + 1] = path
    return true
  end

  local into = "/Home/Downloads/" .. name

  if path ~= into then
    local ok, why = files.copy(path, into .. ".part")

    if ok then ok, why = files.move(into .. ".part", into) end
    if not ok then
      notify.post{ title = "Couldn't install " .. name, body = tostring(why) }
      return false
    end
  end

  notify.post{ title = "Installing " .. name, body = "Android installs it in a few seconds." }
  tell("installing " .. name)
  return true
end

local function heard_android(line)
  if line:match("^kosmos%-android: front ") and not android_up then
    android_up = true
    for _, path in ipairs(to_install) do install(path) end
    to_install = {}
  end

  local done = line:match("^kosmos%-android: installed (.+)$")
  local failed, why = line:match("^kosmos%-android: failed: (.+) would not install %- (.*)$")

  if done then
    notify.post{ title = done .. " installed", body = "It is in Android's applications." }
    tell("installed " .. done)
  elseif failed then
    notify.post{ title = "Couldn't install " .. failed, body = why }
    tell("not installed " .. failed)
  end
end

local function heard_setup(line)
  local what = line:match("^kosmos%-setup: (.*)$")

  if not what then return end

  if what == "done" then
    steps[3].done, steps[3].said = 100, "done"
    fs.write(READY, "set up from " .. REPO .. " with " .. PACKAGES .. "\n")
    tell("set up")
  elseif what:match("^failed") then
    stage = "failed"
    say("Setting up Linux " .. what)
  elseif what == "preparing the disk" then
    -- ext4 being made: the filesystem's step, half way while it runs.
    steps[2].done, steps[2].said = 0.5, ""
    steps[2].detail = "Formatting"
    say("Formatting disk")
  elseif what:match("^package ") then
    -- The package apk is on: downloaded, then unpacked onto the disk.
    local name, n, of = what:match("^package (%S+) (%d+) (%d+)")

    if name then
      steps[2].done, steps[2].said, steps[2].detail = 1, "ext4", "Done"
      steps[3].detail = ("Installing %s, %s of %s"):format(name, n, of)
    end
  else
    local percent = math.tointeger(tonumber(what:match("^(%d+)%%$") or ""))

    -- Installing begins once the filesystem is made.
    if what:match("^installing") or percent then
      steps[2].done, steps[2].said, steps[2].detail = 1, "ext4", "Done"
    end

    if percent then
      steps[3].done, steps[3].said = percent, percent .. "%"
      say(("Installing Linux, %d%%"):format(percent))
    else
      say("Setting up Linux: " .. what)
    end
  end

  draw_all()
end

if not draw_all() then return end

if stage == "console" or stage == "run" then
  if start(stage) then
    say(stage == "console" and "Console" or RUNNING)
  end
elseif stage == "disk" and fs.getattr(DISK) then
  -- A disk there from a setup that did not finish. Whole: set up again on
  -- it. Part made, its window closed while it grew: made again.
  local there = fs.getattr(DISK)

  if (there.size or 0) >= DISK_MB * 1024 * 1024 then
    made, stage = DISK_MB, "setup"
    steps[1].done, steps[1].of, steps[1].said = DISK_MB, DISK_MB, DISK_MB .. " MB"
    steps[1].detail = "Done"
    steps[2].detail = "Starting Linux"
    if start("setup") then say("Setting up Linux") end
  else
    fs.send(DISK, { type = "delete" })
  end
end

-- Moves with no button held too: Linux draws its own pointer's hover.
wmproto.track(win.handle, true)

local looked, heard, partial = sys.ticks(), 0, ""

while win.running do
  if stage == "disk" then make_disk() end

  screen:tick()
  screen:show(win, draw_all)

  -- Twice a second: what Linux said on its serial line - the setup's
  -- progress, a test's lines - and whether it is still running.
  if id and sys.ticks() - looked >= hz // 2 then
    looked = sys.ticks()

    -- Read until nothing is waiting, so a burst is not left behind.
    local text, next_at, r, got
    for _ = 1, 32 do
      text, next_at, r = sandboxes.read(s.name, heard)
      heard = next_at or heard
      if not text or #text == 0 then break end
      got = true
      partial = partial .. text

      for line in partial:gmatch("([^\n]*)\n") do
        line = line:gsub("\r", "")
        if TELL then print("linux: serial: " .. line) end
        heard_android(line)
        if stage == "setup" then heard_setup(line) end
      end

      partial = partial:match("([^\n]*)$") or ""
    end

    -- Ended: stopped only once its last lines have been read.
    if (not r or not r.running) and not got then
      sandboxes.stop(s.name)
      id = nil
      screen:stopped()

      -- Set up: started again, from its disk.
      if stage == "setup" and fs.getattr(READY) then
        stage = "run"
        sys.sleep(25)
        if start("run") then say(RUNNING) end
      elseif stage ~= "failed" then
        say("Linux stopped")
        tell("stopped")
      end
    end
  end

  -- Resting when there is nothing to watch: Linux stopped, or failed.
  local reply = wmproto.poll(win.handle, (id or stage == "disk") and 1 or 25)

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
      -- Files dropped from Tracker, a path a line: APKs into Android.
      local n = 0

      if ev.kind == "files" and RUNNING == "Android" then
        for path in tostring(ev.payload or ""):gmatch("[^\n]+") do
          if install(path) then n = n + 1 end
        end
      end

      pcall(ui.dropped, win, n > 0, n)
    else
      screen:event(ev)
    end
  end
end

if id then sandboxes.stop(s.name) end
