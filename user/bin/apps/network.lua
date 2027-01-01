-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon network
-- kosmos: name Network
-- kosmos: words network
-- kosmos: says {kind}, password not saved | No link | full duplex | half duplex
-- kosmos: section System
-- kosmos: about Wired, Wi-Fi and VPN: what this machine is on and how to change it
-- kosmos: needs network vpn firewall keyring-wifi wifi
-- kosmos: opens conf
-- kosmos: place connections | Connections | adapters in use order internet online
-- kosmos: place ethernet | Ethernet | cable wired address router dns
-- kosmos: place wifi | Wi-Fi | wireless internet
-- kosmos: place vpn | VPN | wireguard private
-- kosmos: folders Preferences/network, Preferences/VPN, Preferences/vpn-on
-- What this machine is on the network, and how to change it.
--
--   wm network
--   wm network:ethernet             open on the cable's page
--   wm network:vpn                  open on the VPN page
--   wm network:wifi                 open on the Wi-Fi page
--   wm network:"wifi Kosmos WPA2"   and the password sheet for that network
--   wm network:/Home/Downloads/x.conf   a provider's file, to add
--
-- **Connections** first, every adapter and which one is in use
-- (`docs/netadapters.html`, `connview.lua`), then a page a kind, as `docs/vpn.html` and `docs/wifi.html` draw them (`docs/vpn.md`
-- V5, `docs/wifi.md` W9a): **Wi-Fi** between the other two, drawn below
-- with its own section; **Ethernet**,
-- the card, its addresses and a way to try them - a settings window that
-- writes a file and tells the thing that cares, so the change takes effect
-- now *and* survives a reboot - and **VPN**, every VPN this machine keeps,
-- the switch that is the one way to turn one on, and how the one that is
-- on is going.
--
-- **A VPN's private key is never in this window**: a provider's file is
-- read, its key handed to `wgd`'s keyring door through `/Network/VPN` and
-- the rest kept in `/Home/Preferences/VPN` (`vpn.lua`), and all that is
-- shown of the pair after is the public half. `kosmos: needs vpn` is what
-- hands this window that door, and only because the image serves it.

local ui = use("/Kosmos/Libraries/ui.lua")
local tr = ui.words("network")
local hardware = use("/Kosmos/Libraries/hardware.lua")
local files = use("/Kosmos/Libraries/files.lua")
local theme = ui.theme
local L = ui.layout

local W, H = 800, 620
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

-- What the window was opened on: a page, a network to join on the Wi-Fi
-- page (quick settings' list, for one that needs its password), or a
-- provider's file to add.
local opened, opened_rest = files.words(args, 1)
opened = opened[1]
local page = (opened == "vpn" or (opened and opened:lower():match("%.conf$"))) and "vpn"
             or (opened == "wifi" or opened == "ethernet") and opened or "connections"
local join_on_open = opened == "wifi" and opened_rest ~= "" and opened_rest or nil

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

-- Wi-Fi between Ethernet and VPN (`docs/wifi.html`, question 1), each
-- with what it is doing at its right ("Joined"), as the drawing has them.
local side = ui.sidebar{ x = 0, y = L.head + 2, w = SIDE - 1, h = H - L.head - 2,
                         name = "Pages",
                         items = { { id = "connections", name = "Connections", icon = "lan" },
                                   { id = "ethernet", name = "Ethernet", icon = "wired" },
                                   { id = "wifi", name = "Wi-Fi", icon = "wifi" },
                                   { id = "vpn", name = "VPN", icon = "shield" },
                                   { gap = true },
                                   { id = "firewall", name = "Firewall\u{2026}", icon = "secure" } },
                         selected = page,
                         on_select = function(self, id)
                           -- A window of its own; this one stays on its page.
                           if id == "firewall" then
                             self.selected = page
                             fs.send("/Running/wm", { type = "launch", program = "firewall" })
                             return
                           end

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
-- Connections (`docs/netadapters.html`): what is heard of every adapter, on
-- the window's own clock, and what the other pages show of it.
--------------------------------------------------------------------------

local conn = { last = 0, notes = {} }

conn.lib = use("/Kosmos/Libraries/connections.lua")
conn.ASK = [[return use("/Kosmos/Libraries/connections.lua").look()]]

conn.ASK_ORDER = [[local order = ...
local ok, why = fs.net_order("/Network", order)
if not ok then return nil, why end
local prefs = use("/Kosmos/Libraries/prefs.lua")
local saved = prefs.read("network")
saved.order = table.concat(order, " ")
local put, pwhy = prefs.write("network", saved)
return true, not put and tostring(pwhy) or nil]]

-- The cable in use, or the first one there is: its name, its model as the
-- bus or the USB port names it, and its hardware address.
function conn.cable()
  local at

  for _, a in ipairs(conn.look and conn.look.adapters or {}) do
    if a.kind ~= "wifi" and (not at or a.in_use) then at = a end
  end

  if not at then return nil end

  local model

  if at.kind == "usb" then
    model = conn.look.usb_name
  else
    for _, d in ipairs(driven) do
      if not d.radio and not model then model = d.name end
    end
  end

  return { kind = at.kind, name = conn.lib.NAMES[at.kind], model = model or conn.lib.NAMES[at.kind],
           mac = at.mac, in_use = at.in_use }
end

-- What a page starts with: whether what it is about carries this computer.
function conn.band(id)
  local note = conn.notes[id]
  local cable = id == "ethernet"

  if note == "In use" then
    return "In use", cable and "Everything goes through this cable." or "Everything goes through Wi-Fi."
  end

  if note == "No internet" then
    return note, cable
                 and "The cable is connected, but it can't reach the internet. Kosmos uses it again when it can."
                 or "Wi-Fi is connected, but it can't reach the internet. Kosmos uses it again when it can."
  end

  if note == "Ready" then
    return "Ready", cable and "Wi-Fi is in use. The cable takes over if Wi-Fi loses its network."
                    or "The cable is in use. Wi-Fi takes over if you unplug it."
  end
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
  local here = conn.cable()

  if here then
    return { label = here.model,
             note = ("%s · %s · MTU %d"):format(tr(here.name), mac_text(here.mac), info and info.mtu or 0) }
  end

  if not info or not info.card then
    -- A controller found and not driven is not "no card", and on a laptop
    -- with an Ethernet port that is the case this row is most likely to say.
    return { label = undriven[1]
                     and tr("No driver for {card}", { card = undriven[1].name })
                     or "No network card found",
             note = undriven[1] and tr("At {place}, so nothing below will do anything",
                                       { place = undriven[1].place })
                    or "Nothing below will do anything" }
  end

  return { label = driven[1] and driven[1].name or "A card the bus did not list",
           note = ("%s · %s · MTU %d")
                  :format(driven[1] and driven[1].place or "?",
                          mac_text(info.mac), info.mtu or 0) }
end

--
-- **What is kept for the cable** (6 December 2026, `docs/netsettings.html`),
-- in `/Home/Preferences/network`, every choice a word that says what it
-- does: `ipv4` "dhcp" or "manual", the address, netmask and router typed,
-- `gateway_from` and `dns_from` "dhcp" or "own", the DNS servers, and
-- `wired = "off"`. `ipv4.settings` reads it into what the stack takes, and
-- init reads it at boot by the same rules. A file from before the words
-- named an address and was used as given, so it opens as Manually.
--
local saved = prefs.read("network")

saved.ipv4 = saved.ipv4 or (saved.address and "manual") or "dhcp"
saved.dns_from = saved.dns_from or ((saved.address and saved.dns) and "own") or "dhcp"
saved.gateway_from = saved.gateway_from or "dhcp"

local function field(value, name)
  return ui.field{ w = 190, text = value or "", name = name }
end

-- What the stack has, and what was saved when it has none.
local address = field(ipv4.text(info and info.address, saved.address or ""), "Address")
local netmask = field(ipv4.text(info and info.netmask, saved.netmask or "255.255.255.0"), "Netmask")
local gateway = field(ipv4.text(info and info.gateway, saved.gateway or ""), "Router")

--
-- **The DNS servers**, up to four with commas between them, the first one
-- asked (`NET_OP_RESOLVE`) - your own with DHCP as well as with an address
-- typed, as macOS and Windows have them.
--
local dns = field(saved.dns or "", "DNS servers")

local function trimmed(f) return f.text:match("^%s*(.-)%s*$") end

--
-- **Ethernet never waits on the stack**: everything it asks goes to the
-- window's worker (`win:ask`, `docs/nowait.md`), as Wi-Fi's does. What it
-- shows meanwhile is what it last heard, painted at the click with the
-- change the click makes, and corrected by the answer after.
--
local NET_ASK_INFO = [[return fs.net_info("/Network")]]

-- The settings kept, applied: the stack told first, so a setting it will
-- not take is not the one the machine starts with next time.
local NET_ASK_APPLY = [[local saved = ...
local s, why = use("/Kosmos/Libraries/ipv4.lua").settings(saved)
if not s then return nil, why end
local ok, nwhy = fs.net_ifconfig("/Network", "wired", s)
if not ok then return nil, tostring(nwhy) end
local put, pwhy = use("/Kosmos/Libraries/prefs.lua").write("network", saved)
return fs.net_info("/Network"), not put and tostring(pwhy) or nil]]

local NET_ASK_LINK = [[local a = ...
local ok, why = fs.net_link("/Network", "wired", a.on)
if not ok then return nil, why end
local put, pwhy = use("/Kosmos/Libraries/prefs.lua").write("network", a.saved)
return fs.net_info("/Network"), not put and tostring(pwhy) or nil]]

local NET_ASK_RENEW = [[local ok, why = fs.net_dhcp("/Network")
if not ok then return nil, why end
return fs.net_info("/Network")]]

local eth = {
  said = "",                        -- what the last thing done said
  asking = false,                   -- an INFO on its way
  last = 0,                         -- when it was last asked, in counter ticks
  shown = nil,                      -- the facts as last drawn and printed
}

local function eth_off() return info and info.wired_off == true end

-- Took in what the stack said, and painted it if it changed.
local function eth_heard(got)
  if type(got) ~= "table" then return end

  info = got

  local now = ("%s %s %s %s off=%s link=%s"):format(tostring(info.iface), ipv4.text(info.address, "none"),
                                                    tostring(info.addressed_by), ipv4.text(info.dns, "none"),
                                                    tostring(info.wired_off),
                                                    (tostring(hardware.link_words(info.wired_link)):gsub(" ", "_")))
  local drawn = now .. " " .. ipv4.text(info.gateway, "") .. " " .. ((info.lease_left or 0) // 60)

  if now ~= eth.shown then
    eth.shown = now
    print("network: ethernet now " .. now)
  end

  -- Made again only when what it draws changed - the lease's minutes
  -- among it - so a field being typed in keeps its place.
  if drawn ~= eth.drawn then
    eth.drawn = drawn
    if page == "ethernet" then rebuild() end
  end
end

local function eth_say(text)
  eth.said = text or ""
  status.text = eth.said
  win.dirty = true
end

local words_fill = use("/Kosmos/Libraries/words.lua").fill

-- `what` is the sentence for when it fails, with `{why}` in it.
local function eth_ask(code, arg, what)
  win:ask(code, arg, function(got, why)
    if got then
      eth_say(why and tr("It works now, but Kosmos couldn't save it: {why}", { why = why }) or eth.said)
      eth_heard(got)
    else
      eth_say(tr(what, { why = tr(tostring(why)) }))
      print("network: ethernet " .. words_fill(what, { why = tostring(why) }))
      eth.last = 0                  -- and look again at once
    end
  end, "ethernet")
end

--
-- The settings in the fields, into what is kept - nil and why when a field
-- is not an address. Only what the choices show is read: an address typed
-- under Manually and then left by Automatically is kept, unused.
--
local function collect()
  local want = {}

  for k, v in pairs(saved) do want[k] = v end

  if want.ipv4 == "manual" then
    want.address, want.netmask, want.gateway = trimmed(address), trimmed(netmask), trimmed(gateway)
  elseif want.gateway_from == "own" then
    want.gateway = trimmed(gateway)
  end

  if want.dns_from == "own" then want.dns = trimmed(dns) end

  local ok, why = ipv4.settings(want)

  if not ok then return nil, why end

  return want
end

--
-- **Apply**: the stack told and the choice kept, in that order, and in one
-- press - a setting that could not be applied should not be the one the
-- machine boots with next time. Said at once; the worker's answer after.
--
local function apply()
  local want, why = collect()

  if not want then
    eth_say(why)
    print("network: ethernet not applied: " .. tostring(why))
    return
  end

  saved = want
  eth_say(saved.ipv4 == "dhcp" and "Asking for an address\u{2026}" or "Applying\u{2026}")
  print("network: ethernet apply " .. saved.ipv4
        .. (saved.ipv4 == "manual" and (" " .. saved.address) or "")
        .. (saved.dns_from == "own" and (" dns " .. saved.dns) or "")
        .. (saved.gateway_from == "own" and saved.ipv4 == "dhcp" and (" router " .. saved.gateway) or ""))
  eth_ask(NET_ASK_APPLY, saved, "Couldn't apply it: {why}")
end

--
-- A choice that needs nothing typed is applied as it is made; one that
-- needs an address waits for Apply, which it shows.
--
local function choose(key, value, needs_typing)
  if saved[key] == value then return end

  saved[key] = value
  print(("network: ethernet %s %s"):format(key, value))

  if needs_typing then
    eth_say("Type it, then Apply")
    rebuild()
  else
    rebuild()
    apply()
  end
end

local ipv4_choice = ui.segments{ items = { "Automatically (DHCP)", "Manually" },
                                 name = "Configure IPv4",
                                 on_change = function(_, i)
                                   choose("ipv4", i == 1 and "dhcp" or "manual", i == 2)
                                 end }
local gateway_choice = ui.segments{ items = { "From DHCP", "Your own" }, name = "Router",
                                    on_change = function(_, i)
                                      choose("gateway_from", i == 1 and "dhcp" or "own", i == 2)
                                    end }
local dns_choice = ui.segments{ items = { "From DHCP", "Your own" }, name = "DNS servers",
                                on_change = function(_, i)
                                  choose("dns_from", i == 1 and "dhcp" or "own", i == 2)
                                end }

--
-- And a way to find out whether any of it worked.
--
-- One echo to the router, which is the first thing that can be wrong and
-- the only address the machine is certain to have been told about. A
-- settings window with no way to test the setting sends people to a prompt.
-- On the worker, as everything here is: an echo waits for its answer.
--
local NET_ASK_TEST = [[local a = ...
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local reply, why, said = fs.ping("/Network", a, 1, "kosmos network settings test")
if not reply then return nil, said or tostring(why) end
return reply.ticks * 1000000 // hz]]

local function test_gateway()
  local a = info and ipv4.given(info.gateway) and info.gateway

  if not a then
    eth_say("There is no router to test")
    return
  end

  eth_say("Asking the router\u{2026}")
  win:ask(NET_ASK_TEST, a, function(us, why)
    eth_say(us and tr("The router answered in {ms} ms", { ms = ("%d.%03d"):format(us // 1000, us % 1000) })
            or tr("No answer from the router: {why}", { why = tostring(why) }))
  end, "ethernet test")
end

local function renew()
  eth_say("Asking for an address\u{2026}")
  print("network: ethernet renew")
  eth_ask(NET_ASK_RENEW, nil, "Couldn't renew the lease: {why}")
end

local ethernet_more = ui.iconbutton{ icon = "more" }

ethernet_more.on_click = function()
  win:open_menu(win.origin_x + SIDE + ethernet_more.x, win.origin_y + L.head, {
    { text = "Renew Lease", on_choose = renew,
      disabled = saved.ipv4 ~= "dhcp" or eth_off() },
    { text = "Test Router", on_choose = test_gateway,
      disabled = not (info and ipv4.given(info.gateway)) or eth_off() },
  })
end

local apply_button = ui.button{ text = "Apply", go = true, on_click = apply }

--
-- **The header's switch**: the cable off and on (`NET_OP_LINK`), as Wi-Fi's
-- turns the radio. Painted at the click - the page says Off and greys what
-- it knows - and the stack told after; kept as `wired = "off"`, which init
-- reads at boot before anything is asked through the cable.
--
local ethernet_switch = ui.switch{ name = "Ethernet", on = not eth_off() }

ethernet_switch.on_change = function(_, on)
  if info then
    info.wired_off = not on

    if not on then info.address, info.addressed_by = "\0\0\0\0", "none" end
  end

  saved.wired = (not on) and "off" or nil
  print("network: ethernet " .. (on and "on" or "off"))
  eth_say(on and (saved.ipv4 == "dhcp" and "Asking for an address\u{2026}" or "") or "")
  rebuild()
  eth_ask(NET_ASK_LINK, { on = on, saved = saved },
          on and "Couldn't turn Ethernet on: {why}" or "Couldn't turn Ethernet off: {why}")
end

head_for("ethernet", { apply_button, ethernet_switch, ethernet_more })

-- What a lease has left, in the page's words.
local function lease_words(seconds)
  if not seconds or seconds <= 0 then return "Ended" end
  if seconds < 90 then return tr("Ends in {n} seconds", { n = seconds }) end
  if seconds < 3600 then return tr("Ends in {n} min", { n = seconds // 60 }) end

  return tr("Ends in {h} h {n} min", { h = seconds // 3600, n = seconds % 3600 // 60 })
end

local function page_ethernet()
  local off = eth_off()
  local manual = saved.ipv4 == "manual"
  local asking = info and info.addressed_by == "asking"

  header.title = "Ethernet"
  header.sub = off and "Off" or (driven[1] and driven[1].name or "No card")
  ethernet_switch.on = not off
  ethernet_switch.disabled = not (info and info.card)
  apply_button.hidden = off or not (manual or saved.dns_from == "own" or saved.gateway_from == "own")
  ipv4_choice.on, ipv4_choice.disabled = manual and 2 or 1, off
  gateway_choice.on, gateway_choice.disabled = saved.gateway_from == "own" and 2 or 1, off
  dns_choice.on, dns_choice.disabled = saved.dns_from == "own" and 2 or 1, off

  if not info or not info.card then
    status.text = "This computer has no network card, so these settings do nothing"
  else
    status.text = off and "Ethernet is off. The cable sends and receives nothing. This machine uses "
                          .. "Wi-Fi while it is connected."
                  or (eth.said ~= "" and eth.said)
                  or (asking and "Asking for an address\u{2026}") or ""
  end

  local function fact(bytes)
    if off then return "None: Ethernet is off" end
    if asking then return "Asking\u{2026}" end
    return ipv4.given(bytes) and ipv4.text(bytes) or "None"
  end

  -- The card, and its link as its driver says it: "1000 Mbps, full
  -- duplex", or "No link" with the cable out.
  local device = { device_row() }
  local link = info and info.card and hardware.link_words(info.wired_link)

  if link then link = link:gsub("%a+ duplex", function(words) return tr(words) end) end
  if link then device[2] = { label = "Link", value = off and "Off" or link } end

  local groups = { { name = "Device", rows = device } }
  local word, line = conn.band("ethernet")

  if word and not off then table.insert(groups, 1, { rows = { { label = word, note = line } } }) end

  local rows = { { label = "Configure IPv4", control = ipv4_choice } }

  if manual and not off then
    rows[#rows + 1] = { label = "Address", control = address }
    rows[#rows + 1] = { label = "Netmask", control = netmask }
    rows[#rows + 1] = { label = "Router", control = gateway }
  else
    rows[#rows + 1] = { label = "Address", value = fact(info and info.address) }
    rows[#rows + 1] = { label = "Netmask", value = fact(info and info.netmask) }

    if not off and info and info.addressed_by == "dhcp" then
      rows[#rows + 1] = { label = "Lease", note = tr("From {router}", { router = ipv4.text(info.lease_from, "?") }),
                          value = lease_words(info.lease_left) }
    end
  end

  groups[#groups + 1] = { name = "IPv4", rows = rows }

  -- With DHCP, the router chosen apart; typed in, it is the address's own.
  if not manual then
    local r = { { label = "Router", control = gateway_choice } }

    if saved.gateway_from == "own" and not off then
      r[2] = { label = "Your router", control = gateway }
    else
      r[2] = { label = "In use", value = fact(info and info.gateway) }
    end

    groups[#groups + 1] = { name = "Router", rows = r }
  end

  local d = { { label = "DNS servers", control = dns_choice } }

  if saved.dns_from == "own" and not off then
    d[2] = { label = "Servers", note = "Up to four, with commas between them. Kosmos asks the first.",
             control = dns }
  else
    d[2] = { label = "In use", value = manual and not off and "None" or fact(info and info.dns) }
  end

  groups[#groups + 1] = { name = "DNS servers", rows = d }

  return groups
end

-- Asked on the page's own clock, every second and a half while it is
-- shown, and never while it is not.
local ETH_HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local function ethernet_tick()
  local now = sys.ticks()

  if eth.asking or now - eth.last < ETH_HZ * 3 // 2 then return false end

  eth.asking, eth.last = true, now
  win:ask(NET_ASK_INFO, nil, function(got)
    eth.asking = false
    eth_heard(got)
  end, "ethernet info")

  return false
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
local last_name = nil             -- the one the header's switch turns on
local showing = nil               -- the name whose details are shown
local sheet = nil
local said = ""                   -- what the last thing done on this page said

local function now_unix() return (fs.read("/Devices/clock") or {}).epoch or 0 end

local function ago(seconds)
  if seconds < 90 then return tr("{n} seconds", { n = seconds }) end
  if seconds < 3600 then return tr("{n} min", { n = seconds // 60 }) end
  return tr("{h} h {n} min", { h = seconds // 3600, n = seconds % 3600 // 60 })
end

local function through(conf)
  return wgconf.full(conf) and tr("Everything")
         or tr("Only {networks}", { networks = table.concat(wgconf.networks(conf), ", ") })
end

-- What a VPN is doing, in the drawing's words: Connected, Connecting,
-- Down - blocked, Off.
local function state_of(name)
  if not st or st.name ~= name or st.state == "off" then return "Off" end
  if st.state == "up" then
    return st.since_unix > 0 and tr("Connected, {time}", { time = ago(math.max(0, now_unix() - st.since_unix)) })
           or "Connected"
  end
  if st.kill_switch and st.problem then return "Down - blocked" end
  return "Connecting"
end

local function listen()
  if not vpn then return end

  kept = vpn.list()
  for _, v in ipairs(kept) do tr.own(v.name) end
  st = vpn.status()
  last_name = vpn.last()
end

local function switch_for(v)
  local on = st and st.name == v.name and st.state ~= "off"

  return ui.switch{ on = on, disabled = v.broken ~= nil,
                    on_change = function(_, want)
                      if want then
                        local r, why = vpn.on(v.name)

                        said = r and tr("Turning on {name}", { name = v.name }) or tostring(why)
                        print("network: vpn " .. v.name .. (r and " asked on" or (" not on: " .. tostring(why))))
                      else
                        vpn.off()
                        said = tr("{name} is off", { name = v.name })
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

                      said = ok and "" or tr("Couldn't save it: {why}", { why = tostring(why) })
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
    said = "That file has no PrivateKey. Use New\u{2026} to make one for your own server"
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
                      text = tr("From {file}. You can delete the file once you add it.", { file = path }) })
  sheet:put(ui.label{ x = 18, y = 76, w = 120, text = "Name", color = "text_dim" })
  sheet:put(name)

  local function line(label, value)
    sheet:put(ui.label{ x = 18, y = y, w = 120, text = label, color = "text_dim" })
    sheet:put(ui.label{ x = 150, y = y, w = SW - 168, text = ui.fitted(value, SW - 168, "ui") })
    y = y + 26
  end

  line("Private key", "Kept in the keyring")
  line("Address", ipv4.text(conf.address) .. "/" .. conf.prefix)
  line("DNS", conf.dns and ipv4.text(conf.dns) or "The network's own")
  line("Server's key", wgconf.key(conf.peer))
  line("Server", conf.host .. ":" .. conf.port)
  line("Through it", through(conf))
  line("Keepalive", (conf.keepalive or 0) > 0 and tr("Every {n} seconds", { n = conf.keepalive }) or "Off")

  if #conf.ignored > 0 then
    sheet:put(ui.label{ x = 18, y = y + 4, w = SW - 36, color = "text_dim", role = "ui",
                        text = ui.fitted(tr("Left out: {list}", { list = table.concat(conf.ignored, "; ") }), SW - 36, "ui") })
  end

  local function add()
    local as = name.text:match("^%s*(.-)%s*$")

    if find(as) then
      said = tr("There is a VPN called {name} already", { name = as })
      print("network: vpn not added: " .. said)
      sheet:close()
      rebuild()
      return
    end

    local got, public = vpn.import(text, as)

    if got then
      said = tr("Added {name}. Its private key is in the keyring", { name = as })
      showing = as
      print("network: vpn added " .. as .. ", public " .. wgconf.key(public))
    else
      said = tr("Couldn't add it: {why}", { why = tostring(public) })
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
    endings = { "conf" },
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
                      text = "For your own server. This machine makes a key pair when you add it." })

  local y, fields = 74, {}

  local function ask(key, label, hint, text)
    sheet:put(ui.label{ x = 18, y = y + 4, w = 120, text = label, color = "text_dim" })
    fields[key] = ui.field{ x = 150, y = y, w = SW - 168, h = 26, text = text or "", hint = hint }
    sheet:put(fields[key])
    y = y + 34
  end

  ask("name", "Name", "Home")
  ask("peer", "Server's key", "From the server's wg show")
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
      said = tr("Couldn't add it: {why}", { why = tostring(why) })
    elseif find(v.name) then
      said = tr("There is a VPN called {name} already", { name = v.name })
    else
      local made, public = vpn.make(v.name, conf)

      said = made and tr("Give the server this machine's public key: {key}", { key = wgconf.key(public) })
             or tr("Couldn't add it: {why}", { why = tostring(public) })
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

  said = ok and tr("Removed {name} and its key", { name = v.name }) or tostring(why)
  print("network: vpn " .. (ok and "removed " .. v.name .. " and its key" or tostring(why)))
  showing = nil
  listen()
  rebuild()
end

local vpn_more = ui.iconbutton{ icon = "more" }

vpn_more.on_click = function()
  win:open_menu(win.origin_x + SIDE + vpn_more.x, win.origin_y + L.head, {
    { text = "New\u{2026}", on_choose = new_vpn },
    { text = tr("Remove {name}", { name = tostring(showing or "") }), disabled = not find(showing),
      on_choose = remove_shown },
  })
end

--
-- **The header's switch** (6 December 2026, `docs/netsettings.html`): on
-- whenever any VPN is; off turns off the one that is on, on turns on the
-- one used last (`vpn.last`). Painted at the click and `wgd` told by the
-- window's worker after, so the window never waits on it; greyed while no
-- VPN is kept. The rows' switches stay, and choose one VPN over another.
--
local VPN_ASK_OFF = [[return use("/Kosmos/Libraries/vpn.lua").off()]]
local VPN_ASK_ON = [[local name = ...
local st, why = use("/Kosmos/Libraries/vpn.lua").on(name)
if not st then return nil, why end
return name]]

local vpn_switch = ui.switch{ name = "VPN" }

vpn_switch.on_change = function(_, on)
  local name = on and last_name or (st and st.name)

  if on and not name then
    vpn_switch.on = false
    said = "There is no VPN to turn on"
    rebuild()
    return
  end

  -- What the click makes, drawn now: the one asked for connecting, or off.
  st = st or { since_unix = 0, handshake_unix = 0, tx_bytes = 0, rx_bytes = 0, killed = 0 }
  st.state, st.name, st.since_unix = on and "connecting" or "off", name or "", 0
  st.problem = nil
  showing = name or showing
  said = on and tr("Turning on {name}", { name = name })
         or name and name ~= "" and tr("{name} is off", { name = name }) or "The VPN is off"
  print("network: vpn header " .. (on and ("on " .. name) or "off"))
  rebuild()

  win:ask(on and VPN_ASK_ON or VPN_ASK_OFF, name, function(r, why)
    if not r and on then
      said = tostring(why)
      print("network: vpn header not on: " .. tostring(why))
    end

    listen()
    rebuild()
  end, "vpn")
end

head_for("vpn", { ui.button{ text = "Add from file\u{2026}", on_click = choose_file }, vpn_switch, vpn_more })

local function page_vpn()
  header.title = "VPN"
  header.sub = st and st.state ~= "off" and (st.name .. ": " .. tr(state_of(st.name)))
               or "One VPN on at a time"

  vpn_switch.on = st ~= nil and st.state ~= "off"
  vpn_switch.disabled = not vpn or (#kept == 0 and not vpn_switch.on)

  if not vpn then
    status.text = "This window has no access to the VPN"
    return {}
  end

  if not st then
    status.text = "The VPN is not answering"
  end

  -- Shown: the one on, else the one last touched, else the first.
  local on = st and st.state ~= "off" and find(st.name)
  local shown = on or find(showing) or kept[1]

  showing = shown and shown.name

  local rows = {}

  for _, v in ipairs(kept) do
    rows[#rows + 1] = {
      label = v.name,
      note = v.broken and tr("Couldn't read its file: {why}", { why = v.broken })
             or tr("{what}, through {server} · {state}",
                   { what = through(v.conf), server = v.conf.host .. ":" .. v.conf.port,
                     state = tr(state_of(v.name)) }),
      control = switch_for(v),
    }
  end

  if #rows == 0 then
    rows[1] = { label = "No VPN yet",
                note = "Add from file\u{2026} takes the .conf a provider gives you; New\u{2026} is "
                       .. "for your own server" }
  end

  local groups = { { name = "VPNs", rows = rows } }

  if shown and shown.conf then
    local c, live = shown.conf, st and st.name == shown.name and st.state ~= "off"
    local details = {
      { label = "Server", value = tr("{address}, port {port}", { port = c.port,
          address = live and st.endpoint and ipv4.given(st.endpoint) and ipv4.text(st.endpoint) or c.host }) },
      { label = "This machine in it", value = ipv4.text(c.address) },
      { label = "DNS server",
        value = c.dns and tr("{address}, through it", { address = ipv4.text(c.dns) }) or "The network's own" },
    }

    if live then
      local now = now_unix()

      details[#details + 1] = { label = "Last handshake",
        value = st.handshake_unix > 0 and tr("{time} ago", { time = ago(math.max(0, now - st.handshake_unix)) }) or "Not yet" }
      details[#details + 1] = { label = "Sent", value = files.size(st.tx_bytes) }
      details[#details + 1] = { label = "Received", value = files.size(st.rx_bytes) }
    end

    groups[#groups + 1] = { name = shown.name, rows = details }
    groups[#groups + 1] = { name = "What goes through it", rows = {
      { label = through(c), note = wgconf.full(c) and "Every address except the VPN server's"
                                   or "Other traffic goes as before" },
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
    status.text = tr("Kosmos is blocking traffic because the VPN is down. This machine sends only "
                     .. "handshakes to the VPN's server. {n} packets blocked.", { n = st.killed })
  elseif st and st.state == "up" then
    status.text = "Connections opened before the VPN came on stay outside it until they close."
  else
    status.text = ""
  end

  return groups
end

--------------------------------------------------------------------------
-- Wi-Fi (`docs/wifi.md` W9a, `docs/wifi.html`): the network joined at the
-- top with its address and signal, everything else heard below it,
-- strongest first, a lock where it needs a password; the password asked in
-- a sheet; every network joined remembered in the keyring, each with its
-- own "Join when Kosmos starts", which W9b's `wifid` reads at start.
--
-- **The window never waits on the station.** Everything it asks goes to
-- its worker (`win:ask`, `docs/nowait.md`), and what it shows meanwhile is
-- what it last heard - painted at the click with the change the click
-- makes, the answer correcting it after (`instant-feedback`). It asks on
-- its own clock and only while the page is shown: what is around every
-- second and a half, a fresh scan every six, and a join it asked for
-- twice a second until it is joined or refused.
--
-- **What the page draws is a view of its own**, not cards: a row here has
-- the arcs at its left, a lock, a channel, a state and a button, which a
-- card's row has no places for.
--------------------------------------------------------------------------

local wifi = use("/Kosmos/Libraries/wifi.lua")
local arcs = use("/Kosmos/Libraries/wifiarcs.lua")

local LIB = "/Kosmos/Libraries/wifi.lua"
local ASK_LOOK = [[local scan = ...
local r, why = use("]] .. LIB .. [[").look(scan)
if r then r.info = fs.net_info("/Network") end
return r, why]]
local ASK_STATE = [[return use("]] .. LIB .. [[").state()]]
local ASK_CONNECT = [[local a = ...
return use("]] .. LIB .. [[").connect(a.ssid, a.security, a.password)]]
local ASK_LEAVE = [[return use("]] .. LIB .. [[").leave()]]
local ASK_RADIO = [[local on = ...
return use("]] .. LIB .. [[").radio(on)]]
local ASK_REMEMBER = [[local a = ...
return use("]] .. LIB .. [[").remember(a.ssid, a.security, a.password, a.at_start)]]
local ASK_AT_START = [[local a = ...
return use("]] .. LIB .. [[").at_start(a.ssid, a.security, a.on)]]
local ASK_FORGET = [[local a = ...
local w = use("]] .. LIB .. [[")
local ok, why = w.forget(a.ssid)
if a.leave then w.leave() end
return ok, why]]

local AMBER = 0xffb7791f              -- the mockup's "wait" ink: joining
local PADX, ROWH, LIST_ROWH = 22, 54, 46

local wl = {
  look = nil,                         -- the last `wifi.look`, or nil before it
  nets = {},                          -- the rows, strongest first
  known = {},                         -- the networks remembered
  info = nil,                         -- the stack's addresses, for the details
  answered = false,                   -- whether the station has said anything
  asking = false,                     -- a look or a state on its way
  last_look = 0, last_scan = 0,       -- when each was last asked, in counter ticks
  scans = nil, looked_at = nil,       -- the station's scans, and when they last moved
  joining = nil,                      -- { ssid, security, password, at_start, sheet, started }
  leaving = nil,                      -- a name being left, drawn so at the click
  said = "",                          -- what the last thing done said
  names_said = nil,                   -- the list as last printed, for the suite
  ago_said = nil,                     -- "Looked N seconds ago" as last drawn
}

local wsheet = nil                    -- the password or hidden-network sheet

local function counter_hz() return (fs.read("/Devices/cpu") or {}).counter_hz or 62500000 end
local HZ = counter_hz()

local function wstate() return wl.look and wl.look.state end

local function radio_none() return wstate() and wstate().radio == "none" end

local function known_of(ssid) return wifi.find(wl.known, ssid) end

-- The network the top card is about: the one joined, or being joined.
local function joined_net()
  local s = wstate()

  if wl.joining then
    for _, n in ipairs(wl.nets) do
      if n.ssid == wl.joining.ssid then return n, "joining" end
    end
    return { ssid = wl.joining.ssid, security = wl.joining.security, channel = 0,
             rssi = -100 }, "joining"
  end

  if s and s.state == "connected" and s.joined then
    for _, n in ipairs(wl.nets) do
      if n.ssid == s.joined.ssid then return n, "joined" end
    end
    return s.joined, "joined"
  end
end

local wifi_page                       -- the view, made below
local rebuild_wifi                    -- forward: the controls are made again
local start_join, password_sheet, hidden_sheet

local function wsay(text)
  wl.said = text or ""
  status.text = wl.said
  win.dirty = true
end

-- The sidebar's word at Wi-Fi's right, from what was last heard.
local function side_note()
  local s = wstate()
  local note = nil

  if wl.joining then note = "Joining"
  else note = conn.notes.wifi or (s and s.state == "off" and "Off") or nil end

  for i, want in pairs{ [2] = conn.notes.ethernet, [3] = note or "" } do
    want = want ~= "" and want or nil

    if side.items[i].note ~= want then
      side.items[i].note = want
      side.items[i].note_ink = want == "In use" and "good" or want == "No internet" and "warn" or nil
      win.dirty = true
    end
  end
end

--
-- **The header's switch**: the radio off and on, as quick settings' tile
-- turns it (`WIFI_OP_RADIO`). Painted at the click; the page says "off"
-- at once and the station is told after.
--
local wifi_switch = ui.switch{ name = "Wi-Fi", on = true }

wifi_switch.on_change = function(_, on)
  if wl.look then wl.look.state.state = on and "idle" or "off" end
  if not on then wl.joining = nil end
  print("network: wifi radio " .. (on and "on" or "off"))
  rebuild_wifi()
  win:ask(ASK_RADIO, on, function(s, why)
    if not s then
      wsay(tr(on and "Couldn't turn Wi-Fi on: {why}" or "Couldn't turn Wi-Fi off: {why}",
              { why = tostring(why) }))
    end
    wl.last_look = 0
  end, "radio")
end

local wifi_more = ui.iconbutton{ icon = "more", name = "more" }

local function look_again()
  wl.last_look, wl.last_scan = 0, 0
  print("network: wifi looking again")
end

wifi_more.on_click = function()
  win:open_menu(win.origin_x + SIDE + wifi_more.x, win.origin_y + L.head, {
    { text = "Join a Hidden Network\u{2026}", on_choose = function() hidden_sheet() end,
      disabled = radio_none() or (wstate() and wstate().state == "off") },
    { text = "Look Again", on_choose = look_again },
  })
end

head_for("wifi", { wifi_switch, wifi_more })

--------------------------------------------------------------------------
-- What the station said, taken in.
--------------------------------------------------------------------------

local function took_look(r)
  if not r then
    wl.failed = true
    return
  end

  wl.answered, wl.failed = true, false

  local keep = r.networks == nil      -- scanning: the list shown stands
  local nets = keep and wl.nets or r.networks

  r.networks = nets
  wl.look, wl.nets, wl.known, wl.info = r, nets, r.known or {}, r.info

  if wl.scans ~= r.state.scans then
    if wl.scans ~= nil or not keep then wl.looked_at = sys.ticks() end
    wl.scans = r.state.scans
  end

  if wl.leaving and r.state.state ~= "connected" then wl.leaving = nil end

  if not keep then
    local names = {}

    for _, n in ipairs(nets) do names[#names + 1] = tr.own(n.ssid) end

    local line = table.concat(names, ", ")

    if line ~= wl.names_said then
      wl.names_said = line
      print(("network: wifi heard %d, %d networks: %s"):format(r.heard or 0, #nets, line))
    end
  end

  if join_on_open and not wsheet and not wl.joining and not keep then
    local want = join_on_open

    join_on_open = nil

    local found = nil

    for _, n in ipairs(nets) do
      if n.ssid == want then found = n end
    end

    password_sheet(found or { ssid = want, security = "WPA2", channel = 0, rssi = -100 })
  end
end

--
-- **A join, to its end**: a state read twice a second while it goes, and
-- then what it came to - joined, and remembered with the password it
-- worked with; or refused, and the reason in plain words, in the sheet it
-- was asked from when it was asked from one.
--
local function join_over(outcome, words)
  local j = wl.joining

  if not j then return end

  wl.joining = nil

  if outcome == "joined" then
    print("network: wifi joined " .. j.ssid)

    if j.sheet then
      j.sheet:close()
      wsheet = nil
    end

    wsay(tr("Joined {name}.", { name = j.ssid }))

    -- Remembered: with the password typed, or with none - which keeps the
    -- one kept, or makes an open network's entry.
    win:ask(ASK_REMEMBER, { ssid = j.ssid, security = j.security,
                            password = j.typed or "", at_start = j.at_start ~= false },
            function(ok, why)
              if ok then
                print("network: wifi remembered " .. j.ssid
                      .. (j.security == "open" and "" or ", its password in the keyring"))
                wsay(tr(j.security == "open" and "Joined {name}. Kosmos remembers it."
                        or "Joined {name}. Its password is in the keyring.", { name = j.ssid }))
              else
                print("network: wifi " .. j.ssid .. " joined, not remembered: " .. tostring(why))
                wsay(tr("Joined {name}, but couldn't save it: {why}", { name = j.ssid, why = tostring(why) }))
              end
              wl.last_look = 0
            end, "remember")
  else
    print("network: wifi not joined " .. j.ssid .. ": " .. tostring(words))

    local secured = j.security ~= "open"
    local about_password = words == wifi.FAILURES[11] or words == wifi.FAILURES[3]

    if j.sheet and not j.sheet.gone then
      -- Asked again, the reason over the field (`docs/wifi.html`).
      j.sheet:close()
      wsheet = nil

      if j.hidden then
        hidden_sheet(words, j)
      else
        password_sheet({ ssid = j.ssid, security = j.security }, words, j)
      end
    elseif secured and about_password then
      password_sheet({ ssid = j.ssid, security = j.security }, words)
    else
      wsay(j.ssid .. ": " .. tr(tostring(words)))
    end
  end

  wl.last_look = 0
  rebuild_wifi()
end

local function took_state(s)
  local j = wl.joining

  if not j then return end

  if s and wl.look then wl.look.state = s end

  local outcome, words = wifi.outcome(s, j.ssid)

  -- Thirty seconds and still on its way: said so, and let go.
  if outcome == "joining" and sys.ticks() - j.started > 30 * HZ then
    outcome, words = "failed", wifi.FAILURES[7]
  end

  if outcome ~= "joining" then join_over(outcome, words) end
end

start_join = function(j)
  j.started = sys.ticks()
  wl.joining = j
  wl.leaving = nil
  print("network: wifi joining " .. j.ssid)
  rebuild_wifi()

  win:ask(ASK_CONNECT, { ssid = j.ssid, security = j.security, password = j.typed },
          function(r, why)
            if wl.joining ~= j then return end

            if not r then
              if why == "needs a password" then
                wl.joining = nil
                password_sheet({ ssid = j.ssid, security = j.security })
                rebuild_wifi()
              else
                join_over("failed", tostring(why):gsub("^%l", string.upper) .. ".")
              end
              return
            end

            took_state(r.state)
          end, "join")
end

--
-- Join on a row: an open network, or one whose password is kept, at once;
-- one that needs a password not kept, through the sheet.
--
local function join_row(n)
  if not wifi.joinable(n) then return end

  if n.security == "open" then
    start_join({ ssid = n.ssid, security = "open", at_start = true })
  elseif known_of(n.ssid) then
    start_join({ ssid = n.ssid, security = n.security, at_start = known_of(n.ssid).at_start })
  else
    password_sheet(n)
  end
end

local function leave()
  local s = wstate()
  local name = s and s.joined and s.joined.ssid

  wl.leaving = name
  print("network: wifi leaving " .. tostring(name))
  rebuild_wifi()
  win:ask(ASK_LEAVE, nil, function(r, why)
    if not r then wsay(tr("Couldn't leave: {why}", { why = tostring(why) }))
    else wsay(tr("Left {name}.", { name = tostring(name) })) end
    wl.last_look = 0
  end, "leave")
end

local function forget(n)
  local name = n.ssid
  local s = wstate()
  local here = s and s.state == "connected" and s.joined and s.joined.ssid == name

  -- Gone from what the page knows at the click.
  for i = #wl.known, 1, -1 do
    if wl.known[i].ssid == name then table.remove(wl.known, i) end
  end

  if here then wl.leaving = name end
  rebuild_wifi()

  win:ask(ASK_FORGET, { ssid = name, leave = here }, function(ok, why)
    if ok then
      print("network: wifi forgot " .. name)
      wsay(tr("Forgot {name} and deleted its password.", { name = name }))
    else
      print("network: wifi not forgotten " .. name .. ": " .. tostring(why))
      wsay(tr("Couldn't forget {name}: {why}", { name = name, why = tostring(why) }))
    end
    wl.last_look = 0
  end, "forget")
end

-- Asks before forgetting, since only the person can type the password back.
local function ask_forget(n)
  if wsheet then wsheet:close() end

  local s = ui.sheet{ title = tr("Forget \u{201c}{name}\u{201d}?", { name = n.ssid }), w = 420,
                      sub = n.security == "open" and "Kosmos won't join it again."
                            or "This deletes its password, and Kosmos won't join it again.",
                      on_close = function(self) if wsheet == self then wsheet = nil end end }

  s:top(52)
  s:foot{ { "Forget", function() s:close() forget(n) end, true },
          { "Cancel", function() s:close() end } }
  wsheet = s
  win:add(s)
  print("network: wifi asks to forget " .. n.ssid)
end

--
-- **A Wi-Fi network's own addresses** (`docs/netsettings.html`, "Wi-Fi,
-- each network's own"): kept in `saved.wifi[name]`, in the same file as the
-- cable's, and given to the stack for that network, which uses them
-- whenever the radio joins it. All automatic forgets them.
--
local NET_ASK_NETWORK = [[local a = ...
local s, why = nil, nil
if a.own then
  s, why = use("/Kosmos/Libraries/ipv4.lua").settings(a.own)
  if not s then return nil, why end
end
local ok, nwhy = fs.net_ifconfig("/Network", "radio", s, a.ssid)
if not ok then return nil, tostring(nwhy) end
local put, pwhy = use("/Kosmos/Libraries/prefs.lua").write("network", a.saved)
return fs.net_info("/Network"), not put and tostring(pwhy) or nil]]

-- The draft's choices, kept for network `ssid` and told to the stack.
-- Settings that are not addresses call `refused` with why, and go no further.
local function apply_network(ssid, draft, s, refused)
  local own = nil

  if draft.ipv4 == "manual" or draft.gateway_from == "own" or draft.dns_from == "own" then
    own = { ipv4 = draft.ipv4, gateway_from = draft.gateway_from, dns_from = draft.dns_from }

    if draft.ipv4 == "manual" then
      own.address, own.netmask, own.gateway = draft.address, draft.netmask, draft.gateway
    elseif draft.gateway_from == "own" then
      own.gateway = draft.gateway
    end

    if draft.dns_from == "own" then own.dns = draft.dns end

    local ok, why = ipv4.settings(own)

    if not ok then
      refused(why)
      return
    end
  end

  s:close()
  saved.wifi = saved.wifi or {}
  saved.wifi[ssid] = own
  if next(saved.wifi) == nil then saved.wifi = nil end
  wsay(own and "Applying\u{2026}" or "Addresses from the router")
  print(("network: wifi %s addresses %s"):format(ssid, own and own.ipv4 or "automatic")
        .. (own and own.address and (" " .. own.address) or "")
        .. (own and own.dns and (" dns " .. own.dns) or ""))

  win:ask(NET_ASK_NETWORK, { ssid = ssid, own = own, saved = saved }, function(got, why)
    if got then
      wl.info = got
      wsay(why and tr("It works now, but Kosmos couldn't save it: {why}", { why = why })
           or own and "Applied" or "Addresses from the router")
    else
      wsay(tr("Couldn't apply it: {why}", { why = tr(tostring(why)) }))
      print("network: wifi addresses not applied: " .. tostring(why))
    end
  end, "addresses")
end

local function address_sheet(n, draft)
  if wsheet then wsheet:close() end

  local kept = (saved.wifi or {})[n.ssid] or {}

  draft = draft or { ipv4 = kept.ipv4 or "dhcp", address = kept.address or "",
                     netmask = kept.netmask or "255.255.255.0", gateway = kept.gateway or "",
                     gateway_from = kept.gateway_from or "dhcp",
                     dns = kept.dns or "", dns_from = kept.dns_from or "dhcp" }

  local s = ui.sheet{ title = tr("Addresses on \u{201c}{name}\u{201d}", { name = n.ssid }), w = 470,
                      sub = "Kept for this network, and used whenever Kosmos joins it.",
                      on_close = function(self) if wsheet == self then wsheet = nil end end }
  local typed = {}

  local function take()
    for key, f in pairs(typed) do draft[key] = trimmed(f) end
  end

  local function choice(words, key, a, b)
    local c = ui.segments{ items = words, name = key, on = draft[key] == b and 2 or 1 }

    c.on_change = function(_, i)
      take()
      draft[key] = i == 2 and b or a
      address_sheet(n, draft)
    end

    return c
  end

  local function typing(label, key)
    typed[key] = field(draft[key], label)
    s:row(label, typed[key])
  end

  s:top(52)

  if draft.err then
    s:text(draft.err, theme.bad)
    draft.err = nil
  end

  s:row("Configure IPv4", choice({ "Automatically", "Manually" }, "ipv4", "dhcp", "manual"))

  if draft.ipv4 == "manual" then
    typing("Address", "address")
    typing("Subnet mask", "netmask")
    typing("Router", "gateway")
  else
    s:row("Router", choice({ "From DHCP", "Your own" }, "gateway_from", "dhcp", "own"))
    if draft.gateway_from == "own" then typing("Router's address", "gateway") end
  end

  s:row("DNS servers", choice({ "From DHCP", "Your own" }, "dns_from", "dhcp", "own"),
        "Up to four, with commas between them. Kosmos asks the first")
  if draft.dns_from == "own" then typing("DNS addresses", "dns") end

  local function refused(why)
    draft.err = why
    address_sheet(n, draft)
  end

  s:foot{ { "Apply", function() take() apply_network(n.ssid, draft, s, refused) end, true },
          { "Cancel", function() s:close() end } }
  wsheet = s
  win:add(s)
end

local function set_at_start(n, on)
  local k = known_of(n.ssid)

  if k then k.at_start = on end

  win:ask(ASK_AT_START, { ssid = n.ssid, security = k and k.security or n.security, on = on },
          function(ok, why)
            print(("network: wifi %s joins at start: %s%s"):format(n.ssid, on and "on" or "off",
                  ok and "" or (", not kept: " .. tostring(why))))
            if not ok then wsay(tr("Couldn't save it: {why}", { why = tostring(why) })) end
          end, "at start")
end

--------------------------------------------------------------------------
-- The sheets (`docs/wifi.html`, question 3): the password over the window,
-- as Save and Close ask; and a hidden network's name, security and
-- password.
--------------------------------------------------------------------------

local function foot_button(s, words)
  for _, c in ipairs(s.panel.children or {}) do
    if c.control == "button" and c.text == words then return c end
  end
end

local function sheet_closed(s)
  s.gone = true
  if wsheet == s then wsheet = nil end
  if wl.joining and wl.joining.sheet == s then wl.joining.sheet = nil end
end

-- `j`, a join that was refused, gives back what was chosen in it.
password_sheet = function(n, err, j)
  if wsheet then wsheet:close() end

  local s = ui.sheet{ title = tr("Join \u{201c}{name}\u{201d}", { name = n.ssid }), w = 420,
                      sub = "This network needs its password.",
                      on_close = function(self) sheet_closed(self) end }

  s:top(52)

  if err then s:text(err, theme.bad) end

  local pw = s:row("Password", ui.field{ w = 260, secret = true, name = "Password",
                                         text = j and j.typed or "" })
  local show = s:line(ui.checkbox{ text = "Show the password", name = "Show the password" })
  local start = s:line(ui.checkbox{ text = "Join when Kosmos starts",
                                    name = "Join when Kosmos starts",
                                    checked = not j or j.at_start ~= false })

  show.on_change = function(_, on)
    pw.secret = not on
    win.dirty = true
  end

  local function join()
    local typed = pw.text

    if #typed < 8 or #typed > 63 then
      password_sheet(n, "A WPA2 password is 8 to 63 characters.",
                     { typed = typed, at_start = start.checked })
      return
    end

    local button = foot_button(s, "Join")

    if button then
      button.text, button.disabled = "Joining\u{2026}", true
      win.dirty = true
    end

    start_join({ ssid = n.ssid, security = n.security ~= "open" and n.security or "WPA2",
                 typed = typed, at_start = start.checked, sheet = s })
  end

  pw.on_enter = join
  s:foot{ { "Join", join, true }, { "Cancel", function() s:close() end } }

  wsheet = s
  win:add(s)
  win:focus_on(pw)
  print("network: wifi password sheet for " .. n.ssid .. (err and (" - " .. err) or ""))
end

hidden_sheet = function(err, j)
  if wsheet then wsheet:close() end

  local s = ui.sheet{ title = "Join a hidden network", w = 420,
                      sub = "This network hides its name. Type the name exactly as the router has it.",
                      on_close = function(self) sheet_closed(self) end }

  s:top(52)

  if err then s:text(err, theme.bad) end

  local name = s:row("Name", ui.field{ w = 240, name = "Name", text = j and j.ssid or "" })
  local security = s:row("Security", ui.dropdown{ name = "Security",
                                                  choices = { { "WPA2", "WPA2" }, { "open", "No password" } },
                                                  value = j and j.security or "WPA2" })
  local pw = s:row("Password", ui.field{ w = 240, secret = true, name = "Password",
                                         text = j and j.typed or "" })

  local function join()
    local ssid, open = name.text, security.value == "open"

    if #ssid < 1 or #ssid > 32 then
      hidden_sheet("A network's name is 1 to 32 characters.",
                   { ssid = ssid, security = security.value, typed = pw.text })
      return
    end

    if not open and (#pw.text < 8 or #pw.text > 63) then
      hidden_sheet("A WPA2 password is 8 to 63 characters.",
                   { ssid = ssid, security = security.value, typed = pw.text })
      return
    end

    local button = foot_button(s, "Join")

    if button then button.text, button.disabled = "Joining\u{2026}", true end

    start_join({ ssid = ssid, security = open and "open" or "WPA2",
                 typed = (not open) and pw.text or nil, at_start = true, sheet = s,
                 hidden = true })
  end

  pw.on_enter = join
  s:foot{ { "Join", join, true }, { "Cancel", function() s:close() end } }

  wsheet = s
  win:add(s)
  win:focus_on(name)
  print("network: wifi hidden-network sheet" .. (err and (" - " .. err) or ""))
end

--------------------------------------------------------------------------
-- The page.
--------------------------------------------------------------------------

wifi_page = ui.view{ x = SIDE, y = L.head, w = W - SIDE, h = H - L.head }
wifi_page.control, wifi_page.name = "networks", "Networks"
wifi_page.hidden = true
win:add(wifi_page)

local NO_RADIO = "No Wi-Fi radio found. Kosmos works with Intel's AX201 and with "
                 .. "Realtek USB adapters (RTL8188EU, RTL8192EU, RTL8192FU)."

local function hint_words()
  local s = wstate()

  if not wl.look then
    return wl.failed and "The Wi-Fi station is not answering." or "Asking the Wi-Fi station\u{2026}"
  end
  if s.radio == "none" then return NO_RADIO end
  if s.state == "off" then return "Wi-Fi is off. The radio sends nothing until it is on again." end

  local word, line = conn.band("wifi")

  if word then return tr(word) .. ". " .. tr(line) end
  return "Kosmos joins your networks again when it starts."
end

-- The line under the joined network's name.
local function joined_line(n, how)
  if how == "joining" then
    local s = wstate()

    return (s and s.state == "handshake") and "Checking the password\u{2026}" or "Joining\u{2026}"
  end

  if wl.leaving == n.ssid then return "Leaving\u{2026}" end

  local sec = n.security == "open" and "No password" or (n.mixed and "WPA2 (WPA2/WPA3 router)" or n.security)

  return tr("Joined. {security}, {channel}, {strength} signal",
            { security = tr(sec), channel = wifi.where(n.channel, tr), strength = tr(wifi.strength(n.rssi)) })
end

local function address_text(a)
  if not a or not ipv4.given(a) then return nil end
  return ipv4.text(a)
end

-- The joined network's facts, as the mockup's left panel lists them.
local function details(n)
  local i = wl.info or {}
  local asking = i.addressed_by == "asking" or i.addressed_by == "none"
  local k = known_of(n.ssid)
  local security

  if n.security == "open" then
    security = "Open: nothing sent is encrypted"
  else
    security = tr(k and "{kind}, password in the keyring" or "{kind}, password not saved",
                  { kind = n.mixed and tr("WPA2 (the router offers WPA3 too)") or n.security })
  end

  return {
    { "This machine", (not asking and address_text(i.address)) or "Asking the router\u{2026}" },
    { "Router", address_text(i.gateway) or "-" },
    { "DNS server", address_text(i.dns) or "-" },
    { "Signal", ("%d dBm, %s"):format(n.rssi or 0, tr(wifi.strength(n.rssi))) },
    { "Speed", wstate().mbps > 0 and ("%g Mb/s"):format(wstate().mbps) or "-" },
    { "Security", security },
  }
end

-- Where the page's parts are, worked out by `rebuild_wifi` and drawn by
-- `draw`: { y =, ... } each.
local lay = {}

local function link_view(words, on_click)
  local v = ui.view{ w = gfx.measure(words, "ui") + 4, h = gfx.height("ui") + 6 }

  v.control, v.label, v.text = "button", words, words
  v.focusable = true

  function v:press() on_click() end

  function v:draw(g)
    g:text(0, 3, words, theme.accent, nil, "ui")
  end

  function v:mouse(action, x, y)
    if action == "release" and x >= 0 and x < self.w and y >= 0 and y < self.h then on_click() end
    return true
  end

  return v
end

local function row_button(words, name, on_click, disabled)
  local b = ui.button{ text = words, name = name, disabled = disabled }

  b:fit()
  b.on_click = function() if not b.disabled then on_click() end end
  return b
end

rebuild_wifi = function()
  local v = wifi_page

  for i = #v.children, 1, -1 do v.children[i] = nil end

  lay = {}

  local s = wstate()
  local right = v.w - PADX
  local y = 16

  wifi_switch.hidden = radio_none() or false
  wifi_switch.on = not (s and s.state == "off")

  lay.hint = { y = y, lines = ui.wrapped(hint_words(), right - PADX, "ui") }
  y = y + #lay.hint.lines * (gfx.height("ui") + 3) + 12

  side_note()

  if not s or s.radio == "none" or s.state == "off" then
    lay.bottom = y
    return
  end

  -- The network joined, or being joined, on a card of its own.
  local n, how = joined_net()

  if n then
    lay.joined = { y = y, n = n, how = how }

    if how == "joined" and wl.leaving ~= n.ssid then
      local b = row_button("Leave", "Leave", leave)

      b.x, b.y = right - 14 - b.w, y + (ROWH - b.h) // 2
      v:add(b)
      lay.joined.button_x = b.x
    end

    y = y + ROWH + 14

    if how == "joined" then
      local pw = (right - PADX - 14) // 2
      local rows = details(n)
      local ph = 34 + #rows * 21 + 10

      lay.panels = { y = y, w = pw, h = ph, n = n, rows = rows }

      local k = known_of(n.ssid)
      local sw = ui.switch{ name = "Join when Kosmos starts", on = k and k.at_start or false,
                            disabled = not k }

      sw.on_change = function(_, on) set_at_start(n, on) end
      sw.x, sw.y = PADX + pw + 14 + 14, y + 34
      v:add(sw)

      local f = row_button("Forget this network", "Forget this network",
                           function() ask_forget(n) end, not k)

      f.x, f.y = PADX + pw + 14 + 14, y + ph - 14 - f.h
      v:add(f)

      local a = row_button("Addresses\u{2026}", "Addresses", function() address_sheet(n) end)

      a.x, a.y = f.x, f.y - 8 - a.h
      v:add(a)
      y = y + ph + 18
    end
  end

  if not n then
    lay.unjoined = { y = y }
    y = y + ROWH + 14
  end

  -- Everything else heard, then the networks remembered and not heard.
  local others, heard = {}, {}

  for _, o in ipairs(wl.nets) do
    heard[o.ssid] = true
    if not n or o.ssid ~= n.ssid then others[#others + 1] = o end
  end

  -- Only after a scan has heard something, so the rows do not jump when it does.
  local away = {}

  for _, k in ipairs(#wl.nets > 0 and wl.known or {}) do
    if not heard[k.ssid] and not (n and n.ssid == k.ssid) then
      away[#away + 1] = { ssid = k.ssid, security = k.security, away = true }
    end
  end

  lay.heading = y
  y = y + 26

  local room = (v.h - 40) - y
  local fits = math.max(1, room // LIST_ROWH)
  local kept = math.min(#away, math.max(0, fits - 1))
  local shown = math.min(#others, fits - kept)

  if #others > fits - kept then shown = math.max(1, fits - kept - 1) end
  for i = 1, kept do others[shown + i] = away[i] end
  for i = shown + kept + 1, #others do others[i] = nil end

  lay.list = { y = y, rows = {}, more = math.max(0, #wl.nets - (n and 1 or 0) - shown) }
  shown = shown + kept

  for i = 1, shown do
    local o = others[i]
    local ry = y + (i - 1) * LIST_ROWH
    local ok = not o.away and wifi.joinable(o)
    local busy = wl.joining ~= nil
    local edge = right - 14

    if not o.away then
      local b = row_button("Join", "Join " .. o.ssid, function() join_row(o) end, not ok or busy)

      b.x, b.y = edge - b.w, ry + (LIST_ROWH - b.h) // 2
      v:add(b)
      edge = b.x - 8
    end

    if known_of(o.ssid) then
      local f = row_button("Forget", "Forget " .. o.ssid, function() ask_forget(o) end, busy)

      f.x, f.y = edge - f.w, ry + (LIST_ROWH - f.h) // 2
      v:add(f)
      edge = f.x - 8
    end

    lay.list.rows[i] = { y = ry, n = o, ok = ok, edge = edge }
  end

  if #others == 0 then
    lay.list.empty = (s.state == "scanning" or not wl.looked_at) and "Looking\u{2026}"
                     or "No other network answered."
    shown = 1
  end

  y = y + shown * LIST_ROWH + (lay.list.more > 0 and 22 or 0) + 10

  local link = link_view("Join a hidden network\u{2026}", function() hidden_sheet() end)

  link.x, link.y = PADX + 2, y
  v:add(link)
  lay.bottom = y + link.h
  win.dirty = true
end

-- "Looked 4 seconds ago": from when the station's scans last moved.
local function looked_words()
  if not wl.looked_at then return "" end

  local secs = (sys.ticks() - wl.looked_at) // HZ

  if secs < 2 then return "Looked just now" end
  if secs < 90 then return tr("Looked {n} seconds ago", { n = secs }) end
  return tr("Looked {n} minutes ago", { n = secs // 60 })
end

local function card(g, x, y, w, h)
  g:fill_round(x, y, w, h, theme.sunken, L.card_r)
  g:frame_round(x, y, w, h, theme.line_soft, L.card_r)
end

local function pill(g, x, y, words, ink)
  local small = ui.type("small")
  local w = gfx.measure(words, small) + 18

  g:fill_round(x - w, y, w, 20, theme.mix(theme.sunken, ink, 160), 20 // 2)
  g:text(x - w + 9, y + (20 - gfx.height(small)) // 2, words, ink, nil, small)
  return w
end

-- One network's row: the arcs, the name over its line, the lock, the
-- channel, and what is at its right edge (a pill, the button).
local function draw_row(g, y, h, n, sub, right_edge, dim)
  local x0 = PADX
  local ink = dim and theme.text_dim or theme.text
  local faint = theme.mix(theme.sunken, theme.text, 250)

  if n.rssi then
    arcs.draw(g, x0 + 14, y + (h - 20) // 2, 20, wifi.bars(n.rssi), ink, faint)
  end

  local lh, uh = gfx.height("label"), gfx.height("ui")
  local ty = y + (h - lh - uh - 2) // 2
  local name_room = right_edge - 150 - (x0 + 46)

  g:text(x0 + 46, ty, ui.fitted(n.ssid, name_room, "label"), ink, nil, "label")
  g:text(x0 + 46, ty + lh + 2, ui.fitted(sub, name_room, "ui"), theme.text_dim, nil, "ui")

  local cx = right_edge

  if (n.channel or 0) > 0 then
    local words = wifi.where(n.channel, tr)

    cx = right_edge - gfx.measure(words, "ui")
    g:text(cx, y + (h - uh) // 2, words, theme.text_dim, nil, "ui")
  end

  if n.security ~= "open" then
    arcs.lock(g, cx - 14 - 15, y + (h - 15) // 2, 15, theme.text_dim)
  end
end

function wifi_page:draw(g)
  g:fill(0, 0, self.w, self.h, "window")

  local right = self.w - PADX

  if lay.hint then
    local y = lay.hint.y

    for _, line in ipairs(lay.hint.lines) do
      g:text(PADX, y, line, theme.text_dim, nil, "ui")
      y = y + gfx.height("ui") + 3
    end
  end

  if lay.joined then
    local j = lay.joined
    local n = j.n
    local edge = (j.button_x or (right - 14)) - 12

    local ink = j.how == "joining" and AMBER or theme.good

    -- Tinted in its state's colour, so the network joined is seen at once.
    g:fill_round(PADX, j.y, right - PADX, ROWH, theme.mix(theme.sunken, ink, 120), L.card_r)
    g:frame_round(PADX, j.y, right - PADX, ROWH, theme.mix(theme.sunken, ink, 500), L.card_r)
    local pw = pill(g, edge, j.y + (ROWH - 20) // 2,
                    j.how == "joining" and "Joining" or (wl.leaving == n.ssid and "Leaving" or "Joined"),
                    ink)

    if j.how == "joining" then
      arcs.draw(g, PADX + 14, j.y + (ROWH - 20) // 2, 20, 3, AMBER, nil, "joining")
      draw_row(g, j.y, ROWH, { ssid = n.ssid, security = n.security, channel = n.channel },
               joined_line(n, j.how), edge - pw - 16)
    else
      draw_row(g, j.y, ROWH, n, joined_line(n, j.how), edge - pw - 16)
    end
  end

  if lay.unjoined then
    local y = lay.unjoined.y
    local lh, uh = gfx.height("label"), gfx.height("ui")
    local ty = y + (ROWH - lh - uh - 2) // 2

    card(g, PADX, y, right - PADX, ROWH)
    arcs.draw(g, PADX + 14, y + (ROWH - 20) // 2, 20, 0, theme.text_dim, nil, "off")
    g:text(PADX + 46, ty, "Not joined", theme.text, nil, "label")
    g:text(PADX + 46, ty + lh + 2, "Choose a network below to join it.", theme.text_dim, nil, "ui")
  end

  if lay.panels then
    local p = lay.panels
    local hx = PADX + p.w + 14
    local small = ui.type("small")

    g:frame_round(PADX, p.y, p.w, p.h, theme.line_soft, L.card_r)
    g:frame_round(hx, p.y, p.w, p.h, theme.line_soft, L.card_r)
    g:text(PADX + 14, p.y + 12, ui.fitted(p.n.ssid:upper(), p.w - 28, small), theme.text_dim, nil, small)
    g:text(hx + 14, p.y + 12, "THIS NETWORK", theme.text_dim, nil, small)

    local y = p.y + 34

    for _, r in ipairs(p.rows) do
      g:text(PADX + 14, y, r[1], theme.text_dim, nil, "ui")
      g:text(PADX + 14 + 112, y, ui.fitted(r[2], p.w - 28 - 112, "ui"), theme.text, nil, "ui")
      y = y + 21
    end

    -- Beside the switch the rows made: what it does, and its note.
    local sx = hx + 14 + 40 + 10

    g:text(sx, p.y + 32, "Join when Kosmos starts", theme.text, nil, "ui")
    g:text(sx, p.y + 32 + gfx.height("ui") + 2,
           ui.fitted("Kosmos picks the strongest network you know.", p.w - (sx - hx) - 10, small),
           theme.text_dim, nil, small)
  end

  if lay.heading then
    g:text(PADX + 2, lay.heading, "Other networks", theme.text, nil, "heading")

    local words = looked_words()

    wl.ago_said = words
    g:text(right - gfx.measure(words, "ui"), lay.heading + 3, words, theme.text_dim, nil, "ui")
  end

  if lay.list then
    local l = lay.list
    local rows = math.max(1, #l.rows)

    card(g, PADX, l.y, right - PADX, rows * LIST_ROWH)

    for i, r in ipairs(l.rows) do
      if i > 1 then g:fill(PADX + 1, r.y, right - PADX - 2, 1, theme.line_soft) end
      local sub = r.n.away and ("Not nearby, remembered")
                  or wifi.describe(r.n, known_of(r.n.ssid) ~= nil, tr)

      draw_row(g, r.y, LIST_ROWH, r.n, sub, r.edge - 4, not r.ok)
    end

    if l.empty then
      g:text(PADX + 46, l.y + (LIST_ROWH - gfx.height("ui")) // 2, l.empty, theme.text_dim, nil, "ui")
    end

    if l.more > 0 then
      g:text(PADX + 4, l.y + rows * LIST_ROWH + 4,
             tr("{n} more, weaker", { n = l.more }), theme.text_dim, nil, "ui")
    end
  end
end

--
-- **What an automation reads** (`window:controls`): the page as words, a
-- line a part - the hint, the network joined and its facts, then every
-- other row with its line - so a suite reads what a person sees.
--
function wifi_page:read()
  local out = { hint_words() }

  if lay.joined then
    local n = lay.joined.n

    out[#out + 1] = ("%s: %s | %s"):format(lay.joined.how, n.ssid, joined_line(n, lay.joined.how))
  end

  if lay.panels then
    for _, r in ipairs(lay.panels.rows) do out[#out + 1] = r[1] .. ": " .. r[2] end

    local k = known_of(lay.panels.n.ssid)

    out[#out + 1] = "Join when Kosmos starts: " .. ((k and k.at_start) and "on" or "off")
  end

  for _, r in ipairs(lay.list and lay.list.rows or {}) do
    out[#out + 1] = ("%s | %s | %s | %s%s"):format(r.n.ssid,
      wifi.describe(r.n, known_of(r.n.ssid) ~= nil), wifi.where(r.n.channel),
      wifi.strength(r.n.rssi), r.n.security ~= "open" and " | locked" or "")
  end

  return table.concat(out, "\n")
end

local function page_wifi()
  header.title = "Wi-Fi"

  local s = wstate()

  header.sub = (s and s.state == "connected" and s.joined and s.joined.ssid)
               or (radio_none() and "No radio") or ""
  status.text = wl.said
  rebuild_wifi()
  return nil
end

--
-- The page's clock, from `on_frame`: a join's state twice a second, else
-- what is around every second and a half and a scan every six - one ask
-- at a time, never two.
--
local function wifi_tick()
  local now = sys.ticks()
  local changed = false

  -- "Looked N seconds ago" moves on its own.
  if lay.heading and looked_words() ~= wl.ago_said then changed = true end

  if wl.asking then return changed end

  if wl.joining then
    if now - wl.last_look < HZ // 2 then return changed end

    wl.last_look, wl.asking = now, true
    win:ask(ASK_STATE, nil, function(s)
      wl.asking = false
      took_state(s)
      rebuild_wifi()
    end, "state")
    return changed
  end

  if now - wl.last_look < HZ * 3 // 2 then return changed end

  local scan = now - wl.last_scan >= HZ * 6

  wl.last_look, wl.asking = now, true
  if scan then wl.last_scan = now end

  win:ask(ASK_LOOK, scan, function(r)
    wl.asking = false
    if wl.joining then return end
    took_look(r)
    if page == "wifi" then
      local s = wstate()

      header.sub = (s and s.state == "connected" and s.joined and s.joined.ssid)
                   or (radio_none() and "No radio") or ""
      rebuild_wifi()
    end
  end, "look")

  return changed
end

--------------------------------------------------------------------------

--
-- The Connections page: a view of its own, as Wi-Fi's is. A new order is
-- shown at once and told to the network stack after.
--
conn.view = use("/Kosmos/Libraries/connview.lua").new{
  x = SIDE, y = L.head, w = W - SIDE, h = H - L.head, win = win,
  open = function(id)
    print("network: connections opened " .. id)
    side.on_select(side, id)
    if id ~= "firewall" then side.selected = id end
  end,
  order = function(order)
    print("network: order " .. table.concat(order, " "))
    saved.order = table.concat(order, " ")
    conn.set(order)
    win:ask(conn.ASK_ORDER, order, function(ok, why)
      status.text = ok and (why and tr("It works now, but Kosmos couldn't save it: {why}", { why = why }) or "") or tr("Couldn't change the order: {why}", { why = tostring(why) })
      conn.last = 0
    end, "order")
  end,
}
win:add(conn.view)

conn.more = ui.iconbutton{ icon = "more", name = "more" }
conn.more.on_click = function()
  win:open_menu(win.origin_x + SIDE + conn.more.x, win.origin_y + L.head, {
    { text = "Network Monitor", on_choose = function()
      fs.send("/Running/wm", { type = "launch", program = "sysmon", args = "network" })
    end },
  })
end
head_for("connections", { conn.more })

function conn.show()
  if not conn.look then return end

  local p = conn.lib.page(conn.look)

  conn.notes, conn.online = p.notes, p.online
  conn.view:show(p, conn.look.order)
  if page == "connections" then header.sub = p.online and "Online" or "Not online" end

  local said = p.say .. " " .. p.more

  if said ~= conn.said then
    conn.said = said
    print("network: connections " .. said)
    print(("network: connections rows at %d,%d, %d each"):format(
          conn.view.x + conn.view.PADX, conn.view.y + conn.view.card_y, conn.view.ROWH))
  end
end

-- The adapters in a new order, before the network stack has answered.
function conn.set(order)
  local rank = {}

  if not conn.look then return end

  for i, k in ipairs(order) do rank[k] = i end
  conn.look.order = order
  conn.stale = conn.asking            -- what is being asked now is the old order
  table.sort(conn.look.adapters, function(a, b) return (rank[a.kind] or 9) < (rank[b.kind] or 9) end)
  conn.show()
end

function conn.tick()
  local now = sys.ticks()

  if conn.asking or now - conn.last < HZ * 3 // 2 then return end

  conn.asking, conn.last = true, now
  win:ask(conn.ASK, nil, function(look)
    local stale = conn.stale

    conn.asking, conn.stale = false, false
    if not look or stale then return end

    local had = table.concat({ conn.notes.ethernet or "", conn.notes.wifi or "" }, "|")

    conn.look = look
    conn.show()
    side_note()

    -- The other pages say whether they are in use, so they follow a change.
    if had ~= table.concat({ conn.notes.ethernet or "", conn.notes.wifi or "" }, "|") then
      if page == "ethernet" then rebuild() end
      if page == "wifi" then rebuild_wifi() end
    end
  end, "connections")
end

local function page_connections()
  header.title = "Connections"
  header.sub = conn.look and (conn.online and "online" or "not online") or ""
end

local PAGES = { connections = page_connections, ethernet = page_ethernet, wifi = page_wifi, vpn = page_vpn }
local shown_state = nil

rebuild = function()
  for id, h in pairs(heads) do h.hidden = (id ~= page) end
  header = heads[page]
  status.text = ""

  -- Connections and Wi-Fi are views of their own; the other two are cards.
  wifi_page.hidden = page ~= "wifi"
  conn.view.hidden = page ~= "connections"
  cards.hidden = page == "wifi" or page == "connections"

  if cards.hidden then
    PAGES[page]()
    status.y = H - 30
    win.dirty = true
    return
  end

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
  conn.tick()

  if page == "connections" then return false end
  if page == "wifi" then return wifi_tick() end
  if page == "ethernet" then return ethernet_tick() end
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

-- Escape puts a sheet away, as its Cancel does.
function win:on_key(c)
  if c == 27 and wsheet then wsheet:close() return true end
  if c == 27 and sheet then sheet:close() return true end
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
