-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The VPN, from the prompt (`docs/vpn.md` V4; V5 adds the rest).
-- kosmos: needs vpn
--
--   vpn                 what is on, and how it is going
--   vpn off             the VPN off
--   vpn check PRIV PEER a VPN to 10.9.0.1:51820 brought up and used, for
--                       `tools/run_vpn.py`: PRIV this machine's private key
--                       and PEER the server's public key, in base64 as a
--                       `.conf` writes them (and as fits a boot command's
--                       128 bytes, which hex would not)
--
-- Through `/Network/VPN`, `wgd`'s door, which this program holds because
-- it declares it and the image serves it (`vpn.lua`, the library).
--
-- What `check` does, each said on a line of its own and `FAIL` when not:
--   - the private key kept in the keyring, its public key told back;
--   - a full tunnel asked for, with the kill switch, and up within ten
--     seconds - a handshake with the server;
--   - a page fetched from 10.7.0.1, which only the tunnel reaches;
--   - a name asked of the tunnel's DNS, answered as only it answers;
--   - a megabyte downloaded through it, and the rate said;
--   - "stop the peer": `run_vpn.py` stops the server, and a connection
--     tried then must not leave but to it;
--   - off, and on again to the stopped server: connecting, and never up,
--     and with the kill switch a connection and a datagram tried then
--     dropped - nothing on the wire but WireGuard's handshakes;
--   - the VPN off, and the tunnel gone with it.
--

local vpn = use("/Kosmos/Libraries/vpn.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

local function hex(s)
  return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

local function key_of(text)
  if type(text) ~= "string" or #text ~= 44 or text:find("[^%w%+/=]") then return nil end

  local compress = use("/Kosmos/Kits/compress")
  local ok, bytes = pcall(compress.unbase64, text)

  return ok and type(bytes) == "string" and #bytes == 32 and bytes or nil
end

local function show(st)
  if st.state == "off" then
    print("vpn: off")
    return
  end

  print(("vpn: %s is %s, server %s:%d, this machine %s inside"):format(
    st.name, st.state, ipv4.text(st.endpoint), st.port, ipv4.text(st.address)))
  print(("vpn: %d handshakes, %d bytes out, %d in, %d refused%s"):format(
    st.handshakes, st.tx_bytes, st.rx_bytes, st.refused,
    st.kill_switch and (", the kill switch on, " .. st.killed .. " blocked") or ""))

  if st.problem then print("vpn: " .. st.problem) end
end

if words[1] == nil or words[1] == "status" then
  local st, why = vpn.status()

  if not st then print("vpn: " .. tostring(why)) return end
  show(st)
  return
end

if words[1] == "off" then
  local st, why = vpn.down()

  print(st and "vpn: off" or ("vpn: " .. tostring(why)))
  return
end

if words[1] ~= "check" then
  print("vpn: status, off, or check PRIVATE PEER")
  return
end

local private, peer = key_of(words[2]), key_of(words[3])

if not private or not peer then
  print("vpn: check PRIVATE PEER, each a key in base64")
  return
end

local failed = 0

local function fail(what)
  failed = failed + 1
  print("vpn: FAIL " .. what)
end

local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local public, why = vpn.keep_key("check", private)

if not public then
  print("vpn: FAIL the key was not kept: " .. tostring(why))
  print("vpn: check done, 1 failed")
  return
end

print("vpn: key kept, public " .. hex(public))

if vpn.public("check") ~= public then
  fail("the keyring's key did not give the same public key")
end

local st, err = vpn.up({
  name = "check", host = "10.9.0.1", port = 51820, peer = peer,
  address = ipv4.bytes("10.7.0.2"), dns = ipv4.bytes("10.7.0.1"), mtu = 1420,
  kill_switch = true, allowed = { { ipv4.bytes("0.0.0.0"), 0 } },
})

if not st then
  print("vpn: FAIL not asked up: " .. tostring(err))
  print("vpn: check done, 1 failed")
  return
end

print("vpn: asked up, " .. st.state)

-- Up within ten seconds: the handshake, and the stack told.
local began = sys.ticks()

for _ = 1, 100 do
  st = vpn.status()
  if st and st.state == "up" then break end
  sys.sleep(25)
end

if not st or st.state ~= "up" then
  fail("not up in ten seconds: " .. tostring(st and st.state) .. " "
       .. tostring(st and st.problem))
else
  print(("vpn: up in %d ms, %d handshake"):format(
    (sys.ticks() - began) * 1000 // hz, st.handshakes))
end

local http = use("/Kosmos/Libraries/http.lua")

-- A page only the tunnel reaches.
do
  local reply, why = http.get("http://10.7.0.1/")

  if reply and reply:find("kosmos through wireguard", 1, true) then
    print("vpn: the page came through the tunnel")
  else
    fail("no page from 10.7.0.1: " .. tostring(why))
  end
end

-- A name: only the tunnel's DNS answers 10.7.0.53.
do
  local address, why = fs.resolve("vpn.kosmos.test", 250)

  if address == ipv4.bytes("10.7.0.53") then
    print("vpn: vpn.kosmos.test is 10.7.0.53, asked through the tunnel")
  else
    fail("the name was not answered by the tunnel's DNS: "
         .. tostring(address and ipv4.text(address) or why))
  end
end

-- A megabyte, and how fast.
do
  local want = 1048576
  local t0 = sys.ticks()
  local reply, why = http.get("http://10.7.0.1/bytes/" .. want)
  local s = math.max((sys.ticks() - t0) / hz, 1e-6)
  local body = reply and reply:match("\r\n\r\n(.*)$")

  if body and #body == want then
    print(("vpn: %d bytes through the tunnel in %.2f s, %.2f MB a second"):format(
      want, s, want / s / 1e6))
  else
    fail("the download brought " .. tostring(body and #body) .. " bytes: " .. tostring(why))
  end
end

st = vpn.status()

if st and st.rx_bytes > 1048576 and st.tx_packets > 0 then
  print(("vpn: counted %d bytes in, %d out"):format(st.rx_bytes, st.tx_bytes))
else
  fail("the counters did not see the download")
end

-- The server stopped: what is tried now goes to it or nowhere.
-- `run_vpn.py` stops it on reading this line; two seconds is room.
print("vpn: stop the peer")
sys.sleep(500)

do
  local c = fs.connect("/Network", ipv4.bytes("203.0.113.5"), 80, true)

  sys.sleep(250)
  if c then c:close() end
  print("vpn: a connection tried with the server gone")
end

-- Off, and on again to a server that does not answer: connecting, with the
-- kill switch - so what is tried now is dropped, never sent around.
vpn.down()

st = vpn.up({
  name = "check", host = "10.9.0.1", port = 51820, peer = peer,
  address = ipv4.bytes("10.7.0.2"), dns = ipv4.bytes("10.7.0.1"), mtu = 1420,
  kill_switch = true, allowed = { { ipv4.bytes("0.0.0.0"), 0 } },
})

for _ = 1, 100 do
  st = vpn.status()
  if st and st.tunnel_open then break end
  sys.sleep(5)
end

if not st or not st.tunnel_open then
  fail("on again, tun0 was never opened")
else
  local before = st.killed
  local c = fs.connect("/Network", ipv4.bytes("203.0.113.5"), 80, true)
  local sock = fs.udp("/Network", 0)

  if sock then sock:send(ipv4.bytes("203.0.113.5"), 7, "while connecting") end
  sys.sleep(500)
  if c then c:close() end
  if sock then sock:close() end

  st = vpn.status()

  if st.state ~= "connecting" then
    fail("with the server gone, the VPN said " .. tostring(st.state))
  elseif st.killed <= before then
    fail(("the kill switch dropped nothing while connecting: %d before, %d after, "
          .. "a connection %s"):format(before, st.killed, c and "made" or "refused"))
  else
    print(("vpn: connecting to a server gone, the kill switch dropped %d"):format(
      st.killed - before))
  end
end

-- Off, and the tunnel with it.
st = vpn.down()

if not st or st.state ~= "off" then
  fail("not off: " .. tostring(st and st.state))
else
  print("vpn: off")
end

sys.sleep(100)
print(("vpn: check done, %d failed"):format(failed))
