-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon sandboxes
-- kosmos: name Windows
-- kosmos: section System
-- kosmos: about Windows programs by Wine, in a Linux sandbox
-- kosmos: depends alpine
-- kosmos: opens exe msi
-- kosmos: folders Sandboxes/Images read, Sandboxes/windows, Sandboxes/windows.img, Sandboxes/windows.img.ready, Downloads, Deskbar/Windows, Preferences/startup
-- kosmos: needs sandboxes
-- **Windows programs in a Kosmos window** (`docs/windows.md`,
-- `docs/windows.html`): Wine in a Linux sandbox of its own, its desktop
-- shown here. The sandbox, its setup and its screen are Linux's and
-- Android's (`sandboxsetup`, `sandboxscreen`); this file is the window.
--
--   windows                 Wine's desktop, 1024 by 768
--   windows PATH.exe        asks whether to run that program (or .msi)
--   windows --open ID       opens an installed program, as its launcher does
--   windows 1280x800        at that size (a width a multiple of 16)
--   windows --memory MB     with that much memory, not Settings' (2048)
--   windows --processors N  with that many processors, not Settings' (4)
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
local startup = use("/Kosmos/Libraries/startup.lua")
local opts = use("/Kosmos/Libraries/prefs.lua").open("windows", { memory = 2048, processors = 4 })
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

local FOLDER = "/Home/Apps/Windows"
local PACKAGES = "alpine-base eudev seatd cage wlr-randr dbus mesa-dri-gallium "
                 .. "font-dejavu xwayland wine"
local REPO = "http://dl-cdn.alpinelinux.org/alpine/v3.24"
local DISK = wine.DISK
local KEY_ESC = 1
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

-- An installed program to open, as its launcher asks.
local OPEN = ARGS:match("%-%-open%s+(%S+)")

-- A program handed to it, as Tracker hands a file it opens.
local PROGRAM = ARGS:match('^%s*"([^"]+%.[EeMm][XxSs][EeIi])"') or ARGS:match("^%s*(%S+%.[EeMm][XxSs][EeIi])")

local function tell(text)
  if TELL then print("windows: " .. text) end
end

-- Its memory in MB and its processors: the command line's, or Settings'.
local function memory()
  return math.tointeger(tonumber(option("memory") or "")) or math.tointeger(opts.memory) or 2048
end

local function processors()
  return math.tointeger(tonumber(option("processors") or "")) or math.tointeger(opts.processors) or 4
end

-- The sandbox's folders: Windows' own, the control folder, and each given
-- in Settings at `/kosmos/drives/<letter>`, which the agent makes that
-- drive. One that is no longer there is left out.
local function shares()
  local list = { FOLDER .. ":/kosmos/windows:ro", wine.CONTROL .. ":/kosmos/control" }

  for _, f in ipairs(opts.folders or {}) do
    if fs.getattr(f.path) then
      list[#list + 1] = f.path .. ":/kosmos/drives/" .. f.letter .. (f.write and "" or ":ro")
    else
      tell("folder " .. f.path .. " is not there")
    end
  end

  return list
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
      if OPEN then wine.open(OPEN) end
      fs.send("/Running/wm", { type = "raise", window = w.handle })
      tell("already open; brought forward")
      return
    end
  end
end

local win = ui.window{ title = "Windows", w = W, h = H, x = 80, y = 60,
                       direct = true, header = true, resizable = true, drops = true }
win.takes_keys = true         -- Control-C and the rest are the guest's

local screen = sandboxscreen.new{ w = SW, h = SH, top = L.head, most_w = MOST_W, most_h = MOST_H,
                                  name = "windows", tell = TELL }

if not win or not win:surface() then
  print("windows: no window")
  return
end

-- The folder requests and answers pass through, shared with the guest,
-- which the sandbox refuses to start without.
files.make_folder(wine.CONTROL)

local state = "Starting\u{2026}"
local say

local life = sandboxsetup.new{
  name = "windows", title = "Windows", disk = DISK, disk_mb = 8192,
  image = "/Home/Sandboxes/Images/alpine",
  memory = memory(), processors = processors(),
  repo = REPO, packages = PACKAGES, app = "sh /kosmos/windows/windows.sh",
  running = "Running", installs = "Install Linux and Wine",
  folders = shares(),
  screen = screen, most = ("%dx%d"):format(MOST_W, MOST_H), tell = TELL,
  on_say = function(text) say(text) end,
  on_line = function(line)
    if line:find("windows: ", 1, true) then tell("guest: " .. line:match("windows: (.*)")) end
    if line:find("windows: making C:", 1, true) then say("Making drive C:")
    elseif line:find("windows: desktop", 1, true) then say("Running") end
  end,
}

-- The header's tools: Run Program…, Programs… and the dots, at its right,
-- left of the three (`hig.md` 4).
local runtool = { icon = "run", w = 26, h = 26 }
local programstool = { icon = "all", w = 26, h = 26 }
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

-- A file that is not a program, dropped on the window, copied into
-- Downloads, which is Windows' D:, and the banner saying where. A folder
-- is refused: Windows Settings gives one. Returns whether it is there.
local function copy_in(path)
  local name = path:match("([^/]+)$") or path
  local attrs = fs.getattr(path)

  if attrs and attrs.kind == "directory" then
    notify.post{ title = "You can't drop a folder on Windows",
                 body = "Give " .. name .. " to Windows in Windows Settings, as its own drive." }
    return false
  end

  if files.parent(path) == "/Home/Downloads" then
    notify.post{ title = name .. " is in D:", body = "Downloads is drive D: in Windows." }
    return true
  end

  local as = files.free_name("/Home/Downloads", name)
  local ok, why = files.copy(path, "/Home/Downloads/" .. as)

  if not ok then
    notify.post{ title = "Couldn't copy " .. name, body = tostring(why) }
    return false
  end

  tell("copied " .. path .. " to D:\\" .. as)
  notify.post{ title = "Copied to D:\\" .. as, body = "Downloads is drive D: in Windows." }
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
    lines[3] = { text = "A library that other programs load. It does not run by itself.", bad = true }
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
    endings = { "exe", "msi" },
    on_choose = function(path) offer(path) end,
  }

  if chooser then chooser:run() end
end

--
-- **Programs…** (`docs/windows.html`): everything installed, each with its
-- icon from Windows and its folder; Open brings it up in the window.
-- Windows' picture waits behind it, dimmed.
--
local shelf = nil

-- Windows Settings, while it shows, and how it is drawn (below).
local settings, draw_settings = nil, nil

local function open_programs()
  shelf = { programs = wine.programs() or {}, top = 0, pictures = {} }
  draw_all()
end

local function close_programs()
  shelf = nil
  screen:redraw()
  draw_all()
end

-- A program's icon, read once.
local function picture_of(p)
  local got = shelf.pictures[p.id]

  if got == nil then
    local bytes = p.icon and fs.read(p.icon)
    local ok, made = false, nil

    if type(bytes) == "string" then ok, made = pcall(gfx.png, bytes) end
    got = ok and made or false
    shelf.pictures[p.id] = got
  end

  return got or nil
end

local function draw_programs(s)
  local rows = {}

  for _, p in ipairs(shelf.programs) do
    rows[#rows + 1] = { picture = picture_of(p), name = p.name, sub = p.folder, program = p,
                        second = { text = "Remove", disabled = not life.id },
                        button = { text = "Open", disabled = not life.id } }
  end

  shelf.sheet = { title = "Programs", top = shelf.top, rows = rows,
                 sub = #rows == 0 and "Nothing installed yet. An installer run from Downloads adds its programs here."
                       or (#rows == 1 and "1 installed" or ("%d installed"):format(#rows)) }
  pk.list(s, W, H, L.head, shelf.sheet)

  if TELL and shelf.told ~= shelf.top then
    shelf.told = shelf.top
    for i = shelf.top + 1, math.min(#rows, shelf.top + shelf.sheet.shown) do
      local b = rows[i].button

      local r = rows[i].second

      tell(("row %s Open at %d,%d, Remove at %d,%d"):format(rows[i].program.id,
           win.origin_x + b.x + b.w // 2, win.origin_y + b.y + b.h // 2,
           win.origin_x + r.x + r.w // 2, win.origin_y + r.y + r.h // 2))
    end
    local done = shelf.sheet.done

    tell(("programs %d; Done at %d,%d"):format(#rows, win.origin_x + done.x + done.w // 2,
                                              win.origin_y + done.y + done.h // 2))
  end
end

-- Opens the program `id` once Windows runs.
local opening = {}

local function open_program(id)
  if not life.id or state ~= "Running" then
    opening[#opening + 1] = id
    return
  end

  local n, why = wine.open(id)

  tell(n and ("asked to open " .. id) or ("could not ask: " .. tostring(why)))
end

-- Asks Windows to run the uninstaller of program `p`, which asks the
-- person itself. Programs… lists it no longer once its shortcut is gone.
local removing = {}

local function remove_program(p)
  local n, why = wine.remove(p.id)

  tell(n and ("asked to remove " .. p.id) or ("could not ask: " .. tostring(why)))
  if n then
    removing[n] = p
  else
    notify.post{ title = "Couldn't remove " .. p.name, body = tostring(why) }
  end
end

-- The agent's answers to Remove: a banner when it could not start one.
local function removed()
  for n, p in pairs(removing) do
    local said = wine.answer(n)

    if said then
      removing[n] = nil
      tell("remove " .. p.id .. ": " .. said)
      if said ~= "ok" then
        notify.post{ title = "Couldn't remove " .. p.name, body = said:gsub("^failed:?%s*", "") }
      end
    end
  end
end

-- An event while Programs… is open: it takes them all. Escape and Done put
-- it away, and the wheel scrolls its rows.
local function programs_event(ev)
  local sh = shelf.sheet

  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then
    close_programs()
  elseif ev.type == "wheel" and sh then
    shelf.top = math.max(0, math.min(#sh.rows - sh.shown, shelf.top - (ev.n or 0)))
    draw_all()
  elseif ev.type == "mouse" and ev.action == "press" and not ev.menu and sh then
    if pk.inside(sh.done, ev.x, ev.y) then return close_programs() end

    for i = shelf.top + 1, math.min(#sh.rows, shelf.top + sh.shown) do
      local row = sh.rows[i]

      if not row.button.disabled and pk.inside(row.button, ev.x, ev.y) then
        open_program(row.program.id)
        return close_programs()
      end

      if not row.second.disabled and pk.inside(row.second, ev.x, ev.y) then
        remove_program(row.program)
        return close_programs()
      end
    end
  end
end

function draw_all()
  local surface = win:surface()
  local three = (win.lights and win.lights.w) or 68

  dots.x, dots.y = W - L.lights_in - three - L.head_edge - 26, (L.head - 1 - 26) // 2
  programstool.x, programstool.y = dots.x - 8 - 26, dots.y
  runtool.x, runtool.y = programstool.x - 4 - 26, dots.y
  pk.header(surface, 0, 0, W, "Windows", state, runtool.x - 8)
  pk.iconbutton(surface, runtool)
  pk.iconbutton(surface, programstool)
  pk.iconbutton(surface, dots)
  surface:fill(0, L.head, W, H - L.head, 0xff101114)
  screen:blit(surface)

  if life:setting_up() then life:panel(surface, 0, L.head, W, H - L.head) end
  if confirm then draw_confirm(surface)
  elseif shelf then draw_programs(surface)
  elseif settings then draw_settings(surface) end

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

-- What it is doing now, in the header. Once Windows runs, what was asked
-- to run before it did is run.
function say(text)
  state = text
  tell(text)

  if text == "Running" then
    local paths, ids = waiting, opening

    waiting, opening = {}, {}
    for _, path in ipairs(paths) do run(path) end
    for _, id in ipairs(ids) do open_program(id) end
  end

  screen:redraw()
  draw_all()
end

--------------------------------------------------------------------------
-- **Windows Settings** (`docs/windows.html`): memory and processors, used
-- from the next start; the folders Windows may use, each a drive from E:,
-- read only until switched; and whether it starts with Kosmos.
--------------------------------------------------------------------------

local MEMORIES, COUNTS, LETTERS = { 1024, 2048, 4096 }, { 1, 2, 4 }, { "e", "f", "g", "h" }

local function index_of(list, value)
  for i, v in ipairs(list) do
    if v == value then return i end
  end
end

local function open_settings()
  settings = { startup = startup.has("windows") }
  screen:redraw()
  draw_all()
end

-- Closed, and what was chosen handed to the next start.
local function close_settings()
  settings = nil
  life.memory, life.processors, life.folders = memory(), processors(), shares()
  screen:redraw()
  draw_all()
end

-- A folder of /Home chosen, given the first free letter, read only.
local function add_folder()
  local chooser = panel.folder{
    start = "/Home", title = "Give Windows a Folder", button = "Add",
    on_choose = function(path)
      local given, used = opts.folders or {}, {}

      if not path:match("^/Home/[^%s:]+$") then
        notify.post{ title = "Windows can't use " .. path,
                     body = "Windows can use a folder in /Home whose path has no spaces or colons." }
        return
      end

      for _, f in ipairs(given) do
        if f.path == path then return end
        used[f.letter] = true
      end

      for _, letter in ipairs(LETTERS) do
        if not used[letter] then
          given[#given + 1] = { path = path, letter = letter, write = false }
          opts:set("folders", given)
          tell("folder " .. path .. " as " .. letter:upper() .. ":")
          break
        end
      end

      draw_all()
    end,
  }

  if chooser then chooser:run() end
end

function draw_settings(s)
  local theme = ui.theme
  local given = opts.folders or {}
  local mem = { w = 180, chosen = index_of(MEMORIES, memory()),
                items = { { text = "1 GB" }, { text = "2 GB" }, { text = "4 GB" } } }
  local cpus = { w = 180, chosen = index_of(COUNTS, processors()),
                 items = { { text = "1" }, { text = "2" }, { text = "4" } } }
  local add = { text = "Add Folder…", h = 28, disabled = #given >= #LETTERS }
  local start = { on = settings.startup }
  local rows = {}

  local function draw_folders(_, x, y, w)
    s:text(x, y + 6, "Downloads as D: · read and write", theme.text_dim, nil, "ui")

    for i, f in ipairs(given) do
      local ry = y + 30 + (i - 1) * 36
      local remove = { text = "Remove", h = 28, y = ry }
      local mode = { w = 200, y = ry, chosen = f.write and 2 or 1,
                     items = { { text = "Read Only" }, { text = "Read and Write" } } }

      remove.w = pk.button_width(remove.text)
      remove.x = x + w - remove.w
      mode.x = remove.x - 10 - mode.w
      s:text(x, ry + 6, ui.fitted((f.path:match("[^/]+$") or f.path) .. " as " .. f.letter:upper() .. ":",
                                  mode.x - 10 - x, "ui"), theme.text, nil, "ui")
      pk.segments(s, mode)
      pk.button(s, remove)
      rows[i] = { mode = mode, remove = remove }
    end

    add.x, add.y, add.w = x, y + 30 + #given * 36, pk.button_width(add.text)
    pk.button(s, add)
  end

  local form = { title = "Windows Settings", w = 620, rows = {
    { label = "Memory", h = 44, draw = function(_, x, y)
      mem.x, mem.y = x, y
      pk.segments(s, mem)
    end },
    { label = "Processors", h = 54, draw = function(_, x, y)
      cpus.x, cpus.y = x, y
      pk.segments(s, cpus)
      s:text(x, y + 34, "Used from the next start.", theme.text_dim, nil, "ui")
    end },
    { label = "Folders", h = 30 + #given * 36 + 40, draw = draw_folders },
    { label = "Start with Kosmos", h = 44, draw = function(_, x, y)
      start.x, start.y = x, y
      pk.switch(s, start)
    end },
  } }

  pk.form(s, W, H, L.head, form)
  settings.mem, settings.cpus, settings.rows, settings.add = mem, cpus, rows, add
  settings.start, settings.done = start, form.done

  if TELL then
    local function at(b, dx) return ("%d,%d"):format(win.origin_x + b.x + dx, win.origin_y + b.y + b.h // 2) end
    local said = ("settings memory %d processors %d folders %d startup %s; 4 GB at %s; 1 processor at %s; "
                  .. "Add Folder at %s; switch at %s; Done at %s"):format(
      memory(), processors(), #given, settings.startup and "on" or "off", at(mem, mem.w * 5 // 6),
      at(cpus, cpus.w // 6), at(add, add.w // 2), at(start, 20), at(form.done, form.done.w // 2))

    for i, f in ipairs(given) do
      said = said .. ("; %s: %s %s, Read and Write at %s, Remove at %s"):format(f.letter:upper(), f.path,
        f.write and "write" or "read", at(rows[i].mode, rows[i].mode.w * 3 // 4), at(rows[i].remove, 20))
    end

    if said ~= settings.told then
      settings.told = said
      tell(said)
    end
  end
end

-- An event while Windows Settings shows.
local function settings_event(ev)
  if ev.type == "rawkey" and ev.code == KEY_ESC and ev.down then return close_settings() end
  if not (ev.type == "mouse" and ev.action == "press" and not ev.menu) then return end

  local given = opts.folders or {}
  local m = pk.segment_at(settings.mem, ev.x, ev.y)
  local c = pk.segment_at(settings.cpus, ev.x, ev.y)

  if m then
    opts:set("memory", MEMORIES[m])
  elseif c then
    opts:set("processors", COUNTS[c])
  elseif pk.inside(settings.start, ev.x, ev.y) then
    settings.startup = not settings.startup
    startup.set("windows", settings.startup)
  elseif not settings.add.disabled and pk.inside(settings.add, ev.x, ev.y) then
    return add_folder()
  elseif pk.inside(settings.done, ev.x, ev.y) then
    return close_settings()
  else
    for i, row in ipairs(settings.rows) do
      local mode = pk.segment_at(row.mode, ev.x, ev.y)

      if mode then
        given[i].write = mode == 2
        opts:set("folders", given)
        break
      elseif pk.inside(row.remove, ev.x, ev.y) then
        table.remove(given, i)
        opts:set("folders", #given > 0 and given or nil)
        break
      end
    end
  end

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
          say("Starting\u{2026}")
        end
      end },
    { text = "Run Program…", line = "run", on_choose = choose_program },
    { text = "Programs…", line = "all", on_choose = open_programs },
    { heading = true, text = "Files" },
    { text = "Show Downloads", on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/tracker.lua",
                               args = "/Home/Downloads", wait = false })
    end },
    { foot = "right", text = "Windows Settings…", line = "settings", on_choose = open_settings },
  }

  win:open_app_menu(dots, items)
end

if not draw_all() then return end

do
  local began = life:begin()

  if began then say(began == "run" and "Starting\u{2026}" or "Setting up Windows") end
  if PROGRAM then offer(PROGRAM) end
  if OPEN then open_program(OPEN) end
end

local PROGRAM_FILE = FOLDER .. "/windows.lua"
local looked, handed_at = 0, 0

wmproto.track(win.handle, true)

while win.running do
  life:tick()
  if next(removing) then removed() end
  screen:tick()
  screen:show(win, draw_all)

  local reply = wmproto.poll(win.handle, (life.id or life.stage == "disk") and 1 or 25)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      -- a menu's own
    elseif confirm and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      confirm_event(ev)
    elseif shelf and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      programs_event(ev)
    elseif settings and ev.type ~= "close" and ev.type ~= "resize" and ev.type ~= "drop" then
      settings_event(ev)
    elseif ev.type == "close" then
      win:close()
    elseif ev.type == "resize" and ev.w and ev.h then
      W, H = ev.w, ev.h
      screen:follow(ev.w, ev.h)
      draw_all()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and pk.inside(dots, ev.x, ev.y) then
      dots_menu()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and pk.inside(runtool, ev.x, ev.y) then
      choose_program()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and pk.inside(programstool, ev.x, ev.y) then
      open_programs()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" and ev.y < L.head then
      win:take_hold(ev.x, ev.y)
    elseif ev.type == "drop" then
      local n = 0

      if ev.kind == "files" then
        for path in tostring(ev.payload or ""):gmatch("[^\n]+") do
          if offer(path) or copy_in(path) then n = n + 1 end
        end
      end

      pcall(ui.dropped, win, n > 0, n)
    else
      screen:event(ev)
    end
  end

  -- Programs a second copy of the window handed over, once a second, and
  -- the launchers kept to what is installed, every ten.
  if sys.ticks() - handed_at > HZ then
    handed_at = sys.ticks()
    for _, path in ipairs(wine.handed()) do offer(path) end
  end
  if state == "Running" and sys.ticks() - looked > 10 * HZ then
    looked = sys.ticks()
    for _, line in ipairs(wine.launchers(PROGRAM_FILE) or {}) do tell("launcher " .. line) end
  end
end

life:stop()
