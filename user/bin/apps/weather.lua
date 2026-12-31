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
-- kosmos: folders Cache/Weather, Cache/Maps read
--
--   weather                    the places kept, the first one shown
--   weather --source URL       Open-Meteo somewhere else - a suite's own
--   weather --finder URL       places looked up somewhere other than
--                              Nominatim, with "?q=" added
--
-- A tour of this program, for a reader learning from it
-- -----------------------------------------------------
--
-- What it does: a window with your places in a sidebar on the left, each
-- with its sky and temperature. On the right, the chosen place's weather
-- in cards: now, the next 48 hours with a line through their temperatures,
-- the next ten days each with a bar on the week's range, and details such
-- as wind, humidity and sunrise. A search in the header finds new places.
--
-- What it stands on: the forecast itself - fetching it, keeping it on disk,
-- reading it, its units and its words - is the Weather library
-- (`weather.lua`, beside this file in the IDE's example). Places found by
-- name come from the `tiles` server, the same finder Maps uses. The header,
-- the sidebar, the menu and the sheets come from the UI kit (`ui.lua`).
-- What this file draws itself is the page of cards.
--
-- How it is laid out, in order:
--
--   1. Start-up: the libraries, the command line, the window.
--   2. State: what the window knows - places, forecasts, what is selected.
--   3. Colours: the few colours the look does not supply.
--   4. Asking the worker: reading kept forecasts and fetching new ones.
--   5. The sidebar.
--   6. The header.
--   7. The page: each card's drawing, and where every card goes.
--   8. The foot: the data's credit, and what the window is doing.
--   9. Choosing a place, showing and hiding the sidebar.
--  10. Finding a place, and keeping one that was found.
--  11. The commands: refresh, remove, units, the menu, the keys.
--  12. The window's own clock, and start.
--
-- Techniques to look for:
--
--   - A window that never waits. The network can take seconds, so every
--     fetch runs on the window's worker (`win:ask_with`). The window draws
--     what it already has, and paints again when the answer arrives.
--   - Caching on disk. The last forecast for each place is kept, so the
--     window shows something at once, even with no network.
--   - The kit's pieces. `ui.header`, `ui.sidebar`, `ui.dots` and `ui.sheet`
--     give the standard window parts; the application only says what is
--     in them.
--   - Drawing a chart. The 48 hours draw a line through their temperatures
--     with `g:polyline`, each card clipped to its own rectangle by `g:push`.
--   - A layout that adapts. `plan_page` places the cards for the window's
--     width, and stacks them when there is no room side by side.
--   - Settings that persist. Places, units and the place last shown are
--     written with the settings kit through the library.
--   - Forward declarations. Lua needs a local to exist before a function
--     can refer to it, so a few names are declared early ("local x -- below")
--     and given their function further down.
--
-- The `print` lines starting "weather:" are read by the test suite
-- (`tools/run_weather.py`), which drives this window under QEMU.
--
-- Design notes: `docs/weather.md` (feature set and architecture),
-- `docs/weather.html` (the drawing), `hig.md` 2.1 and 3.1 (the window's
-- parts). Warnings, the bar's indicator and air quality are steps W5 to W7
-- there, so the menu offers none of them yet.

--------------------------------------------------------------------------
-- 1. Start-up.
--------------------------------------------------------------------------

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
local layout = ui.layout

-- The command line: `--source URL` and `--finder URL`, both optional.
local source_override
local finder_override

do
  local words = {}

  for word in tostring(args or ""):gmatch("%S+") do
    words[#words + 1] = word
  end

  local index = 1

  while index <= #words do
    if words[index] == "--source" and words[index + 1] then
      source_override = words[index + 1]
      index = index + 2
    elseif words[index] == "--finder" and words[index + 1] then
      finder_override = words[index + 1]
      index = index + 2
    else
      index = index + 1
    end
  end
end

-- The drawing's measurements, all in pixels (`docs/weather.html`).
local SIDEBAR_WIDTH = 232
local FOOT_HEIGHT = 26
local PAGE_MARGIN_TOP = 18             -- from the header to the first card
local PAGE_MARGIN_SIDE = 22            -- from the page's sides to the cards
local CARD_GAP = 14                    -- between cards
local DETAIL_GAP = 10                  -- between the detail cards
local NOW_CARD_WIDTH = 290
local HOUR_COLUMN_WIDTH = 50           -- one hour of the 48-hour strip
local HOUR_TIME_HEIGHT = 20            -- its time
local HOUR_ICON_HEIGHT = 24            -- its sky
local HOUR_TEMPERATURE_HEIGHT = 64     -- its temperature, on the line
local HOUR_RAIN_HEIGHT = 16            -- its chance of rain
local DAY_ROW_HEIGHT = 33              -- one of the ten days
local DETAIL_MIN_HEIGHT = 84

-- The detail cards go three to a row from this width, two below it.
local THREE_DETAILS_FROM = 3 * 200 + 2 * DETAIL_GAP

-- The window's size: the drawing's, or less where the screen is smaller.
-- They change when the window is resized (`win:on_resize`).
local window_width, window_height = 1180, 790

-- The text faces, by their role in the look. Asked for each time, because
-- the look can change while the window is open.
local function small_face()
  return ui.type("small")
end

local function small_bold_face()
  return ui.type("small", "bold")
end

local function caption_face()
  return ui.type("caption")
end

local function display_face()
  return ui.type("display")
end

local function figure_face()
  return ui.type("figure")
end

-- On a small screen the window is made to fit the room under the bar.
do
  local ok, area = pcall(fs.send, "/Running/wm", { type = "workarea", header = true })

  if ok and type(area) == "table" and area.ok and tonumber(area.w) and tonumber(area.h) then
    window_width = math.max(640, math.min(window_width, math.floor(area.w) - 40))
    window_height = math.max(480, math.min(window_height, math.floor(area.h) - 70))
  end
end

local win, err = ui.window{
  title = "Weather",
  w = window_width,
  h = window_height,
  x = 60,
  y = 40,
  header = true,
}

if not win then
  print("weather: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- 2. State: what the window knows.
--------------------------------------------------------------------------

local settings = weather.settings()
local places = settings.places        -- the kept places, in order

-- By place id: the forecast last read or fetched.
local forecasts = {}

-- By place id: what is under way for it - { reading, fetching, failed,
-- read, keep_after, asked_at }.
local place_states = {}

local found_places = nil              -- the last search's places, or nil
local search_number = nil             -- the search under way: its number
local search_status = nil             -- what the foot says of the search

-- The place shown: the one shown when the window last closed, if it is
-- still kept, and otherwise the first.
local chosen_id = places[1] and places[1].id or nil

for _, place in ipairs(places) do
  if place.id == settings.shown then
    chosen_id = place.id
  end
end

local sidebar_shown = true
local page_scroll = 0                 -- the page, scrolled down this far (pixels)
local first_hour_column = 0           -- the 48 hours, scrolled along this many columns

-- How fast the system counter runs, for measuring time on the window's clock.
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

if source_override then
  print("weather: forecasts from " .. source_override)
end

if finder_override then
  local refused = tiles.finder(finder_override) and "" or ", refused"

  print("weather: places from " .. finder_override .. refused)
end

-- The time now, in seconds since 1970, or nil.
local function seconds_now()
  local reading = fs.read("/Devices/clock")

  if type(reading) == "table" then
    return reading.epoch
  end

  return nil
end

local function forecast_source()
  return source_override or settings.source
end

local function units()
  return settings.units
end

-- A place by its id, and whether it is a found place (true) or a kept one (false).
local function place_of(id)
  for _, place in ipairs(places) do
    if place.id == id then
      return place, false
    end
  end

  for _, place in ipairs(found_places or {}) do
    if place.id == id then
      return place, true
    end
  end

  return nil
end

local function chosen_place()
  if not chosen_id then
    return nil
  end

  return place_of(chosen_id)
end

-- A place's state, made when it is first wanted.
local function state_of(id)
  local place_state = place_states[id] or {}

  place_states[id] = place_state
  return place_state
end

--------------------------------------------------------------------------
-- 3. Colours: cold and hot for the bars and the line, and the warm of
-- sunrise and sunset, each in a light and a dark version.
--------------------------------------------------------------------------

-- Whether the look is dark, judged by the brightness of the window colour.
local function is_dark_look()
  local colour = theme.window or 0xffffffff

  if type(colour) ~= "number" then
    return false
  end

  local red = (colour >> 16) & 255
  local green = (colour >> 8) & 255
  local blue = colour & 255
  local brightness = (red * 299 + green * 587 + blue * 114) // 1000

  return brightness < 128
end

local function cold_colour()
  return is_dark_look() and 0xff7fb2ea or 0xff3b82c4
end

local function hot_colour()
  return is_dark_look() and 0xfff2a65a or 0xffe0782b
end

local function warm_colour()
  return is_dark_look() and 0xfff2b25a or 0xffb45309
end

-- A colour part way from `from` to `to`; `fraction` 0 is `from`, 1 is `to`.
local function blend_colours(from, to, fraction)
  local function channel(colour, shift)
    return (colour >> shift) & 255
  end

  local function blended(shift)
    local start = channel(from, shift)
    local finish = channel(to, shift)

    return math.floor(start + (finish - start) * fraction + 0.5)
  end

  return 0xff000000 | (blended(16) << 16) | (blended(8) << 8) | blended(0)
end

--------------------------------------------------------------------------
-- 4. Asking the worker: reading what is kept, and fetching.
--
-- `win:ask_with(LIB, job, args, answered)` runs the library's `job` on the
-- window's worker thread and calls `answered` here when it is done. Only
-- copies cross between the two, so places are sent as plain tables.
--------------------------------------------------------------------------

-- Defined further down; declared here so the functions below can call them.
local say_shown, refresh_sidebar, update_header, say_controls
local fetch

-- A place as the worker needs it: nothing but plain fields.
local function copy_for_worker(place)
  return { id = place.id, name = place.name, lat = place.lat, lon = place.lon }
end

-- The worker's answer for a place, stored. `fetched` says whether it was a
-- fetch, whose failure is remembered; a failed read only means nothing kept.
local function store_answer(id, answer, why, fetched)
  local place_state = state_of(id)

  if answer and answer.forecast then
    forecasts[id] = answer.forecast

    if fetched then
      place_state.failed = nil
    end
  elseif fetched then
    place_state.failed = (answer and answer.why) or why or "no answer"
    print(("weather: %s could not be fetched: %s"):format(id, tostring(place_state.failed)))
  end
end

-- The forecast kept on disk for a place, read on the worker. When there is
-- none, or it is older than `weather.FRESH`, a fetch follows.
local function read_kept(place)
  local place_state = state_of(place.id)
  local job_args = { place = copy_for_worker(place), now = seconds_now() }

  place_state.reading = true

  win:ask_with(LIB, "read_job", job_args, function(answer, why)
    place_state.reading = false
    place_state.read = true
    store_answer(place.id, answer, why, false)

    local forecast = forecasts[place.id]
    local said

    if forecast then
      said = "from " .. weather.age_words(forecast.age)
    else
      said = tostring(answer and answer.why or why)
    end

    print(("weather: kept %s: %s"):format(place.name, said))

    if not forecast or (forecast.age or 0) > weather.FRESH then
      fetch(place)
    end

    refresh_sidebar()
    update_header()
    win:paint()
  end)
end

-- A place's forecast fetched on the worker. A kept place's forecast is kept
-- on disk; a found one is only shown (`keep` false).
function fetch(place, keep)
  local place_state = state_of(place.id)

  if place_state.fetching then
    -- A found place's fetch is still under way and the place has been kept
    -- since: fetch it again, to keep it, when this one lands.
    if keep ~= false then
      place_state.keep_after = true
    end

    return
  end

  place_state.fetching = true
  place_state.asked_at = seconds_now()

  local shown_meanwhile = forecasts[place.id] and ", the last one shown" or ""

  print(("weather: fetching %s%s"):format(place.name, shown_meanwhile))

  -- Painted at once, so the spinner and "Updating..." appear the moment the
  -- fetch starts.
  refresh_sidebar()
  update_header()
  win:paint()

  local job

  if keep == false then
    job = "peek_job"
  else
    job = "fetch_job"
  end

  local job_args = {
    place = copy_for_worker(place),
    source = forecast_source(),
    now = seconds_now(),
  }

  win:ask_with(LIB, job, job_args, function(answer, why)
    place_state.fetching = false
    store_answer(place.id, answer, why, true)

    if place_state.keep_after then
      place_state.keep_after = nil
      fetch(place)
    end

    local forecast = forecasts[place.id]

    if answer and answer.forecast then
      local temperature = weather.show(forecast.now.temp, "temperature", units())
      local sky = weather.condition(forecast.now.code, forecast.now.is_day)

      print(("weather: fetched %s, %s, %s"):format(place.name, temperature, sky))
    end

    refresh_sidebar()
    update_header()

    if place.id == chosen_id then
      say_shown()
    end

    win:paint()
  end)
end

local function fetch_all()
  for _, place in ipairs(places) do
    fetch(place)
  end
end

--------------------------------------------------------------------------
-- 5. The sidebar: a heading with the window's name, then Places and Found.
--------------------------------------------------------------------------

-- The sidebar's ground, its edge, and the "Weather" heading at its top.
local sidebar_ground = ui.view{ x = 0, y = 0, w = SIDEBAR_WIDTH, h = window_height }

function sidebar_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:fill(0, layout.head - 1, self.w - 1, 1, theme.line_soft)

  local title_y = (layout.head - 1 - gfx.height("title")) // 2

  g:text(layout.head_in, title_y, "Weather", theme.text, nil, "title")
end

-- A sidebar row for a place: its sky's icon and its temperature.
local function row_for(place, id, subtitle)
  local forecast = forecasts[place.id]
  local icon = "cloud"
  local temperature

  if forecast then
    icon = select(2, weather.condition(forecast.now.code, forecast.now.is_day))
    temperature = weather.show(forecast.now.temp, "temperature", units())
  end

  -- Still waiting for its first forecast: a spinner where the temperature
  -- will be.
  local place_state = place_states[place.id] or {}
  local busy = not forecast and (place_state.fetching or place_state.reading) or nil

  return {
    id = id or place.id,
    name = place.name,
    icon = icon,
    note = temperature,
    sub = subtitle,
    busy = busy,
  }
end

-- "Canelones, Uruguay": a place's region and country, as far as known.
local function where_words(place)
  local parts = {}

  if place.region and place.region ~= "" then
    parts[#parts + 1] = place.region
  end

  if place.country and place.country ~= "" then
    parts[#parts + 1] = place.country
  end

  return table.concat(parts, ", ")
end

-- Every row of the sidebar: the kept places, then what a search found.
local function sidebar_items()
  local items = {}

  if #places > 0 then
    items[#items + 1] = { heading = true, id = "h:places", name = "Places" }

    for _, place in ipairs(places) do
      items[#items + 1] = row_for(place)
    end
  end

  if search_number then
    items[#items + 1] = { heading = true, id = "h:found", name = "Found" }
    items[#items + 1] = {
      id = "h:searching",
      name = "Searching\u{2026}",
      quiet = true,
      busy = true,
    }
  elseif found_places and #found_places > 0 then
    items[#items + 1] = { heading = true, id = "h:found", name = "Found" }

    for _, place in ipairs(found_places) do
      local where = where_words(place)
      local row = row_for(place, place.id, where ~= "" and where or nil)

      -- A press on the row already shown keeps it (`again`).
      row.again = true
      items[#items + 1] = row
    end
  end

  return items
end

local choose, keep_found              -- defined below

-- Choosing a found place keeps it: a press on a row under Found, or Return
-- on it, adds it to Places and writes the settings at once. There is no
-- Add button to forget. The first place found is shown before it is
-- chosen, as the drawing has it.
local sidebar = ui.sidebar{
  x = 0,
  y = layout.head + 4,
  w = SIDEBAR_WIDTH - 1,
  h = window_height - layout.head - 4,
  items = {},
  filled = true,
  sub_role = "small",
  on_select = function(self, id)
    -- A heading is not a place: keep the selection where it was.
    if id:match("^h:") then
      self.selected = chosen_id
      return
    end

    local _, is_found = place_of(id)

    choose(id)

    if is_found then
      keep_found(id)
    end
  end,
}

function refresh_sidebar()
  sidebar.items = sidebar_items()
  sidebar.selected = chosen_id
end

--------------------------------------------------------------------------
-- 6. The header: the sidebar's button; the place and how fresh its
-- forecast is; the search; Refresh; and the menu behind the three dots.
--------------------------------------------------------------------------

local menu_items, refresh, toggle_sidebar     -- defined below

local sidebar_button = ui.iconbutton{ icon = "sidebar", name = "Sidebar" }
local search_field = ui.field{
  w = 200,
  text = "",
  hint = "Find a place",
  icon = "search",
  name = "Find a place",
}
local refresh_button = ui.iconbutton{ icon = "refresh", name = "Refresh" }
local dots = ui.dots(function() return menu_items() end)

sidebar_button.on_click = function() toggle_sidebar() end
refresh_button.on_click = function() refresh() end

local header = ui.header{
  x = SIDEBAR_WIDTH,
  y = 0,
  w = window_width - SIDEBAR_WIDTH,
  title = "Weather",
  title_bar = true,
  left = { sidebar_button },
  right = { search_field, refresh_button, dots },
}

-- "14:20 there", when the place's time zone is not this machine's.
local function time_there(forecast, now)
  if not forecast or not now then
    return nil
  end

  if forecast.offset // 60 == clock.offset() then
    return nil
  end

  return weather.hm(now, forecast) .. " there"
end

-- The header's title and the line under it, for the place shown.
function update_header()
  local place, is_found = chosen_place()

  if not place then
    header.title, header.sub = "Weather", nil
    refresh_button.hidden = #places == 0
    return
  end

  local forecast = forecasts[place.id]
  local place_state = place_states[place.id] or {}
  local now = seconds_now()
  local parts = {}

  if is_found then
    local where = where_words(place)

    if where ~= "" then
      parts[#parts + 1] = where
    end
  elseif place_state.fetching then
    parts[#parts + 1] = "Updating\u{2026}"
  elseif forecast and place_state.failed then
    local age = (now or forecast.fetched) - forecast.fetched

    parts[#parts + 1] = "Offline"
    parts[#parts + 1] = "showing the forecast from " .. weather.age_words(age)
  elseif forecast then
    local age = (now or forecast.fetched) - forecast.fetched

    parts[#parts + 1] = "Updated " .. weather.age_words(age)
  elseif place_state.failed then
    parts[#parts + 1] = "Offline"
  end

  local there = time_there(forecast, now)

  if there then
    parts[#parts + 1] = there
  end

  header.title = place.name
  header.sub = #parts > 0 and table.concat(parts, " \u{b7} ") or nil
  refresh_button.busy = place_state.fetching or nil
  refresh_button.hidden = false
end

--------------------------------------------------------------------------
-- 7. The page: the cards.
--
-- Every card is drawn by a function that takes the graphics context `g`
-- and a rectangle (x, y, w, h). The page clips each card to its rectangle
-- and moves the origin to its corner first, so inside a card function
-- (0, 0) is the card's top left.
--------------------------------------------------------------------------

local page = ui.view{
  x = SIDEBAR_WIDTH,
  y = layout.head,
  w = window_width - SIDEBAR_WIDTH,
  h = window_height - layout.head - FOOT_HEIGHT,
}

-- Where parts were drawn on the last paint, for the mouse and the log.
local drawn_at = {}

-- A card's ground and its rounded frame.
local function draw_card(g, x, y, w, h)
  g:fill_round(x, y, w, h, "sunken", layout.card_r)
  g:frame_round(x, y, w, h, "line_soft", layout.card_r)
end

local CARD_TITLE_TOP = 10            -- from a card's top to its title (pixels)

-- How much of a card its title takes.
local function card_title_height()
  return CARD_TITLE_TOP + gfx.height(small_face()) + 4
end

-- A card's title, small and dim, with an icon before it if given.
local function draw_card_title(g, x, y, words, icon)
  local text_x = x + 14

  if icon then
    local icon_y = y + CARD_TITLE_TOP + (gfx.height(small_face()) - 15) // 2

    g:line_icon(text_x, icon_y, icon, theme.text_dim)
    text_x = text_x + 15 + 6
  end

  g:text(text_x, y + CARD_TITLE_TOP, words, theme.text_dim, nil, small_face())
end

-- A number and its unit, the unit smaller and dim: "19 km/h".
local function draw_number_and_unit(g, x, y, number_text, unit, unit_face)
  g:text(x, y, number_text, theme.text, nil, display_face())

  if unit and unit ~= "" then
    local unit_x = x + gfx.measure(number_text, display_face()) + 8
    local face = unit_face or "text"
    local unit_y = y + gfx.height(display_face()) - gfx.height(face) - 2

    g:text(unit_x, unit_y, unit, theme.text_dim, nil, face)
  end
end

-- A bar 5 pixels tall and `w` wide, its colour running through `colours`
-- from one end to the other. It is drawn as narrow strips, each blended
-- between the two colours it falls between.
local function draw_gradient_bar(g, x, y, w, colours)
  if w <= 0 then
    return
  end

  local count = #colours
  local strip_width = 3

  g:fill_round(x, y, w, 5, colours[1], 3)

  for offset = 2, w - 3, strip_width do
    local along = offset / math.max(1, w - 1)
    local position = along * (count - 1)
    local index = math.min(count - 1, math.floor(position))
    local colour = blend_colours(colours[index + 1], colours[index + 2], position - index)

    g:fill(x + offset, y, math.min(strip_width, w - 2 - offset), 5, colour)
  end

  g:fill_round(x + w - 5, y, 5, 5, colours[count], 3)
end

-- A round marker on a bar: the text colour inside a ring of the card's.
local function draw_marker(g, x, y)
  g:fill_round(x - 7, y - 7, 14, 14, "sunken", 7)
  g:fill_round(x - 5, y - 5, 10, 10, theme.text, 5)
end

local BIG_ICON = 64                  -- the Now card's sky (pixels)

-- The Now card: the sky's icon, the temperature in the large figure face,
-- the sky in words, and under them feels like, today's high and low.
local function draw_now(g, x, y, w, h, forecast, now)
  draw_card(g, x, y, w, h)

  local words, icon = weather.condition(forecast.now.code, forecast.now.is_day)
  local figure_height = gfx.height(figure_face())
  local label_height = gfx.height("label")
  local block = math.max(BIG_ICON, figure_height + 2 + label_height)
  local top = y + 14

  g:line_icon(x + 18, top + (block - BIG_ICON) // 2, icon, theme.text, BIG_ICON)

  local text_x = x + 18 + BIG_ICON + 14
  local text_y = top + (block - figure_height - 2 - label_height) // 2
  local temperature = weather.show(forecast.now.temp, "temperature", units())
  local sky_words = ui.fitted(words, x + w - 14 - text_x, "label")

  g:text(text_x, text_y, temperature, theme.text, nil, figure_face())
  g:text(text_x, text_y + figure_height + 2, sky_words, theme.text, nil, "label")

  local today = weather.today(forecast, now)
  local line_y = top + block + 12
  local line_x = x + 18
  local figures = {
    { "Feels like", forecast.now.feels },
    { "High", today and today.high },
    { "Low", today and today.low },
  }

  for _, pair in ipairs(figures) do
    local label = pair[1] .. " "
    local value = weather.show(pair[2], "temperature", units())

    g:text(line_x, line_y, label, theme.text_dim, nil, small_face())
    line_x = line_x + gfx.measure(label, small_face())
    g:text(line_x, line_y, value, theme.text, nil, small_bold_face())
    line_x = line_x + gfx.measure(value, small_bold_face()) + 14
  end
end

local function now_card_height()
  local block = math.max(BIG_ICON, gfx.height(figure_face()) + 2 + gfx.height("label"))

  return 14 + block + 12 + gfx.height(small_face()) + 16
end

local function hours_card_height()
  return card_title_height() + HOUR_TIME_HEIGHT + 2 + HOUR_ICON_HEIGHT + 2
         + HOUR_TEMPERATURE_HEIGHT + 2 + HOUR_RAIN_HEIGHT + 12
end

local FIRST_COLUMN_X = 6             -- the first hour's column, from the card's left
local SMALL_ICON = 19                -- an hour's or a day's sky (pixels)
local LINE_LOWEST = 56               -- the coldest hour's point, under the row's top
local LINE_RISE = 32                 -- how much higher the warmest hour's point is
local FADE_WIDTH = 48                -- the fade at the strip's right edge

-- The last columns report printed, so it is printed only when it changes.
local last_hours_report = nil

-- The 48 hours: a column an hour, sunrise and sunset at their minute, a
-- line through the temperatures, and the chance of rain under each. The
-- columns run from the card's left to its right edge; where the strip goes
-- on, the last is cut and faded.
local function draw_hours(g, x, y, w, h, forecast, now)
  draw_card(g, x, y, w, h)
  draw_card_title(g, x, y, "Next 48 hours")

  local columns = weather.strip(forecast, now)
  local inner_width = w - 12
  local shown = math.max(1, inner_width // HOUR_COLUMN_WIDTH)

  first_hour_column = math.max(0, math.min(first_hour_column, #columns - shown))
  drawn_at.hours = { x = x, y = y, w = w, h = h, shown = shown, total = #columns }

  -- Said when it changes, for a suite to hold the columns to the card.
  local report = ("%d,%d,%d"):format(w, shown, #columns)

  if report ~= last_hours_report then
    last_hours_report = report
    print(("weather: 48 hours in a card %d wide, %d columns of %d, from %d"):format(
      w, math.min(shown + 1, #columns), HOUR_COLUMN_WIDTH, FIRST_COLUMN_X))
  end

  -- The coldest and the warmest hour, which the line is scaled between.
  local lowest, highest = math.huge, -math.huge

  for _, column in ipairs(columns) do
    if column.kind == "hour" then
      lowest = math.min(lowest, column.hour.temp)
      highest = math.max(highest, column.hour.temp)
    end
  end

  local row_top = card_title_height()
  local temperatures_top = row_top + HOUR_TIME_HEIGHT + 2 + HOUR_ICON_HEIGHT + 2
  local saved = g:push(x + 1, y + 1, w - 2, h - 2)

  -- `g:push` moved the origin 1 pixel in, so the positions below take 1 off.
  local function column_x(number)
    return FIRST_COLUMN_X - 1 + (number - 1 - first_hour_column) * HOUR_COLUMN_WIDTH
  end

  local function line_y(temperature)
    local scale = (temperature - lowest) / math.max(1, highest - lowest)

    return temperatures_top - 1 + LINE_LOWEST - scale * LINE_RISE
  end

  -- The line runs from the hour before the first shown to the one after the
  -- last, so it leaves the card at both edges, clipped there.
  local points = {}
  local line_from = math.max(1, first_hour_column)
  local line_to = math.min(#columns, first_hour_column + shown + 2)

  for number = line_from, line_to do
    local column = columns[number]

    if column.kind == "hour" then
      points[#points + 1] = column_x(number) + HOUR_COLUMN_WIDTH // 2
      points[#points + 1] = line_y(column.hour.temp)
    end
  end

  if #points >= 4 then
    g:polyline(points, 2, hot_colour())
  end

  -- Each column: its time, its sky, its temperature and its chance of rain.
  local last_shown = math.min(#columns, first_hour_column + shown + 1)

  for number = first_hour_column + 1, last_shown do
    local column = columns[number]
    local middle = column_x(number) + HOUR_COLUMN_WIDTH // 2
    local top = row_top - 1
    local label, colour, face

    if column.kind == "hour" and column.first then
      label, colour, face = "Now", theme.text, small_bold_face()
    elseif column.kind == "hour" then
      label = tostring(weather.at(column.time, forecast).hour)
      colour, face = theme.text_dim, small_face()
    else
      label, colour, face = weather.hm(column.time, forecast), warm_colour(), small_face()
    end

    local label_x = middle - gfx.measure(label, face) // 2
    local label_y = top + (HOUR_TIME_HEIGHT - gfx.height(face)) // 2

    g:text(label_x, label_y, label, colour, nil, face)

    -- A sunrise or sunset column's icon is named after its kind.
    local icon = column.kind

    if column.kind == "hour" then
      icon = select(2, weather.condition(column.hour.code, column.hour.is_day))
    end

    g:line_icon(middle - SMALL_ICON // 2, top + HOUR_TIME_HEIGHT + 2 + 3, icon, theme.text,
                SMALL_ICON)

    if column.kind == "hour" then
      local point_y = line_y(column.hour.temp)
      local temperature = weather.show(column.hour.temp, "temperature", units())
      local temperature_x = middle - gfx.measure(temperature, small_face()) // 2 + 2
      local temperature_y = math.floor(point_y) - 4 - gfx.height(small_face())

      g:text(temperature_x, temperature_y, temperature, theme.text, nil, small_face())

      local chance = column.hour.chance

      if chance and chance > 0 then
        local percent = ("%d%%"):format(chance)
        local percent_x = middle - gfx.measure(percent, caption_face()) // 2
        local percent_y = temperatures_top - 1 + HOUR_TEMPERATURE_HEIGHT + 2

        g:text(percent_x, percent_y, percent, cold_colour(), nil, caption_face())
      end
    end
  end

  -- The strip fades out at its right edge where it goes on: twelve strips
  -- 4 pixels wide, each a little more opaque than the last.
  if first_hour_column + shown < #columns then
    local ground = (theme.sunken or 0xffffffff) & 0x00ffffff

    for step = 0, 11 do
      local alpha = (step + 1) * 21

      g:wash(w - 2 - FADE_WIDTH + step * 4, row_top - 1, 4, h - row_top - 2,
             ground | (alpha << 24))
    end
  end

  g:pop(saved)
end

-- The ten days. Each day's bar runs from its low to its high, placed on the
-- range of all ten days, so a warm day's bar sits further right.
local function draw_days(g, x, y, w, h, forecast, now)
  draw_card(g, x, y, w, h)
  draw_card_title(g, x, y, "Next 10 days")

  local lowest, highest = math.huge, -math.huge

  for _, day in ipairs(forecast.days) do
    lowest = math.min(lowest, day.low)
    highest = math.max(highest, day.high)
  end

  local span = math.max(1, highest - lowest)
  local today = weather.today(forecast, now)
  local top = y + card_title_height() + 4

  for index, day in ipairs(forecast.days) do
    local row_y = top + (index - 1) * DAY_ROW_HEIGHT

    if row_y + DAY_ROW_HEIGHT > y + h then
      break
    end

    if index > 1 then
      g:fill(x + 1, row_y, w - 2, 1, theme.line_soft)
    end

    local centre_y = row_y + DAY_ROW_HEIGHT // 2
    local column_x = x + 14

    -- The day's name, its sky, and its chance of rain, in columns.
    local name = weather.day_name(day.time, forecast, now)

    g:text(column_x, centre_y - gfx.height() // 2, name, theme.text)
    column_x = column_x + 70 + 6
    g:line_icon(column_x, centre_y - 9, select(2, weather.condition(day.code, 1)), theme.text,
                SMALL_ICON)
    column_x = column_x + 26 + 6

    if day.chance and day.chance > 0 then
      local percent = ("%d%%"):format(day.chance)

      g:text(column_x, centre_y - gfx.height(small_face()) // 2, percent, cold_colour(), nil,
             small_face())
    end

    column_x = column_x + 44 + 6

    -- The low on the left, the high on the right, the bar between them.
    local low = weather.show(day.low, "temperature", units())
    local high = weather.show(day.high, "temperature", units())
    local right = x + w - 14

    g:text(column_x + 34 - gfx.measure(low), centre_y - gfx.height() // 2, low, theme.text_dim)
    g:text(right - gfx.measure(high, "label"), centre_y - gfx.height("label") // 2, high,
           theme.text, nil, "label")

    local bar_x = column_x + 34 + 6
    local bar_width = right - 34 - 6 - (column_x + 34 + 6)

    g:fill_round(bar_x, centre_y - 2, bar_width, 5, ui.quiet_ground(), 3)

    local from = bar_x + math.floor((day.low - lowest) / span * bar_width)
    local to = bar_x + math.floor((day.high - lowest) / span * bar_width)

    draw_gradient_bar(g, from, centre_y - 2, math.max(5, to - from),
                      { cold_colour(), hot_colour() })

    -- Today's bar marks the temperature now.
    if day == today and forecast.now.temp then
      local now_temperature = math.max(lowest, math.min(highest, forecast.now.temp))
      local marker_x = bar_x + math.floor((now_temperature - lowest) / span * bar_width)

      draw_marker(g, marker_x, centre_y)
    end
  end
end

local function days_card_height(forecast)
  return card_title_height() + 4 + #forecast.days * DAY_ROW_HEIGHT + 6
end

-- Which way the pressure goes over the next three hours.
local function pressure_trend(forecast, now)
  local hours = weather.ahead(forecast, now)
  local pressure_now = hours[1] and hours[1].pressure
  local pressure_later = hours[4] and hours[4].pressure

  if not pressure_now or not pressure_later then
    return ""
  end

  local change = pressure_later - pressure_now

  if change <= -1 then
    return "Falling"
  elseif change >= 1 then
    return "Rising"
  end

  return "Steady"
end

-- Today's hours, by the place's date, and today's row of the ten days.
local function today_hours(forecast, now)
  local today = weather.today(forecast, now)
  local hours = {}

  for _, hour in ipairs(forecast.hours) do
    if today and hour.time >= today.time and hour.time < today.time + 86400 then
      hours[#hours + 1] = hour
    end
  end

  return hours, today
end

-- "13 h 48 min".
local function length_words(seconds)
  seconds = math.max(0, seconds or 0)

  return ("%d h %d min"):format(seconds // 3600, (seconds % 3600) // 60)
end

-- The wind's arrow: Lucide's navigation-2 shape, filled in the accent
-- colour, turned to point where the wind goes. `from` is in degrees.
local function draw_wind_arrow(g, centre_x, centre_y, from)
  local angle = math.rad((from or 0) + 180)
  local shape = { { 0, -10 }, { 7, 9 }, { 0, 5 }, { -7, 9 } }
  local points = {}

  -- Each corner of the shape turned by `angle` around the centre.
  for _, corner in ipairs(shape) do
    local dx, dy = corner[1], corner[2]

    points[#points + 1] = centre_x + dx * math.cos(angle) - dy * math.sin(angle)
    points[#points + 1] = centre_y + dx * math.sin(angle) + dy * math.cos(angle)
  end

  g:polygon(points, theme.accent)
end

-- The UV bar's colours, from low (green) to extreme (purple).
local UV_COLOURS = { 0xff3aa757, 0xffe6c229, 0xffe8862f, 0xffd6453d, 0xff8e44ad }

-- The detail cards, as data: each { title, icon, number, unit, line }, and
-- what a card needs to draw something more: `arrow` (the wind's direction),
-- `uv` (the index, for its bar) or `sun` (today's row, for the arc).
local function detail_cards(forecast, now)
  local chosen_units = units()
  local cards = {}
  local hours = weather.ahead(forecast, now)
  local this_hour = hours[1] or {}

  -- Wind: its speed, where it comes from, and its gusts.
  local _, wind_number, wind_unit = weather.show(forecast.now.wind, "wind", chosen_units)
  local gusts = select(2, weather.show(forecast.now.gusts, "wind", chosen_units))
  local wind_from = weather.compass(forecast.now.wind_from)
  local wind_line = ""

  if wind_from then
    wind_line = "From the " .. wind_from
  end

  if forecast.now.gusts then
    wind_line = wind_line .. ", gusts to " .. gusts
  end

  cards[#cards + 1] = {
    title = "Wind",
    icon = "wind",
    number = wind_number,
    unit = wind_unit,
    arrow = forecast.now.wind_from,
    line = wind_line,
  }

  -- Humidity, and the dew point.
  local humidity = "-"
  local dew_line = ""

  if forecast.now.humidity then
    humidity = ("%d%%"):format(forecast.now.humidity)
  end

  if this_hour.dew then
    dew_line = "Dew point " .. weather.show(this_hour.dew, "temperature", chosen_units)
  end

  cards[#cards + 1] = { title = "Humidity", icon = "droplet", number = humidity, line = dew_line }

  -- Pressure, and which way it goes.
  local _, pressure_number, pressure_unit = weather.show(forecast.now.pressure, "pressure",
                                                         chosen_units)

  cards[#cards + 1] = {
    title = "Pressure",
    icon = "gauge",
    number = pressure_number,
    unit = pressure_unit,
    line = pressure_trend(forecast, now),
  }

  -- The UV index now, and its bar.
  local uv = this_hour.uv or 0

  cards[#cards + 1] = {
    title = "UV index",
    icon = "sun",
    number = ("%d"):format(math.floor(uv + 0.5)),
    unit = weather.uv_word(uv),
    uv = uv,
  }

  -- Sunrise and sunset, and the length of the day.
  local today = weather.today(forecast, now)

  if today and today.sunrise and today.sunset then
    local sunrise = weather.hm(today.sunrise, forecast)
    local sunset = weather.hm(today.sunset, forecast)
    local day_length = length_words(today.sunset - today.sunrise)

    cards[#cards + 1] = {
      title = "Sunrise and sunset",
      icon = "sunrise",
      sun = today,
      line = ("%s and %s \u{b7} %s"):format(sunrise, sunset, day_length),
    }
  end

  -- Rain today, and the hour when most of it falls.
  local hours_today, today_row = today_hours(forecast, now)
  local wettest

  for _, hour in ipairs(hours_today) do
    if (hour.rain or 0) > 0 and (not wettest or hour.rain > wettest.rain) then
      wettest = hour
    end
  end

  local rain_today = today_row and today_row.rain or 0
  local _, rain_number, rain_unit = weather.show(rain_today, "rain", chosen_units)
  local rain_line = "None expected"

  if wettest then
    rain_line = "Most of it from " .. weather.hm(wettest.time, forecast)
  end

  cards[#cards + 1] = {
    title = "Rain",
    icon = "umbrella",
    number = rain_number,
    unit = rain_unit .. " today",
    line = rain_line,
  }

  -- Visibility, in words as well (metres: 10 km and more is clear).
  local _, visibility_number, visibility_unit = weather.show(this_hour.visibility, "visibility",
                                                             chosen_units)
  local visibility = this_hour.visibility or 0
  local visibility_words

  if visibility >= 10000 then
    visibility_words = "Clear"
  elseif visibility >= 1000 then
    visibility_words = "Hazy"
  else
    visibility_words = "Fog"
  end

  cards[#cards + 1] = {
    title = "Visibility",
    icon = "eye",
    number = visibility_number,
    unit = visibility_unit,
    line = visibility_words,
  }

  return cards
end

-- A point on the day's arc: `fraction` 0 is sunrise on the left, 1 is
-- sunset on the right, and the arc's top is noon.
local function arc_point(left, top, arc_width, arc_height, fraction)
  local x = left + 8 + fraction * (arc_width - 16)
  local y = top + arc_height - 2 - math.sin(fraction * math.pi) * (arc_height - 6)

  return x, y
end

-- The Sunrise and sunset card's picture: the day's arc dashed, the part of
-- the day already gone drawn solid up to the sun, and the times under it.
local function draw_sun_arc(g, x, y, w, detail, now)
  local arc_width, arc_height = math.min(190, w - 28), 34
  local sun = detail.sun
  local elapsed = (now or sun.sunrise) - sun.sunrise
  local day_fraction = math.max(0, math.min(1, elapsed / math.max(1, sun.sunset - sun.sunrise)))
  local whole_arc, arc_gone = {}, {}

  for step = 0, 24 do
    local fraction = step / 24
    local point_x, point_y = arc_point(x, y, arc_width, arc_height, fraction)

    -- One assignment each: `t[#t + 1], t[#t + 1] = x, y` would work out
    -- both indices before storing either, and put x and y in one slot.
    whole_arc[#whole_arc + 1] = point_x
    whole_arc[#whole_arc + 1] = point_y

    if fraction <= day_fraction then
      arc_gone[#arc_gone + 1] = point_x
      arc_gone[#arc_gone + 1] = point_y
    end
  end

  -- The horizon.
  g:fill(x, y + arc_height - 2, arc_width, 1, theme.line_soft)

  -- Dashes: every other segment of the whole arc.
  for index = 1, #whole_arc - 2, 4 do
    local segment = { whole_arc[index], whole_arc[index + 1], whole_arc[index + 2],
                      whole_arc[index + 3] }

    g:polyline(segment, 2, theme.line)
  end

  if #arc_gone >= 4 then
    g:polyline(arc_gone, 2.5, warm_colour())
  end

  -- The sun, while it is up.
  if day_fraction > 0 and day_fraction < 1 then
    local sun_x, sun_y = arc_point(x, y, arc_width, arc_height, day_fraction)

    g:fill_round(math.floor(sun_x) - 5, math.floor(sun_y) - 5, 10, 10, warm_colour(), 5)
  end

  local words = ui.fitted(detail.line, w - 28, small_face())

  g:text(x, y + arc_height + 4, words, theme.text_dim, nil, small_face())
end

-- One detail card: its title, then its number and a line under - or, for
-- the sun, the day's arc; for the UV index, a coloured bar.
local function draw_detail(g, x, y, w, h, detail, now)
  draw_card(g, x, y, w, h)
  draw_card_title(g, x, y, detail.title, detail.icon)

  local value_y = y + card_title_height() + 6
  local value_x = x + 14

  if detail.sun then
    draw_sun_arc(g, value_x, value_y, w, detail, now)
    return
  end

  local number_x = value_x

  if detail.arrow then
    draw_wind_arrow(g, value_x + 11, value_y + gfx.height(display_face()) // 2, detail.arrow)
    number_x = value_x + 22 + 8
  end

  draw_number_and_unit(g, number_x, value_y, detail.number or "-", detail.unit)

  local line_y = value_y + gfx.height(display_face()) + 2

  if detail.uv then
    local bar_width = w - 28
    local marker_x = value_x + math.floor(math.min(1, detail.uv / 11) * (bar_width - 1))

    draw_gradient_bar(g, value_x, line_y + 6, bar_width, UV_COLOURS)
    draw_marker(g, marker_x, line_y + 8)
  elseif detail.line and detail.line ~= "" then
    local words = ui.fitted(detail.line, w - 28, small_face())

    g:text(value_x, line_y, words, theme.text_dim, nil, small_face())
  end
end

local function detail_card_height()
  local needed = card_title_height() + 6 + gfx.height(display_face()) + 2
                 + gfx.height(small_face()) + 12

  return math.max(DETAIL_MIN_HEIGHT, needed)
end

-- The widths from which the page puts cards side by side; below them it
-- stacks them (pixels): Now over the 48 hours when the hours would have
-- fewer than six columns beside it, and the ten days over the details when
-- either half would be under 360.
local HOURS_BESIDE_NOW_FROM = NOW_CARD_WIDTH + CARD_GAP + 6 * HOUR_COLUMN_WIDTH + 12
local DAYS_BESIDE_DETAILS_FROM = 2 * 360 + CARD_GAP

-- Where every card goes on a page `page_width` wide: a rectangle for now,
-- hours and days, one per detail card, and where the cards end. The page
-- scrolls when that is taller than the window.
local function plan_page(page_width, forecast)
  local x = PAGE_MARGIN_SIDE
  local width = page_width - 2 * PAGE_MARGIN_SIDE
  local y = PAGE_MARGIN_TOP
  local plan = {}

  -- The first row: Now and the 48 hours, side by side or stacked.
  if width >= HOURS_BESIDE_NOW_FROM then
    local row_height = math.max(now_card_height(), hours_card_height())

    plan.now = { x = x, y = y, w = NOW_CARD_WIDTH, h = row_height }
    plan.hours = {
      x = x + NOW_CARD_WIDTH + CARD_GAP,
      y = y,
      w = width - NOW_CARD_WIDTH - CARD_GAP,
      h = row_height,
    }
    y = y + row_height + CARD_GAP
  else
    plan.now = { x = x, y = y, w = width, h = now_card_height() }
    y = y + plan.now.h + CARD_GAP
    plan.hours = { x = x, y = y, w = width, h = hours_card_height() }
    y = y + plan.hours.h + CARD_GAP
  end

  -- The second row: the ten days, and the details beside or under them.
  local cards = detail_cards(forecast, seconds_now())
  local detail_height = detail_card_height()
  local days_width
  local details_x, details_width, details_y

  if width >= DAYS_BESIDE_DETAILS_FROM then
    days_width = (width - CARD_GAP) // 2
    details_x = x + days_width + CARD_GAP
    details_width = width - days_width - CARD_GAP
    details_y = y
  else
    days_width = width
    details_x = x
    details_width = width
    details_y = y + days_card_height(forecast) + CARD_GAP
  end

  local per_row = details_width >= THREE_DETAILS_FROM and 3 or 2
  local detail_width = (details_width - (per_row - 1) * DETAIL_GAP) // per_row

  plan.days = { x = x, y = y, w = days_width, h = days_card_height(forecast) }
  plan.details = {}

  for index, card in ipairs(cards) do
    local column = (index - 1) % per_row
    local row = (index - 1) // per_row

    plan.details[index] = {
      x = details_x + column * (detail_width + DETAIL_GAP),
      y = details_y + row * (detail_height + DETAIL_GAP),
      w = detail_width,
      h = detail_height,
      detail = card,
    }
  end

  local rows = (#cards + per_row - 1) // per_row
  local details_bottom = details_y + rows * detail_height + (rows - 1) * DETAIL_GAP

  plan.bottom = math.max(y + plan.days.h, details_bottom) + PAGE_MARGIN_TOP
  return plan
end

local empty_button_box = nil          -- the empty page's button, when shown
local last_page_report = nil
local find_place                      -- defined below

function page:draw(g)
  drawn_at = {}
  empty_button_box = nil

  local place = chosen_place()
  local forecast = place and forecasts[place.id]

  if not place then
    empty_button_box = ui.empty(g, 0, 0, self.w, self.h, "No places yet", "Find a Place\u{2026}")
    return
  end

  if not forecast then
    local place_state = place_states[place.id] or {}

    if place_state.failed then
      ui.empty(g, 0, 0, self.w, self.h, "Couldn't get the forecast for " .. place.name)
    else
      ui.waiting(g, 0, 0, self.w, self.h, "Getting the forecast for " .. place.name .. "\u{2026}")
    end

    return
  end

  local now = seconds_now()
  local plan = plan_page(self.w, forecast)

  page_scroll = math.max(0, math.min(page_scroll, plan.bottom - self.h))

  -- Where the cards end, said when it changes: under them is the page's
  -- ground, which a suite holds to having nothing drawn on it.
  local report = ("%d,%d,%d"):format(plan.bottom, self.w, self.h)

  if report ~= last_page_report then
    last_page_report = report
    print(("weather: cards end at %d, page %dx%d"):format(plan.bottom - PAGE_MARGIN_TOP, self.w,
                                                         self.h))
  end

  local saved = g:push(0, -page_scroll, self.w, self.h + page_scroll)

  -- Each card drawn inside a clip of its own size, from its own corner, so
  -- nothing a card draws - a line, a word too long - reaches past it.
  local function inside_card(box, draw)
    local held = g:push(box.x, box.y, box.w, box.h)

    draw(box.w, box.h)
    g:pop(held)
  end

  inside_card(plan.now, function(w, h)
    draw_now(g, 0, 0, w, h, forecast, now)
  end)

  inside_card(plan.hours, function(w, h)
    draw_hours(g, 0, 0, w, h, forecast, now)
  end)

  inside_card(plan.days, function(w, h)
    draw_days(g, 0, 0, w, h, forecast, now)
  end)

  for _, box in ipairs(plan.details) do
    inside_card(box, function(w, h)
      draw_detail(g, 0, 0, w, h, box.detail, now)
    end)
  end

  g:pop(saved)

  -- The hours card in the page's coordinates, for the mouse.
  if drawn_at.hours then
    drawn_at.hours.x = plan.hours.x
    drawn_at.hours.y = plan.hours.y - page_scroll
  end

  drawn_at.plan = plan
end

-- A drag along the 48 hours: where it started, and the first column then.
local hours_drag = nil

local function inside(box, x, y)
  return box and x >= box.x and x < box.x + box.w and y >= box.y and y < box.y + box.h
end

function page:mouse(action, x, y)
  if action == "press" then
    if inside(empty_button_box, x, y) then
      find_place()
      return true
    end

    if inside(drawn_at.hours, x, y) then
      hours_drag = { x = x, column = first_hour_column }
    end

    return true
  end

  if action == "move" and hours_drag then
    local column = hours_drag.column - (x - hours_drag.x) // HOUR_COLUMN_WIDTH

    if column ~= first_hour_column then
      first_hour_column = column
      win:paint()
    end

    return true
  end

  if action == "release" then
    hours_drag = nil
  end

  return true
end

-- Over the 48 hours the wheel moves along them; elsewhere, down the page.
function page:wheel(clicks, _, y)
  local hours_box = drawn_at.hours

  if hours_box and y and y >= hours_box.y and y < hours_box.y + hours_box.h then
    first_hour_column = math.max(0, first_hour_column - clicks * 2)
  else
    page_scroll = math.max(0, page_scroll - clicks * 40)
  end

  win:paint()
  return true
end

--------------------------------------------------------------------------
-- 8. The foot: the data's credit on the left, and on the right what the
-- window is doing, with Try Again when a fetch failed.
--------------------------------------------------------------------------

local foot = ui.view{
  x = SIDEBAR_WIDTH,
  y = window_height - FOOT_HEIGHT,
  w = window_width - SIDEBAR_WIDTH,
  h = FOOT_HEIGHT,
}

local try_again_box = nil

-- The foot's words on the right, and an action to press after them.
local function foot_status()
  if search_number then
    return "Searching\u{2026}"
  end

  if search_status then
    return search_status
  end

  local place = chosen_place()
  local place_state = place and place_states[place.id] or {}

  if place_state.fetching and place and forecasts[place.id] then
    return "Updating\u{2026}"
  end

  if place_state.failed then
    return "Couldn't reach Open-Meteo", "Try Again"
  end

  return ""
end

function foot:draw(g)
  g:fill(0, 0, self.w, self.h, "sunken")
  g:fill(0, 0, self.w, 1, theme.line_soft)

  local text_y = (self.h - gfx.height(small_face())) // 2

  g:text(14, text_y, "Weather data by Open-Meteo.com", theme.text_dim, nil, small_face())

  local words, action = foot_status()
  local right = self.w - 14

  try_again_box = nil

  if action then
    local action_width = gfx.measure(action, small_face())
    local separator = " \u{b7} "

    g:text(right - action_width, text_y, action, theme.accent, nil, small_face())
    try_again_box = { x = right - action_width, w = action_width }
    right = right - action_width - gfx.measure(separator, small_face())
    g:text(right, text_y, separator, theme.text_dim, nil, small_face())
  end

  if words ~= "" then
    g:text(right - gfx.measure(words, small_face()), text_y, words, theme.text_dim, nil,
           small_face())
  end
end

function foot:mouse(action, x)
  local on_try_again = try_again_box and x >= try_again_box.x
                       and x < try_again_box.x + try_again_box.w

  if action == "press" and on_try_again then
    refresh()
  end

  return true
end

--------------------------------------------------------------------------
-- 9. Choosing a place, and where the views go as the window is resized
-- and the sidebar shown or hidden.
--------------------------------------------------------------------------

local function place_views()
  local left = sidebar_shown and SIDEBAR_WIDTH or 0

  sidebar_ground.hidden = not sidebar_shown
  sidebar.hidden = not sidebar_shown
  sidebar_ground.h = window_height
  sidebar.h = window_height - layout.head - 4
  header.x, header.w = left, window_width - left
  page.x, page.w, page.h = left, window_width - left, window_height - layout.head - FOOT_HEIGHT
  foot.x, foot.y, foot.w = left, window_height - FOOT_HEIGHT, window_width - left
end

function win:on_resize(w, h)
  window_width, window_height = w, h
  place_views()
end

function toggle_sidebar()
  sidebar_shown = not sidebar_shown
  place_views()
  print("weather: sidebar " .. (sidebar_shown and "shown" or "hidden"))
  win:paint()
end

-- What the page shows, in one line for the log a suite reads.
function say_shown()
  local place, is_found = chosen_place()
  local forecast = place and forecasts[place.id]

  if not place then
    print("weather: showing nothing, no places yet")
    return
  end

  if not forecast then
    print(("weather: showing %s, no forecast yet"):format(place.name))
    return
  end

  local now = seconds_now()
  local sky = weather.condition(forecast.now.code, forecast.now.is_day)
  local today = weather.today(forecast, now)
  local strip = weather.strip(forecast, now)
  local sun_times = {}

  for _, column in ipairs(strip) do
    if column.kind ~= "hour" then
      sun_times[#sun_times + 1] = column.kind .. " " .. weather.hm(column.time, forecast)
    end
  end

  local chosen_units = units()

  print(("weather: showing %s%s, %s, %s, high %s, low %s, %d columns (%s), %d days, sub %q"):format(
    place.name,
    is_found and " (found)" or "",
    weather.show(forecast.now.temp, "temperature", chosen_units),
    sky,
    weather.show(today and today.high, "temperature", chosen_units),
    weather.show(today and today.low, "temperature", chosen_units),
    #strip,
    table.concat(sun_times, ", "),
    #forecast.days,
    tostring(header.sub)))
end

-- A place shown. A kept place becomes the one shown next time the window
-- opens; its forecast is read from disk, or fetched if it is stale.
function choose(id)
  if id == chosen_id then
    return
  end

  chosen_id = id
  first_hour_column, page_scroll = 0, 0
  sidebar.selected = id
  update_header()
  say_shown()

  local place, is_found = chosen_place()

  if place and not is_found and settings.shown ~= place.id then
    settings.shown = place.id
    weather.set("shown", place.id)
  end

  if place and not forecasts[place.id] then
    if is_found then
      fetch(place, false)
    else
      read_kept(place)
    end
  elseif place and not is_found then
    local forecast = forecasts[place.id]

    if forecast and (seconds_now() or 0) - forecast.fetched > weather.FRESH then
      fetch(place)
    end
  end

  win:paint()
end

--------------------------------------------------------------------------
-- 10. Finding a place: Return in the search asks the tiles server's place
-- finder, and its answer is listed under Found. Only Return searches; the
-- finder is never asked while you type.
--------------------------------------------------------------------------

local function search_for(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")

  if text == "" then
    return
  end

  -- The tiles server answers with a number at once, and the answer itself
  -- later; the window's clock asks after it (section 12).
  local number, why = tiles.find(text)

  if not number then
    search_status = "The search could not be asked"
    print("weather: the search could not be asked: " .. tostring(why))
    win:paint()
    return
  end

  search_number, search_status = number, nil
  print(("weather: searching for %q"):format(text))
  refresh_sidebar()
  win:paint()
end

-- The search cleared: Found goes, and a found place shown gives way to the
-- first kept one.
local function put_found_away()
  if not found_places and not search_status then
    return
  end

  local was_found = select(2, chosen_place())

  found_places, search_status, search_number = nil, nil, nil

  if was_found then
    chosen_id = places[1] and places[1].id or nil
  end

  refresh_sidebar()
  update_header()
  say_shown()
  win:paint()
end

-- The finder's answer, once the server says it came.
local function took_found(number, status)
  local list, why = tiles.places(number, status)

  search_number = nil

  if not list then
    found_places, search_status = nil, "The search could not be answered"
    print("weather: the search: " .. tostring(why))
    refresh_sidebar()
    win:paint()
    return
  end

  -- One row a place: the library leaves out a second answer for the same
  -- place (`weather.found`).
  local places_found = weather.found(list, 6)

  if #places_found == 0 then
    found_places, search_status = nil, "No places called that"
    print("weather: found nothing")
  else
    found_places = places_found

    local noun = #places_found == 1 and "place" or "places"

    search_status = ("%d %s called that"):format(#places_found, noun)

    local names = {}

    for _, place in ipairs(places_found) do
      names[#names + 1] = place.name .. " (" .. where_words(place) .. ")"
    end

    print(("weather: found %d: %s"):format(#places_found, table.concat(names, "; ")))

    if not sidebar_shown then
      toggle_sidebar()
    end

    for _, place in ipairs(places_found) do
      if not forecasts[place.id] then
        fetch(place, false)
      end
    end

    chosen_id = places_found[1].id
    first_hour_column, page_scroll = 0, 0

    -- The keys go to the list, so the next Return keeps the place shown:
    -- the search's Return found it, the list's keeps it.
    win:focus_on(sidebar)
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

search_field.on_enter = function(_, text)
  search_for(text)
end

search_field.on_change = function(_, text)
  if tostring(text or "") == "" then
    put_found_away()
  end
end

function find_place()
  win:focus_on(search_field)
  win:paint()
end

-- A found place kept: added at the end of Places, written to the settings
-- as the place shown, and its forecast fetched and kept on disk.
function keep_found(id)
  local place, is_found = place_of(id or chosen_id)

  if not place or not is_found then
    return
  end

  local list, why = weather.add(place)

  if not list then
    win:notice("Not kept: " .. tostring(why))
    return
  end

  weather.set("shown", place.id)
  settings = weather.settings()
  places = settings.places
  chosen_id = place.id

  -- It is no longer a found place.
  local still_found = {}

  for _, other in ipairs(found_places or {}) do
    if other.id ~= place.id then
      still_found[#still_found + 1] = other
    end
  end

  if #still_found > 0 then
    found_places = still_found
  else
    found_places = nil
    search_status = nil
  end

  print(("weather: added %s, %d places"):format(place.name, #places))
  fetch(place)
  refresh_sidebar()
  update_header()
  say_shown()
  win:paint()
end

--------------------------------------------------------------------------
-- 11. The commands.
--------------------------------------------------------------------------

-- Every kept place fetched again, and the found place shown, if one is.
function refresh()
  local place, is_found = chosen_place()

  if place and is_found then
    fetch(place, false)
  end

  fetch_all()
  win:paint()
end

local sheet = nil                     -- the sheet shown, if any
local sheet_default = nil             -- what Return does on it

local function close_sheet()
  if sheet then
    sheet:close()
  end

  sheet, sheet_default = nil, nil
end

-- Remove the place shown, after a sheet asks.
local function remove_chosen()
  local place, is_found = chosen_place()

  if not place or is_found then
    return
  end

  close_sheet()

  local SHEET_WIDTH = 420

  sheet = ui.sheet{
    title = "Remove " .. place.name .. "?",
    sub = "Its forecast kept on this machine goes too.",
    w = SHEET_WIDTH,
  }

  local function remove_it()
    close_sheet()

    local list = weather.remove(place.id)

    if not list then
      win:notice("Not removed")
      return
    end

    settings = weather.settings()
    places = settings.places
    forecasts[place.id], place_states[place.id] = nil, nil
    chosen_id = places[1] and places[1].id or nil
    print(("weather: removed %s, %d places"):format(place.name, #places))
    refresh_sidebar()
    update_header()
    say_shown()
    win:paint()
  end

  sheet:top(70)
  sheet:foot{
    { "Remove", remove_it, true, stop = true },
    { "Cancel", function() close_sheet() end },
  }
  sheet_default = remove_it
  win:add(sheet)
  print("weather: asked to remove " .. place.name)
end

-- A sheet saying where the forecast comes from and what is sent there.
local function about_data()
  close_sheet()

  local SHEET_WIDTH = 480
  local text = "The forecast is Open-Meteo's (open-meteo.com), its data under CC BY 4.0. "
               .. "Every 30 minutes each place's latitude and longitude, rounded to two "
               .. "decimals, is sent to it, with the name of this system. No account, no key, "
               .. "and nothing about which place is home. A search sends the words typed, "
               .. "when Return is pressed."
  local lines = ui.wrapped(text, SHEET_WIDTH - 40, "ui", 8)

  sheet = ui.sheet{ title = "About the Data", w = SHEET_WIDTH }
  sheet:top(56)

  local y = 56

  for _, line in ipairs(lines) do
    sheet:put(ui.label{
      x = 20,
      y = y,
      w = SHEET_WIDTH - 40,
      text = line,
      color = "text_dim",
      role = "ui",
    })
    y = y + gfx.height() + 2
  end

  sheet:top(y + 8)
  sheet:foot{ { "Done", function() close_sheet() end, true } }
  sheet_default = close_sheet
  win:add(sheet)
end

-- Maps opened at the place shown.
local function show_in_maps()
  local place = chosen_place()

  if not place then
    return
  end

  fs.send("/Running/wm", {
    type = "launch",
    program = "maps",
    args = ("--at %.4f,%.4f"):format(place.lat, place.lon),
    wait = false,
  })
  print("weather: shown in Maps " .. place.name)
end

-- The place shown moved up (-1) or down (1) in Places.
local function move(by)
  local place, is_found = chosen_place()

  if not place or is_found then
    return
  end

  local list = weather.move(place.id, by)

  if list then
    places = list
    settings.places = list
    refresh_sidebar()
    win:paint()
  end
end

-- A unit chosen, written to the settings. Nothing is fetched again: the
-- forecasts are metric, and only how they are shown changes.
local function set_unit(key, id)
  local new_units = {}

  for kind, unit in pairs(settings.units) do
    new_units[kind] = unit
  end

  new_units[key] = id
  weather.set("units", new_units)
  settings.units = new_units
  print(("weather: units %s %s"):format(key, id))
  refresh_sidebar()
  say_shown()
  win:paint()
end

-- The Units submenu, a group per kind with a mark on the one chosen.
local function units_menu()
  local items = {}

  for _, group in ipairs(weather.UNITS) do
    items[#items + 1] = { heading = true, text = group.name }

    for _, choice in ipairs(group.choices) do
      items[#items + 1] = {
        text = choice.text,
        mark = settings.units[group.key] == choice.id,
        on_choose = function() set_unit(group.key, choice.id) end,
      }
    end
  end

  return items
end

-- The menu behind the three dots, built each time it opens so what is
-- disabled matches the place shown.
function menu_items()
  local place, is_found = chosen_place()
  local is_kept = place and not is_found
  local position = 0

  for index, kept in ipairs(places) do
    if place and kept.id == place.id then
      position = index
    end
  end

  return {
    { heading = true, text = "Place" },
    {
      text = "Find a Place",
      line = "search",
      hint = "Ctrl F",
      on_choose = function() find_place() end,
    },
    {
      text = "Refresh",
      line = "refresh",
      hint = "Ctrl R",
      disabled = (#places == 0 and not place) or nil,
      on_choose = function() refresh() end,
    },
    {
      text = "Show in Maps",
      line = "map",
      disabled = (not place) or nil,
      on_choose = show_in_maps,
    },
    {
      text = "Move Up",
      line = "moveup",
      hint = "Alt \u{2191}",
      disabled = not (is_kept and position > 1) or nil,
      on_choose = function() move(-1) end,
    },
    {
      text = "Move Down",
      line = "movedown",
      hint = "Alt \u{2193}",
      disabled = not (is_kept and position < #places) or nil,
      on_choose = function() move(1) end,
    },
    {
      text = "Remove\u{2026}",
      line = "trash",
      hint = "Delete",
      disabled = (not is_kept) or nil,
      on_choose = remove_chosen,
    },
    { heading = true, text = "View" },
    {
      text = "Sidebar",
      line = "sidebar",
      hint = "Ctrl B",
      mark = sidebar_shown,
      on_choose = function() toggle_sidebar() end,
    },
    { text = "Units", line = "ruler", submenu = units_menu() },
    { heading = true, text = "Weather" },
    { text = "About the Data\u{2026}", line = "info", on_choose = about_data },
    ui.shortcuts_foot(),
  }
end

-- The control keys arrive as their ASCII codes.
local CTRL_B = 2
local CTRL_F = 6
local CTRL_R = 18
local LINE_FEED = 10                  -- some keyboards send Return as this

local function is_return(key)
  return key == keys.ENTER or key == LINE_FEED
end

function win:on_key(key)
  -- With a sheet up, only Escape and Return mean anything.
  if sheet then
    if key == keys.ESCAPE then
      close_sheet()
      win:paint()
      return true
    end

    if is_return(key) and sheet_default then
      sheet_default()
      win:paint()
      return true
    end

    return false
  end

  if key == CTRL_F then
    find_place()
    return true
  end

  if key == CTRL_R then
    refresh()
    return true
  end

  if key == CTRL_B then
    toggle_sidebar()
    return true
  end

  if key == keys.DELETE then
    remove_chosen()
    return true
  end

  if key == keys.with(keys.UP, keys.ALT) then
    move(-1)
    return true
  end

  if key == keys.with(keys.DOWN, keys.ALT) then
    move(1)
    return true
  end

  -- Return on a found place, the list having the keys, keeps it.
  if is_return(key) and select(2, chosen_place()) then
    keep_found(chosen_id)
    return true
  end

  if key == keys.ESCAPE and found_places then
    search_field.text, search_field.caret = "", 1
    put_found_away()
    return true
  end

  return false
end

--------------------------------------------------------------------------
-- 12. The window's own clock, and start.
--
-- An invisible view whose `tick` the window calls often. It asks after the
-- search's answer five times a second, turns the spinners while anything
-- is coming, says the forecasts' ages again every 30 seconds, and fetches
-- every place again every `weather.EVERY` seconds. Times are measured on
-- the system counter: `counter_hz` counts make one second.
--------------------------------------------------------------------------

local clock_view = ui.view{ x = 0, y = 0, w = 0, h = 0 }

local last_search_poll = 0
local last_age_update = sys.ticks()
local last_fetch_all = sys.ticks()
local last_spinner_frame = 0

function clock_view:tick()
  local ticks = sys.ticks()

  if search_number and ticks - last_search_poll >= counter_hz // 5 then
    last_search_poll = ticks

    local done, status = tiles.poll()

    if done and done >= search_number then
      took_found(search_number, status)
    end
  end

  -- While anything is coming, painted eight times a second so its spinner
  -- turns.
  if ticks - last_spinner_frame >= counter_hz // 8 then
    last_spinner_frame = ticks

    local busy = search_number ~= nil

    for _, place_state in pairs(place_states) do
      if place_state.fetching or place_state.reading then
        busy = true
      end
    end

    if busy then
      win:paint()
    end
  end

  if ticks - last_age_update >= 30 * counter_hz then
    last_age_update = ticks
    update_header()
    win:paint()
  end

  if ticks - last_fetch_all >= weather.EVERY * counter_hz then
    last_fetch_all = ticks
    fetch_all()
  end
end

for _, view in ipairs({ sidebar_ground, sidebar, header, page, foot, clock_view }) do
  win:add(view)
end

-- Where the controls are, in the window, for a suite to press.
function say_controls()
  local function position(control, base_x)
    return ("%d,%d"):format(base_x + control.x, control.y)
  end

  print(("weather: controls sidebar %s; search %s; refresh %s; more %s"):format(
    position(sidebar_button, header.x), position(search_field, header.x),
    position(refresh_button, header.x), position(dots, header.x)))
end

place_views()
refresh_sidebar()
update_header()

local place_names = {}

for _, place in ipairs(places) do
  place_names[#place_names + 1] = place.name
end

local names_said = #place_names > 0 and table.concat(place_names, ", ") or "none"

print(("weather: %d places: %s"):format(#places, names_said))

for _, place in ipairs(places) do
  read_kept(place)
end

say_shown()

win:soon(function()
  header:measure()
  say_controls()
end)

win:focus_on(#places > 0 and sidebar or search_field)
win:run()
