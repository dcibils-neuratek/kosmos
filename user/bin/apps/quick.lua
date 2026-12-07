-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon preferences
-- kosmos: name Quick Settings
-- kosmos: section none
-- kosmos: about The sound, the brightness and a few switches, under the strip
-- kosmos: needs screen bluetooth vpn keyring-wifi
--
-- quick: quick settings, a panel under the strip's indicators
-- (`docs/quicksettings.md`, drawn in `docs/quicksettings.html`; `astra.md`
-- A6). A press on the indicators or Super A opens it; a second press,
-- Escape, or a press anywhere else closes it.
--
--   quick          the panel
--   quick wifi     the networks around, under the Deskbar's arcs (W9a)
--
-- **A program of its own, a popup under the strip**, the notification
-- history's shape exactly: every tile is a call to a server - the audio
-- server, the backlight, the preferences, later `wifid` and the Bluetooth
-- host - and a Deskbar that asked one inside a press would stop drawing
-- while that server was slow (`CLAUDE.md`, *Nothing waits on hardware*).
-- Here a slow server holds the panel and nothing else.
--
-- **Every tile paints its new state at the press**, from what it already
-- knows, and the call goes after (`instant-feedback`). A slider moves under
-- the pointer and sends at most one `set` a pass; what the servers say is
-- read again once a second while the panel is open, so a change made
-- elsewhere - Mixer, a volume key - shows here too.
--
-- Q1 of the steps: the top row, the volume, the brightness, Do Not Disturb
-- and Screenshot; Q2 Wi-Fi and Bluetooth; Q3 the VPN and Servers.

local ui         = use("/Kosmos/Libraries/ui.lua")
local prefs      = use("/Kosmos/Libraries/prefs.lua")
local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
local indicators = use("/Kosmos/Libraries/indicators.lua")
local theme      = ui.theme

local have_audio, audio = pcall(use, "/Kosmos/Libraries/audio.lua")
local have_light, backlight = pcall(use, "/Kosmos/Libraries/backlight.lua")
local have_wifi, wifi = pcall(use, "/Kosmos/Libraries/wifi.lua")
local have_bt, bt = pcall(use, "/Kosmos/Libraries/bluetooth.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local netprogram = use("/Kosmos/Libraries/netprogram.lua")
local have_vpn, vpn = pcall(use, "/Kosmos/Libraries/vpn.lua")

local TITLE = "Quick Settings"

local function say(text) print("quick: " .. text) end

--
-- **Where it opens from, with the one bar** (`docs/dockposition.html`,
-- *What a click does*): its tray's edge and anchor, which the Deskbar puts
-- on the command line when its tray opened this - "--from bottom,1708,1380"
-- - or, opened by a key, asked of the Deskbar once. Nil with no one bar:
-- under the strip's indicators as before.
--
local function tray_from()
  local dock = use("/Kosmos/Libraries/dock.lua")
  local edge, x, y = dock.read_from(args)

  if edge then return edge, x, y end

  return dock.read_from(fs.read("/Running/Deskbar/tray"))
end

--------------------------------------------------------------------------
-- What the servers say, each nil when it does not answer.
--------------------------------------------------------------------------

-- The master gain 0 to 256 and whether it is muted, as the strip's speaker
-- reads them (`indicators.lua`).
local function volume_now()
  if not have_audio then return nil end

  local ok, stats = pcall(audio.stats)

  if not ok or not stats or not stats.master then return nil end

  return stats.master, stats.master_muted and true or false
end

-- The backlight's level 0 to 256, or nil on a machine without one the
-- driver knows - then the row is not there.
local function light_now()
  if not have_light then return nil end

  local ok, level = pcall(backlight.get)

  return ok and level or nil
end

local function battery_now()
  local ok, b = pcall(fs.read, "/Devices/battery")

  if not ok or type(b) ~= "table" or b.present ~= 1 or not b.percent then return nil end

  return b
end

-- Do Not Disturb: one preference, which the notification history's switch
-- and this tile both write, and the banners read when something arrives.
local function dnd_now()
  return prefs.read("notifications").dnd == true
end

--
-- **The network's tile** (decision 3): Wi-Fi where `wifid` has a radio;
-- where it has none and a cable is in, the tile is the network - "Wired"
-- and the address - and a press does nothing but its › opens Network; with
-- neither there is no tile. `{ kind = "wifi", s = the station's state }`,
-- `{ kind = "wired", address = "10.0.2.15" }`, or nil.
--
local function network_now()
  if have_wifi then
    local ok, s = pcall(wifi.state)

    if ok and s and s.radio ~= "none" then return { kind = "wifi", s = s } end
  end

  local ok, info = pcall(fs.net_info, "/Network")

  if ok and type(info) == "table" and info.card then
    return { kind = "wired", address = ipv4.text(info.address, ""), off = info.wired_off == true }
  end

  return nil
end

-- Bluetooth: whether it is on, and the names of what is connected; nil
-- where there is no adapter (then no tile).
local function bluetooth_now()
  if not have_bt then return nil end

  local ok, s = pcall(bt.state)

  if not ok or not s or not s.present then return nil end

  local names = {}

  if s.on then
    local got, list = pcall(bt.devices)

    for _, d in ipairs(got and list or {}) do
      if d.connected then names[#names + 1] = (d.name ~= "" and d.name or d.address) end
    end
  end

  return { on = s.on, names = names }
end

--
-- **The VPN** (decision 2: only on a machine with one kept): the one on,
-- or else the first kept; whether it is up or on its way.
-- `{ name = "Office", state = "up" | "connecting" | "off" }`, or nil.
--
local function vpn_now()
  if not have_vpn then return nil end

  local ok, list = pcall(vpn.list)

  if not ok or type(list) ~= "table" or #list == 0 then return nil end

  local got, st = pcall(vpn.status)

  if got and type(st) == "table" and st.state and st.state ~= "off" and st.name then
    return { name = st.name, state = (st.state == "up") and "up" or "connecting" }
  end

  return { name = list[1].name, state = "off" }
end

--
-- **The servers**: how many of Web, SSH, Telnet and Screen sharing are
-- running, as the Servers window reads each (`netprogram`).
--
local SERVER_PROGRAMS = { "httpd", "sshd", "telnetd", "vncd" }

local function servers_now()
  local n = 0

  for _, program in ipairs(SERVER_PROGRAMS) do
    if netprogram.running(program) then n = n + 1 end
  end

  return n
end

local function percent(level) return (level * 100 + 128) // 256 end

--------------------------------------------------------------------------
-- **`quick wifi`: the networks around, under the Deskbar's arcs**
-- (`docs/wifi.html`, *In the Deskbar*, question 4). A press on the arcs
-- opens this instead of the whole panel: the switch, every network heard
-- with its arcs, the one joined marked, a lock where a password is needed,
-- and Wi-Fi settings... at the foot. Choosing an open network, or one
-- whose password is kept, joins it from here; one whose password is not
-- kept opens Network's Wi-Fi page with the same password sheet over it.
--
-- Everything it asks goes to its worker (`win:ask`); what it draws
-- meanwhile is what it last heard, with a choice painted at the press.
--------------------------------------------------------------------------

local function wifi_list()
  local arcs = use("/Kosmos/Libraries/wifiarcs.lua")
  local LIB = "/Kosmos/Libraries/wifi.lua"
  local LW, TOP, RH, MOST, FOOT = 330, 46, 34, 8, 40
  local LH = TOP + MOST * RH + FOOT

  local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
  local screen = gfx.screen()
  local sw, sh = 1920, 1080

  if screen then sw, sh = screen:size() end

  local X, Y = sw - (tonumber(wa.right) or 0) - 8 - LW, (tonumber(wa.y) or 34) + 6

  -- Or from the one bar's tray, as the panel below opens (`tray_from`).
  local edge, ax, ay = tray_from()

  if edge then X, Y = use("/Kosmos/Libraries/dock.lua").popup_at(edge, ax, ay, LW, LH, sw, sh) end

  local win = ui.window{ title = TITLE, w = LW, h = LH, x = X, y = Y, popup = true }

  if not win then
    say("no window")
    return
  end

  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local look, nets, known = nil, {}, {}
  local joining = nil                 -- { ssid, security, started }
  local said = ""
  local asking, last = false, 0
  local rows = {}

  local root = ui.view{ x = 0, y = 0, w = LW, h = LH }
  local ON_RADIO = { idle = true }

  local function launch(program, args_)
    win:close()
    fs.send("/Running/wm", { type = "launch", program = program, args = args_ })
    say("opened " .. program .. (args_ and (" " .. args_) or ""))
  end

  local switch = ui.switch{ name = "Wi-Fi", on = true, x = LW - 14 - 40, y = 14 }

  local function state() return look and look.state end

  local function is_known(ssid) return wifi.find(known, ssid) ~= nil end

  local rebuild

  switch.on_change = function(_, on)
    if look then look.state.state = on and "idle" or "off" end
    joining = nil
    rebuild()
    win:ask([[local on = ... return use("]] .. LIB .. [[").radio(on)]], on, function(s, why)
      say(s and ("Wi-Fi " .. (on and "on" or "off")) or ("Wi-Fi not turned: " .. tostring(why)))
      last = 0
    end, "radio")
  end

  local function choose(n)
    local s = state()

    if s and s.state == "connected" and s.joined and s.joined.ssid == n.ssid then
      launch("/Kosmos/Apps/network.lua", "wifi")
      return
    end

    if not wifi.joinable(n) or joining then return end

    if n.security ~= "open" and not is_known(n.ssid) then
      say("wifi " .. n.ssid .. " needs its password, asked in Network")
      launch("/Kosmos/Apps/network.lua", "wifi " .. n.ssid)
      return
    end

    joining = { ssid = n.ssid, security = n.security, started = sys.ticks() }
    said = ""
    say("wifi joining " .. n.ssid)
    rebuild()

    win:ask([[local a = ... return use("]] .. LIB .. [[").connect(a.ssid, a.security)]],
            { ssid = n.ssid, security = n.security }, function(r, why)
              if not r then
                joining = nil
                if why == "needs a password" then
                  launch("/Kosmos/Apps/network.lua", "wifi " .. n.ssid)
                else
                  said = tostring(why)
                  rebuild()
                end
              end
            end, "join")
  end

  -- A row: the arcs, the name, and at its right "Joined", "Joining..." or
  -- the lock; dim, and not chosen, where it cannot be joined.
  local function row_view(n, y)
    local v = ui.view{ x = 0, y = y, w = LW, h = RH }

    v.control, v.label = "button", n.ssid
    v.focusable = true

    function v:press() choose(n) end

    function v:draw(g)
      local s = state()
      local here = s and s.state == "connected" and s.joined and s.joined.ssid == n.ssid
      local ok = wifi.joinable(n)
      local ink = ok and theme.text or theme.text_dim
      local faint = theme.mix(theme.window, theme.text, 250)

      if self.pressed then g:fill_round(6, 1, self.w - 12, self.h - 2, theme.line_soft, 7) end

      g:fill(14, 0, self.w - 28, 1, theme.line_soft)

      if joining and joining.ssid == n.ssid then
        arcs.draw(g, 14, (RH - 20) // 2, 20, 3, 0xffb7791f, nil, "joining")
      else
        arcs.draw(g, 14, (RH - 20) // 2, 20, wifi.bars(n.rssi), ink, faint)
      end

      g:text(44, (RH - gfx.height()) // 2, ui.fitted(n.ssid, self.w - 44 - 90), ink)

      local small = ui.type("small")

      if joining and joining.ssid == n.ssid then
        local words = "Joining\u{2026}"

        g:text(self.w - 14 - gfx.measure(words, small), (RH - gfx.height(small)) // 2, words,
               0xffb7791f, nil, small)
      elseif here then
        local words = "Joined"
        local w = gfx.measure(words, small) + 18

        g:fill_round(self.w - 14 - w, (RH - 20) // 2, w, 20, theme.mix(theme.window, theme.good, 160), 20 // 2)
        g:text(self.w - 14 - w + 9, (RH - gfx.height(small)) // 2, words, theme.good, nil, small)
      elseif n.security ~= "open" then
        arcs.lock(g, self.w - 14 - 15, (RH - 15) // 2, 15, theme.text_dim)
      end
    end

    function v:mouse(action, x, y)
      local inside = x >= 0 and x < self.w and y >= 0 and y < self.h

      if action == "press" then self.pressed = true
      elseif action == "move" then self.pressed = inside
      elseif action == "release" then
        local fire = self.pressed and inside

        self.pressed = false
        if fire then choose(n) end
      end

      win.dirty = true
      return true
    end

    return v
  end

  local foot = ui.view{ x = 0, y = LH - FOOT, w = LW, h = FOOT }

  foot.control, foot.label = "button", "Wi-Fi settings\u{2026}"

  function foot:press() launch("/Kosmos/Apps/network.lua", "wifi") end

  function foot:draw(g)
    g:fill(14, 0, self.w - 28, 1, theme.line_soft)
    g:text(16, (FOOT - gfx.height()) // 2, "Wi-Fi settings\u{2026}", theme.accent)
  end

  function foot:mouse(action, x, y)
    if action == "release" and x >= 0 and x < self.w and y >= 0 and y < self.h then self:press() end
    return true
  end

  rebuild = function()
    for i = #root.children, 1, -1 do root.children[i] = nil end

    local s = state()

    switch.on = not (s and s.state == "off")
    root:add(switch)
    rows = {}

    if s and s.state ~= "off" and s.radio ~= "none" then
      for i, n in ipairs(nets) do
        if i > MOST then break end
        rows[i] = root:add(row_view(n, TOP + (i - 1) * RH))
      end
    end

    root:add(foot)
    win.dirty = true
  end

  function root:draw(g)
    g:fill(0, 0, self.w, self.h, "window")
    g:text(16, 14 + (23 - gfx.height("label")) // 2, "Wi-Fi", theme.text, nil, "label")

    local s = state()
    local words = nil

    if not look then words = "Looking\u{2026}"
    elseif s.radio == "none" then words = "No Wi-Fi radio was found."
    elseif s.state == "off" then words = "Wi-Fi is off."
    elseif #nets == 0 then words = "Looking\u{2026}" end

    if said ~= "" then words = said end

    if words then
      local y = TOP + (#rows) * RH + 10

      for _, line in ipairs(ui.wrapped(words, self.w - 32, "ui")) do
        g:text(16, y, line, theme.text_dim, nil, "ui")
        y = y + gfx.height("ui") + 3
      end
    end
  end

  win:add(root)
  rebuild()
  say(("the Wi-Fi list at %d,%d %dx%d"):format(X, Y, LW, LH))

  -- Every half second while a join goes, else every two: one ask at a time.
  win.on_frame = function()
    if asking then return false end

    local now = sys.ticks()

    if now - last < (joining and hz // 2 or hz * 2) then return false end

    last, asking = now, true

    if joining then
      win:ask([[return use("]] .. LIB .. [[").state()]], nil, function(s)
        asking = false

        local j = joining

        if not j then return end

        if s and look then look.state = s end

        local outcome, words = wifi.outcome(s, j.ssid)

        if outcome == "joining" and sys.ticks() - j.started > 30 * hz then
          outcome, words = "failed", wifi.FAILURES[7]
        end

        if outcome == "joined" then
          joining = nil
          say("wifi joined " .. j.ssid)
          -- Remembered as Network remembers it: an open network's entry
          -- made, a kept password's left as it is.
          win:ask([[local a = ... return use("]] .. LIB .. [[").remember(a.ssid, a.security, "", true)]],
                  { ssid = j.ssid, security = j.security }, function(ok, why)
                    say(ok and ("wifi remembered " .. j.ssid) or ("wifi " .. j.ssid .. " not remembered: " .. tostring(why)))
                  end, "remember")
          last = 0
        elseif outcome == "failed" then
          joining = nil
          say("wifi not joined " .. j.ssid .. ": " .. tostring(words))

          if j.security ~= "open" and (words == wifi.FAILURES[11] or words == wifi.FAILURES[3]) then
            launch("/Kosmos/Apps/network.lua", "wifi " .. j.ssid)
            return
          end

          said = j.ssid .. ": " .. tostring(words)
        end

        rebuild()
      end, "state")
      return false
    end

    win:ask([[local scan = ... return use("]] .. LIB .. [[").look(scan)]], true, function(r)
      asking = false
      if joining then return end

      if r then
        look, known = r, r.known or {}
        if r.networks then nets = r.networks end

        local names = {}

        for _, n in ipairs(nets) do names[#names + 1] = n.ssid end
        if r.networks then say(("wifi heard %d: %s"):format(#nets, table.concat(names, ", "))) end
      end

      rebuild()
    end, "look")
    return false
  end

  function win:on_key(c)
    if c == 27 then
      win:close()
      return true
    end

    return false
  end

  win:run()
  say("closed")
end

if use("/Kosmos/Libraries/files.lua").words(args)[1] == "wifi" and have_wifi then
  wifi_list()
  return
end

--------------------------------------------------------------------------
-- The panel.
--------------------------------------------------------------------------

local W, PAD, GAP = 380, 14, 12
local ROW, BUTTON = 40, 34
local TILE_H, TILE_GAP = 64, 8

local level, muted = volume_now()
local light = light_now()
local battery = battery_now()
local dnd = dnd_now()
local net = network_now()
local blue = bluetooth_now()
local tunnel = vpn_now()
local serving = servers_now()

-- The tiles, two to a row, in decision 2's order: Wi-Fi, Bluetooth, Do Not
-- Disturb, then the VPN and Servers (Q3), and Screenshot last. A tile with
-- nothing behind it on this machine is not there.
local tile_specs = {}

if net and net.kind == "wifi" then
  tile_specs[#tile_specs + 1] = { id = "wifi", icon = "wifi", name = "Wi-Fi", more = true }
elseif net then
  tile_specs[#tile_specs + 1] = { id = "wifi", icon = "wired", name = "Network", more = true }
end

if blue then
  tile_specs[#tile_specs + 1] = { id = "bt", icon = "bluetooth", name = "Bluetooth", more = true }
end

tile_specs[#tile_specs + 1] = { id = "dnd", icon = "moon", name = "Do Not Disturb" }

if tunnel then
  tile_specs[#tile_specs + 1] = { id = "vpn", icon = "vpn", name = "VPN", more = true }
end

tile_specs[#tile_specs + 1] = { id = "servers", icon = "server", name = "Servers", more = true }
tile_specs[#tile_specs + 1] = { id = "shot", icon = "camera", name = "Screenshot", once = true }

--
-- **The update at login, while it runs** (`docs/updating.md`, drawn in
-- `docs/updating.html`): the banner's row, at the top - what is coming in,
-- how many are done, a bar for the bytes of the whole - read from
-- `systemapps`' report when the panel opens and once a second after, and a
-- press on it opens Packages. It is what the strip's ring opens, under Do
-- Not Disturb or once the banner was closed.
--
local packages = use("/Kosmos/Libraries/packages.lua")
local update = packages.read_update(fs.read(packages.UPDATING))

if update and update.state ~= "running" then update = nil end

local UPD_H = update and (10 + gfx.height("title") + gfx.height(ui.type("small")) + 8 + 6 + 4
                          + gfx.height(ui.type("small")) + 10) or 0
local TOP = PAD + (update and (UPD_H + GAP) or 0)

local rows_h = BUTTON + GAP + ROW + (light and (GAP // 2 + ROW) or 0)
local tile_rows = (#tile_specs + 1) // 2
local H = TOP + rows_h + GAP + tile_rows * TILE_H + (tile_rows - 1) * TILE_GAP + PAD

-- Under the indicators at the right of the strip, in the bar and in the
-- dock alike: its right edge 8 in from the screen's, its top 6 under what
-- windows may not cover - and beside a dock on the right edge rather than
-- under it (`wa.right`, the room that dock takes; `docs/dockposition.html`).
local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
local screen = gfx.screen()
local sw, sh = 1920, 1080

if screen then sw, sh = screen:size() end

local X, Y = sw - (tonumber(wa.right) or 0) - 8 - W, (tonumber(wa.y) or 34) + 6

-- From the one bar's tray instead, its foot on the tray's anchor
-- (`tray_from`): above a bar along the foot, its right edge at the tray,
-- and beside one on a side, its foot level with the tray.
do
  local edge, ax, ay = tray_from()

  if edge then
    X, Y = use("/Kosmos/Libraries/dock.lua").popup_at(edge, ax, ay, W, H, sw, sh)
    say(("from the one bar's tray, on the %s edge"):format(edge))
  end
end

local win = ui.window{ title = TITLE, w = W, h = H, x = X, y = Y, popup = true }

if not win then
  say("no window")
  return
end

say(("open at %d,%d %dx%d, volume %s, brightness %s, Do Not Disturb %s"):format(
    X, Y, W, H, level and tostring(percent(level)) or "none",
    light and tostring(percent(light)) or "none", dnd and "on" or "off"))

local root = ui.view{ x = 0, y = 0, w = W, h = H }

local ver_text = "Kosmos " .. tostring((sys.build() or {}).version or "")

function root:draw(g)
  -- By name, so the kit answers it with the glass where the panel is
  -- glass (`theme.glass_for`, A4b), and with the window's colour where not.
  g:fill(0, 0, self.w, self.h, "window")

  local small = ui.type("small")

  -- The update's row, as the banner says it.
  if update then
    local rx, ry, rw = PAD, PAD, self.w - 2 * PAD
    local coming = nil

    for _, it in ipairs(update.list) do
      if it.state == "coming" then coming = it end
    end

    g:fill_round(rx, ry, rw, UPD_H, theme.raised or 0xff2a3446, theme.radius.float)

    local title = ("Updating %d package%s"):format(update.count, update.count == 1 and "" or "s")
    local x0, y0, w0 = rx + 12, ry + 10, rw - 24

    g:text(x0, y0, title, theme.text, nil, "title")
    g:text(x0 + w0 - gfx.measure("Details", small), y0 + 2, "Details", theme.accent, nil, small)
    y0 = y0 + gfx.height("title")

    local line = (coming and ("%s, %s of %s MB"):format(coming.title, packages.in_mb(coming.got),
                                                        packages.in_mb(coming.bytes)) or "Asking")
                 .. (" \u{b7} %d of %d done"):format(update.done, update.count)

    g:text(x0, y0, ui.fitted(line, w0, small), theme.text_dim, nil, small)
    y0 = y0 + gfx.height(small) + 8

    local f = update.got / math.max(1, update.total)

    g:fill_round(x0, y0, w0, 6, theme.sunken or 0xff343f53, 3)
    if f > 0 then g:fill_round(x0, y0, math.max(6, math.floor(w0 * f + 0.5)), 6, theme.accent, 3) end
    y0 = y0 + 6 + 4

    local pct = ("%d%%"):format(math.floor(f * 100))

    g:text(x0, y0, ("%s of %s MB"):format(packages.in_mb(update.got), packages.in_mb(update.total)),
           theme.text_dim, nil, small)
    g:text(x0 + w0 - gfx.measure(pct, small), y0, pct, theme.text_dim, nil, small)
  end

  -- The version, and the battery beside it on a machine with one.
  local ty = TOP + (BUTTON - gfx.height(ui.type("small"))) // 2

  g:text(PAD + 2, ty, ver_text, theme.text_dim, nil, small)

  if battery then
    local bx = PAD + 2 + gfx.measure(ver_text, small) + 12
    local glyph = indicators.battery_glyph(battery)

    g:line_icon(bx, TOP + (BUTTON - 15) // 2, glyph, theme.text, 15)
    g:text(bx + 19, ty, ("%d%%"):format(battery.percent), theme.text, nil, small)
  end

  -- The percentages at each slider's end.
  local vy = TOP + BUTTON + GAP

  if level then
    local n = ("%d%%"):format(percent(level))

    g:text(self.w - PAD - gfx.measure(n, small), vy + (ROW - gfx.height(small)) // 2, n,
           theme.text_dim, nil, small)
  end

  if light then
    local n = ("%d%%"):format(percent(light))
    local ly = vy + ROW + GAP // 2

    g:text(self.w - PAD - gfx.measure(n, small), ly + (ROW - gfx.height(small)) // 2, n,
           theme.text_dim, nil, small)
    g:line_icon(PAD + (BUTTON - 19) // 2, ly + (ROW - 19) // 2, "brightness", theme.text, 19)
  end
end

--
-- The top row: Preferences, then Lock Screen, Restart and Shut Down - the
-- Kosmos menu's own three (`kosmosmenu.power_items`), not copies of them.
--
local top = {
  { icon = "settings", name = "Preferences",
    run = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/preferences.lua" })
      say("Preferences asked for")
    end },
}

for _, item in ipairs(kosmosmenu.power_items({ say = say })) do
  top[#top + 1] = { icon = item.button_icon, name = item.text, run = item.on_choose }
end

for i, t in ipairs(top) do
  local bx = W - PAD - (#top - i + 1) * BUTTON - (#top - i) * 6

  root:add(ui.iconbutton{
    x = bx, y = TOP, w = BUTTON, h = BUTTON, icon = t.icon, name = t.name,
    glyph = 19, ground = ui.quiet_ground(), ink = theme.text,
    on_click = function()
      win:close()
      t.run()
    end,
  })
end

--
-- The volume: its speaker mutes, its slider sets the master, at most one
-- `set` a pass (`pending`), sent from the window's frame.
--
local vy = TOP + BUTTON + GAP
local pending_volume, pending_light = nil, nil
local moved_at = 0          -- when a slider last moved, so a read does not fight the pointer
local speaker, volume, brightness

if level then
  speaker = root:add(ui.iconbutton{
    x = PAD, y = vy + (ROW - BUTTON) // 2, w = BUTTON, h = BUTTON, name = "Mute",
    icon = muted and "muted" or "sound", glyph = 19,
    ink = muted and theme.text_dim or theme.text,
    on_click = function(self)
      muted = not muted
      self.icon = muted and "muted" or "sound"
      self.ink = muted and theme.text_dim or theme.text
      win.dirty = true

      local ok, why = audio.set{ master_muted = muted }

      say(ok and ("muted " .. (muted and "on" or "off")) or ("mute refused: " .. tostring(why)))
    end,
  })

  volume = root:add(ui.slider{
    x = PAD + BUTTON + 8, y = vy + (ROW - 20) // 2, w = W - 2 * PAD - BUTTON - 8 - 50, h = 20,
    max = 256, value = level, name = "Volume",
    on_change = function(_, value)
      level = value
      pending_volume = value
      moved_at = sys.ticks()
      win.dirty = true
    end,
  })
else
  say("no audio to set")
end

if light then
  brightness = root:add(ui.slider{
    x = PAD + BUTTON + 8, y = vy + ROW + GAP // 2 + (ROW - 20) // 2,
    w = W - 2 * PAD - BUTTON - 8 - 50, h = 20, max = 256, value = light, name = "Brightness",
    on_change = function(_, value)
      light = value
      pending_light = value
      win.dirty = true
    end,
  })
end

--
-- The tiles.
--
local tiles = {}
local ty0 = TOP + rows_h + GAP

-- A press on the update's row: Packages, where each package has its line.
if update then
  root:add(ui.view{ x = PAD, y = PAD, w = W - 2 * PAD, h = UPD_H, name = "Updating",
                    mouse = function(self, action, x, y)
                      return ui.click(self, action, x, y, function()
                        return "update", function()
                          win:close()
                          fs.send("/Running/wm", { type = "launch", program = "packages",
                                                   wait = false })
                          say("Packages opened from the update's row")
                        end
                      end)
                    end })
  say(("the update's row: %d of %d done, %d of %d bytes"):format(update.done, update.count,
      update.got, update.total))
end
local TILE_W = (W - 2 * PAD - TILE_GAP) // 2

-- Each tile's on or off and its line, from what was last heard.
local JOINING = { scanning = true, authenticating = true, associating = true, handshake = true }

local function state_of(id)
  if id == "dnd" then return dnd, dnd and "Banners hidden" or "Banners shown" end
  if id == "shot" then return false, "Whole screen" end

  if id == "wifi" then
    if net.kind == "wired" then
      -- Turned off in Network's Ethernet page (`NET_OP_LINK`).
      if net.off then return false, "Off" end

      return true, net.address ~= "" and ("Wired, " .. net.address) or "Wired"
    end

    local st = net.s

    if st.state == "off" then return false, "Off" end
    if st.state == "connected" and st.joined then return true, st.joined.ssid end
    if JOINING[st.state] and st.joined then return true, "Joining " .. st.joined.ssid end

    return true, "Not connected"
  end

  if id == "vpn" then
    if tunnel.state == "up" then return true, tunnel.name .. ", Connected" end
    if tunnel.state == "connecting" then return true, tunnel.name .. ", Connecting" end

    return false, tunnel.name
  end

  if id == "servers" then
    return serving > 0, serving > 0 and ("%d on"):format(serving) or "None on"
  end

  if id == "bt" then
    if not blue.on then return false, "Off" end
    if #blue.names == 1 then return true, blue.names[1] end
    if #blue.names > 1 then return true, ("%d connected"):format(#blue.names) end

    return true, "On"
  end
end

-- When a tile was last pressed: what the server says is not read back for
-- two seconds after, so the state painted at the press is not undone by
-- an answer from before it.
local pressed_at = {}

local function launch(program, args_)
  win:close()
  fs.send("/Running/wm", { type = "launch", program = program, args = args_ })
  say("opened " .. program)
end

local press = {
  -- The radio off and on (`WIFI_OP_RADIO`); a wired network's tile is
  -- only a way into Network, by its ›.
  wifi = function(t)
    if net.kind ~= "wifi" then return end

    local on = not t.on

    t.on, t.state = on, on and "Not connected" or "Off"
    pressed_at.wifi = sys.ticks()
    win.dirty = true

    local st, why = wifi.radio(on)

    if st then net.s = st end
    say(st and ("Wi-Fi " .. (on and "on" or "off")) or ("Wi-Fi not turned: " .. tostring(why)))
  end,

  bt = function(t)
    local on = not t.on

    t.on, t.state = on, on and "On" or "Off"
    pressed_at.bt = sys.ticks()
    win.dirty = true

    local st, why = bt.power(on)

    if st then blue.on = st.on end
    say(st and ("Bluetooth " .. (on and "on" or "off")) or ("Bluetooth not turned: " .. tostring(why)))
  end,

  -- The VPN on or off, through `vpn.lua` as Network's page and the
  -- Deskbar's key do; on, it is "Connecting" until `wgd` says it is up.
  vpn = function(t)
    local on = not t.on

    tunnel.state = on and "connecting" or "off"
    t.on, t.state = state_of("vpn")
    pressed_at.vpn = sys.ticks()
    win.dirty = true

    local st, why

    if on then st, why = vpn.on(tunnel.name) else st, why = vpn.off() end

    say(st and ("VPN " .. tunnel.name .. (on and " asked on" or " off"))
        or ("VPN not turned: " .. tostring(why)))
  end,

  -- Servers opens its window, as its › does: which servers a switch
  -- would start, on which ports, is the Servers window's to know.
  servers = function() launch("/Kosmos/Apps/servers.lua") end,

  dnd = function(t)
    dnd = not dnd
    t.on, t.state = state_of("dnd")
    win.dirty = true

    local ok, why = prefs.open("notifications"):set("dnd", dnd)

    say(ok ~= false and ("Do Not Disturb " .. (dnd and "on" or "off"))
        or ("Do Not Disturb not kept: " .. tostring(why)))
  end,

  -- After the panel has gone, so it is not in the picture: as Print
  -- Screen does, by the program of its own (`screenshot.lua`).
  shot = function()
    win:close()
    fs.send("/Running/wm", { type = "launch", program = "screenshot" })
    say("a screenshot asked for")
  end,
}

-- The ›: the window behind a tile - Wi-Fi's, Network on its Wi-Fi page
-- (W9a); a wired network's, Network as it opens.
local more_of = {
  wifi = function()
    launch("/Kosmos/Apps/network.lua", (net and net.kind == "wifi") and "wifi" or nil)
  end,
  bt = function() launch("/Kosmos/Apps/bluetooth.lua") end,
  vpn = function() launch("/Kosmos/Apps/network.lua", "vpn") end,
  servers = function() launch("/Kosmos/Apps/servers.lua") end,
}

for i, spec in ipairs(tile_specs) do
  local col, row = (i - 1) % 2, (i - 1) // 2
  local on, state = state_of(spec.id)

  tiles[spec.id] = root:add(ui.tile{
    x = PAD + col * (TILE_W + TILE_GAP), y = ty0 + row * (TILE_H + TILE_GAP),
    w = TILE_W, h = TILE_H, icon = spec.icon, name = spec.name, once = spec.once,
    on = on, state = state, more = spec.more,
    on_press = press[spec.id],
    on_more = more_of[spec.id],
  })
end

local order = {}

for _, spec in ipairs(tile_specs) do order[#order + 1] = spec.id end

say(("tiles %s; network %s, Bluetooth %s, VPN %s, servers %d"):format(table.concat(order, " "),
    net and ((net.kind == "wired") and ("wired " .. net.address) or ("wifi " .. net.s.state)) or "none",
    blue and (blue.on and "on" or "off") or "none",
    tunnel and (tunnel.name .. " " .. tunnel.state) or "none", serving))

win:add(root)

--
-- The keys: Escape closes it, and the arrows move between the controls on
-- a tile or a button - on a slider they move the slider, which takes them
-- first (`hig.md` 14).
--
local function step_focus(by)
  local list = win.frame:focusables()

  if #list == 0 then return end

  win.focus = ((win.focus or 1) - 1 + by) % #list + 1
  win.keyed = true
  win.dirty = true
end

function win:on_key(c)
  if c == 27 then
    win:close()
    return true
  end

  if c == -2 or c == -3 then step_focus(1) return true end
  if c == -1 or c == -4 then step_focus(-1) return true end

  return false
end

--
-- Every pass: what a slider asked for, sent once; once a second, what the
-- servers say now, so a change made elsewhere shows.
--
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local asked = sys.ticks()

win.on_frame = function()
  local changed = false

  if pending_volume then
    local ok, why = audio.set{ master = pending_volume }

    if not ok then say("volume refused: " .. tostring(why)) end
    pending_volume = nil
  end

  if pending_light then
    local now = backlight.set(pending_light)

    if not now then say("brightness refused") end
    pending_light = nil
  end

  if sys.ticks() - asked >= hz then
    asked = sys.ticks()

    -- The update's row, read again.
    if update then
      local u = packages.read_update(fs.read(packages.UPDATING))

      if u and (u.got ~= update.got or u.done ~= update.done) then
        update = u
        changed = true
      end
    end

    local l, m = volume_now()

    if l and volume and asked - moved_at > hz and (l ~= level or m ~= muted) then
      level, muted = l, m
      volume.value = l
      speaker.icon = m and "muted" or "sound"
      speaker.ink = m and theme.text_dim or theme.text
      changed = true
    end

    local d = dnd_now()

    if d ~= dnd then
      dnd = d
      tiles.dnd.on, tiles.dnd.state = state_of("dnd")
      changed = true
    end

    battery = battery_now() or battery

    -- The network and Bluetooth, unless a tile was pressed just now.
    if tiles.wifi and asked - (pressed_at.wifi or 0) > 2 * hz then
      net = network_now() or net
      local on, line_ = state_of("wifi")

      if on ~= tiles.wifi.on or line_ ~= tiles.wifi.state then
        tiles.wifi.on, tiles.wifi.state = on, line_
        changed = true
      end
    end

    if tiles.vpn and asked - (pressed_at.vpn or 0) > 2 * hz then
      tunnel = vpn_now() or tunnel
      local on, line_ = state_of("vpn")

      if on ~= tiles.vpn.on or line_ ~= tiles.vpn.state then
        tiles.vpn.on, tiles.vpn.state = on, line_
        changed = true
      end
    end

    serving = servers_now()

    do
      local on, line_ = state_of("servers")

      if on ~= tiles.servers.on or line_ ~= tiles.servers.state then
        tiles.servers.on, tiles.servers.state = on, line_
        changed = true
      end
    end

    if tiles.bt and asked - (pressed_at.bt or 0) > 2 * hz then
      blue = bluetooth_now() or blue
      local on, line_ = state_of("bt")

      if on ~= tiles.bt.on or line_ ~= tiles.bt.state then
        tiles.bt.on, tiles.bt.state = on, line_
        changed = true
      end
    end
  end

  return changed
end

win:focus_on(tiles[tile_specs[1].id])
win:run()
say("closed")
