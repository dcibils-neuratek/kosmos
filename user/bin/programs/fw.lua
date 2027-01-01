-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The firewall, from the prompt (`docs/firewall.md`).
-- kosmos: needs firewall
-- kosmos: folders none
--
--   fw                            how it stands, and who may reach what
--   fw on | off                   on, or everything let in
--   fw home | public              what the network it is on is
--   fw vpn home | public          and the VPN's
--   fw disconnect | connect       nothing in and nothing out, or as before
--   fw ping on | off              ping answered on a Home network
--   fw guard on | off             an address blocked after 10 wrong passwords
--   fw PROGRAM nobody | local | anyone | ADDRESS ...
--                                 who may reach it: `fw sshd anyone`,
--                                 `fw vncd 192.168.0.31`
--   fw block ADDRESS              that computer never let in
--   fw unblock ADDRESS
--   fw log                        who was stopped, for seven days
--   fw clear                      that forgotten
--   fw reset                      settings that cannot be read put aside, in
--                                 /Home/Preferences/firewall.unread

local firewall = use("/Kosmos/Libraries/firewall.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local clock = use("/Kosmos/Libraries/clock.lua")

local words = use("/Kosmos/Libraries/files.lua").words(args)
local verb = words[1]

local function network_text(n, home)
  local name = ({ cable = "a cable", wifi = n.name, vpn = "the VPN" })[n.kind]

  return name and ("%s, %s"):format(name, home and "Home" or "Public") or "not known yet"
end

local function reach_text(p)
  if p.reach ~= "chosen" then return firewall.REACH_WORDS[p.reach] end

  local list = {}

  for i, a in ipairs(p.chosen) do list[i] = ipv4.text(a) end

  return table.concat(list, ", ")
end

local function show()
  local now = clock.now()
  local since = now and now.epoch - now.hour * 3600 - now.min * 60 - now.sec or 0
  local st, why = firewall.status(since)

  if not st then
    print("firewall: " .. why)
    return
  end

  if st.line then
    print(("firewall: couldn't read line %d of the firewall's settings, so nobody "
           .. "may connect; `fw reset` starts over"):format(st.line))
  end

  print("firewall: " .. (st.cut and "everything disconnected" or st.on and "on" or "off"))
  print("  network   " .. network_text(st.here, st.home))
  if st.vpn.kind ~= "none" then print("  VPN       " .. network_text(st.vpn, st.vpn_home)) end
  print("  ping      " .. (st.ping and "answered on a Home network" or "not answered"))
  print(("  refused   %d today, from %d addresses"):format(st.stopped, st.addresses))

  for _, p in ipairs(firewall.programs() or {}) do
    print(("  %-12s %-9s %s"):format(firewall.name(p.file),
          p.running and (p.datagrams and "udp " or "port ") .. p.port or "-", reach_text(p)))
  end

  for _, b in ipairs(firewall.blocks() or {}) do
    print(("  blocked   %s%s"):format(ipv4.text(b.address),
          b.left and (", for %d more minutes"):format((b.left + 59) // 60) or ""))
  end
end

local function log()
  local list, why = firewall.activity(200)

  if not list then
    print("firewall: " .. why)
    return
  end

  if #list == 0 then print("firewall: it has stopped nobody") end

  local now = clock.now()

  for _, e in ipairs(list) do
    local to = e.ports > 1 and e.ports .. " ports" or e.port ~= 0 and "port " .. e.port or "ping"

    print(("%-18s %-15s %-10s %4d  %s"):format(
          now and clock.relative(e.at, now.epoch) or "-", ipv4.text(e.address),
          e.why == "passwords" and "" or to, e.count,
          firewall.why(e, e.program and firewall.name(e.program))))
  end
end

-- Says how it went, and then how it stands.
local function did(r, why)
  if r then show() else print("firewall: " .. tostring(why)) end
end

local SIMPLE = {
  on = function() return firewall.set{ on = true } end,
  off = function() return firewall.set{ on = false } end,
  disconnect = function() return firewall.set{ cut = true } end,
  connect = function() return firewall.set{ cut = false } end,
  home = function() return firewall.network(true) end,
  public = function() return firewall.network(false) end,
  reset = firewall.reset,
}
local SWITCH = { on = true, off = false }
local NETWORK = { home = true, public = false }

local function usage()
  print("usage: fw [on | off | home | public | vpn home | vpn public | disconnect | connect |")
  print("                 ping on | ping off | guard on | guard off | block ADDRESS |")
  print("                 unblock ADDRESS | log | clear | reset |")
  print("                 PROGRAM nobody | PROGRAM local | PROGRAM anyone | PROGRAM ADDRESS ...]")
end

-- `fw sshd anyone`, or the addresses chosen for it.
local function program(name, who)
  local file = firewall.find(name)

  if not file then
    print("firewall: there is no program called " .. name)
    return
  end

  if #who == 1 and firewall.REACH_WORDS[who[1]] and who[1] ~= "chosen" then
    did(firewall.program(file, who[1]))
    return
  end

  local chosen = {}

  for i, text in ipairs(who) do
    chosen[i] = ipv4.bytes(text)

    if not chosen[i] then
      print("firewall: " .. text .. " is not an address")
      return
    end
  end

  did(firewall.program(file, "chosen", chosen))
end

if not verb then
  show()
elseif SIMPLE[verb] and #words == 1 then
  did(SIMPLE[verb]())
elseif verb == "log" then
  log()
elseif verb == "clear" then
  print(firewall.clear() and "firewall: cleared the log" or "firewall: couldn't clear the log")
elseif (verb == "ping" or verb == "guard") and SWITCH[words[2]] ~= nil then
  did(firewall.set{ [verb] = SWITCH[words[2]] })
elseif verb == "vpn" and NETWORK[words[2]] ~= nil then
  did(firewall.vpn(NETWORK[words[2]]))
elseif verb == "block" or verb == "unblock" then
  local address = ipv4.bytes(words[2])

  if address then did(firewall[verb](address)) else usage() end
elseif words[2] then
  program(verb, { table.unpack(words, 2) })
else
  usage()
end
