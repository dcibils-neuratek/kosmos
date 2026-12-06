-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon network
-- kosmos: name Network
-- kosmos: section System
-- kosmos: about Wired, Wi-Fi and VPN: what this machine is on and how to change it
-- kosmos: needs network vpn
-- kosmos: opens conf
-- What this machine is on the network, and how to change it.
--
--   wm network
--   wm network:vpn                  open on the VPN page
--   wm network:/Home/Downloads/x.conf   a provider's file, to add
--
-- Two pages, as `docs/vpn.html` draws them (`docs/vpn.md` V5): **Ethernet**,
-- the card, its addresses and a way to try them - a settings window that
-- writes a file and tells the thing that cares, so the change takes effect
-- now *and* survives a reboot - and **VPN**, every VPN this machine keeps,
-- the switch that is the one way to turn one on, and how the one that is
-- on is going.
--
-- **The device list is one row long and that is not a placeholder.** This
-- machine has one network card, `hal_net_init` takes the first one it finds,
-- and a list that offered a choice between one thing would be an interface
-- pretending to a generality the system does not have. It shows what was
-- found; when there are two cards, choosing between them is a real feature
-- with a real question behind it - which one is the default route - and it
-- can be built then.
--
-- **A VPN's private key is never in this window**: a provider's file is
-- read, its key handed to `wgd`'s keyring door through `/Network/VPN` and
-- the rest kept in `/Home/Preferences/VPN` (`vpn.lua`), and all that is
-- shown of the pair after is the public half. `kosmos: needs vpn` is what
-- hands this window that door, and only because the image serves it.

local ui = use("/Kosmos/Libraries/ui.lua")
local hardware = use("/Kosmos/Libraries/hardware.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme
local L = ui.layout

local W, H = 760, 560
local SIDE = 190

local prefs = use("/Kosmos/Libraries/prefs.lua")

local win, err = ui.window{ title = "Network", w = W, h = H, x = 140, y = 90,
                            header = true }

if not win then
  print("network: " .. tostring(err))
  return
end

--------------------------------------------------------------------------
-- Addresses, between four bytes and four numbers.
--
-- The protocol carries bytes in the order they go on the wire; a person
-- writes them with dots. The conversion is a program's, not the stack's,
-- for the reason `ping` gives: text is a presentation, and a stack that
-- parsed dotted quads would be deciding how somebody else writes an
-- address. Every program that writes one shares `ipv4.lua` for it.
--------------------------------------------------------------------------

local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local function mac_text(bytes)
  if type(bytes) ~= "string" or #bytes ~= 6 then return "unknown" end

  local out = {}

  for i = 1, 6 do out[i] = ("%02x"):format(bytes:byte(i)) end

  return table.concat(out, ":")
end

--------------------------------------------------------------------------

local info = fs.net_info("/Network")

-- Which card, from the bus. See `/Kosmos/Libraries/hardware.lua` for why it is not the
-- name of the driver.
local driven, undriven = hardware.network(sys.bus())

-- What the window was opened on: a page, or a provider's file to add.
local opened = files.words(args)[1]
local page = (opened == "vpn" or (opened and opened:lower():match("%.conf$"))) and "vpn"
             or "ethernet"

--------------------------------------------------------------------------
-- The window: the pages on the left, a page of cards on the right, as
-- Preferences and Servers are.
--------------------------------------------------------------------------

--
-- A header a page: each has its own verbs at the right - Apply and the
-- dots for the card, Add from file and the dots for the VPNs - and the one
-- not shown is hidden, as a header's controls are fixed when it is made.
--
local heads = {}
local header                        -- the page's, as it is shown
local cards = ui.cards{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head, width = 520 }

local rebuild                       -- forward: the list calls it

local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2,
                         items = { { id = "ethernet", name = "Ethernet", icon = "wired" },
                                   { id = "vpn", name = "VPN", icon = "shield" } },
                         selected = page,
                         on_select = function(_, id)
                           page = id
                           rebuild()
                         end }

local side_ground = ui.view{ x = 0, y = 0, w = SIDE, h = H }

function side_ground:draw(g)
  g:fill(0, 0, self.w, self.h, "panel")
  g:fill(self.w - 1, 0, 1, self.h, theme.line_soft)
  g:text(L.head_in, (L.head - 1 - gfx.height("title")) // 2, "Network",
         theme.text, nil, "title")
end

--
-- What the last thing done said, under the cards where the drawings put a
-- page's note: 10 below the last card, in the dim `ui` face.
--
local status = ui.label{ x = SIDE + L.page_side + 3, y = H - 40,
                         w = W - SIDE - 2 * L.page_side - 3, text = "",
                         color = "text_dim", role = "ui" }

win:add(side_ground)
win:add(side)
win:add(cards)
win:add(status)
local function head_for(id, right)
  heads[id] = ui.header{ x = SIDE, y = 0, w = W - SIDE, title = "", title_bar = true,
                         right = right }
  heads[id].hidden = true
  win:add(heads[id])
end

--------------------------------------------------------------------------
-- Ethernet: the card, as facts rather than as a control, and its
-- addresses.
--------------------------------------------------------------------------

--
-- Every line here is something the machine found out rather than something
-- a person chose, so none of it is editable. A settings window that lets you
-- type a MAC address is a settings window that lies about what it can do.
--
local function device_row()
  if not info or not info.card then
    -- A controller found and not driven is not "no card", and on a laptop
    -- with an Ethernet port that is the case this row is most likely to say.
    return { label = undriven[1]
                     and ("No driver for " .. undriven[1].name)
                     or "No network card found",
             note = undriven[1] and ("at " .. undriven[1].place
                                     .. ", so nothing below will do anything")
                    or "nothing below will do anything" }
  end

  return { label = driven[1] and driven[1].name or "A card the bus did not list",
           note = ("%s · %s · MTU %d")
                  :format(driven[1] and driven[1].place or "?",
                          mac_text(info.mac), info.mtu or 0) }
end

local saved = prefs.read("network")

local function field(value)
  return ui.field{ w = 190, text = value or "" }
end

-- What the stack has, and what was saved when it has none.
local address = field(ipv4.text(info and info.address, saved.address or ""))
local netmask = field(ipv4.text(info and info.netmask, saved.netmask or ""))
local gateway = field(ipv4.text(info and info.gateway, saved.gateway or ""))

--
-- **The name server**: the stack resolves names through it (`NET_OP_RESOLVE`),
-- and init applies the saved one at boot. Apply hands it to the stack with
-- the rest - until 0.11 it did not, and Apply switched name resolution off
-- until the next boot, under a note that said there was no resolver.
--
local dns = field(saved.dns or "10.0.2.3")

local function collect()
  local a, m, g = ipv4.bytes(address.text), ipv4.bytes(netmask.text),
                  ipv4.bytes(gateway.text)
  local d = ipv4.bytes(dns.text)

  if not a then return nil, "the address is not four numbers and three dots" end
  if not m then return nil, "the netmask is not four numbers and three dots" end
  if not g then return nil, "the gateway is not four numbers and three dots" end
  if not d then return nil, "the name server is not four numbers and three dots" end

  return a, m, g, d
end

--
-- Apply, and then save.
--
-- In that order, and it matters: a setting that could not be applied should
-- not be the one the machine boots with next time.
--
local function apply(and_save)
  local a, m, g, d = collect()

  if not a then
    status.text = m
    return
  end

  local ok, why = fs.net_configure("/Network", a, m, g, d)

  if not ok then
    status.text = "the stack refused it: " .. tostring(why)
    return
  end

  info = fs.net_info("/Network")

  if not and_save then
    status.text = "applied, until the next reboot"
    return
  end

  local put, werr = prefs.write("network", {
    address = address.text:match("^%s*(.-)%s*$"),
    netmask = netmask.text:match("^%s*(.-)%s*$"),
    gateway = gateway.text:match("^%s*(.-)%s*$"),
    dns     = dns.text:match("^%s*(.-)%s*$"),
  })

  status.text = put and "applied, and saved for next time"
                or ("applied, but not saved: " .. tostring(werr))
end

--
-- And a way to find out whether any of it worked.
--
-- One echo to the gateway, which is the first thing that can be wrong and
-- the only address the machine is certain to have been told about. A
-- settings window with no way to test the setting sends people to a prompt.
--
local function test_gateway()
  local a = ipv4.bytes(gateway.text)

  if not a then
    status.text = "the gateway is not an address"
    return
  end

  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local reply, why, said = fs.ping("/Network", a, 1, "kosmos network settings test")

  if reply then
    local us = reply.ticks * 1000000 // hz

    status.text = ("the gateway answered in %d.%03d ms")
                  :format(us // 1000, us % 1000)
  else
    status.text = "no answer from the gateway: " .. (said or tostring(why))
  end
end

local ethernet_more = ui.iconbutton{ icon = "more" }

ethernet_more.on_click = function()
  win:open_menu(win.origin_x + SIDE + ethernet_more.x, win.origin_y + L.head, {
    { text = "Save", on_choose = function() apply(true) end },
    { text = "Test gateway", on_choose = test_gateway },
  })
end

head_for("ethernet", { ui.button{ text = "Apply", go = true,
                                  on_click = function() apply(false) end },
                       ethernet_more })

local function page_ethernet()
  header.title = "Ethernet"
  header.sub = driven[1] and driven[1].name or "no card"

  if not info or not info.card then
    status.text = "there is no card; these settings will not take effect"
  end

  return {
    { name = "Device", rows = { device_row() } },
    { name = "Addresses", rows = {
        { label = "Address", control = address },
        { label = "Netmask", control = netmask },
        { label = "Gateway", control = gateway },
        { label = "DNS", control = dns } } },
  }
end

--------------------------------------------------------------------------
-- VPN (`docs/vpn.md` V5, `docs/vpn.html`): the VPNs kept, each with the
-- switch that turns it on; the one on, or the first, in full; and the two
-- things this machine decides about it.
--------------------------------------------------------------------------

local vpn, wgconf = nil, nil

do
  local ok, got = pcall(use, "/Kosmos/Libraries/vpn.lua")

  vpn = ok and got or nil
  wgconf = use("/Kosmos/Libraries/wgconf.lua")
end

local kept, st = {}, nil          -- the VPNs kept, and `wgd`'s last answer
local showing = nil               -- the name whose details are shown
local sheet = nil
local said = ""                   -- what the last thing done on this page said

local function now_unix() return (fs.read("/Devices/clock") or {}).epoch or 0 end

local function ago(seconds)
  if seconds < 90 then return seconds .. " seconds" end
  if seconds < 3600 then return (seconds // 60) .. " min" end
  return ("%d h %d min"):format(seconds // 3600, seconds % 3600 // 60)
end

local function through(conf)
  return wgconf.full(conf) and "Everything"
         or ("Only " .. table.concat(wgconf.networks(conf), ", "))
end

-- What a VPN is doing, in the drawing's words: Connected, Connecting,
-- Down - blocked, Off.
local function state_of(name)
  if not st or st.name ~= name or st.state == "off" then return "Off" end
  if st.state == "up" then
    return "Connected" .. (st.since_unix > 0 and (", " .. ago(math.max(0, now_unix() - st.since_unix))) or "")
  end
  if st.kill_switch and st.problem then return "Down - blocked" end
  return "Connecting"
end

local function listen()
  if not vpn then return end

  kept = vpn.list()
  st = vpn.status()
end

local function switch_for(v)
  local on = st and st.name == v.name and st.state ~= "off"

  return ui.switch{ on = on, disabled = v.broken ~= nil,
                    on_change = function(_, want)
                      if want then
                        local r, why = vpn.on(v.name)

                        said = r and (v.name .. " asked on") or tostring(why)
                        print("network: vpn " .. v.name .. (r and " asked on" or (" not on: " .. tostring(why))))
                      else
                        vpn.off()
                        said = v.name .. " off"
                        print("network: vpn " .. v.name .. " off")
                      end

                      showing = v.name
                      listen()
                      rebuild()
                    end }
end

local function find(name)
  for _, v in ipairs(kept) do
    if v.name == name then return v end
  end
end

-- A choice of this machine's, kept in the VPN's file as it changes.
local function choice(v, key)
  return ui.switch{ on = v.conf[key] == true or (key == "kill_switch" and v.conf[key] ~= false),
                    on_change = function(_, on)
                      v.conf[key] = on
                      local ok, why = vpn.save(v.name, v.conf)

                      said = ok and "" or ("not kept: " .. tostring(why))
                      print(("network: vpn %s %s %s"):format(v.name, key, tostring(on)))
                    end }
end

--
-- **Add from file**: what the file says, shown before it is kept, and a
-- name for it - the file's, unless changed. The private key is named and
-- never shown: "Kept in the keyring", once Add is pressed.
--
local function add_from(path)
  local text = fs.read(path)
  local conf, why = wgconf.read(type(text) == "string" and text or nil)

  if not conf then
    said = files.label({ name = path:match("[^/]+$") or path }) .. ": " .. tostring(why)
    print("network: vpn file refused: " .. tostring(why))
    rebuild()
    return
  end

  if not conf.private then
    said = "that file has no PrivateKey; New... makes one for a server of your own"
    rebuild()
    return
  end

  local SW, SH = 470, 400

  sheet = ui.sheet{ title = "Add from file", w = SW, h = SH,
                    on_close = function() sheet = nil end }

  local name = ui.field{ x = 150, y = 72, w = SW - 168, h = 26, text = vpn.name_from(path) }
  local y = 108

  sheet:put(ui.label{ x = 18, y = 18, w = SW - 36, text = "Add from file", role = "heading" })
  sheet:put(ui.label{ x = 18, y = 42, w = SW - 36, color = "text_dim", role = "ui",
                      text = "From " .. path .. ". The file can be thrown away once it is added." })
  sheet:put(ui.label{ x = 18, y = 76, w = 120, text = "Name", color = "text_dim" })
  sheet:put(name)

  local function line(label, value)
    sheet:put(ui.label{ x = 18, y = y, w = 120, text = label, color = "text_dim" })
    sheet:put(ui.label{ x = 150, y = y, w = SW - 168, text = ui.fitted(value, SW - 168, "ui") })
    y = y + 26
  end

  line("Private key", "Kept in the keyring")
  line("Address", ipv4.text(conf.address) .. "/" .. conf.prefix)
  line("DNS", conf.dns and ipv4.text(conf.dns) or "the network's own")
  line("Server's key", wgconf.key(conf.peer))
  line("Server", conf.host .. ":" .. conf.port)
  line("Through it", through(conf) .. (wgconf.full(conf) and " - everything" or ""))
  line("Keepalive", (conf.keepalive or 0) > 0 and ("Every " .. conf.keepalive .. " seconds") or "Off")

  if #conf.ignored > 0 then
    sheet:put(ui.label{ x = 18, y = y + 4, w = SW - 36, color = "text_dim", role = "ui",
                        text = ui.fitted("Left out: " .. table.concat(conf.ignored, "; "), SW - 36, "ui") })
  end

  local function add()
    local as = name.text:match("^%s*(.-)%s*$")

    if find(as) then
      said = "there is a VPN called " .. as .. " already"
      print("network: vpn not added: " .. said)
      sheet:close()
      rebuild()
      return
    end

    local got, public = vpn.import(text, as)

    if got then
      said = as .. " added; its private key is in the keyring"
      showing = as
      print("network: vpn added " .. as .. ", public " .. wgconf.key(public))
    else
      said = "not added: " .. tostring(public)
      print("network: vpn not added: " .. tostring(public))
    end

    sheet:close()
    listen()
    rebuild()
  end

  sheet:put(ui.button{ x = SW - 18 - 96, y = SH - 44, w = 96, h = 26, text = "Add", go = true,
                       on_click = add })
  sheet:put(ui.button{ x = SW - 18 - 96 - 104, y = SH - 44, w = 96, h = 26, text = "Cancel",
                       on_click = function() sheet:close() end })
  win:add(sheet)
  win:focus_on(name)
  print("network: vpn file read, " .. conf.host .. ":" .. conf.port .. ", " .. through(conf))
end

-- The panel hands back its window and the caller runs it, as every other
-- caller does: dropped, nothing collected its events, it never drew, and
-- the window manager closed it as not answering - Network with it (the
-- M700, 2 December 2026).
local function choose_file()
  local chooser = use("/Kosmos/Libraries/panel.lua").open{
    start = "/Home/Downloads", title = "Add a VPN from its file",
    filter = function(n) return n:lower():match("%.conf$") end,
    on_choose = function(path) add_from(path) end,
  }

  if chooser then chooser:run() end
end

--
-- **New**, for a server of your own: the server's key, where it is, this
-- machine's address inside it and what goes through. The key pair is made
-- when Add is pressed - `wgd` makes it and keeps it, under the name - and
-- the public half shown then, to give the server.
--
local function new_vpn()
  local SW, SH = 470, 330

  sheet = ui.sheet{ title = "New VPN", w = SW, h = SH, on_close = function() sheet = nil end }

  sheet:put(ui.label{ x = 18, y = 18, w = SW - 36, text = "New VPN", role = "heading" })
  sheet:put(ui.label{ x = 18, y = 42, w = SW - 36, color = "text_dim", role = "ui",
                      text = "A server of your own. A key pair is made on this machine when you add it." })

  local y, fields = 74, {}

  local function ask(key, label, hint, text)
    sheet:put(ui.label{ x = 18, y = y + 4, w = 120, text = label, color = "text_dim" })
    fields[key] = ui.field{ x = 150, y = y, w = SW - 168, h = 26, text = text or "", hint = hint }
    sheet:put(fields[key])
    y = y + 34
  end

  ask("name", "Name", "Home")
  ask("peer", "Server's key", "from the server's wg show")
  ask("server", "Server", "203.0.113.7:51820")
  ask("address", "Address", "10.8.0.2/32")
  ask("allowed", "Through it", "0.0.0.0/0 is everything", "0.0.0.0/0")

  local function add()
    local v = {}

    for k, f in pairs(fields) do v[k] = f.text:match("^%s*(.-)%s*$") end

    local conf, why = wgconf.read(table.concat({
      "[Interface]", "Address = " .. v.address,
      "[Peer]", "PublicKey = " .. v.peer, "Endpoint = " .. v.server, "AllowedIPs = " .. v.allowed,
    }, "\n"))

    if not conf then
      said = "not added: " .. tostring(why)
    elseif find(v.name) then
      said = "there is a VPN called " .. v.name .. " already"
    else
      local made, public = vpn.make(v.name, conf)

      said = made and ("Give the server this machine's public key: " .. wgconf.key(public))
             or ("not added: " .. tostring(public))
      showing = made and v.name or showing
    end

    print("network: vpn new - " .. said)
    sheet:close()
    listen()
    rebuild()
  end

  sheet:put(ui.button{ x = SW - 18 - 96, y = SH - 44, w = 96, h = 26, text = "Add", go = true,
                       on_click = add })
  sheet:put(ui.button{ x = SW - 18 - 96 - 104, y = SH - 44, w = 96, h = 26, text = "Cancel",
                       on_click = function() sheet:close() end })
  win:add(sheet)
  win:focus_on(fields.name)
end

local function remove_shown()
  local v = find(showing)

  if not v then return end

  local ok, why = vpn.remove(v.name)

  said = ok and (v.name .. " removed, its key forgotten") or tostring(why)
  print("network: vpn " .. said)
  showing = nil
  listen()
  rebuild()
end

local vpn_more = ui.iconbutton{ icon = "more" }

vpn_more.on_click = function()
  win:open_menu(win.origin_x + SIDE + vpn_more.x, win.origin_y + L.head, {
    { text = "New...", on_choose = new_vpn },
    { text = "Remove " .. tostring(showing or ""), disabled = not find(showing),
      on_choose = remove_shown },
  })
end

head_for("vpn", { ui.button{ text = "Add from file...", on_click = choose_file }, vpn_more })

local function page_vpn()
  header.title = "VPN"
  header.sub = st and st.state ~= "off" and (st.name .. " " .. state_of(st.name):lower())
               or "One VPN on at a time"

  if not vpn then
    status.text = "this window was not handed the VPN"
    return {}
  end

  if not st then
    status.text = "the VPN is not answering"
  end

  -- Shown: the one on, else the one last touched, else the first.
  local on = st and st.state ~= "off" and find(st.name)
  local shown = on or find(showing) or kept[1]

  showing = shown and shown.name

  local rows = {}

  for _, v in ipairs(kept) do
    rows[#rows + 1] = {
      label = v.name,
      note = v.broken and ("A file that does not read: " .. v.broken)
             or ("%s, through %s:%d · %s"):format(through(v.conf), v.conf.host, v.conf.port,
                                                  state_of(v.name)),
      control = switch_for(v),
    }
  end

  if #rows == 0 then
    rows[1] = { label = "No VPN yet",
                note = "Add from file... takes the .conf a provider gives you; New... is for a server of your own" }
  end

  local groups = { { name = "VPNs", rows = rows } }

  if shown and shown.conf then
    local c, live = shown.conf, st and st.name == shown.name and st.state ~= "off"
    local details = {
      { label = "Server", value = ("%s, port %d"):format(
          live and st.endpoint and ipv4.given(st.endpoint) and ipv4.text(st.endpoint) or c.host, c.port) },
      { label = "This machine in it", value = ipv4.text(c.address) },
      { label = "Names asked of", value = c.dns and (ipv4.text(c.dns) .. ", through it") or "the network's own" },
    }

    if live then
      local now = now_unix()

      details[#details + 1] = { label = "Last handshake",
        value = st.handshake_unix > 0 and (ago(math.max(0, now - st.handshake_unix)) .. " ago") or "not yet" }
      details[#details + 1] = { label = "Sent", value = files.size(st.tx_bytes) }
      details[#details + 1] = { label = "Received", value = files.size(st.rx_bytes) }
    end

    groups[#groups + 1] = { name = shown.name, rows = details }
    groups[#groups + 1] = { name = "What goes through it", rows = {
      { label = through(c), note = wgconf.full(c) and "every address but the VPN's server's own"
                                   or "the rest of the network as it was" },
      { label = "Block traffic when the VPN is down",
        note = "Nothing leaves this machine, except to the VPN's server, until it is back.",
        control = choice(shown, "kill_switch") },
      { label = "On again when Kosmos starts",
        note = "If it was on when the machine went down.",
        control = choice(shown, "at_start") },
    } }
  end

  -- What to say under the cards: what was just done, the blocked state in
  -- the drawing's words, or the stack's honest limit.
  if said ~= "" then
    status.text = said
  elseif st and st.state ~= "off" and st.state ~= "up" and st.kill_switch then
    status.text = ("Nothing is leaving this machine except handshakes to the VPN's server, "
                   .. "because Block traffic when the VPN is down is on. %d packets held back.")
                  :format(st.killed)
  elseif st and st.state == "up" then
    status.text = "Connections opened before the VPN came on stay outside it until they close."
  else
    status.text = ""
  end

  return groups
end

--------------------------------------------------------------------------

local PAGES = { ethernet = page_ethernet, vpn = page_vpn }
local shown_state = nil

rebuild = function()
  for id, h in pairs(heads) do h.hidden = (id ~= page) end
  header = heads[page]
  status.text = ""
  cards:set(PAGES[page]())
  status.y = math.min(H - 30, L.head + (cards.content_h or 0) + 10)
end

-- What the VPN page shows changing, so it is made again only then: a
-- field being typed in keeps its place.
local function vpn_state()
  if not st then return "none" end

  local names = {}

  for _, v in ipairs(kept) do names[#names + 1] = v.name end

  return table.concat({ st.state, st.name, st.handshakes, st.killed, st.since_unix,
                        table.concat(names, ","), tostring(st.problem) }, "|")
end

local last = 0

function win:on_frame()
  self.poll_wait_ticks = 125

  if page ~= "vpn" or sheet then return false end

  local now = sys.ticks()
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  if now - last < hz then return false end

  last = now
  listen()

  local state = vpn_state()

  if state ~= shown_state then
    if shown_state and st then
      local name = (st.name and st.name ~= "") and (st.name .. " ") or ""
      print("network: vpn " .. name .. st.state)
    end
    shown_state = state
    rebuild()
    return true
  end

  return false
end

listen()
shown_state = vpn_state()
rebuild()

if opened and opened:lower():match("%.conf$") then
  add_from(files.abs(opened, cwd))
end

print(("network: open on %s, %d VPNs kept"):format(page, #kept))
win:run()
