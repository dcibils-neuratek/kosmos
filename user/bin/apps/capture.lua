-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon camera
-- kosmos: name Screenshot
-- kosmos: section System
-- kosmos: about A picture of a region, a window or the screen, or a film of it
-- kosmos: words capture picture
-- capture: the capture bar under the strip (`docs/screenshot.md` part 3,
-- drawn in `docs/screenshot.html`). Super+Shift+5 or Super+Shift+S opens
-- it; while the screen is being recorded the same keys stop it instead.
--
--   capture          the bar
--
-- Region, Window or Screen, or Record Screen; a timer; Options, kept in
-- `/Home/Preferences/screenshot`; Capture. The bar closes before the
-- picture is taken, and `screenshot` waits for a pass without it.

local ui    = use("/Kosmos/Libraries/ui.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local theme = ui.theme

local RECORDER = "record-screen"

local function say(text) print("capture: " .. text) end

-- While a film is being made, the keys that open the bar stop it.
if fs.getattr("/Running/" .. RECORDER) then
  fs.send("/Running/wm", { type = "launch", program = RECORDER, args = "stop" })
  say("the recording stopped")
  return
end

local opts = prefs.open("screenshot", { mode = "region", timer = 0, save_to = "Captures",
                                        pointer = false, thumbnail = true })

local MODES = { "region", "window", "screen" }
local TIMERS = { 0, 3, 5, 10 }
local TIMER_NAMES = { "No Timer", "3 Seconds", "5 Seconds", "10 Seconds" }
local SAVE_TO = { "Captures", "Desktop", "Photos", "Clipboard" }

local H, PAD, GAP = 50, 8, 6

local function index_of(list, value)
  for i, v in ipairs(list) do
    if v == value then return i end
  end
end

local mode = opts.mode

local modes = ui.segments{ items = { "Region", "Window", "Screen" },
                           icons = { "capregion", "capwindow", "capscreen" },
                           on = index_of(MODES, mode) or 1 }
local record = ui.segments{ items = { "Record Screen" }, icons = { "record" },
                            on = mode == "record" and 1 or 0 }
local timer = ui.dropdown{ choices = {}, value = TIMER_NAMES[index_of(TIMERS, opts.timer) or 1] }

for i, name in ipairs(TIMER_NAMES) do timer.choices[i] = { name, name, line = "timer" } end
if timer.fit then timer:fit() end

local options = ui.button{ text = "Options", icon = "options", chevron = true }
local go = ui.button{ text = mode == "record" and "Record" or "Capture",
                      icon = mode == "record" and "record" or "camera", go = true }
local close = ui.iconbutton{ icon = "close" }

-- Left to right with the gaps and rules of the drawing; the bar as wide
-- as what it holds.
local row = { modes, "rule", record, "rule", timer, options, go, close }
local x, rules = PAD, {}

for _, c in ipairs(row) do
  if c == "rule" then
    rules[#rules + 1] = x + 4
    x = x + 9 + GAP
  else
    if c.fit then c:fit() end
    c.x, c.y = x, (H - c.h) // 2
    x = x + c.w + GAP + (c == go and 4 or 0)
  end
end

local W = x - GAP + PAD

local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
local screen = gfx.screen()
local sw = 1920

if screen then sw = screen:size() end

local X, Y = (sw - W) // 2, (tonumber(wa.y) or 34) + 12

local win = ui.window{ title = "Screenshot", w = W, h = H, x = X, y = Y, popup = true }

if not win then
  say("no window")
  return
end

local root = ui.view{ x = 0, y = 0, w = W, h = H }

function root:draw(g)
  g:fill(0, 0, self.w, self.h, "window")

  for _, rx in ipairs(rules) do g:fill(rx, (H - 26) // 2, 1, 26, theme.line_soft) end
end

win:add(root)
for _, c in ipairs(row) do
  if c ~= "rule" then win:add(c) end
end

local function set_mode(m)
  mode = m
  modes.on = index_of(MODES, m) or 0
  record.on = m == "record" and 1 or 0
  go.text, go.icon = m == "record" and "Record" or "Capture", m == "record" and "record" or "camera"
  opts:set("mode", m)
  win.dirty = true
  say("mode " .. m)
end

modes.on_change = function(_, i) set_mode(MODES[i]) end
record.on_change = function() set_mode("record") end

timer.on_change = function(_, value)
  local i = index_of(TIMER_NAMES, value) or 1

  opts:set("timer", TIMERS[i])
  say("timer " .. TIMERS[i])
end

options.on_click = function()
  local items = { { text = "Save to", heading = true } }

  for _, place in ipairs(SAVE_TO) do
    items[#items + 1] = { text = place, mark = opts.save_to == place,
                          on_choose = function() opts:set("save_to", place) say("save to " .. place) end }
  end

  items[#items + 1] = { separator = true }
  items[#items + 1] = { text = "Show", heading = true }
  items[#items + 1] = { text = "Show Pointer", mark = opts.pointer == true,
                        on_choose = function()
                          opts:set("pointer", not opts.pointer)
                          say("show pointer " .. tostring(opts.pointer))
                        end }
  items[#items + 1] = { text = "Show Thumbnail", mark = opts.thumbnail ~= false,
                        on_choose = function()
                          opts:set("thumbnail", opts.thumbnail == false)
                          say("show thumbnail " .. tostring(opts.thumbnail ~= false))
                        end }

  win:open_menu(win.origin_x + options.x, win.origin_y + H + 6, items)
end

local function capture()
  win:close()

  if mode == "record" then
    fs.send("/Running/wm", { type = "launch", program = RECORDER })
    say("recording")
    return
  end

  local words = { mode == "screen" and "" or mode }

  if (opts.timer or 0) > 0 then words[#words + 1] = "--timer " .. opts.timer end

  local args = table.concat(words, " "):match("^%s*(.-)%s*$")

  fs.send("/Running/wm", { type = "launch", program = "screenshot", args = args })
  say("capture " .. (args == "" and "screen" or args))
end

go.on_click = capture
close.on_click = function() win:close() end

function win:on_key(c)
  if c == 27 then
    win:close()
    return true
  end

  if c == 10 or c == 13 then
    capture()
    return true
  end

  return false
end

say(("open at %d,%d %dx%d, %s"):format(X, Y, W, H, mode))

-- Where each control's middle is on the screen, for a suite to press.
do
  local cy = Y + H // 2
  local places = {}

  for i, name in ipairs{ "Region", "Window", "Screen" } do
    local sx, sw_ = modes:segment(i)
    places[#places + 1] = ("%s %d,%d"):format(name, X + modes.x + sx + sw_ // 2, cy)
  end

  places[#places + 1] = ("Record %d,%d"):format(X + record.x + record.w // 2, cy)
  places[#places + 1] = ("Capture %d,%d"):format(X + go.x + go.w // 2, cy)
  say("at " .. table.concat(places, ", "))
end
win:run()
