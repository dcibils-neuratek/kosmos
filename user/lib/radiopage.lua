-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Internet radio as a page of a player (`docs/player.html`, 11 and 12): the
-- list of stations a person keeps, the sheet that adds one, and the station
-- playing. `radio.lua` plays; `stations.lua` holds the list's form.
--
--   local page = radiopage.open{ win =, x =, y =, w =, h =, follow =,
--                                on_play = function() end,      -- before a station begins
--                                sheet = function(handle) end,  -- a sheet opened, or nil
--                                on_list = function() end }     -- the list changed
--   page.view                 the list, a view of the window
--   page:now()                the station playing, or nil:
--                             { title, by, badge, seconds, playing, station }
--   page:toggle()  page:step(1)  page:stop()  page:volume(0.8)  page:add()
--   page:tick()               on the window's clock; true when something changed
--   page:spectrum(t)          as a stream's, for `ui.spectrum.feed`
--   page.cover(g, station, x, y, size)

local ui = use("/Kosmos/Libraries/ui.lua")
local audio = use("/Kosmos/Libraries/audio.lua")
local files = use("/Kosmos/Libraries/files.lua")
local radio = use("/Kosmos/Libraries/radio.lua")
local stations = use("/Kosmos/Libraries/stations.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local theme = ui.theme

local radiopage = { FILE = "/Home/Library/Stations" }

local HEAD_ROW, ROW, TILE = 30, 42, 30
local PROBE_S = 10              -- how long a new address has to answer
local COLOURS = { 0xffc8622d, 0xff3d4f9a, 0xff5b4b8a, 0xff3b5d3a, 0xff155a6d, 0xff8a3b52, 0xff6b5a2a, 0xff2f6f63 }

local function name_of(s)
  return s.name or s.address:match("^%a+://([^/:]+)") or s.address
end

-- What a station sends, as its row says it.
local function sends(state)
  return state.kbps and ("MP3 \u{00b7} %d kbps"):format(state.kbps) or "MP3"
end

-- A station's square: its first letters on a colour of its own.
function radiopage.cover(g, s, x, y, size)
  local name, sum = name_of(s), 0

  for i = 1, #s.address do sum = (sum * 31 + s.address:byte(i)) % 65521 end

  local a, b = name:match("^(%w)%w*%s+(%w)")
  local letters = (a and a .. b or name:match("%w%w?") or "?"):upper()
  local role = size > 40 and "title" or "ui"

  g:fill_round(x, y, size, size, COLOURS[sum % #COLOURS + 1], size // 6)
  g:text(x + (size - gfx.measure(letters, role)) // 2, y + (size - gfx.height(role)) // 2,
         letters, 0xffffffff, nil, role)
end

local page = { cover = radiopage.cover }
page.__index = page

function page:save()
  self.on_list()

  files.make_folder("/Home/Library")

  local ok, why = fs.write(radiopage.FILE, stations.pack(self.list))

  if not ok then print("radio: the stations were not kept: " .. tostring(why)) end
  return ok, why
end

--------------------------------------------------------------------------
-- Playing
--------------------------------------------------------------------------

function page:close_radio()
  if self.r then self.r:close() end
  self.r, self.state = nil, nil
end

-- A station begun, or begun again live.
function page:play(s)
  self.on_play()
  self:close_radio()
  self.station, self.since, self.why = s, nil, nil

  local r, why = radio.open(s.address, { name = name_of(s) })

  if not r then
    self.why = tostring(why)
  else
    self.r = r
    if self.gain then audio.set{ stream = r.out.id, gain = self.gain } end
  end

  print(("radio: playing %s"):format(name_of(s)))
  self.win.dirty = true
end

function page:stop()
  self:close_radio()
  self.station, self.since, self.why = nil, nil, nil
  self.win.dirty = true
end

-- Pause ends the connection, and playing joins the station again live.
function page:toggle()
  if self.r then
    self:close_radio()
    self.since = nil
    print("radio: paused")
    self.win.dirty = true
  elseif self.station then
    self:play(self.station)
  end
end

-- The station `by` places on in the list, round its ends.
function page:step(by)
  for i, s in ipairs(self.list) do
    if s == self.station then
      self:play(self.list[(i - 1 + by) % #self.list + 1])
      return
    end
  end
end

function page:volume(level)
  self.gain = math.floor(level * 256 + 0.5)
  if self.r then audio.set{ stream = self.r.out.id, gain = self.gain } end
end

function page:spectrum(t)
  return self.r and self.r.out:spectrum(t) or 0
end

function page:now()
  local s, state = self.station, self.state

  if not s then return nil end

  return { title = name_of(s), by = self.why or (state and state.title) or s.kind or "",
           badge = s.sends, playing = self.r ~= nil, station = s,
           seconds = self.since and (sys.ticks() - self.since) / self.hz or 0 }
end

function page:tick()
  local changed = self.probe and self:tick_probe() or false

  if not self.r then return changed end

  self.r:tick()

  local t = sys.ticks()

  if t - self.asked < self.hz // 4 then return changed end

  self.asked = t

  local before, state = self.state or {}, self.r:state()
  local s = self.station

  self.state, self.why = state, state.why
  if state.frames > 0 and not self.since then self.since = t end

  if state.title ~= before.title and state.title then
    print(("radio: %s plays %s"):format(name_of(s), state.title))
  end
  if state.why ~= before.why and state.why then
    print(("radio: %s: %s"):format(name_of(s), state.why))
  end

  -- What the station says of itself is kept with it.
  if state.status == 200 and state.type and (s.sends ~= sends(state) or not s.kind and state.kind) then
    s.sends, s.kind = sends(state), s.kind or state.kind
    self:save()
  end

  if state.step == "refused" then self:close_radio() end
  return true
end

--------------------------------------------------------------------------
-- The sheet that adds a station, or changes one
--------------------------------------------------------------------------

function page:tick_probe()
  local p = self.probe
  local address = (p.address.text or ""):match("^%s*(.-)%s*$")

  if address ~= p.seen then
    p.seen, p.typed, p.answer = address, sys.ticks(), nil
    if p.r then p.r:close() p.r = nil end
    p.say("")
    return true
  end

  if p.answer or address == "" then return false end

  if not p.r then
    -- Asked once the typing has stopped for a moment.
    if sys.ticks() - p.typed < self.hz * 6 // 10 then return false end

    if not address:lower():match("^https?://[^/%s]+") then
      p.answer = { why = "An address begins with http:// or https://" }
    else
      local why

      p.r, why = radio.open(address, { silent = true })
      p.began = sys.ticks()
      p.say("Listening\u{2026}")
      if not p.r then p.answer = { why = tostring(why) } end
    end
  else
    p.r:tick()

    local state = p.r:state()

    if state.status == 200 and state.type and state.got > 0 then
      p.answer = { address = address, sends = sends(state) }
      if p.name.text == "" and state.name then p.name.text = state.name end
      if p.kind.text == "" and state.kind then p.kind.text = state.kind end
      p.say(("Answering: MP3%s%s"):format(state.kbps and (", %d kbps"):format(state.kbps) or "",
                                         state.names and ", with song names" or ""), "good")
    elseif state.why or sys.ticks() - p.began > PROBE_S * self.hz then
      p.answer = { why = state.why or "The station did not answer" }
    end
  end

  if p.answer then
    if p.r then p.r:close() p.r = nil end
    if p.answer.why then p.say(p.answer.why, "bad") end
    print("radio: probe, " .. p.said)
  end

  return true
end

function page:add(old)
  local s = ui.sheet{ title = old and "Edit station" or "Add a station", w = 520 }
  local function field(text, name) return ui.field{ w = 390, text = text or "", name = name } end
  local p = { address = field(old and old.address, "Station address"),
              name = field(old and old.name, "Station name"), kind = field(old and old.kind, "Station kind"),
              typed = sys.ticks(), said = "" }
  local words = ui.label{ x = 18, y = 0, w = 340, h = gfx.height("ui"), text = "", role = "ui" }

  function p.say(text, colour)
    p.said, words.text, words.color = text, ui.fitted(text, 340, "ui"), colour or "text_dim"
    self.win.dirty = true
  end

  local function close()
    if p.r then p.r:close() end
    self.probe = nil
    self.sheet(nil)
    s:close()
    self.win:focus_on(self.view)
    self.win.dirty = true
  end

  local function keep()
    local a = p.answer
    local kept = old or {}

    -- A station already kept can be renamed while it is not answering.
    if old and old.address == p.seen and not (a and a.address) then a = old end
    if p.seen == "" or not p.seen then return p.say("Type the station's address", "bad") end
    if not a then return p.say("Wait for the station to answer") end
    if not a.address then return end

    local function typed(f) return f.text:match("%S") and f.text or nil end

    kept.address, kept.sends = a.address, a.sends
    kept.name, kept.kind = typed(p.name), typed(p.kind)

    if not old then
      self.list[#self.list + 1] = kept
      self.selected = #self.list
    end

    self:save()
    print(("radio: kept %s, %d stations"):format(name_of(kept), #self.list))
    close()
  end

  p.address.on_enter, p.name.on_enter, p.kind.on_enter = keep, keep, keep
  s:row("Address", p.address)
  s:row("Name", p.name)
  s:row("Kind", p.kind)
  s:put(words)
  s:foot{ { old and "Save" or "Add", keep, true }, { "Cancel", close } }
  words.y = s.panel.h - 28 - gfx.height("ui") // 2

  self.probe = p
  self.sheet{ view = s, close = close }
  self.win:add(s)
  p.address.caret = #p.address.text + 1
  self.win:focus_on(p.address)
  self.win.dirty = true
end

--------------------------------------------------------------------------
-- The list
--------------------------------------------------------------------------

function page:remove(s)
  for i, x in ipairs(self.list) do
    if x == s then
      table.remove(self.list, i)
      self.selected = math.max(1, math.min(self.selected, #self.list))
      if self.station == s then self:stop() end
      self:save()
      print(("radio: removed %s, %d stations"):format(name_of(s), #self.list))
      break
    end
  end
  self.win.dirty = true
end

local function make_view(self, spec)
  local v = ui.view{ x = spec.x, y = spec.y, w = spec.w, h = spec.h, follow = spec.follow, hidden = true }
  local top, last = 0, { at = 0 }

  v.focusable = true

  function v:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    if #self.page.list == 0 then
      g:text(22, 22, "No stations yet. Add one by its address.", theme.text_dim, nil, "text")
      return
    end

    local p, w, th = self.page, self.w, gfx.height("ui")
    local names = { { 56, "Station" }, { 56 + (w - 56) * 30 // 100, "Kind" },
                    { 56 + (w - 56) * 48 // 100, "Playing now" }, { 56 + (w - 56) * 80 // 100, "Sends" } }
    local function cell(i, y, text, colour)
      local room = (names[i + 1] and names[i + 1][1] or w) - names[i][1] - 12

      g:text(names[i][1], y, ui.fitted(text or "", room, "ui"), colour, nil, "ui")
    end
    local saved = g:push(0, HEAD_ROW, w, self.h - HEAD_ROW)

    for i, s in ipairs(p.list) do
      local y = (i - 1) * ROW - top
      local on, playing = i == p.selected, s == p.station
      local ink, dim = on and theme.text_on or theme.text, on and theme.text_on or theme.text_dim
      local ty = y + (ROW - th) // 2

      if on then g:fill(0, y, w, ROW, theme.accent)
      elseif playing then g:fill(0, y, w, ROW, theme.mix(theme.window, theme.accent, 60))
      elseif i % 2 == 0 then g:fill(0, y, w, ROW, theme.mix(theme.window, theme.text, 5)) end

      radiopage.cover(g, s, 14, y + (ROW - TILE) // 2, TILE)
      cell(1, ty, playing and ui.fitted(name_of(s), names[2][1] - names[1][1] - 34, "ui") or name_of(s), ink)
      if playing and p.r then
        local bx = names[1][1] + gfx.measure(ui.fitted(name_of(s), names[2][1] - names[1][1] - 34, "ui"), "ui") + 8
        local by = y + ROW // 2 + 5

        for n, tall in ipairs({ 6, 11, 8 }) do g:fill(bx + (n - 1) * 5, by - tall, 3, tall, ink) end
      end
      cell(2, ty, s.kind, dim)
      if playing then
        cell(3, ty, p.why or (p.state and p.state.title) or (p.r and "Live" or "Paused"),
             p.why and not on and theme.bad or dim)
      end
      cell(4, ty, s.sends, dim)
    end

    g:pop(saved)
    for i, c in ipairs(names) do cell(i, (HEAD_ROW - th) // 2, c[2], theme.text_dim) end
    g:fill(0, HEAD_ROW - 1, w, 1, theme.line_soft)
  end

  local function at(y)
    return y >= HEAD_ROW and self.list[(y - HEAD_ROW + top) // ROW + 1] and (y - HEAD_ROW + top) // ROW + 1
  end

  local function show(i)
    self.selected = i
    top = math.max(i * ROW - (v.h - HEAD_ROW), math.min(top, (i - 1) * ROW))
    self.win.dirty = true
  end

  function v:wheel(n)
    local most = math.max(0, #self.page.list * ROW - (self.h - HEAD_ROW))

    top = math.max(0, math.min(most, top - n * ui.WHEEL_ROWS * ROW))
    self.page.win.dirty = true
    return true
  end

  function v:mouse(action, _, y)
    local i = action == "press" and at(y)

    if i then
      local t = sys.ticks()

      self.page.win:focus_on(self)
      show(i)
      if last.row == i and t - last.at <= ui.double_click_ticks() then self.page:play(self.page.list[i]) end
      last.row, last.at = i, t
    end
    return true
  end

  function v:on_context(x, y)
    local p, i = self.page, at(y)
    local s = i and p.list[i]

    if not s then return false end

    show(i)
    p.win:open_menu(p.win.origin_x + self.x + x, p.win.origin_y + self.y + y, {
      { text = "Play", on_choose = function() p:play(s) end },
      { separator = true },
      { text = "Edit\u{2026}", on_choose = function() p:add(s) end },
      { text = "Copy Address", on_choose = function() wmproto.copy(s.address) end },
      { separator = true },
      { text = "Remove", on_choose = function() p:remove(s) end },
    })
    return true
  end

  function v:key(c)
    local k, p = ui.keyparts(c), self.page

    if k == ui.UP and p.selected > 1 then show(p.selected - 1)
    elseif k == ui.DOWN and p.selected < #p.list then show(p.selected + 1)
    elseif (c == 13 or c == 10) and p.list[p.selected] then p:play(p.list[p.selected])
    else return false end

    return true
  end

  return v
end

function radiopage.open(spec)
  local self = setmetatable({
    win = spec.win, on_play = spec.on_play, on_list = spec.on_list, sheet = spec.sheet, selected = 1, asked = 0,
    list = stations.unpack(fs.getattr(radiopage.FILE) and fs.read(radiopage.FILE) or nil),
    hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000,
  }, page)

  self.view = make_view(self, spec)
  self.view.page = self
  return self
end

return radiopage
