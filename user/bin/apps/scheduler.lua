-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon scheduler
-- kosmos: name Scheduler
-- kosmos: section System
-- kosmos: about How Kosmos shares its processors, drawn as it happens
-- kosmos: folders none
-- kosmos: needs gpu
-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- How Kosmos shares its processors, shown so a person can see it.
--
--   wm scheduler
--
-- **As `docs/scheduler.html` draws it** (`docs/scheduler.md` G2; Diego, 11
-- October 2026: "it should be redesigned to better explain what it does,
-- how changing the scheduler affects performance and responsiveness, and
-- else in a visual way", and of the drawing: "Perfect"):
--
--   - **the modes as cards**, each with one line saying what it is for, a
--     tick on the one in force - Balanced (the priority policy), Fair (round robin)
--     and Game mode (G3 and G4, built 14 October: a band of its own
--     and a core of its own for one application);
--   - **who ran**: a lane for each processor over the last two seconds,
--     a colour a band, from what each core records at every tick
--     (`sys.sched_lane`) - drawn by the kit's `ui.lanes`, which System
--     Monitor's CPU page draws too, and counted by `meters.lanes`;
--   - **the bands as a ladder**, each with what lives in it;
--   - **the time slice** - the quantum - from snappier to throughput;
--   - **the numbers that matter**: how often the processors switch and the
--     longest the keys waited.
--
-- A choice takes effect at once on every core and is kept for every start
-- (`scheduling.lua`, G1).

local ui         = use("/Kosmos/Libraries/ui.lua")
local text       = use("/Kosmos/Libraries/text.lua")
local scheduling = use("/Kosmos/Libraries/scheduling.lua")
local meters     = use("/Kosmos/Libraries/meters.lua")
local theme      = ui.theme
local L          = ui.layout

local TELL = (tostring(args or "")):find("%-%-tell") ~= nil

local info = sys.scheduler()

if not info then
  print("scheduler: this machine does not report its scheduler")
  return
end

local cpu = fs.read("/Devices/cpu") or {}
local counter_hz = cpu.counter_hz or 62500000
local CORES = 1

-- As many processors as answer for themselves.
do
  local n = 0
  while sys.sched_lane(n + 1) do n = n + 1 end
  CORES = math.max(1, n)
end

-- The bands by the kernel's names for its numbers (`band_names`), so this
-- page does not keep a numbering of its own; and their colours, the kit's
-- (`ui.lanes.inks`) - a sign, the same in every look, and the same as the
-- lanes System Monitor draws.
local INKS = ui.lanes.inks(info.band_names)
local BAND = INKS.number

local INPUT, AUDIO, DISPLAY = BAND.input or -1, BAND.audio or -1, BAND.display or -1
local NORMAL, LOW = BAND.normal or -1, BAND.low or -1
local GAME_INK = ui.lanes.GAME
local BAND_INK = INKS.by
local SELECT = 0xff2f6bdc

local W = 960
local PAD, GAP = 16, 12

--------------------------------------------------------------------------
-- The modes.
--------------------------------------------------------------------------

local MODES = {
  { key = "priority", title = "Balanced",
    text = "Keys, sound and the screen never wait." },
  { key = "round-robin", title = "Fair",
    text = "Every thread gets equal turns." },
  { key = "game", title = "Game mode",
    text = "The game in front runs above other programs.", game = true },
}

local RUNGS = {
  { band = INPUT, name = "Keyboard, mouse", text = "Always first" },
  { band = AUDIO, name = "Sound", text = "Groove, Music" },
  { band = DISPLAY, name = "Display", text = "Window manager" },
  { band = "game", name = "Game", text = "Game mode is off" },
  { band = NORMAL, name = "Normal", text = "Applications and servers" },
  { band = LOW, name = "Low", text = "Indexing, thumbnails" },
}

local TURNS_MS = { 4, 8, 20, 40, 100 }

local function policy_name() return info.policies[info.policy] or "?" end

local function mode_of_policy()
  for i, m in ipairs(MODES) do
    if m.key == policy_name() then return i end
  end
end

--------------------------------------------------------------------------
-- What the processors did: sampled twice a second.
--------------------------------------------------------------------------

-- Who ran, its switches a second and the keys' longest wait: the
-- differences `meters.lanes`', which System Monitor's CPU page reads too.
local who_ran = meters.lanes(counter_hz, INPUT)
local lanes = who_ran.lanes
local switches_per_second = nil
local keys_wait_ms = nil
local said = "read from the kernel, not remembered"
local readings = {}

local function sample()
  for c = 1, CORES do readings[c] = sys.sched_lane(c) or false end

  who_ran:take(readings, sys.ticks(), CORES)
  switches_per_second, keys_wait_ms = who_ran.switches, who_ran.keys_ms
end

--
-- **Game mode is the window manager's** (`wm/gamemode.lua`): which
-- application has it, and the applications with a window to give it to,
-- asked twice a second with the lanes.
--
local game = { state = {}, apps = {} }

local function read_game(op, pid)
  local ok, reply = pcall(fs.send, "/Running/wm", { type = "game", op = op or "state", pid = pid })

  if ok and type(reply) == "table" and reply.ok ~= false then
    game.state = reply.state or {}
    game.apps = reply.apps or game.apps
  end

  return ok and reply
end

local function refresh(words)
  info = sys.scheduler() or info
  said = words or said
end

local game_menu                       -- forward: the Game mode card's menu
local win, err                        -- made below, once the page is measured

local function choose_mode(i, spot)
  local m = MODES[i]

  if m.game then
    game_menu(spot)
    return
  end

  local index = scheduling.index_of(m.key, info)

  if not index then
    refresh(("no policy called %s here"):format(m.key))
    return
  end

  local ok, why = sys.set_policy(index)

  if ok then scheduling.keep{ policy = m.key } end

  refresh(ok and m.title
          or ("Couldn't choose %s: %s"):format(m.title, tostring(why)))
  print(("scheduler: chose %s - %s, the kernel says %s"):format(m.key, ok and "in force" or tostring(why),
        policy_name()))
end

--
-- **The Game mode card asks which application** (`docs/scheduler.md`: "the
-- running ones ... and any can be chosen"): a menu of the applications with
-- a window, the one that has it ticked, and "Game mode off".
--
local function game_items()
  read_game("state")

  local items = {}

  for _, a in ipairs(game.apps) do
    local title = tostring(a.title or a.program or a.pid)

    items[#items + 1] = { text = title, mark = game.state.pid == a.pid, on_choose = function()
      read_game("start", a.pid)
      refresh(("Game mode: %s"):format(title))
      print(("scheduler: game mode for %s, the window manager says %s"):format(title, tostring(game.state.title)))
    end }
  end

  if game.state.pid then
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Game mode off", on_choose = function()
      read_game("stop")
      refresh("Game mode off")
      print("scheduler: game mode off, the window manager says " .. tostring(game.state.title))
    end }
  end

  return items
end

function game_menu(spot)
  local items = game_items()

  print(("scheduler: game mode menu, %d application%s"):format(#game.apps, #game.apps == 1 and "" or "s"))
  win:open_menu(win.origin_x + spot.x, win.origin_y + L.head + spot.y + spot.h, items)
end

local function choose_turn(ms)
  local ticks = math.max(1, (ms * info.tick_hz + 500) // 1000)
  local ok, why = sys.set_quantum(ticks)

  if ok then scheduling.keep{ quantum = ticks } end

  refresh(ok and ("Time slice %d ms"):format(ms)
          or ("Couldn't set a time slice of %d ms: %s"):format(ms, tostring(why)))
  print(("scheduler: a turn of %d ms - %s"):format(ms, ok and "in force" or tostring(why)))
end

--------------------------------------------------------------------------
-- The page: measured from the faces in force, not copied from the
-- drawing's pixels, so a larger look's type still fits.
--------------------------------------------------------------------------

local LBL = "label"
local LH = gfx.height(LBL)
local UH = gfx.height("ui")
local MODE_W = (W - 2 * PAD - 2 * GAP) // 3
local MODE_TEXT_W = MODE_W - 24

local mode_h = 0

for _, m in ipairs(MODES) do
  local lines = #ui.wrapped(m.text, MODE_TEXT_W, LBL)

  mode_h = math.max(mode_h, 10 + UH + 4 + lines * LH + 10)
end

-- A time slice: its title, the choices, the bar, and its two ends - on one
-- line where they fit, else one under the other.
local TRADE_LEFT, TRADE_RIGHT = "Snappier", "Throughput"
local function trade_lines(w)
  return gfx.measure(TRADE_LEFT, "label") + 16 + gfx.measure(TRADE_RIGHT, "label") <= w - 24 and 1 or 2
end
local LEFT_W = (W - 2 * PAD - GAP) * 155 // 255
local RIGHT_W = W - 2 * PAD - GAP - LEFT_W
local TURN_H = 10 + LH + 6 + UH + 4 + 10 + 6 + 6 + trade_lines(RIGHT_W) * LH + 10
local LANES_H = 10 + LH + 8 + ui.lanes.height(CORES, { face = LBL, w = LEFT_W - 24, inks = INKS }) + 10
local TILE_H = 8 + gfx.height("title") + LH + 8
local LADDER_H = 10 + LH + 8 + #RUNGS * (LH + 8) + 6 + LH + 10

local BODY_TOP = GAP
local MODES_Y = BODY_TOP
local PANES_Y = MODES_Y + mode_h + GAP
local LEFT_H = LANES_H + GAP + TILE_H
local RIGHT_H = LADDER_H + GAP + TURN_H
local H = L.head + PANES_Y + math.max(LEFT_H, RIGHT_H) + PAD

win, err = ui.window{ title = "Scheduler", w = W, h = H, x = 120, y = 70, header = true }

if not win then
  print("scheduler: " .. tostring(err))
  return
end

local function sub()
  local m = MODES[mode_of_policy() or 1]

  return mode_of_policy() and m.title or policy_name()
end

local icon = ui.view{ x = 0, y = 0, w = 26, h = 26 }
function icon:draw(g) g:icon(0, 0, "scheduler.png", 26) end

--
-- **The three dots** (`docs/dots.html`): the modes, Game Mode's choice of
-- window as a submenu - the card's own menu - and the turns, the ones in
-- force ticked.
--
local dots = ui.dots(function()
  local using = mode_of_policy()
  local now_ms = info.quantum * 1000 // info.tick_hz
  local items = { { heading = true, text = "Mode" } }

  for i, m in ipairs(MODES) do
    if m.game then
      local games = game_items()

      items[#items + 1] = { text = "Game Mode", mark = game.state.pid ~= nil,
                            submenu = (#games > 0) and games or nil,
                            disabled = (#games == 0) or nil }
    else
      items[#items + 1] = { text = m.title, mark = using == i,
                            on_choose = function() choose_mode(i) end }
    end
  end

  items[#items + 1] = { heading = true, text = "Turn" }

  for _, ms in ipairs(TURNS_MS) do
    items[#items + 1] = { text = ("%d ms"):format(ms), mark = ms == now_ms,
                          on_choose = function() choose_turn(ms) end }
  end

  items[#items + 1] = ui.shortcuts_foot()
  return items
end)

local head = ui.header{ x = 0, y = 0, w = W, title = "Scheduler", sub = sub(), left = { icon },
                        right = { dots }, title_bar = true }

win:add(head)

local page = ui.view{ x = 0, y = L.head, w = W, h = H - L.head }
local spots = {}                    -- what a click lands on, made as it is drawn

local function pane(g, x, y, w, h)
  g:fill_round(x, y, w, h, theme.sunken, theme.radius.card)
  g:frame_round(x, y, w, h, theme.line_soft, theme.radius.card)
end

local function pane_title(g, x, y, w, title, note)
  g:text(x + 12, y + 10, title, theme.text, nil, LBL)

  if note then
    g:text(x + w - 12 - gfx.measure(note, LBL), y + 10, note, theme.text_dim, nil, LBL)
  end
end

local function draw_modes(g)
  local using = mode_of_policy()

  for i, m in ipairs(MODES) do
    local x, y = PAD + (i - 1) * (MODE_W + GAP), MODES_Y
    local on = i == using or (m.game and game.state.pid ~= nil)
    local tag = m.game and game.state.pid and ui.fitted(tostring(game.state.title), MODE_W // 3, LBL)
    local title = on and ("\u{2713} " .. m.title) or m.title

    g:fill_round(x, y, MODE_W, mode_h, on and theme.mix(theme.raised, SELECT, 150) or theme.raised, theme.radius.card)
    g:frame_round(x, y, MODE_W, mode_h, on and SELECT or theme.line_soft, theme.radius.card)
    if on then g:frame_round(x + 1, y + 1, MODE_W - 2, mode_h - 2, SELECT, theme.radius.card - 1) end

    g:text(x + 12, y + 10, title, theme.text, nil, "ui")
    if tag then g:text(x + MODE_W - 12 - gfx.measure(tag, LBL), y + 11, tag, theme.text_dim, nil, LBL) end

    local ty = y + 10 + UH + 4

    for _, line in ipairs(ui.wrapped(m.text, MODE_TEXT_W, LBL)) do
      g:text(x + 12, ty, line, theme.text_dim, nil, LBL)
      ty = ty + LH
    end

    local spot = { x = x, y = y, w = MODE_W, h = mode_h, key = "mode " .. m.key }

    spot.act = function() choose_mode(i, spot) end
    spots[#spots + 1] = spot
  end
end

local function draw_lanes(g, x, y, w)
  pane(g, x, y, w, LANES_H)
  pane_title(g, x, y, w, "Processors", "Last 2 seconds")

  -- The kit's lanes (`ui.lanes`), with their legend, inside the pane.
  ui.lanes.draw(g, x + 12, y + 10 + LH + 8, w - 24, lanes, { cores = CORES, inks = INKS, face = LBL })
end

local function draw_tiles(g, x, y, w)
  local tw = (w - 8) // 2
  local tiles = {
    { switches_per_second and text.grouped(switches_per_second) or "\u{2013}",
      "Switches per second" },
    { keys_wait_ms and (keys_wait_ms > 0 and ("%.1f ms"):format(keys_wait_ms) or "0 ms") or "\u{2013}",
      "Longest key wait" },
  }

  for i, t in ipairs(tiles) do
    local tx = x + (i - 1) * (tw + 8)

    g:fill_round(tx, y, tw, TILE_H, theme.raised, theme.radius.card)
    g:frame_round(tx, y, tw, TILE_H, theme.line_soft, theme.radius.card)
    g:text(tx + 10, y + 8, t[1], theme.text, nil, "title")
    g:text(tx + 10, y + 8 + gfx.height("title"), ui.fitted(t[2], tw - 20, LBL), theme.text_dim, nil, LBL)
  end
end

local function draw_ladder(g, x, y, w)
  local fair = policy_name() == "round-robin"

  pane(g, x, y, w, LADDER_H)
  pane_title(g, x, y, w, "Bands")

  local ry = y + 10 + LH + 8
  local bw = 0

  for _, r in ipairs(RUNGS) do bw = math.max(bw, gfx.measure(r.name, LBL) + 16) end

  for _, r in ipairs(RUNGS) do
    local ink = r.band == "game" and GAME_INK or BAND_INK[r.band]
    local playing = r.band == "game" and game.state.pid
    local dim = (r.band == "game" and not playing) or fair
    local words = playing and ("%s - %s"):format(tostring(game.state.title),
                  game.state.in_front and (game.state.core and ("in front, core %d"):format(game.state.core)
                                           or "in front")
                  or "not in front")
                  or r.text

    g:fill_round(x + 12, ry, bw, LH + 2, dim and theme.mix(theme.sunken, ink, 430) or ink, 5)
    g:text(x + 12 + (bw - gfx.measure(r.name, LBL)) // 2, ry + 1, r.name, dim and theme.text_dim or 0xff12151b, nil, LBL)
    g:text(x + 12 + bw + 10, ry + 1, ui.fitted(words, w - 24 - bw - 10, LBL), dim and theme.text_dim or theme.text, nil, LBL)
    ry = ry + LH + 8
  end

  g:text(x + 12, ry + 2, ui.fitted(fair and "Fair ignores the bands"
         or "\u{2191} Higher bands run first", w - 24, LBL),
         theme.text_dim, nil, LBL)
end

local function draw_turn(g, x, y, w)
  pane(g, x, y, w, TURN_H)
  pane_title(g, x, y, w, "Time slice")

  local ny = y + 10 + LH

  local now_ms = info.quantum * 1000 // info.tick_hz
  local sx, sy = x + 12, ny + 6
  local cell_h = UH + 4

  for i, ms in ipairs(TURNS_MS) do
    local word = ("%d ms"):format(ms)
    local cw = gfx.measure(word, LBL) + 18
    local on = ms == now_ms

    g:fill(sx, sy, cw, cell_h, on and SELECT or theme.raised)
    g:frame_round(sx, sy, cw, cell_h, theme.line_soft, 0)
    g:text(sx + 9, sy + (cell_h - LH) // 2, word, on and 0xffffffff or theme.text, nil, LBL)
    spots[#spots + 1] = { x = sx, y = sy, w = cw, h = cell_h, key = "turn " .. ms,
                          act = function() choose_turn(ms) end }
    sx = sx + cw
  end

  if not (function() for _, ms in ipairs(TURNS_MS) do if ms == now_ms then return true end end end)() then
    g:text(sx + 10, sy + (cell_h - LH) // 2, ("now %d ms"):format(now_ms), theme.text_dim, nil, LBL)
  end

  -- What it trades: shorter is snappier and switches more, longer gets more
  -- work done; the marker where the turn in force sits between 4 and 100.
  local by = sy + cell_h + 10
  local bw = w - 24
  local steps = 24

  for i = 0, steps - 1 do
    local mix = (i * 1000) // (steps - 1)
    g:fill(x + 12 + (i * bw) // steps, by, bw // steps + 1, 6, theme.mix(0xff4f8cf0, 0xfff0b43c, mix))
  end

  local share = math.max(0, math.min(1, (math.log(math.max(now_ms, 4)) - math.log(4)) / (math.log(100) - math.log(4))))
  g:fill_round(x + 12 + math.floor(share * (bw - 4)), by - 3, 4, 12, 0xffffffff, 2)

  g:text(x + 12, by + 12, TRADE_LEFT, theme.text_dim, nil, LBL)

  if trade_lines(w) == 1 then
    g:text(x + w - 12 - gfx.measure(TRADE_RIGHT, LBL), by + 12, TRADE_RIGHT, theme.text_dim, nil, LBL)
  else
    g:text(x + w - 12 - gfx.measure(TRADE_RIGHT, LBL), by + 12 + LH, TRADE_RIGHT, theme.text_dim, nil, LBL)
  end
end

local told = false

function page:draw(g)
  spots = {}
  draw_modes(g)

  local lx, rx = PAD, PAD + LEFT_W + GAP

  draw_lanes(g, lx, PANES_Y, LEFT_W)
  draw_tiles(g, lx, PANES_Y + LANES_H + GAP, LEFT_W)
  draw_ladder(g, rx, PANES_Y, RIGHT_W)
  draw_turn(g, rx, PANES_Y + LADDER_H + GAP, RIGHT_W)

  if TELL and not told then
    told = true

    local where = {}
    for _, s in ipairs(spots) do
      where[#where + 1] = ("%s@%d,%d"):format(s.key, s.x + s.w // 2, L.head + s.y + s.h // 2)
    end

    print("scheduler: spots " .. table.concat(where, " | "))
  end
end

function page:mouse(action, x, y)
  return ui.click(self, action, x, y, function(px, py)
    for _, s in ipairs(spots) do
      if px >= s.x and px < s.x + s.w and py >= s.y and py < s.y + s.h then
        return s.key, s.act
      end
    end
  end)
end

win:add(page)

--
-- **Twice a second**: the lanes, the switches and the waits read again, and
-- the header saying what is in force.
--
local clock = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local said_lanes = false

function clock:tick()
  sample()
  read_game("state")
  head.sub = said ~= "read from the kernel, not remembered" and said or sub()

  if TELL and not said_lanes and switches_per_second then
    said_lanes = true
    print(("scheduler: lanes %d, %d switches a second, keys waited %.2f ms, policy %s"):format(
          CORES, switches_per_second, keys_wait_ms or 0, policy_name()))
  end

  win:paint()
end

win:add(clock)

sample()
print(("scheduler: window at %d,%d, %d by %d, %d cores, policy %s"):format(
      win.origin_x or 0, win.origin_y or 0, W, H, CORES, policy_name()))

win:run()
