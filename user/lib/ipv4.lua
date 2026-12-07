-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- An IPv4 address, between the four bytes the network carries and the
-- four numbers a person writes.
--
--   local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
--   ipv4.text("\10\0\2\15")            "10.0.2.15"; "?" for what is not one
--   ipv4.text(bytes, "")               "" instead, where a field shows it
--   ipv4.bytes("10.0.2.15")            four bytes, or nil
--   ipv4.given(info.address)           four bytes, and not 0.0.0.0
--   ipv4.neighbour(from, info)         on the network `info` says this is on
--   ipv4.dns_list("1.1.1.1, 8.8.8.8")  { four bytes, four bytes }, or nil, why
--   ipv4.dns_text(list)                "1.1.1.1, 8.8.8.8"
--   ipv4.settings(saved)               an interface's settings file, as the
--                                      Network Kit's `ifconfig` takes it
--
-- **Text is a presentation**, as `ping` says: the stack carries four bytes
-- in the order they go on the wire, and how a person writes them is the
-- program's business - which is why the Network Kit does not do this. So
-- each program did it itself: `dotted` was written out in `host`, `ping`,
-- `httpd`, `telnetd`, `vncd`, `neofetch`, Network and Preferences, and four
-- numbers read back into bytes in `telnet`, `ping` and Network. One copy,
-- here (`CLAUDE.md`, *Kits, servers and drivers supply*).

local ipv4 = {}

-- Whether `bytes` are an address at all: four of them.
local function four(bytes)
  return type(bytes) == "string" and #bytes == 4
end

--
-- Four bytes as four numbers with dots, or `otherwise` - "?" unless said -
-- for anything that is not four bytes. What stands in for a missing
-- address is the caller's: a log says "?", a field shows nothing.
--
function ipv4.text(bytes, otherwise)
  if not four(bytes) then
    if otherwise == nil then return "?" end

    return otherwise
  end

  return ("%d.%d.%d.%d"):format(bytes:byte(1, 4))
end

--
-- Four numbers with dots, each under 256, as four bytes; nil for anything
-- else. Spaces at either end are allowed, since a field a person typed in
-- has them.
--
function ipv4.bytes(text)
  local a, b, c, d = tostring(text or ""):match("^%s*(%d+)%.(%d+)%.(%d+)%.(%d+)%s*$")

  if not a then return nil end

  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)

  if a > 255 or b > 255 or c > 255 or d > 255 then return nil end

  return string.char(a, b, c, d)
end

--
-- **An address the machine has been given**: four bytes that are not all
-- zero, which is what the stack answers until DHCP or a person has said
-- one.
--
function ipv4.given(bytes)
  return four(bytes) and bytes ~= "\0\0\0\0"
end

--
-- **Whether `from` is on this machine's own network**: the same bits under
-- the mask as this machine's address, as `info` - what `fs.net_info` says -
-- has them. False for anything that is not four bytes, on either side.
-- What `telnetd` and `vncd` let in, Diego's "no key, local network only".
--
function ipv4.neighbour(from, info)
  local mine, mask = info and info.address, info and info.netmask

  if not (four(from) and four(mine) and four(mask)) then return false end

  for i = 1, 4 do
    if (from:byte(i) & mask:byte(i)) ~= (mine:byte(i) & mask:byte(i)) then
      return false
    end
  end

  return true
end

--
-- **DNS servers as a person writes them**: addresses with commas or spaces
-- between them, at most four - the most an interface keeps
-- (`netproto.h`, `NET_DNS_MAX`). Nil and why for anything else, an empty
-- list included: no servers of your own is the network's, said as such.
--
local DNS_MAX = 4

function ipv4.dns_list(text)
  local out = {}

  for word in tostring(text or ""):gmatch("[^,%s]+") do
    local b = ipv4.bytes(word)

    if not ipv4.given(b) then return nil, word .. " is not an address" end

    out[#out + 1] = b
  end

  if #out == 0 then return nil, "no DNS server" end
  if #out > DNS_MAX then return nil, ("at most %d DNS servers"):format(DNS_MAX) end

  return out
end

function ipv4.dns_text(list)
  local out = {}

  for i, b in ipairs(list or {}) do out[i] = ipv4.text(b) end

  return table.concat(out, ", ")
end

--
-- **An interface's settings, from its preferences file** (Network's
-- Ethernet page, `/Home/Preferences/network`), as the Network Kit's
-- `ifconfig` takes them - or nil and why. Every choice is a word in the
-- file and says what it does:
--
--   ipv4 = "dhcp" | "manual"           how the address is had
--   address, netmask, gateway          by hand, as four numbers
--   dns_from = "dhcp" | "own"          the network's DNS servers, or
--   dns = "1.1.1.1, 8.8.8.8"           these
--   gateway_from = "dhcp" | "own"      with DHCP: the lease's router, or
--                                      `gateway`
--
-- **A file from before these words** named an address, a mask, a router
-- and a DNS server and nothing else, and was used as given - so one with
-- no `ipv4` and an address is "manual" with its DNS server its own, and
-- one with neither is DHCP, as the machine did with no file at all.
-- `init.lua` reads the same file at boot with the same rules, written out
-- there because init runs before there is a `/Kosmos/Libraries` to use.
--
function ipv4.settings(saved)
  saved = type(saved) == "table" and saved or {}

  local how = saved.ipv4 or (saved.address and "manual") or "dhcp"
  local dns_from = saved.dns_from or ((saved.ipv4 == nil and saved.address and saved.dns) and "own") or "dhcp"
  local out = {}

  if how ~= "dhcp" and how ~= "manual" then return nil, "ipv4 is dhcp or manual, not " .. tostring(how) end
  if dns_from ~= "dhcp" and dns_from ~= "own" then
    return nil, "dns_from is dhcp or own, not " .. tostring(dns_from)
  end

  if how == "manual" then
    out.manual = true
    out.address = ipv4.bytes(saved.address)
    out.netmask = ipv4.bytes(saved.netmask or "255.255.255.0")
    out.gateway = ipv4.bytes(saved.gateway or "0.0.0.0")

    if not ipv4.given(out.address) then return nil, "the address is not four numbers and three dots" end
    if not ipv4.given(out.netmask) then return nil, "the netmask is not four numbers and three dots" end
    if not out.gateway then return nil, "the gateway is not four numbers and three dots" end
  elseif saved.gateway_from == "own" then
    out.own_gateway = true
    out.gateway = ipv4.bytes(saved.gateway)

    if not ipv4.given(out.gateway) then return nil, "the gateway is not four numbers and three dots" end
  elseif saved.gateway_from ~= nil and saved.gateway_from ~= "dhcp" then
    return nil, "gateway_from is dhcp or own, not " .. tostring(saved.gateway_from)
  end

  if dns_from == "own" then
    local list, why = ipv4.dns_list(saved.dns)

    if not list then return nil, why end

    out.dns = list
  end

  return out
end

return ipv4
