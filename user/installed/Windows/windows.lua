-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon sandboxes
-- kosmos: name Windows
-- kosmos: section System
-- kosmos: about Windows programs by Wine, in a Linux sandbox
-- kosmos: depends alpine
-- kosmos: opens exe msi
-- **Windows programs in a Kosmos window** (`docs/windows.md`,
-- `docs/windows.html`): Wine in a Linux sandbox of its own, its desktop
-- shown here. The sandbox, its setup and its screen are Linux's and
-- Android's (`sandboxsetup`, `sandboxscreen`); this file is the window.
--
--   windows                 Wine's desktop, 1024 by 768
--   windows PATH.exe        asks whether to run that program (or .msi)
--   windows 1280x800        at that size (a width a multiple of 16)
--   windows --memory MB     with that much memory (2048)
--   windows --processors N  with that many processors (4)
--   windows --tell          and say what it does, for a test to see

local ui = use("/Kosmos/Libraries/ui.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local sandboxscreen = use("/Kosmos/Libraries/sandboxscreen.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local sandboxsetup = use("/Kosmos/Libraries/sandboxsetup.lua")
local wine = use("/Kosmos/Libraries/wine.lua")
local files = use("/Kosmos/Libraries/files.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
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
local DISK = wine.DISK
local KEY_ESC = 1

-- A program handed to it, as Tracker hands a file it opens.
local PROGRAM = ARGS:match('^%s*"([^"]+%.[EeMm][XxSs][EeIi])"') or ARGS:match("^%s*(%S+%.[EeMm][XxSs][EeIi])")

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

-- One Windows: a second opened brings the first forward, hands it the
-- program it was given, and goes.
do
  local open = wmproto.windows()

  for _, w in ipairs(open and open.windows or {}) do
    if w.title == "Windows" and w.handle
       and not tostring(w.program or ""):find("launchfail", 1, true) then
      if PROGRAM then wine.hand_over(PROGRAM) end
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

-- The folder requests and answers pass through, shared with the guest,
-- which the sandbox refuses to start without.
files.make_folder(wine.CONTROL)

local state = "Starting..."
local say

local life = sandboxsetup.new{
  name = "windows", title = "Windows", disk = DISK, disk_mb = 8192,
  image = "/Home/Sandboxes/Images/alpine",
  memory = MEMORY, processors = PROCESSORS,
  repo = REPO, packages = PACKAGES, app = "sh /kosmos/windows/windows.sh",
  running = "Running", installs = "Install Linux and Wine",
  folders = { FOLDER .. ":/kosmos/windows:ro", wine.CONTROL .. ":/kosmos/control" },
  screen = screen, most = ("%dx%d"):format(MOST_W, MOST_H), tell = TELL,
  on_say = function(text) say(text) end,
  on_line = function(line)
    if line:find("windows: making C:", 1, true) then say("Making drive C:")
    elseif line:find("windows: desktop", 1, true) then say("Running") end
  end,
}

-- The dots, at the header's right, left of the three (`hig.md` 4).
local dots = { icon = "more", w = 26, h = 26 }

--
-- **A program run, asked first** (`docs/windows.html`): its name, version,
-- company and size, where it came from, and the processor it was built for,
-- read before anything runs. One this machine cannot run says why, with Run
-- dimmed. Several at once are asked in turn.
--
local queue, confirm = {}, nil
local draw_all

local function next_confirm()
  confirm = nil

  while not confirm and #queue > 0 do
    local path = table.remove(queue, 1)
    local facts, why = wine.peek(path)

    if facts then
      confirm = { path = path, facts = facts }
    else
      notify.post{ title = "Couldn't read " .. (path:match("([^/]+)$") or path), body = tostring(why) }
    end
  end

  screen:redraw()
  draw_all()
end

-- Asks whether to run the program at `path`. Returns false for a file that
-- is not one.
local function offer(path)
  local lower = tostring(path or ""):lower()

  if not (lower:match("%.exe$") or lower:match("%.msi$")) then return false end

  queue[#queue + 1] = path
  if not confirm then next_confirm() end
  return true
end

local function draw_confirm(s)
  local f = confirm.facts
  local version = f.version and (f.version:match("^%d") and ("version " .. f.version) or f.version)
  local facts = { version, f.company, files.size(f.size) }
  local kept = {}

  for _, v in ipairs(facts) do if v and v ~= "" then kept[#kept + 1] = v end end

  local built = f.installer and "A Windows installer"
                or ("Built for %s%s"):format(f.arch, f.dotnet and ", on .NET" or "")
  local lines = { { text = "From " .. confirm.path }, { text = built } }

  if f.dll then
    lines[3] = { text = "A library, which other programs load; it does not run by itself.", bad = true }
  elseif not f.runs then
    lines[3] = { text = "Built for " .. tostring(f.arch) .. ", which this machine can't run.", bad = true }
  end

  local no = { text = "Cancel" }
  local go = { text = f.installer and "Install" or "Run", go = true, disabled = not f.runs }

  pk.sheet(s, W, H, L.head, { title = f.installer and "Install This Program?" or "Run This Program?",
                             name = f.name, facts = table.concat(kept, " · "), lines = lines,
                             buttons = { no, go } })
  confirm.go, confirm.no = go, no

  if TELL and not confirm.told then
    confirm.told = true
    tell(("run sheet %s %s runs %s; %s at %d,%d; Cancel at %d,%d"):format(
         f.name, tostring(f.arch), f.runs and "yes" or "no", go.text,
         win.origin_x + go.x + go.w // 2, win.origin_y + go.y + 15,
         win.origin_x + no.x + no.w // 2, win.origin_y + no.y + 15))
  end
end

-- Runs it: asked of the agent once Windows is running, or kept until then.
local waiting = {}

local function run(path)
  if not life.id or state ~= "Running" then
    waiting[#waiting + 1] = path
    return
  end

  local n, why = wine.run(path)

  tell(n and ("asked to run " .. path) or ("could not ask: " .. tostring(why)))
end

-- An event while it asks: Run, Cancel or Escape, and nothing else.
local function confirm_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    next_confirm()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu then
    if confirm.go and not confirm.go.disabled and pk.inside(confirm.go, ev.x, ev.y) then
      run(confirm.path)
      next_confirm()
    elseif confirm.no and pk.inside(confirm.no, ev.x, ev.y) then
      next_confirm()
    end
  end
end

local function choose_program()
  local chooser = panel.open{
    start = "/Home/Downloads", title = "Run Program",
    filter = function(name)
      local lower = name:lower()
      return lower:match("%.exe$") ~= nil or lower:match("%.msi$") ~= nil
    end,
    on_choose = function(path) offer(path) end,
  }

  if chooser then chooser:run() end
end

function draw_all()
  local surface = win:surface()
  local three = (win.lights and win.lights.w) or 68

  dots.x, dots.y = W - L.lights_in - three - L.head_edge - 26, (L.head - 1 - 26) // 2
  pk.header(surface, 0, 0, W, "Windows", state, dots.x - 8)
  pk.iconbutton(surface, dots)
  surface:fill(0, L.head, W, H - L.head, 0xff101114)
  screen:blit(surface)

  if life:setting_up() then life:panel(surface, 0, L.head, W, H - L.head) end
  if confirm then draw_confirm(surface) end

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

-- What it is doing now, in the header. Once Windows runs, what was asked
-- to run before it did is run.
function say(text)
  state = text
  tell(text)

  if text == "Running" and #waiting > 0 then
    local list = waiting

    waiting = {}
    for _, path in ipairs(list) do run(path) end
  end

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
    { text = "Run Program…", on_choose = choose_program },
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
  if PROGRAM then offer(PROGRAM) end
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
    elseif confirm and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      confirm_event(ev)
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
      local n = 0

      if ev.kind == "files" then
        for path in tostring(ev.payload or ""):gmatch("[^\n]+") do
          if offer(path) then n = n + 1 end
        end
      end

      pcall(ui.dropped, win, n > 0, n)
    else
      screen:event(ev)
    end
  end

  -- Programs a second copy of the window handed over.
  for _, path in ipairs(wine.handed()) do offer(path) end
end

life:stop()
