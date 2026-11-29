-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon Prefs_Backgrounds
-- kosmos: name Loading
-- kosmos: section none
--
-- loading: the desktop starting, over the whole screen - how the machine
-- boots (`docs/pewter.md` P1, *At every boot*).
--
-- The window manager starts what Astra's file names and then the Startup
-- page's items, and posts this window a `loading` event as each one starts
-- and as it arrives - its first window drawn, or running when it opens
-- none. Nothing here asks: what is drawn is what was posted. When every
-- row has settled, or when nothing has moved for a second and a half -
-- the desktop does not wait for a slow one - the window goes, and the
-- desktop is what is underneath it.
--
-- It was the desktop chooser's second half. The chooser offered a card for
-- each desktop, and there were three; Pewter and Starlight were removed on
-- 29 November 2026 (`docs/pewter.md`), and with one desktop the cards had
-- nothing to offer, so only the loader is left.
--
-- A program rather than a part of the window manager, because it is a
-- window like any other, drawn by the kit, and a loader that went wrong
-- is a loader that died rather than a window manager that did.
--

local ui       = use("/Kosmos/Libraries/ui.lua")
local desktops = use("/Kosmos/Libraries/desktops.lua")

-- Its own colours, which are no look's: it comes before the desktop's
-- first window, and is the same whichever look is chosen after it.
local C = {
  ground   = 0xff10131c,
  card     = 0xff1e2433,
  sel      = 0xff7fb0ff,
  ink      = 0xffeef0f6,
  dim      = 0xff9aa1b3,
  foot     = 0xff79809a,
  well     = 0xff262d3f,
  good     = 0xff7ed49a,
  bad      = 0xffff8f84,
  slow     = 0xfff0c36a,
}

local W, H = gfx.screen():size()

local QUIET = 1.5                -- seconds with nothing moving: the loader ends
local LINGER = 0.7               -- seconds the finished loader stays

local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

-- The desktop it starts, by its file's name.
local NAME = desktops.DEFAULT

--------------------------------------------------------------------------
-- What is loading.
--------------------------------------------------------------------------

local load = { name = NAME, rows = {}, changed = sys.ticks() }

--------------------------------------------------------------------------
-- Drawing.
--------------------------------------------------------------------------

local function centred(g, y, s, colour, role, px)
  local face = ui.sized(role or "ui", px)
  g:text((W - gfx.measure(s, face)) // 2, y, s, colour, C.ground, role, px)
end

local STATE = {
  starting = { "starting", C.dim },
  ready    = { "ready", C.good },
  ended    = { "ready", C.good },
  failed   = { "did not start", C.bad },
  slow     = { "left starting", C.slow },
  waiting  = { "left starting", C.slow },
}

local function draw_loader(g)
  local top = H // 5

  centred(g, top, load.done and "READY" or "STARTING", C.dim, "mono", 13)
  centred(g, top + 28, load.name, C.ink, "heading", 30)

  local x, w = (W - 560) // 2, 560
  local y = top + 90
  local part = nil
  local settled = 0

  for _, row in ipairs(load.rows) do
    if row.part ~= part then
      part = row.part
      g:text(x, y, part == "desktop" and "The desktop" or "Opening with it",
             C.foot, C.ground, "ui", 13)
      y = y + 24
    end

    local st = STATE[row.state] or STATE.starting

    if row.state ~= "starting" then settled = settled + 1 end

    g:fill_round(x, y, w, 34, C.card, 6)
    g:text(x + 14, y + 8, row.program, C.ink, C.card, "ui", 15)

    local said = st[1] .. (row.ms and row.state ~= "failed" and ("  " .. row.ms .. " ms") or "")
    local face = ui.sized("mono", 13)

    g:text(x + w - 14 - gfx.measure(said, face), y + 10, said, st[2], C.card, "mono", 13)
    y = y + 40

    if row.error then
      g:text(x + 14, y - 4, row.error, C.bad, C.ground, "ui", 12)
      y = y + 18
    end
  end

  -- The bar: how much has settled.
  y = y + 10
  g:fill_round(x, y, w, 4, C.well, 2)

  if #load.rows > 0 then
    g:fill_round(x, y, w * settled // #load.rows, 4, C.sel, 2)
  end

  local foot = "Each piece is ready when its first window is drawn."

  for _, row in ipairs(load.rows) do
    if row.state == "failed" then
      foot = "One did not start. The desktop opens anyway, and the log says why."
    elseif (row.state == "slow" or row.state == "waiting") and foot:sub(1, 3) ~= "One" then
      foot = "One is slow. The desktop opens without it."
    end
  end

  centred(g, y + 20, foot, C.foot, "ui", 13)
end

local screen = ui.view{ x = 0, y = 0, w = W, h = H }

function screen:draw(g)
  g:fill(0, 0, self.w, self.h, C.ground)
  draw_loader(g)
end

local win = ui.window{ title = "Loading", w = W, h = H, fullscreen = true }

if not win then
  print("loading: no window")
  return
end

win:add(screen)

--------------------------------------------------------------------------
-- What the window manager posts, as each piece moves.
--------------------------------------------------------------------------

--
-- A row's name for a person: the application's own (`-- kosmos: name`),
-- with its words after it - `tracker desktop` is Tracker (desktop). Asked
-- once a program, and the program's word when it has none.
--
local names = {}

local function named(program)
  program = tostring(program or "?")

  local word, rest = program:match("^(%S+)%s*(.*)$")
  word = word or program

  if names[word] == nil then
    local path = fs.program and fs.program(word)
    local attrs = path and fs.getattr(path)

    names[word] = (type(attrs) == "table" and type(attrs.title) == "string"
                   and attrs.title ~= "" and attrs.title) or word
  end

  return names[word] .. ((rest and rest ~= "") and (" (" .. rest .. ")") or "")
end

win.on_event = function(_, ev)
  if ev.type ~= "loading" then return false end

  load.changed = sys.ticks()

  if ev.done then
    load.done = true
    load.leave = sys.ticks() + math.floor(LINGER * hz)
    return true
  end

  local i = math.tointeger(ev.index)

  if not i or i < 1 or i > 64 then return false end

  load.rows[i] = { program = named(ev.program), state = tostring(ev.state or "starting"),
                   ms = math.tointeger(ev.ms), error = ev.error and tostring(ev.error) or nil,
                   part = ev.part == "startup" and "startup" or "desktop" }

  -- Said, as the row is drawn: what this window heard, which is what the
  -- loader shows - the window manager's own line says only what it sent.
  if load.rows[i].state ~= "starting" then
    print(("loading: heard %s %s"):format(load.rows[i].program, load.rows[i].state))
  end

  return true
end

--
-- **Started at once**: the window manager is asked to start the desktop,
-- and told this window is the one to post its rows to.
--
local reply, err = fs.send("/Running/wm", { type = "desktop", name = NAME,
                                            watch = win.handle })

if not reply or not reply.ok then
  -- Gone rather than left over the screen with nothing to say: what the
  -- window manager could not start is in the log.
  print(("loading: %s was not started: %s"):format(NAME,
        tostring(reply and reply.error or err)))
  win:close()
  return
end

print(("loading: starting %s"):format(NAME))

-- Asked again soon while it loads, for the quiet and the linger clocks.
win.poll_wait_ticks = 5

function win:on_frame()
  local now = sys.ticks()

  -- Quiet for a second and a half with something still starting: the
  -- desktop does not wait for it, and neither does this.
  if not load.done and now - load.changed > QUIET * hz and #load.rows > 0 then
    for _, row in ipairs(load.rows) do
      if row.state == "starting" then row.state = "waiting" end
    end

    print("loading: something is slow, and the desktop opens without it")
    load.done = true
    load.leave = now + math.floor(LINGER * hz)
    return true
  end

  if load.leave and now > load.leave then
    print(("loading: %s is up"):format(load.name))
    win:close()
  end

  return false
end

win:run()
