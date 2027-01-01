-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The tunnel interface, `tun0`, from the prompt (`docs/vpn.md` V3).
-- kosmos: needs tunnel
-- kosmos: folders none
--
--   tun check     open a full tunnel, reflect what reaches it, and prove
--                 each of the stack's routes; `tools/run_tun.py` drives it
--
-- Before `wgd` exists, this is the other end of `tun0`: every packet the
-- stack routes into the tunnel arrives in its ring, and is sent back as
-- though from the far side - addresses and ports swapped, which keeps
-- every checksum right, or unchanged when it was to the tunnel's own
-- address. So a datagram to anywhere comes back as that place's echo, and
-- a TCP connection to this machine's tunnel address goes into the ring and
-- out of it at every segment.
--
-- What it proves, each said on a line of its own and `FAIL` when not:
--   - the VPN server's address and the local subnet go through the card,
--     with a full tunnel up (`tools/run_tun.py` sees them on the wire);
--   - anywhere else goes into the tunnel, from the tunnel's address;
--   - TCP through it, its segments held to the tunnel's MTU;
--   - names asked of the tunnel's DNS while it is up;
--   - the kill switch: nothing out while the tunnel is down, and a
--     connection refused at once;
--   - and with it off, a tunnel that is down routes nothing.
--
-- Through the stack's tunnel door (`fs.tun`, V4), which this program holds
-- because it declares it: `/Network` alone cannot open a tunnel, and the
-- check says so first.
--

local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

if words[1] ~= "check" then
  print("tun: check")
  return
end

local ADDRESS = ipv4.bytes("10.7.0.2")
local SERVER  = ipv4.bytes("198.51.100.1")
local DNS     = ipv4.bytes("10.7.0.1")
local FAR     = ipv4.bytes("203.0.113.5")
local SUBNET  = ipv4.bytes("10.9.0.1")
local MTU     = 1420

local failed = 0

local function fail(what)
  failed = failed + 1
  print("tun: FAIL " .. what)
end

-- Without the door, nothing: `/Network`'s own endpoint refuses the
-- operation, as it refuses it of every program that is not `wgd`.
do
  local t, err = fs.tun({ address = ADDRESS, mtu = MTU, up = true }, "/Network")

  if t then
    fail("/Network opened a tunnel without the tunnel's door")
    t:close()
  else
    print("tun: /Network alone refused a tunnel: " .. tostring(err))
  end
end

local tun, why = fs.tun({
  address = ADDRESS, server = SERVER, dns = DNS, mtu = MTU,
  up = true, kill_switch = true,
  routes = { { ipv4.bytes("0.0.0.0"), 0 } },
})

if not tun then
  print("tun: FAIL no tunnel: " .. tostring(why))
  return
end

print(("tun: open, mtu %d"):format(tun:port()))

-- What a packet says of itself: addresses, protocol, ports, payload, and
-- for TCP its flags, its MSS option and how much it carries.
local function parse(p)
  local ihl = (p:byte(1) & 15) * 4
  local info = { src = p:sub(13, 16), dst = p:sub(17, 20), proto = p:byte(10), bytes = #p }

  if info.proto == 17 or info.proto == 6 then
    info.sport = (p:byte(ihl + 1) << 8) | p:byte(ihl + 2)
    info.dport = (p:byte(ihl + 3) << 8) | p:byte(ihl + 4)
  end

  if info.proto == 17 then
    info.payload = p:sub(ihl + 9)
  elseif info.proto == 6 then
    local off = (p:byte(ihl + 13) >> 4) * 4

    info.flags = p:byte(ihl + 14)
    info.carries = #p - ihl - off

    if info.flags & 2 ~= 0 and off > 20 and p:byte(ihl + 21) == 2 then
      info.mss = (p:byte(ihl + 23) << 8) | p:byte(ihl + 24)
    end
  end

  return info
end

-- The packet back as though from where it went: addresses and ports
-- swapped. A sum of sixteen-bit words is the same in any order, so the
-- IP header's checksum and the pseudo-header's both still hold.
local function swapped(p)
  local ihl = (p:byte(1) & 15) * 4
  local src, dst = p:sub(13, 16), p:sub(17, 20)

  if src == dst then return p end

  local body = p:sub(ihl + 1)
  local proto = p:byte(10)

  if proto == 6 or proto == 17 then
    body = body:sub(3, 4) .. body:sub(1, 2) .. body:sub(5)
  end

  return p:sub(1, 12) .. dst .. src .. p:sub(21, ihl) .. body
end

local seen = {}

-- The first SYN-ACK is lost on purpose, as one on the internet may be:
-- the connection must open on the one the stack sends again a second
-- later (`testing.md` 18.1039, where it never did).
local lose_synack = true
local synacks = 0

-- Everything in the ring, recorded and - but for a name's question, which
-- nobody here answers, and the one SYN-ACK lost - sent back.
local function reflect()
  while true do
    local p = tun:receive()

    if not p then return end

    local info = parse(p)

    seen[#seen + 1] = info

    if info.proto == 6 and info.flags == 0x12 then synacks = synacks + 1 end

    if info.proto == 6 and info.flags == 0x12 and lose_synack then
      lose_synack = false
    elseif info.dport ~= 53 then
      tun:send(swapped(p))
    end
  end
end

-- Whether a datagram carrying `text` went into the tunnel.
local function tunnelled(text)
  for _, s in ipairs(seen) do
    if s.payload == text then return s end
  end
end

local sock = fs.udp("/Network", 0)

if not sock then
  print("tun: FAIL no port for datagrams")
  return
end

-- Sent, then a moment for an address's question to be answered and for
-- whatever went into the tunnel to arrive in its ring.
local function send(to, port, text)
  sock:send(to, port, text)

  for _ = 1, 10 do
    sys.sleep(20)
    reflect()
  end
end

-- The VPN's server: through the card, though the tunnel is full.
send(SERVER, 51820, "to the server")

if tunnelled("to the server") then
  fail("the server's datagram went into the tunnel it makes")
else
  print("tun: the server's datagram stayed outside the tunnel")
end

-- The local subnet: through the card.
send(SUBNET, 9, "to the subnet")

if tunnelled("to the subnet") then
  fail("a datagram for the local subnet went into the tunnel")
else
  print("tun: the subnet's datagram stayed outside the tunnel")
end

-- Anywhere else: into the tunnel, from the tunnel's address, and back.
send(FAR, 7, "through the tunnel")

local went = tunnelled("through the tunnel")

if not went then
  fail("a datagram for 203.0.113.5 did not go into the tunnel")
elseif went.src ~= ADDRESS then
  fail("a datagram into the tunnel was from " .. ipv4.text(went.src))
else
  print("tun: 203.0.113.5:7 went into the tunnel, from 10.7.0.2")
end

local echo, from, from_port = sock:receive()

if echo == "through the tunnel" and from == FAR and from_port == 7 then
  print("tun: its echo came out of the tunnel, from 203.0.113.5:7")
else
  fail("no echo out of the tunnel: " .. tostring(echo))
end

-- TCP: a connection to this machine's own tunnel address goes into the
-- ring at every segment, both ways.
do
  local listener = fs.listen("/Network", 8000)
  local client = listener and fs.connect("/Network", ADDRESS, 8000, true)
  local server

  -- Four seconds at most, at 250 ticks a second: the SYN-ACK is sent
  -- again after one.
  for _ = 1, 400 do
    if server or not client then break end
    reflect()
    server = fs.accept("/Network", listener, 1)
    if not server then sys.sleep(2) end
  end

  if not server then
    local tcp, flags = 0, {}

    for _, s in ipairs(seen) do
      if s.proto == 6 then
        tcp = tcp + 1
        flags[#flags + 1] = ("%d>%d:%x"):format(s.sport, s.dport, s.flags)
      end
    end

    local conns = {}
    local st = fs.net_stats("/Network")

    for _, c in ipairs(st and st.connections or {}) do
      conns[#conns + 1] = ("%s/%s %d>%d"):format(c.kind, c.state, c.local_port, c.remote_port)
    end

    local _, why = fs.accept("/Network", listener, 1)

    fail(("no TCP connection through the tunnel: %d segments %s; %s; accept: %s")
         :format(tcp, table.concat(flags, " "), table.concat(conns, ", "), tostring(why)))
  else
    local want, got = 20000, 0
    local text = ("k"):rep(want)
    local at = 1

    for _ = 1, 400 do
      if at <= #text then
        at = at + client:write(text:sub(at))
      end

      reflect()

      local bytes = server:read()

      if bytes then got = got + #bytes end
      if got >= want then break end
      sys.sleep(5)
    end

    local mss, most = nil, 0

    for _, s in ipairs(seen) do
      if s.proto == 6 then
        mss = mss or s.mss
        if s.carries > most then most = s.carries end
      end
    end

    if got ~= want then
      fail(("TCP through the tunnel brought %d of %d bytes"):format(got, want))
    elseif mss ~= MTU - 40 or most > MTU - 40 or most == 0 then
      fail(("TCP's segments did not fit the tunnel: mss %s, the largest %d")
           :format(tostring(mss), most))
    elseif synacks < 2 then
      fail("the connection opened without its SYN-ACK sent again")
    else
      print(("tun: TCP through the tunnel, %d bytes, mss %d, segments at most %d, "
             .. "its lost SYN-ACK sent again"):format(got, mss, most))
    end

    client:close()
    server:close()
  end
end

-- A name: asked of the tunnel's DNS, through the tunnel.
do
  fs.resolve("example.com", 25)
  reflect()

  local asked

  for _, s in ipairs(seen) do
    if s.proto == 17 and s.dport == 53 then asked = s end
  end

  if asked and asked.dst == DNS and asked.src == ADDRESS then
    print("tun: names asked of 10.7.0.1, through the tunnel")
  else
    fail("no question for the tunnel's DNS went into the tunnel")
  end
end

-- The kill switch: the tunnel down, and nothing goes.
tun:state(false, true)
send(FAR, 7, "killed")

local killed = tun:state(false, true)

if tunnelled("killed") then
  fail("with the tunnel down, a datagram went into it")
elseif killed < 1 then
  fail("the kill switch dropped nothing")
else
  print(("tun: the kill switch dropped %d"):format(killed))
end

do
  local c, error = fs.connect("/Network", FAR, 80)

  if c then
    fail("a connection opened while the kill switch was on")
  else
    print("tun: the kill switch refused a connection: " .. tostring(error))
  end
end

-- And without it, a tunnel that is down is as though there were none.
tun:state(false, false)
send(FAR, 7, "outside")

if tunnelled("outside") then
  fail("a datagram went into a tunnel that is down")
else
  print("tun: with the tunnel down and no kill switch, through the card")
end

sock:close()
tun:close()
sys.sleep(50)
print(("tun: check done, %d failed"):format(failed))
