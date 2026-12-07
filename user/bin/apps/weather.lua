-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Weather: the weather in the places you keep - now, the next 48 hours, the
-- next ten days, and the details.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon weather
-- kosmos: name Weather
-- kosmos: section Internet
-- kosmos: about The weather in the places you keep: now, 48 hours and ten days
-- kosmos: needs tiles
--
--   weather                    the places kept, the first one shown
--   weather --source URL       Open-Meteo somewhere else - a suite's own
--   weather --finder URL       places looked up somewhere other than
--                              Nominatim, with "?q=" added
--
-- **W3 and W4** (`docs/weather.md`, drawn in `docs/weather.html` and agreed
-- by Diego on 6 December 2026: "Weather app mockup is perfect. Yes to
-- all"). A browser window (`hig.md` 2.1): the places in the sidebar, each
-- with its picture and temperature; on the right the chosen place's weather
-- in cards - now, the 48 hours with a line through their temperatures, the
-- ten days each with a bar on the ten days' range, and the details two or
-- three wide by the window's width.
--
-- **The thinnest layer** (`CLAUDE.md`, kits supply and applications
-- orchestrate): the forecast - asked, kept, read, its units and its words -
-- is the Weather library's, `weather.lua`, which the bar and Automations
-- read too; places by name are the `tiles` server's finder, Maps' (decision
-- 2); the header, the sidebar, the dots and the sheets are the kit's. What
-- is drawn here is the page, the content this window exists for.
--
-- **Nothing here waits** (`nowait.md`, item 11). A forecast is read and
-- fetched on the window's worker (`window:ask`); the window draws what it
-- already has and paints again when an answer comes. A search is answered
-- by the tiles server at once and asked after on the window's own clock.
--
-- Not yet here, and in `weather.md`'s steps: warnings and `weatherd` (W5),
-- the bar's indicator (W6), air quality (W7) - so the dots show neither
-- Warnings nor Show in the Bar until they work (`hig.md` 1, *only what
-- works*).

-- The Weather library, by its full name: the window's worker loads it by
-- this name too. In the IDE's example, point it at the project's own copy
-- (`/Home/Projects/Weather/weather.lua`) to change the library as well.
local LIB = "/Kosmos/Libraries/weather.lua"

local ui = use("/Kosmos/Libraries/ui.lua")
local weather = use(LIB)
local tiles = use("/Kosmos/Libraries/tiles.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local theme = ui.theme
local L = ui.layout

local source, finder

do
  local words = {}

  for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

  local i = 1

  while i <= #words do
    if words[i] == "--source" and words[i + 1] then
      source, i = words[i + 1], i + 2
    elseif words[i] == "--finder" and words[i + 1] then
      finder, i = words[i + 1], i + 2
    else
      i = i + 1
    end
  end
end

--
-- **The drawing's numbers** (`docs/weather.html`): a window 1180 by 790, its
-- sidebar 232 and a foot 26; the page 18 from the header and 22 from the
-- sides, 14 between cards and 10 between the details; Now 290 wide; an hour
-- 50 wide, its time 20, its picture 24, its temperature 64 and its rain 16;
-- a day 33; a detail at least 84 tall.
--
local W, H = 1180, 790
local SIDE = 232
local FOOT = 26
local PAGE_TOP, PAGE_SIDE, GAP, DGAP = 18, 22, 14, 10
local NOW_W = 290
local HOUR_W = 50
local HOUR_TIME, HOUR_ICON, HOUR_DEG, HOUR_P = 20, 24, 64, 16
local DAY_H = 33
local DETAIL_MIN = 84
local WIDE_DETAILS = 3 * 200 + 2 * DGAP   -- three wide from this width

local function small() return ui.type("small") end
local function small_bold() return ui.type("small", "bold") end
local function caption() return ui.type("caption") end
local function display() return ui.type("display") end
local function figure() return ui.type("figure") end

-- The drawing's size, or the screen's room where that is less - 1280 by
-- 800 has 766 under the bar, the window opens 40 down, and the foot fell
-- off the screen's bottom.
do
  local ok, area = pcall(fs.send, "/Running/wm", { type = "workarea", header = true })

  if ok and type(area) == "table" and area.ok and tonumber(area.w) and tonumber(area.h) then
    W = math.max(640, math.min(W, math.floor(area.w) - 40))
    H = math.max(480, math.min(H, math.floor(area.h) - 70))
  end
end

local win, err = ui.window{ title = "Weather", w = W, h = H, x = 60, y = 40, header = true }

if not win then
  print("weather: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- What is known.
--------------------------------------------------------------------------

local settings = weather.settings()
local places = settings.places
local forecasts = {}            -- by id: the forecast last read or fetched
local state = {}                -- by id: { fetching, failed, read }
local found = nil               -- the last search's places, or nil
local searching = nil           -- the search asked for: its number
local search_said = nil         -- what the foot says of the search
local chosen = places[1] and places[1].id or nil

-- The place shown when the window closed, shown again when it opens - if it
-- is still kept (`shown` in the settings, written as one is chosen).
for _, p in ipairs(places) do
  if p.id == settings.shown then chosen = p.id end
end
local sidebar_on = true
local scroll = 0                -- the page, scrolled down this far
local first_col = 0             -- the 48 hours, scrolled along this many columns
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

if source then print("weather: forecasts from " .. source) end

if finder then
  print("weather: places from " .. finder .. (tiles.finder(finder) and "" or ", refused"))
end

local function now()
  local c = fs.read("/Devices/clock")

  return type(c) == "table" and c.epoch or nil
end

local function the_source() return source or settings.source end

local function units() return settings.units end

local function place_of(id)
  for _, p in ipairs(places) do
    if p.id == id then return p, false end
  end

  for _, p in ipairs(found or {}) do
    if p.id == id then return p, true end
  end

  return nil
end

local function chosen_place()
  if not chosen then return nil end

  return place_of(chosen)
end

-- The colours the drawing names beyond the look's own: cold and hot for the
-- bars and the line, the warm of sunrise and sunset - each in the light and
-- the dark the drawing gives.
local function dark()
  local c = theme.window or 0xffffffff

  if type(c) ~= "number" then return false end

  local r, g, b = (c >> 16) & 255, (c >> 8) & 255, c & 255

  return (r * 299 + g * 587 + b * 114) // 1000 < 128
end

local function cold() return dark() and 0xff7fb2ea or 0xff3b82c4 end
local function hot() return dark() and 0xfff2a65a or 0xffe0782b end
local function warm() return dark() and 0xfff2b25a or 0xffb45309 end

local function mix(a, b, t)
  local function ch(c, s) return (c >> s) & 255 end
  local function at(s) return math.floor(ch(a, s) + (ch(b, s) - ch(a, s)) * t + 0.5) end

  return 0xff000000 | (at(16) << 16) | (at(8) << 8) | at(0)
end

--------------------------------------------------------------------------
-- Asking, on the worker: reading what is kept, and fetching.
--------------------------------------------------------------------------

local say_shown, refresh_sidebar, update_header, say_controls        -- below

local function plain(p)
  return { id = p.id, name = p.name, lat = p.lat, lon = p.lon }
end

local function took(id, answer, why, fetched)
  local st = state[id] or {}

  state[id] = st

  if answer and answer.forecast then
    forecasts[id] = answer.forecast
    if fetched then st.failed = nil end
  elseif fetched then
    st.failed = (answer and answer.why) or why or "no answer"
    print(("weather: %s could not be fetched: %s"):format(id, tostring(st.failed)))
  end
end

local fetch                                     -- below

local function read_kept(p)
  local st = state[p.id] or {}

  state[p.id] = st
  st.reading = true

  win:ask_with(LIB, "read_job", { place = plain(p), now = now() }, function(answer, why)
    st.reading = false
    st.read = true
    took(p.id, answer, why, false)

    local f = forecasts[p.id]

    print(("weather: kept %s: %s"):format(p.name, f and ("from " .. weather.age_words(f.age))
                                          or tostring(answer and answer.why or why)))

    if not f or (f.age or 0) > weather.FRESH then fetch(p) end

    refresh_sidebar()
    update_header()
    win:paint()
  end)
end

--
-- **Fetched**, on the worker: a kept place's forecast is kept on the disk;
-- a found one, not kept, is only shown (`keep = false`).
--
function fetch(p, keep)
  local st = state[p.id] or {}

  state[p.id] = st

  if st.fetching then
    -- A peek in flight for a place kept meanwhile: fetched again, kept,
    -- once it lands.
    if keep ~= false then st.keep_after = true end
    return
  end

  st.fetching = true
  st.asked_at = now()
  print(("weather: fetching %s%s"):format(p.name, forecasts[p.id] and ", the last one shown" or ""))

  -- Said at once: the spinner and "Updating..." are painted as the fetch
  -- starts, never at the next tick (Diego, 6 December 2026: "something
  -- that says its downloading").
  if refresh_sidebar then refresh_sidebar() end
  update_header()
  win:paint()

  local source_ = the_source()
  local job = keep == false and "peek_job" or "fetch_job"

  win:ask_with(LIB, job, { place = plain(p), source = source_, now = now() }, function(answer, why)
    st.fetching = false
    took(p.id, answer, why, true)

    if st.keep_after then
      st.keep_after = nil
      fetch(p)
    end

    local f = forecasts[p.id]

    if answer and answer.forecast then
      print(("weather: fetched %s, %s, %s"):format(p.name,
            weather.show(f.now.temp, "temperature", units()), (weather.condition(f.now.code, f.now.is_day))))
    end

    refresh_sidebar()
    update_header()

    if p.id == chosen then say_shown() end

    win:paint()
  end)
end

local function fetch_all()
  for _, p in ipairs(places) do fetch(p) end
end

--------------------------------------------------------------------------
-- The sidebar, with its head (`hig.md` 2.1).
--------------------------------------------------------------------------

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:fill(0, L.head - 1, self.w - 1, 1, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Weather", theme.text, nil, "title")
end

local function row_for(p, id, sub)
  local f = forecasts[p.id]
  local icon = "cloud"
  local note

  if f then
    icon = select(2, weather.condition(f.now.code, f.now.is_day))
    note = weather.show(f.now.temp, "temperature", units())
  end

  -- Still waiting for its first forecast: a spinner where the temperature
  -- will be.
  local st = state[p.id] or {}
  local busy = not f and (st.fetching or st.reading) or nil

  return { id = id or p.id, name = p.name, icon = icon, note = note, sub = sub, busy = busy }
end

local function where_words(p)
  local parts = {}

  if p.region and p.region ~= "" then parts[#parts + 1] = p.region end
  if p.country and p.country ~= "" then parts[#parts + 1] = p.country end

  return table.concat(parts, ", ")
end

local function side_items()
  local items = {}

  if #places > 0 then
    items[#items + 1] = { heading = true, id = "h:places", name = "Places" }

    for _, p in ipairs(places) do items[#items + 1] = row_for(p) end
  end

  if searching then
    items[#items + 1] = { heading = true, id = "h:found", name = "Found" }
    items[#items + 1] = { id = "h:searching", name = "Searching\u{2026}", quiet = true, busy = true }
  elseif found and #found > 0 then
    items[#items + 1] = { heading = true, id = "h:found", name = "Found" }

    for _, p in ipairs(found) do
      local w = where_words(p)

      local row = row_for(p, p.id, w ~= "" and w or nil)

      -- The row shown is pressed again to keep it (`again`).
      row.again = true
      items[#items + 1] = row
    end
  end

  return items
end

local choose, keep_found                        -- below

--
-- **Choosing a found place keeps it** (Diego, 6 December 2026: "is not
-- saving my locations", "when i close it", "it should save them"). A press
-- on a row under Found, or Return on it, adds it to Places and writes the
-- settings at once; there is no Add to forget. The first place found is
-- shown before it is chosen, as the drawing has it, and kept by a press.
--
local side = ui.sidebar{ x = 0, y = L.head + 4, w = SIDE - 1, h = H - L.head - 4, items = {},
                         filled = true, sub_role = "small",
                         on_select = function(self, id)
                           if id:match("^h:") then
                             self.selected = chosen
                             return
                           end

                           local _, is_found = place_of(id)

                           choose(id)

                           if is_found then keep_found(id) end
                         end }

function refresh_sidebar()
  side.items = side_items()
  side.selected = chosen
end

--------------------------------------------------------------------------
-- The header (`hig.md` 3.1): the sidebar's button; the place and how fresh
-- its forecast is; the search; Refresh; the dots. No go button: a found
-- place is kept by choosing it, so there is no Add to press.
--------------------------------------------------------------------------

local menu_items, refresh, toggle_sidebar     -- below

local side_button = ui.iconbutton{ icon = "sidebar", name = "Sidebar" }
local search = ui.field{ w = 200, text = "", hint = "Find a place", icon = "search", name = "Find a place" }
local refresh_tool = ui.iconbutton{ icon = "refresh", name = "Refresh" }
local dots = ui.dots(function() return menu_items() end)

side_button.on_click = function() toggle_sidebar() end
refresh_tool.on_click = function() refresh() end

local header = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "Weather", title_bar = true,
                          left = { side_button }, right = { search, refresh_tool, dots } }

-- "14:20 there", when the place's offset is not this machine's.
local function there(f, t)
  if not f or not t then return nil end
  if f.offset // 60 == clock.offset() then return nil end

  return weather.hm(t, f) .. " there"
end

function update_header()
  local p, is_found = chosen_place()

  if not p then
    header.title, header.sub = "Weather", nil
    refresh_tool.hidden = #places == 0
    return
  end

  local f, st, t = forecasts[p.id], state[p.id] or {}, now()
  local parts = {}

  if is_found then
    local w = where_words(p)

    if w ~= "" then parts[#parts + 1] = w end
  elseif st.fetching then
    parts[#parts + 1] = "Updating\u{2026}"
  elseif f and st.failed then
    parts[#parts + 1] = "Offline"
    parts[#parts + 1] = "showing the forecast from " .. weather.age_words((t or f.fetched) - f.fetched)
  elseif f then
    parts[#parts + 1] = "Updated " .. weather.age_words((t or f.fetched) - f.fetched)
  elseif st.failed then
    parts[#parts + 1] = "Offline"
  end

  local here = there(f, t)

  if here then parts[#parts + 1] = here end

  header.title = p.name
  header.sub = #parts > 0 and table.concat(parts, " \u{b7} ") or nil
  refresh_tool.busy = st.fetching or nil
  refresh_tool.hidden = false
end

--------------------------------------------------------------------------
-- The page: cards (`hig.md` 7).
--------------------------------------------------------------------------

local page = ui.view{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head - FOOT }
local boxes = {}                -- where each part was drawn, for presses and the log

local function card(g, x, y, w, h)
  g:fill_round(x, y, w, h, "sunken", L.card_r)
  g:frame_round(x, y, w, h, "line_soft", L.card_r)
end

local CT_TOP = 10

local function ct_h() return CT_TOP + gfx.height(small()) + 4 end

local function card_title(g, x, y, words, icon)
  local tx = x + 14

  if icon then
    g:line_icon(tx, y + CT_TOP + (gfx.height(small()) - 15) // 2, icon, theme.text_dim)
    tx = tx + 15 + 6
  end

  g:text(tx, y + CT_TOP, words, theme.text_dim, nil, small())
end

-- A number and its unit, the unit smaller and dim: "19 km/h".
local function value_unit(g, x, y, number_, unit, unit_face)
  g:text(x, y, number_, theme.text, nil, display())

  if unit and unit ~= "" then
    local ux = x + gfx.measure(number_, display()) + 8
    local face = unit_face or "text"

    g:text(ux, y + gfx.height(display()) - gfx.height(face) - 2, unit, theme.text_dim, nil, face)
  end
end

-- A bar 5 tall from `a` to `b`, cold to hot along its own length.
local function warm_bar(g, x, y, w, colours)
  if w <= 0 then return end

  local n = #colours

  g:fill_round(x, y, w, 5, colours[1], 3)

  local step = 3

  for dx = 2, w - 3, step do
    local t = dx / math.max(1, w - 1)
    local seg = t * (n - 1)
    local i = math.min(n - 1, math.floor(seg))

    g:fill(x + dx, y, math.min(step, w - 2 - dx), 5, mix(colours[i + 1], colours[i + 2], seg - i))
  end

  g:fill_round(x + w - 5, y, 5, 5, colours[n], 3)
end

local function dot(g, x, y)
  g:fill_round(x - 7, y - 7, 14, 14, "sunken", 7)
  g:fill_round(x - 5, y - 5, 10, 10, theme.text, 5)
end

-- Now: the picture, the temperature at the figure step, the sky in words,
-- and what it feels like, today's high and low.
local function draw_now(g, x, y, w, h, f, t)
  card(g, x, y, w, h)

  local words, icon = weather.condition(f.now.code, f.now.is_day)
  local fh, ch = gfx.height(figure()), gfx.height("label")
  local block = math.max(64, fh + 2 + ch)
  local top = y + 14

  g:line_icon(x + 18, top + (block - 64) // 2, icon, theme.text, 64)

  local fx = x + 18 + 64 + 14
  local ty = top + (block - fh - 2 - ch) // 2

  g:text(fx, ty, weather.show(f.now.temp, "temperature", units()), theme.text, nil, figure())
  g:text(fx, ty + fh + 2, ui.fitted(words, x + w - 14 - fx, "label"), theme.text, nil, "label")

  local today = weather.today(f, t)
  local my = top + block + 12
  local mx = x + 18
  local pairs_ = { { "Feels like", f.now.feels }, { "High", today and today.high },
                   { "Low", today and today.low } }

  for _, pr in ipairs(pairs_) do
    local a = pr[1] .. " "
    local b = weather.show(pr[2], "temperature", units())

    g:text(mx, my, a, theme.text_dim, nil, small())
    mx = mx + gfx.measure(a, small())
    g:text(mx, my, b, theme.text, nil, small_bold())
    mx = mx + gfx.measure(b, small_bold()) + 14
  end
end

local function now_height(f)
  local block = math.max(64, gfx.height(figure()) + 2 + gfx.height("label"))

  return 14 + block + 12 + gfx.height(small()) + 16
end

local function hours_height()
  return ct_h() + HOUR_TIME + 2 + HOUR_ICON + 2 + HOUR_DEG + 2 + HOUR_P + 12
end

-- The 48 hours: a column an hour, sunrise and sunset at their minute, a
-- line through the temperatures, and the chance of rain under each.
--
-- **Drawn in the card's own coordinates.** `g:push` moves the origin as
-- well as the clip, so everything below is from the card's corner; this
-- drew at the page's coordinates inside a push to them, and on the M700
-- the columns began a card's width to the right and their rain fell off
-- the bottom (6 December 2026). The columns start at the card's left and
-- run to its right edge, the last cut and faded where the strip goes on.
--
local hours_said = nil

local function draw_hours(g, x, y, w, h, f, t)
  card(g, x, y, w, h)
  card_title(g, x, y, "Next 48 hours")

  local cols = weather.strip(f, t)
  local inner = w - 12
  local shown = math.max(1, inner // HOUR_W)

  first_col = math.max(0, math.min(first_col, #cols - shown))
  boxes.hours = { x = x, y = y, w = w, h = h, shown = shown, total = #cols }

  -- Said when it changes, for a suite to hold the columns to the card.
  local said = ("%d,%d,%d"):format(w, shown, #cols)

  if said ~= hours_said then
    hours_said = said
    print(("weather: 48 hours in a card %d wide, %d columns of %d, from %d"):format(
      w, math.min(shown + 1, #cols), HOUR_W, 6))
  end

  local lo, hi = math.huge, -math.huge

  for _, c in ipairs(cols) do
    if c.kind == "hour" then
      lo, hi = math.min(lo, c.hour.temp), math.max(hi, c.hour.temp)
    end
  end

  local sy = ct_h()
  local deg_top = sy + HOUR_TIME + 2 + HOUR_ICON + 2
  local points = {}
  local saved = g:push(x + 1, y + 1, w - 2, h - 2)

  -- The column `k` is at: the card's own x, less the 1 the push took.
  local function col_x(k) return 6 - 1 + (k - 1 - first_col) * HOUR_W end
  local function line_y(temp) return deg_top - 1 + 56 - (temp - lo) / math.max(1, hi - lo) * 32 end

  -- The line runs from the hour before the first shown to the one after
  -- the last, so it leaves the card at both edges, clipped there.
  for k = math.max(1, first_col), math.min(#cols, first_col + shown + 2) do
    local c = cols[k]

    if c.kind == "hour" then
      points[#points + 1] = col_x(k) + HOUR_W // 2
      points[#points + 1] = line_y(c.hour.temp)
    end
  end

  if #points >= 4 then g:polyline(points, 2, hot()) end

  for k = first_col + 1, math.min(#cols, first_col + shown + 1) do
    local c = cols[k]
    local mid = col_x(k) + HOUR_W // 2
    local top = sy - 1
    local label, colour, face

    if c.kind == "hour" then
      label = c.first and "Now" or tostring(weather.at(c.time, f).hour)
      colour = c.first and theme.text or theme.text_dim
      face = c.first and small_bold() or small()
    else
      label, colour, face = weather.hm(c.time, f), warm(), small()
    end

    g:text(mid - gfx.measure(label, face) // 2, top + (HOUR_TIME - gfx.height(face)) // 2, label,
           colour, nil, face)

    local icon = c.kind == "hour" and select(2, weather.condition(c.hour.code, c.hour.is_day)) or c.kind

    g:line_icon(mid - 19 // 2, top + HOUR_TIME + 2 + 3, icon, theme.text, 19)

    if c.kind == "hour" then
      local ly = line_y(c.hour.temp)
      local words = weather.show(c.hour.temp, "temperature", units())

      g:text(mid - gfx.measure(words, small()) // 2 + 2, math.floor(ly) - 4 - gfx.height(small()),
             words, theme.text, nil, small())

      local chance = c.hour.chance

      if chance and chance > 0 then
        local p = ("%d%%"):format(chance)

        g:text(mid - gfx.measure(p, caption()) // 2, deg_top - 1 + HOUR_DEG + 2, p, cold(), nil, caption())
      end
    end
  end

  -- The strip fades out at its right edge where it goes on.
  if first_col + shown < #cols then
    local ground = (theme.sunken or 0xffffffff) & 0x00ffffff

    for i = 0, 11 do
      g:wash(w - 2 - 48 + i * 4, sy - 1, 4, h - sy - 2, ground | (((i + 1) * 21) << 24))
    end
  end

  g:pop(saved)
end

-- The ten days, each bar placed on the ten days' range.
local function draw_days(g, x, y, w, h, f, t)
  card(g, x, y, w, h)
  card_title(g, x, y, "Next 10 days")

  local lo, hi = math.huge, -math.huge

  for _, d in ipairs(f.days) do
    lo, hi = math.min(lo, d.low), math.max(hi, d.high)
  end

  local span = math.max(1, hi - lo)
  local today = weather.today(f, t)
  local top = y + ct_h() + 4

  for i, d in ipairs(f.days) do
    local ry = top + (i - 1) * DAY_H

    if ry + DAY_H > y + h then break end
    if i > 1 then g:fill(x + 1, ry, w - 2, 1, theme.line_soft) end

    local cy = ry + DAY_H // 2
    local cx = x + 14
    local name = weather.day_name(d.time, f, t)

    g:text(cx, cy - gfx.height() // 2, name, theme.text)
    cx = cx + 70 + 6
    g:line_icon(cx, cy - 9, select(2, weather.condition(d.code, 1)), theme.text, 19)
    cx = cx + 26 + 6

    if d.chance and d.chance > 0 then
      g:text(cx, cy - gfx.height(small()) // 2, ("%d%%"):format(d.chance), cold(), nil, small())
    end

    cx = cx + 44 + 6

    local low = weather.show(d.low, "temperature", units())
    local high = weather.show(d.high, "temperature", units())
    local right = x + w - 14

    g:text(cx + 34 - gfx.measure(low), cy - gfx.height() // 2, low, theme.text_dim)
    g:text(right - gfx.measure(high, "label"), cy - gfx.height("label") // 2, high, theme.text, nil, "label")

    local bx, bw = cx + 34 + 6, right - 34 - 6 - (cx + 34 + 6)

    g:fill_round(bx, cy - 2, bw, 5, ui.quiet_ground(), 3)

    local a = bx + math.floor((d.low - lo) / span * bw)
    local b = bx + math.floor((d.high - lo) / span * bw)

    warm_bar(g, a, cy - 2, math.max(5, b - a), { cold(), hot() })

    if d == today and f.now.temp then
      dot(g, bx + math.floor((math.max(lo, math.min(hi, f.now.temp)) - lo) / span * bw), cy)
    end
  end
end

local function days_height(f)
  return ct_h() + 4 + #f.days * DAY_H + 6
end

-- The pressure's way over the next three hours.
local function pressure_trend(f, t)
  local hours = weather.ahead(f, t)
  local a, b = hours[1] and hours[1].pressure, hours[4] and hours[4].pressure

  if not a or not b then return "" end
  if b - a <= -1 then return "Falling" elseif b - a >= 1 then return "Rising" end
  return "Steady"
end

local function today_hours(f, t)
  local d = weather.today(f, t)
  local out = {}

  for _, h in ipairs(f.hours) do
    if d and h.time >= d.time and h.time < d.time + 86400 then out[#out + 1] = h end
  end

  return out, d
end

local function length_words(seconds)
  seconds = math.max(0, seconds or 0)

  return ("%d h %d min"):format(seconds // 3600, (seconds % 3600) // 60)
end

-- The wind's arrow: Lucide's navigation-2 shape, filled in the accent,
-- turned to point where the wind goes.
local function arrow(g, cx, cy, from)
  local a = math.rad((from or 0) + 180)
  local pts = { { 0, -10 }, { 7, 9 }, { 0, 5 }, { -7, 9 } }
  local xy = {}

  for _, p in ipairs(pts) do
    xy[#xy + 1] = cx + p[1] * math.cos(a) - p[2] * math.sin(a)
    xy[#xy + 1] = cy + p[1] * math.sin(a) + p[2] * math.cos(a)
  end

  g:polygon(xy, theme.accent)
end

local UV_STOPS = { 0xff3aa757, 0xffe6c229, 0xffe8862f, 0xffd6453d, 0xff8e44ad }

-- The details, each a card: what it is, its number, and a line under.
local function details(f, t)
  local u = units()
  local list = {}
  local hours = weather.ahead(f, t)
  local h1 = hours[1] or {}

  -- Wind.
  local _, wn, wu = weather.show(f.now.wind, "wind", u)
  local gust = select(2, weather.show(f.now.gusts, "wind", u))
  local from = weather.compass(f.now.wind_from)

  list[#list + 1] = { title = "Wind", icon = "wind", number = wn, unit = wu, arrow = f.now.wind_from,
                      line = (from and ("From the " .. from) or "") .. (f.now.gusts and (", gusts to " .. gust) or "") }

  -- Humidity.
  list[#list + 1] = { title = "Humidity", icon = "droplet",
                      number = f.now.humidity and ("%d%%"):format(f.now.humidity) or "-",
                      line = h1.dew and ("Dew point " .. weather.show(h1.dew, "temperature", u)) or "" }

  -- Pressure.
  local _, pn, pu = weather.show(f.now.pressure, "pressure", u)

  list[#list + 1] = { title = "Pressure", icon = "gauge", number = pn, unit = pu,
                      line = pressure_trend(f, t) }

  -- The UV index now, and its bar.
  local uv = h1.uv or 0

  list[#list + 1] = { title = "UV index", icon = "sun", number = ("%d"):format(math.floor(uv + 0.5)),
                      unit = weather.uv_word(uv), uv = uv }

  -- Sunrise and sunset.
  local today = weather.today(f, t)

  if today and today.sunrise and today.sunset then
    list[#list + 1] = { title = "Sunrise and sunset", icon = "sunrise", sun = today,
                        line = ("%s and %s \u{b7} %s"):format(weather.hm(today.sunrise, f),
                               weather.hm(today.sunset, f), length_words(today.sunset - today.sunrise)) }
  end

  -- Rain today, and when most of it falls.
  local th, d = today_hours(f, t)
  local most

  for _, h in ipairs(th) do
    if (h.rain or 0) > 0 and (not most or h.rain > most.rain) then most = h end
  end

  local _, rn, ru = weather.show(d and d.rain or 0, "rain", u)

  list[#list + 1] = { title = "Rain", icon = "umbrella", number = rn, unit = ru .. " today",
                      line = most and ("Most of it from " .. weather.hm(most.time, f)) or "None expected" }

  -- Visibility.
  local _, vn, vu = weather.show(h1.visibility, "visibility", u)
  local v = h1.visibility or 0

  list[#list + 1] = { title = "Visibility", icon = "eye", number = vn, unit = vu,
                      line = v >= 10000 and "Clear" or v >= 1000 and "Hazy" or "Fog" }

  return list
end

local function draw_detail(g, x, y, w, h, d, f, t)
  card(g, x, y, w, h)
  card_title(g, x, y, d.title, d.icon)

  local vy = y + ct_h() + 6
  local vx = x + 14

  if d.sun then
    -- The day's arc, dashed, and the part of it already gone, solid to the sun.
    local aw, ah = math.min(190, w - 28), 34
    local bx, by = vx, vy
    local full, done = {}, {}
    local frac = math.max(0, math.min(1, ((t or d.sun.sunrise) - d.sun.sunrise)
                                         / math.max(1, d.sun.sunset - d.sun.sunrise)))

    for i = 0, 24 do
      local s = i / 24
      local px = bx + 8 + s * (aw - 16)
      local py = by + ah - 2 - math.sin(s * math.pi) * (ah - 6)

      -- One index each: `t[#t + 1], t[#t + 1] = x, y` works both out before
      -- either is stored, so x and y went to one slot and the arc drew as a
      -- diagonal off the card (the M700, 6 December 2026).
      full[#full + 1] = px
      full[#full + 1] = py

      if s <= frac then
        done[#done + 1] = px
        done[#done + 1] = py
      end
    end

    g:fill(bx, by + ah - 2, aw, 1, theme.line_soft)

    for i = 1, #full - 2, 4 do
      g:polyline({ full[i], full[i + 1], full[i + 2], full[i + 3] }, 2, theme.line)
    end

    if #done >= 4 then g:polyline(done, 2.5, warm()) end

    if frac > 0 and frac < 1 then
      local s = frac
      local px = bx + 8 + s * (aw - 16)
      local py = by + ah - 2 - math.sin(s * math.pi) * (ah - 6)

      g:fill_round(math.floor(px) - 5, math.floor(py) - 5, 10, 10, warm(), 5)
    end

    g:text(vx, by + ah + 4, ui.fitted(d.line, w - 28, small()), theme.text_dim, nil, small())
    return
  end

  local nx = vx

  if d.arrow then
    arrow(g, vx + 11, vy + gfx.height(display()) // 2, d.arrow)
    nx = vx + 22 + 8
  end

  value_unit(g, nx, vy, d.number or "-", d.unit)

  local ly = vy + gfx.height(display()) + 2

  if d.uv then
    local bw = w - 28

    warm_bar(g, vx, ly + 6, bw, UV_STOPS)
    dot(g, vx + math.floor(math.min(1, d.uv / 11) * (bw - 1)), ly + 8)
  elseif d.line and d.line ~= "" then
    g:text(vx, ly, ui.fitted(d.line, w - 28, small()), theme.text_dim, nil, small())
  end
end

local function detail_height()
  return math.max(DETAIL_MIN, ct_h() + 6 + gfx.height(display()) + 2 + gfx.height(small()) + 12)
end

-- Where every part goes, for a page `pw` wide: the same sums the drawing
-- does with its grid, and what a grid does when it is narrower - Now over
-- the 48 hours when the hours would have fewer than six columns beside it,
-- and the ten days over the details when either half would be under 360.
-- The details are three wide where they have 620 and two otherwise. The
-- page scrolls when it is taller than the window.
--
local STACK_HOURS = NOW_W + GAP + 6 * HOUR_W + 12
local STACK_DAYS = 2 * 360 + GAP

local function layout(pw, f)
  local x, w = PAGE_SIDE, pw - 2 * PAGE_SIDE
  local y = PAGE_TOP
  local out = {}

  if w >= STACK_HOURS then
    local r1 = math.max(now_height(f), hours_height())

    out.now = { x = x, y = y, w = NOW_W, h = r1 }
    out.hours = { x = x + NOW_W + GAP, y = y, w = w - NOW_W - GAP, h = r1 }
    y = y + r1 + GAP
  else
    out.now = { x = x, y = y, w = w, h = now_height(f) }
    y = y + out.now.h + GAP
    out.hours = { x = x, y = y, w = w, h = hours_height() }
    y = y + out.hours.h + GAP
  end

  local list = details(f, now())
  local dh = detail_height()
  local dx, dw, dy, days_w

  if w >= STACK_DAYS then
    days_w = (w - GAP) // 2
    dx, dw, dy = x + days_w + GAP, w - days_w - GAP, y
  else
    days_w = w
    dx, dw, dy = x, w, y + days_height(f) + GAP
  end

  local cols = dw >= WIDE_DETAILS and 3 or 2
  local cw = (dw - (cols - 1) * DGAP) // cols

  out.days = { x = x, y = y, w = days_w, h = days_height(f) }
  out.details = {}

  for i, d in ipairs(list) do
    local c, r = (i - 1) % cols, (i - 1) // cols

    out.details[i] = { x = dx + c * (cw + DGAP), y = dy + r * (dh + DGAP), w = cw, h = dh, d = d }
  end

  local rows = (#list + cols - 1) // cols
  local details_bottom = dy + rows * dh + (rows - 1) * DGAP

  out.bottom = math.max(y + out.days.h, details_bottom) + PAGE_TOP
  return out
end

local empty_box = nil
local page_said = nil
local find_place                                 -- below

function page:draw(g)
  boxes = {}
  empty_box = nil

  local p = chosen_place()
  local f = p and forecasts[p.id]

  if not p then
    empty_box = ui.empty(g, 0, 0, self.w, self.h, "No places yet", "Find a Place\u{2026}")
    return
  end

  if not f then
    local st = state[p.id] or {}

    if st.failed then
      ui.empty(g, 0, 0, self.w, self.h, "Couldn't get the forecast for " .. p.name)
    else
      ui.waiting(g, 0, 0, self.w, self.h, "Getting the forecast for " .. p.name .. "\u{2026}")
    end

    return
  end

  local t = now()
  local lay = layout(self.w, f)

  scroll = math.max(0, math.min(scroll, lay.bottom - self.h))

  -- Where the cards end, said when it changes: under them is the page's
  -- ground, which a suite holds to having nothing drawn on it.
  local said = ("%d,%d,%d"):format(lay.bottom, self.w, self.h)

  if said ~= page_said then
    page_said = said
    print(("weather: cards end at %d, page %dx%d"):format(lay.bottom - PAGE_TOP, self.w, self.h))
  end

  local saved = g:push(0, -scroll, self.w, self.h + scroll)

  -- Each card drawn inside a clip of its own size, from its own corner,
  -- so nothing a card draws - a line, a word too long - reaches past it.
  local function in_card(draw, b, extra)
    local held = g:push(b.x, b.y, b.w, b.h)

    draw(g, 0, 0, b.w, b.h, extra or f, extra and f or t, extra and t or nil)
    g:pop(held)
  end

  in_card(draw_now, lay.now)
  in_card(draw_hours, lay.hours)
  in_card(draw_days, lay.days)

  for _, d in ipairs(lay.details) do in_card(draw_detail, d, d.d) end

  g:pop(saved)

  if boxes.hours then
    boxes.hours.x, boxes.hours.y = lay.hours.x, lay.hours.y - scroll
  end

  boxes.layout = lay
end

local drag = nil

function page:mouse(action, x, y)
  if action == "press" then
    if empty_box and x >= empty_box.x and x < empty_box.x + empty_box.w
       and y >= empty_box.y and y < empty_box.y + empty_box.h then
      find_place()
      return true
    end

    local hb = boxes.hours

    if hb and x >= hb.x and x < hb.x + hb.w and y >= hb.y and y < hb.y + hb.h then
      drag = { x = x, col = first_col }
    end

    return true
  end

  if action == "move" and drag then
    local col = drag.col - (x - drag.x) // HOUR_W

    if col ~= first_col then
      first_col = col
      win:paint()
    end

    return true
  end

  if action == "release" then drag = nil end

  return true
end

function page:wheel(n, _, y)
  local hb = boxes.hours

  -- Over the 48 hours, the wheel moves along them; elsewhere, down the page.
  if hb and y and y >= hb.y and y < hb.y + hb.h then
    first_col = math.max(0, first_col - n * 2)
  else
    scroll = math.max(0, scroll - n * 40)
  end

  win:paint()
  return true
end

local foot = ui.view{ x = SIDE, y = H - FOOT, w = W - SIDE, h = FOOT }
local try_again_box = nil

local function foot_right()
  if searching then return "Searching\u{2026}" end
  if search_said then return search_said end

  local p = chosen_place()
  local st = p and state[p.id] or {}

  if st.fetching and p and forecasts[p.id] then return "Updating\u{2026}" end
  if st.failed then return "Couldn't reach Open-Meteo", "Try Again" end

  return ""
end

function foot:draw(g)
  g:fill(0, 0, self.w, self.h, "sunken")
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local ty = (self.h - gfx.height(small())) // 2

  g:text(14, ty, "Weather data by Open-Meteo.com", theme.text_dim, nil, small())

  local words, action = foot_right()

  try_again_box = nil

  local right = self.w - 14

  if action then
    local aw = gfx.measure(action, small())

    g:text(right - aw, ty, action, theme.accent, nil, small())
    try_again_box = { x = right - aw, w = aw }
    right = right - aw - gfx.measure(" \u{b7} ", small())
    g:text(right, ty, " \u{b7} ", theme.text_dim, nil, small())
  end

  if words ~= "" then
    g:text(right - gfx.measure(words, small()), ty, words, theme.text_dim, nil, small())
  end
end

function foot:mouse(action, x)
  if action == "press" and try_again_box and x >= try_again_box.x
     and x < try_again_box.x + try_again_box.w then
    refresh()
  end

  return true
end

--------------------------------------------------------------------------
-- Where things are, as the window is resized and the sidebar shown or not.
--------------------------------------------------------------------------

local function place_views()
  local left = sidebar_on and SIDE or 0

  side_ground.hidden, side.hidden = not sidebar_on, not sidebar_on
  side_ground.h = H
  side.h = H - L.head - 4
  header.x, header.w = left, W - left
  page.x, page.w, page.h = left, W - left, H - L.head - FOOT
  foot.x, foot.y, foot.w = left, H - FOOT, W - left
end

function win:on_resize(w, h)
  W, H = w, h
  place_views()
end

function toggle_sidebar()
  sidebar_on = not sidebar_on
  place_views()
  print("weather: sidebar " .. (sidebar_on and "shown" or "hidden"))
  win:paint()
end

-- What the page shows, for the log a suite reads.
function say_shown()
  local p, is_found = chosen_place()
  local f = p and forecasts[p.id]

  if not p then
    print("weather: showing nothing, no places yet")
    return
  end

  if not f then
    print(("weather: showing %s, no forecast yet"):format(p.name))
    return
  end

  local t = now()
  local words = weather.condition(f.now.code, f.now.is_day)
  local today = weather.today(f, t)
  local strip = weather.strip(f, t)
  local suns = {}

  for _, c in ipairs(strip) do
    if c.kind ~= "hour" then suns[#suns + 1] = c.kind .. " " .. weather.hm(c.time, f) end
  end

  print(("weather: showing %s%s, %s, %s, high %s, low %s, %d columns (%s), %d days, sub %q"):format(
    p.name, is_found and " (found)" or "", weather.show(f.now.temp, "temperature", units()), words,
    weather.show(today and today.high, "temperature", units()),
    weather.show(today and today.low, "temperature", units()), #strip, table.concat(suns, ", "),
    #f.days, tostring(header.sub)))
end

function choose(id)
  if id == chosen then return end

  chosen = id
  first_col, scroll = 0, 0
  side.selected = id
  update_header()
  say_shown()

  local p, is_found = chosen_place()

  if p and not is_found and settings.shown ~= p.id then
    settings.shown = p.id
    weather.set("shown", p.id)
  end

  if p and not forecasts[p.id] then
    if is_found then fetch(p, false) else read_kept(p) end
  elseif p and not is_found then
    local f = forecasts[p.id]

    if f and (now() or 0) - f.fetched > weather.FRESH then fetch(p) end
  end

  win:paint()
end

--------------------------------------------------------------------------
-- Finding a place (W4, decision 2): Return in the search asks the tiles
-- server's finder - Maps' - and its answer is listed under Found. Only
-- Return searches: the finder is never asked as you type.
--------------------------------------------------------------------------

local function search_for(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")

  if text == "" then return end

  local number, why = tiles.find(text)

  if not number then
    search_said = "The search could not be asked"
    print("weather: the search could not be asked: " .. tostring(why))
    win:paint()
    return
  end

  searching, search_said = number, nil
  print(("weather: searching for %q"):format(text))
  refresh_sidebar()
  win:paint()
end

local function put_found_away()
  if not found and not search_said then return end

  local was_found = select(2, chosen_place())

  found, search_said, searching = nil, nil, nil

  if was_found then chosen = places[1] and places[1].id or nil end

  refresh_sidebar()
  update_header()
  say_shown()
  win:paint()
end

-- The finder's answer, once the server says it came.
local function took_found(number, status)
  local list, why = tiles.places(number, status)

  searching = nil

  if not list then
    found, search_said = nil, "The search could not be answered"
    print("weather: the search: " .. tostring(why))
    refresh_sidebar()
    win:paint()
    return
  end

  -- One row a place: the library leaves out a second answer for the same
  -- place (`weather.found`).
  local out = weather.found(list, 6)

  if #out == 0 then
    found, search_said = nil, "No places called that"
    print("weather: found nothing")
  else
    found = out
    search_said = ("%d %s called that"):format(#out, #out == 1 and "place" or "places")

    local names = {}

    for _, p in ipairs(out) do names[#names + 1] = p.name .. " (" .. where_words(p) .. ")" end

    print(("weather: found %d: %s"):format(#out, table.concat(names, "; ")))

    if not sidebar_on then toggle_sidebar() end

    for _, p in ipairs(out) do
      if not forecasts[p.id] then fetch(p, false) end
    end

    chosen = out[1].id
    first_col, scroll = 0, 0

    -- The keys to the list, so the next Return keeps the place shown -
    -- the search's Return found it, the list's keeps it.
    win:focus_on(side)
  end

  win:soon(function()
    header:measure()
    say_controls()
  end)

  refresh_sidebar()
  update_header()
  say_shown()
  win:paint()
end

search.on_enter = function(_, text) search_for(text) end
search.on_change = function(_, text)
  if tostring(text or "") == "" then put_found_away() end
end

function find_place()
  win:focus_on(search)
  win:paint()
end

-- A found place kept: at the end of Places, written to the settings with
-- it as the place shown, and its forecast kept on the disk.
function keep_found(id)
  local p, is_found = place_of(id or chosen)

  if not p or not is_found then return end

  local list, why = weather.add(p)

  if not list then
    win:notice("Not kept: " .. tostring(why))
    return
  end

  weather.set("shown", p.id)
  settings = weather.settings()
  places = settings.places
  chosen = p.id

  local rest = {}

  for _, q in ipairs(found or {}) do
    if q.id ~= p.id then rest[#rest + 1] = q end
  end

  found = #rest > 0 and rest or nil
  if not found then search_said = nil end

  print(("weather: added %s, %d places"):format(p.name, #places))
  fetch(p)
  refresh_sidebar()
  update_header()
  say_shown()
  win:paint()
end

--------------------------------------------------------------------------
-- The commands.
--------------------------------------------------------------------------

function refresh()
  local p, is_found = chosen_place()

  if p and is_found then fetch(p, false) end

  fetch_all()
  win:paint()
end

local sheet, sheet_go = nil, nil         -- the sheet up, and what Return does on it

local function close_sheet()
  if sheet then sheet:close() end
  sheet, sheet_go = nil, nil
end

local function remove_chosen()
  local p, is_found = chosen_place()

  if not p or is_found then return end

  close_sheet()

  local SW = 420

  sheet = ui.sheet{ title = "Remove " .. p.name .. "?", sub = "Its forecast kept on this machine goes too.",
                    w = SW }

  local function go()
    close_sheet()

    local list = weather.remove(p.id)

    if not list then
      win:notice("Not removed")
      return
    end

    settings = weather.settings()
    places = settings.places
    forecasts[p.id], state[p.id] = nil, nil
    chosen = places[1] and places[1].id or nil
    print(("weather: removed %s, %d places"):format(p.name, #places))
    refresh_sidebar()
    update_header()
    say_shown()
    win:paint()
  end

  sheet:top(70)
  sheet:foot{ { "Remove", go, true, stop = true }, { "Cancel", function() close_sheet() end } }
  sheet_go = go
  win:add(sheet)
  print("weather: asked to remove " .. p.name)
end

local function about_data()
  close_sheet()

  local SW = 480
  local text = "The forecast is Open-Meteo's (open-meteo.com), its data under CC BY 4.0. "
               .. "Every 30 minutes each place's latitude and longitude, rounded to two decimals, "
               .. "is sent to it, with the name of this system. No account, no key, and nothing "
               .. "about which place is home. A search sends the words typed, when Return is pressed."
  local lines = ui.wrapped(text, SW - 40, "ui", 8)

  sheet = ui.sheet{ title = "About the Data", w = SW }
  sheet:top(56)

  local y = 56

  for _, line in ipairs(lines) do
    sheet:put(ui.label{ x = 20, y = y, w = SW - 40, text = line, color = "text_dim", role = "ui" })
    y = y + gfx.height() + 2
  end

  sheet:top(y + 8)
  sheet:foot{ { "Done", function() close_sheet() end, true } }
  sheet_go = close_sheet
  win:add(sheet)
end

local function show_in_maps()
  local p = chosen_place()

  if not p then return end

  fs.send("/Running/wm", { type = "launch", program = "maps",
                           args = ("--at %.4f,%.4f"):format(p.lat, p.lon), wait = false })
  print("weather: shown in Maps " .. p.name)
end

local function move(by)
  local p, is_found = chosen_place()

  if not p or is_found then return end

  local list = weather.move(p.id, by)

  if list then
    places = list
    settings.places = list
    refresh_sidebar()
    win:paint()
  end
end

local function set_unit(key, id)
  local u = {}

  for k, v in pairs(settings.units) do u[k] = v end

  u[key] = id
  weather.set("units", u)
  settings.units = u
  print(("weather: units %s %s"):format(key, id))
  refresh_sidebar()
  say_shown()
  win:paint()
end

local function units_menu()
  local items = {}

  for _, group in ipairs(weather.UNITS) do
    items[#items + 1] = { heading = true, text = group.name }

    for _, c in ipairs(group.choices) do
      items[#items + 1] = { text = c.text, mark = settings.units[group.key] == c.id,
                            on_choose = function() set_unit(group.key, c.id) end }
    end
  end

  return items
end

function menu_items()
  local p, is_found = chosen_place()
  local kept = p and not is_found
  local index = 0

  for i, q in ipairs(places) do
    if p and q.id == p.id then index = i end
  end

  return {
    { heading = true, text = "Place" },
    { text = "Find a Place", line = "search", hint = "Ctrl F", on_choose = function() find_place() end },
    { text = "Refresh", line = "refresh", hint = "Ctrl R", disabled = (#places == 0 and not p) or nil,
      on_choose = function() refresh() end },
    { text = "Show in Maps", line = "map", disabled = (not p) or nil, on_choose = show_in_maps },
    { text = "Move Up", line = "moveup", hint = "Alt \u{2191}", disabled = not (kept and index > 1) or nil,
      on_choose = function() move(-1) end },
    { text = "Move Down", line = "movedown", hint = "Alt \u{2193}",
      disabled = not (kept and index < #places) or nil, on_choose = function() move(1) end },
    { text = "Remove\u{2026}", line = "trash", hint = "Delete", disabled = (not kept) or nil,
      on_choose = remove_chosen },
    { heading = true, text = "View" },
    { text = "Sidebar", line = "sidebar", hint = "Ctrl B", mark = sidebar_on,
      on_choose = function() toggle_sidebar() end },
    { text = "Units", line = "ruler", submenu = units_menu() },
    { heading = true, text = "Weather" },
    { text = "About the Data\u{2026}", line = "info", on_choose = about_data },
    ui.shortcuts_foot(),
  }
end

function win:on_key(c)
  if sheet then
    if c == keys.ESCAPE then close_sheet() win:paint() return true end
    if (c == keys.ENTER or c == 10) and sheet_go then sheet_go() win:paint() return true end
    return false
  end

  if c == 6 then find_place() return true end                  -- Ctrl F
  if c == 18 then refresh() return true end                    -- Ctrl R
  if c == 2 then toggle_sidebar() return true end              -- Ctrl B
  if c == keys.DELETE then remove_chosen() return true end
  if c == keys.with(keys.UP, keys.ALT) then move(-1) return true end
  if c == keys.with(keys.DOWN, keys.ALT) then move(1) return true end
  -- Return on a found place, the list having the keys, keeps it.
  if (c == keys.ENTER or c == 10) and select(2, chosen_place()) then
    keep_found(chosen)
    return true
  end

  if c == keys.ESCAPE and found then
    search.text, search.caret = "", 1
    put_found_away()
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- Its own clock: the search's answer asked after, the ages said again each
-- minute, and every place fetched again every 30 minutes (item 12).
--------------------------------------------------------------------------

local watcher = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local polled, aged, every, spun = 0, sys.ticks(), sys.ticks(), 0

function watcher:tick()
  local ticks = sys.ticks()

  if searching and ticks - polled >= counter_hz // 5 then
    polled = ticks

    local done, status = tiles.poll()

    if done and done >= searching then took_found(searching, status) end
  end

  -- While anything is coming, painted eight times a second so its
  -- spinner turns.
  if ticks - spun >= counter_hz // 8 then
    spun = ticks

    local busy = searching ~= nil

    for _, st in pairs(state) do
      if st.fetching or st.reading then busy = true end
    end

    if busy then win:paint() end
  end

  if ticks - aged >= 30 * counter_hz then
    aged = ticks
    update_header()
    win:paint()
  end

  if ticks - every >= weather.EVERY * counter_hz then
    every = ticks
    fetch_all()
  end
end

for _, v in ipairs({ side_ground, side, header, page, foot, watcher }) do win:add(v) end

-- Where the controls are, in the window, for a suite to press.
function say_controls()
  local function at(c, base_x)
    return ("%d,%d"):format(base_x + c.x, c.y)
  end

  print(("weather: controls sidebar %s; search %s; refresh %s; more %s"):format(
    at(side_button, header.x), at(search, header.x), at(refresh_tool, header.x),
    at(dots, header.x)))
end

place_views()
refresh_sidebar()
update_header()

print(("weather: %d places: %s"):format(#places, (function()
  local names = {}

  for _, p in ipairs(places) do names[#names + 1] = p.name end

  return #names > 0 and table.concat(names, ", ") or "none"
end)()))

for _, p in ipairs(places) do read_kept(p) end

say_shown()
win:soon(function()
  header:measure()
  say_controls()
end)
win:focus_on(#places > 0 and side or search)
win:run()
