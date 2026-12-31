-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Bluetooth: turn it on, see what is near, add a keyboard or a mouse, and
-- look after the ones that are yours.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon bluetooth
-- kosmos: name Bluetooth
-- kosmos: section System
-- kosmos: about Keyboards and mice over Bluetooth, found and added
-- kosmos: needs bluetooth
-- kosmos: folders none
--
-- `bluetooth.md` B7, drawn first in `docs/bluetooth.html` and agreed on 20
-- October (Diego: "Mockup is perfect"). One window:
--
--   - Bluetooth on or off, the switch in the header;
--   - the adapter, a line under it: its maker, its version, its address;
--   - My devices: each paired keyboard and mouse, Connected or not, and
--     its menu - Disconnect, and Forget;
--   - Nearby: while the window is open and Bluetooth is on, what is near,
--     nearest first, each keyboard or mouse with Add;
--   - adding a keyboard shows the six digits to type on it, filling in as
--     they are typed.
--
-- **Everything goes through `bluetooth.lua`**, the one door the `bt`
-- program uses too, and the window asks on its own clock - four times a
-- second while it looks or pairs, once otherwise - and never waits on the
-- radio. A click paints its answer at once from what the window already
-- knows; the next reply corrects it if the stack disagrees.
--
-- Battery levels are drawn where a device reports one, and none does yet:
-- Classic keyboards do not say, and Low Energy (B6) is to come.

local ui = use("/Kosmos/Libraries/ui.lua")
local bt = use("/Kosmos/Libraries/bluetooth.lua")

local L = ui.layout
local W = 480
local ROW = 48
local MINE_ROWS, NEAR_ROWS = 4, 5
local SIDE = L.page_side

local ADAPTER_Y = L.head + 10
local MINE_Y = ADAPTER_Y + 34
local MINE_H = ROW * MINE_ROWS
local NEAR_Y = MINE_Y + L.group + MINE_H + 14
local NEAR_H = ROW * NEAR_ROWS
local FOOT_Y = NEAR_Y + L.group + NEAR_H + 10
local H = FOOT_Y + gfx.height() + L.page_foot

local win, err = ui.window{ title = "Bluetooth", w = W, h = H, x = 220, y = 80,
                            header = true }

if not win then
  print("bluetooth: " .. tostring(err))
  return
end

local cpu = fs.read("/Devices/cpu")
local HZ = cpu and cpu.counter_hz or 62500000

-- What the window knows: the last state and list, and what it is doing.
local state, why = bt.state()
local devices = {}
local adding                -- the address being added, while the sheet is up
local sheet                 -- the passkey sheet, or the Forget question
local lease_at = 0          -- the counter when the scan was last renewed
local start_adding, ask_forget   -- a row's Add, a menu's Forget: below

local KIND_ICON = { keyboard = "keyboard", mouse = "mouse",
                    ["keyboard and mouse"] = "keyboard", ["input device"] = "keyboard" }

local function addable(d)
  return d.transport == "classic" and KIND_ICON[d.kind] ~= nil
end

local function mine()
  local out = {}

  for _, d in ipairs(devices) do
    if d.paired then out[#out + 1] = d end
  end

  return out
end

local function nearby()
  local out = {}

  for _, d in ipairs(devices) do
    if not d.paired and d.heard_ms then out[#out + 1] = d end
  end

  return out
end

local function name_of(d)
  return d.name ~= "" and d.name or d.address
end

--
-- Asked again: the state, and the list when there is an adapter. Scanning
-- is a lease, renewed every few seconds while the window is open and
-- Bluetooth is on, so a window that closes leaves no radio busy.
--
local function refresh()
  state, why = bt.state()

  if state and state.present then
    devices = bt.devices()

    if state.on and (sys.ticks() - lease_at) > HZ * 3 then
      lease_at = sys.ticks()
      bt.scan(6000)
    end
  else
    devices = {}
  end
end

--------------------------------------------------------------- the header

local switch = ui.switch{ on = state and state.on or false }
local onoff = ui.label{ text = (state and state.on) and "On" or "Off",
                        color = "text_dim", role = "ui", w = 30 }

-- A device let go: painted now, told after. The row's menu and the dots'.
local function disconnect(d)
  d.connected = false
  win:paint()
  local s, bad = bt.disconnect(d.address)
  print(("bluetooth: disconnected %s%s"):format(d.address,
        s and "" or (" - " .. tostring(bad))))
end

--
-- **The three dots** (`docs/dots.html`): the switch as words, then one
-- Disconnect for each device connected and one Forget for each known.
--
local dots = ui.dots(function()
  local on = switch.on
  local items = {
    { heading = true, text = "Bluetooth" },
    { text = on and "Turn Bluetooth Off" or "Turn Bluetooth On",
      disabled = not (state and state.present) or nil, on_choose = function()
        switch.on = not on
        switch.on_change(switch, not on)
      end },
  }
  local list = mine()

  if #list > 0 then
    items[#items + 1] = { heading = true, text = "Devices" }

    for _, d in ipairs(list) do
      if d.connected and on then
        items[#items + 1] = { text = "Disconnect " .. name_of(d),
                              on_choose = function() disconnect(d) end }
      end
    end

    for _, d in ipairs(list) do
      items[#items + 1] = { text = "Forget " .. name_of(d) .. "\u{2026}",
                            on_choose = function() ask_forget(d) end }
    end
  end

  items[#items + 1] = ui.shortcuts_foot()
  return items
end)

local header = ui.header{ x = 0, y = 0, w = W, title = "Bluetooth",
                          right = { onoff, switch, dots }, title_bar = true }

-- Painted at the click from what the switch now says, and told after.
switch.on_change = function(_, on)
  onoff.text = on and "On" or "Off"
  if state then state.on = on end
  win:paint()

  local s, bad = bt.power(on)

  if s then state = s end
  print(("bluetooth: turned %s%s"):format(on and "on" or "off",
                                          s and "" or (" - " .. tostring(bad))))
  lease_at = 0
  refresh()
  win:paint()
end

------------------------------------------------------------- the adapter

local adapter = ui.view{
  x = SIDE, y = ADAPTER_Y, w = W - 2 * SIDE, h = 26,

  draw = function(self, g)
    local y = (self.h - gfx.height()) // 2

    if not state or not state.present then
      g:text(0, y, "No Bluetooth adapter. Plug one into a USB port.", "text_dim")
      return
    end

    local left = ("%s  \u{00b7}  Bluetooth %s"):format(state.maker, state.version)

    g:text(0, y, left, "text")
    g:text(self.w - gfx.measure(state.address), y, state.address, "text_dim")
    g:fill(0, self.h - 1, self.w, 1, "line_soft")
  end,
}

--------------------------------------------------------------- the rows

local function device_row(g, y, w, d, right)
  g:line_icon(14, y + (ROW - 23) // 2, KIND_ICON[d.kind] or "network", "text", 23)
  g:text(52, y + 7, name_of(d), "text", nil, "label")
  right(g, y)
end

local function card(g, w, h)
  g:fill_round(0, 0, w, h, "sunken", L.card_r)
  g:frame_round(0, 0, w, h, "line_soft", L.card_r)
end

local mine_hits, near_hits = {}, {}

local mine_view = ui.view{
  x = SIDE, y = MINE_Y + L.group, w = W - 2 * SIDE, h = MINE_H,

  draw = function(self, g)
    local list = mine()

    card(g, self.w, self.h)
    mine_hits = {}

    if #list == 0 then
      g:text(14, (ROW - gfx.height()) // 2,
             "None yet. Add a keyboard or a mouse from Nearby.", "text_dim")
      return
    end

    for i, d in ipairs(list) do
      if i > MINE_ROWS then break end

      local y = (i - 1) * ROW

      if i > 1 then g:fill(1, y, self.w - 2, 1, "line_soft") end

      device_row(g, y, self.w, d, function()
        local on = d.connected and state and state.on
        local label = on and (d.typing and "Connected, typing" or "Connected")
                      or "Not connected"

        g:text(52, y + 7 + gfx.height("label"), label, on and "good" or "text_dim")
        g:text(self.w - 34, y + (ROW - gfx.height()) // 2, "\u{00b7}\u{00b7}\u{00b7}",
               "text_dim")
      end)
      mine_hits[i] = { y = y, d = d }
    end
  end,

  mouse = function(self, action, x, y)
    if action ~= "press" then return true end

    for _, h in ipairs(mine_hits) do
      if y >= h.y and y < h.y + ROW then
        local d = h.d

        print(("bluetooth: %s's menu at %d,%d"):format(d.address, self.x + self.w - 150,
                                                       self.y + h.y + ROW - 6))
        win:open_menu(win.origin_x + self.x + self.w - 150,
                      win.origin_y + self.y + h.y + ROW - 6, {
          { text = "Disconnect", disabled = not d.connected,
            on_choose = function() disconnect(d) end },
          { text = "Forget\u{2026}", on_choose = function() ask_forget(d) end },
        })
        return true
      end
    end

    return true
  end,
}

local near_view = ui.view{
  x = SIDE, y = NEAR_Y + L.group, w = W - 2 * SIDE, h = NEAR_H,

  draw = function(self, g)
    local list = nearby()

    card(g, self.w, self.h)
    near_hits = {}

    if not state or not state.present or not state.on then
      return
    end

    if #list == 0 then
      g:text(14, (ROW - gfx.height()) // 2, "Looking\u{2026}", "text_dim")
      return
    end

    for i, d in ipairs(list) do
      if i > NEAR_ROWS then break end

      local y = (i - 1) * ROW

      if i > 1 then g:fill(1, y, self.w - 2, 1, "line_soft") end

      device_row(g, y, self.w, d, function()
        local kind = addable(d) and (d.kind:sub(1, 1):upper() .. d.kind:sub(2))
                     or "Not a keyboard or a mouse"

        g:text(52, y + 7 + gfx.height("label"), kind, "text_dim")

        if addable(d) then
          local busy = adding == d.address
          local words = busy and "Adding" or "Add"
          local bw, bh = ui.button_size(words)
          local bx = self.w - 12 - bw

          g:button(bx, y + (ROW - bh) // 2, words, { go = true, disabled = busy })

          near_hits[#near_hits + 1] = { x = bx, w = bw, y = y, d = d }
        end
      end)
    end
  end,

  mouse = function(self, action, x, y)
    if action ~= "release" then return true end

    for _, h in ipairs(near_hits) do
      if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + ROW then
        start_adding(h.d)
        return true
      end
    end

    return true
  end,
}

-- The two headings, each with its count or what it is doing.
local headings = ui.view{
  x = SIDE, y = MINE_Y, w = W - 2 * SIDE, h = NEAR_Y + L.group - MINE_Y,

  draw = function(self, g)
    local function heading(y, text, note)
      local hy = y + (L.group - gfx.height("heading")) // 2

      g:text(3, hy, text, "text", nil, "heading")
      if note then
        g:text(3 + gfx.measure(text, "heading") + 10,
               y + (L.group - gfx.height()) // 2, note, "text_dim")
      end
    end

    local on = state and state.present and state.on

    heading(0, "My devices", tostring(#mine()))
    heading(NEAR_Y - MINE_Y, "Nearby", on and (state.scanning and "Looking" or "") or nil)
  end,
}

local foot = ui.label{ x = SIDE + 3, y = FOOT_Y, w = W - 2 * SIDE, text = "",
                       color = "text_dim", role = "ui" }

local off_note = ui.view{
  x = SIDE, y = NEAR_Y + L.group, w = W - 2 * SIDE, h = NEAR_H,

  draw = function(self, g)
    if state and state.present and not state.on then
      local a = "Bluetooth is off."
      local b = "Keyboards and mice paired with this machine are not connected."

      g:text((self.w - gfx.measure(a)) // 2, self.h // 2 - gfx.height(), a, "text_dim")
      g:text((self.w - gfx.measure(b)) // 2, self.h // 2 + 4, b, "text_dim")
    end
  end,
}

----------------------------------------------------------- adding, forgetting

local function digits_view(s)
  return ui.view{
    x = 24, y = 78, w = 352, h = 52,

    draw = function(self, g)
      local passkey = ("%06d"):format(s.passkey or 0)
      local typed = s.typed or 0

      for i = 1, 6 do
        local x = (i - 1) * 46 + (i > 3 and 22 or 0)
        local on = i <= typed

        g:fill_round(x, 0, 38, 48, "window", ui.theme.radius.card)
        g:frame_round(x, 0, 38, 48, on and "accent" or "line", ui.theme.radius.card)
        g:text(x + (38 - gfx.measure(passkey:sub(i, i), "title")) // 2,
               (48 - gfx.height("title")) // 2, passkey:sub(i, i),
               on and "text" or "text_dim", nil, "title")
      end
    end,
  }
end

-- Where a button on a sheet is, in the window, for whoever drives it from
-- outside: the kit centres a sheet's panel as this works out.
local function tell_button(button, pw, ph, what)
  local px = (W - pw) // 2
  local py = math.max(L.head, (H - ph) * 2 // 5)

  print(("bluetooth: %s at %d,%d"):format(what, px + button.x + button.w // 2,
                                          py + button.y + button.h // 2))
end

local function close_sheet()
  if sheet then sheet:close() end
  sheet = nil
end

-- The sheet while adding: the digits as the stack says them, and how it
-- ended. Built again each time the pairing moves on.
local function show_adding(d, s)
  close_sheet()

  sheet = ui.sheet{ title = "Adding " .. name_of(d), w = 400, h = 210 }

  local said = ui.label{ x = 18, y = 44, w = 364, text = "", color = "text_dim",
                         role = "ui" }
  local button = ui.button{ x = 300, y = 166, w = 82, text = "Cancel" }

  sheet:put(said)
  sheet:put(button)

  if s.pairing == "passkey" then
    said.text = "Type these digits on the keyboard, then press Return."
    sheet:put(digits_view(s))
  elseif s.pairing == "failed" then
    said.text = "Not added: " .. s.pair_why .. "."
    button.text = "Close"
  elseif s.pairing == "done" then
    said.text = name_of(d) .. " is added."
    button.text = "Done"
  else
    said.text = d.kind == "mouse" and "Connecting\u{2026}"
                or "Connecting to the keyboard\u{2026}"
  end

  tell_button(button, 400, 210, "the sheet's " .. button.text)

  button.on_click = function()
    if s.pairing ~= "done" and s.pairing ~= "failed" then
      bt.forget(d.address)              -- Cancel: the half-made link let go
      print("bluetooth: adding " .. d.address .. " cancelled")
    end
    adding = nil
    close_sheet()
    refresh()
    win:paint()
  end

  win:add(sheet)
end

local shown_step                -- what the sheet last showed

-- The steps of a pairing that is still going on.
local PAIRING_NOW = { connecting = true, authenticating = true, passkey = true,
                      encrypting = true, channels = true }

start_adding = function(d)
  adding = d.address            -- "Adding" at once
  win:paint()

  local s, bad = bt.pair(d.address)

  print(("bluetooth: adding %s %s%s"):format(d.kind, d.address,
        s and "" or (" - " .. tostring(bad))))

  if not s then
    adding = nil
    foot.text = "Not added: " .. tostring(bad) .. "."
    win:paint()
    return
  end

  shown_step = nil
  show_adding(d, s)
end

ask_forget = function(d)
  close_sheet()

  sheet = ui.sheet{ title = "Forget " .. name_of(d) .. "?", w = 400, h = 150 }
  sheet:put(ui.label{ x = 18, y = 44, w = 364, color = "text_dim", role = "ui",
                      text = "It is disconnected, and has to be added again to be used." })

  local cancel = ui.button{ x = 198, y = 106, w = 82, text = "Cancel" }
  local forget = ui.button{ x = 290, y = 106, w = 92, text = "Forget", go = true }

  cancel.on_click = function() close_sheet(); win:paint() end
  forget.on_click = function()
    close_sheet()

    -- Gone from My devices at once, and told after.
    for i, x in ipairs(devices) do
      if x.address == d.address then table.remove(devices, i) break end
    end
    win:paint()

    local s, bad = bt.forget(d.address)

    print(("bluetooth: forgot %s%s"):format(d.address, s and "" or (" - " .. tostring(bad))))
    refresh()
    win:paint()
  end

  sheet:put(cancel)
  sheet:put(forget)
  tell_button(forget, 400, 150, "the sheet's Forget")
  win:add(sheet)
end

---------------------------------------------------------------- the clock

local clock = ui.view{ x = 0, y = 0, w = 0, h = 0 }
local told_mine, told_add, told_switch = nil, {}, false

-- What changed, said once, for whoever reads the log - and where a suite
-- presses: the switch, each Add, each of My devices.
local function tell()
  if not told_switch and switch.w > 0 then
    told_switch = true
    print(("bluetooth: the switch at %d,%d"):format(switch.x + switch.w // 2,
                                                    switch.y + switch.h // 2))
  end

  local words = {}

  for i, d in ipairs(mine()) do
    told_add[d.address] = nil           -- told again if it is forgotten
    words[#words + 1] = ("%s %s at %d,%d"):format(name_of(d),
      (d.connected and state and state.on) and "connected" or "not connected",
      mine_view.x + mine_view.w // 2, mine_view.y + (i - 1) * ROW + ROW // 2)
  end

  local now = #words > 0 and table.concat(words, "; ") or "none"

  if now ~= told_mine then
    told_mine = now
    print("bluetooth: my devices: " .. now)
  end

  for _, h in ipairs(near_hits) do
    if not told_add[h.d.address] then
      told_add[h.d.address] = true
      print(("bluetooth: Add for %s at %d,%d"):format(name_of(h.d),
            near_view.x + h.x + h.w // 2, near_view.y + h.y + ROW // 2))
    end
  end
end

function clock:tick()
  refresh()
  tell()

  -- A pairing begun outside this window - `bt pair`, a script - is shown
  -- here too, so its digits can be read.
  if not adding and state and PAIRING_NOW[state.pairing] then
    adding, shown_step = state.pair_address, nil
    print("bluetooth: showing the pairing with " .. adding)
  end

  -- The sheet follows the pairing: the digits as they are typed, then
  -- how it ended.
  if adding and state then
    local d

    for _, x in ipairs(devices) do
      if x.address == adding then d = x end
    end

    d = d or { address = adding, name = "", kind = "keyboard" }

    local step = state.pairing .. ":" .. state.passkey .. ":" .. state.typed

    if state.pair_address == adding and step ~= shown_step then
      shown_step = step
      show_adding(d, state)
      print(("bluetooth: adding %s: %s%s"):format(adding, state.pairing,
            state.pairing == "passkey" and (" " .. ("%06d"):format(state.passkey)
                                            .. ", " .. state.typed .. " typed") or ""))
    end
  end

  switch.on = state and state.on or false
  onoff.text = switch.on and "On" or "Off"
  -- Out of the way while it says nothing, or it would take Nearby's clicks.
  off_note.hidden = not (state and state.present and not state.on)
  foot.text = (not state or not state.present) and ""
              or state.on and "Put a keyboard or a mouse in pairing mode to see it here."
              or ""

  -- Four times a second while looking or adding; once a second otherwise.
  win.tick_every = (adding or (state and state.scanning)) and HZ // 4 or HZ
  win:paint()
end

win:add(header)
win:add(adapter)
win:add(headings)
win:add(mine_view)
win:add(near_view)
win:add(off_note)
win:add(foot)
win:add(clock)

refresh()
win.tick_every = HZ // 4

-- Said once, for whoever reads the log.
if state and state.present then
  print(("bluetooth: %s, Bluetooth %s, %s; %s; %d paired"):format(state.maker,
        state.version, state.address, state.on and "on" or "off", state.paired))
else
  print("bluetooth: " .. tostring(why or "no adapter"))
end

win:run()
