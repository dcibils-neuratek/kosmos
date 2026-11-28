-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The VPN, from the prompt (`docs/vpn.md` V4 and V5).
-- kosmos: needs vpn
--
--   vpn                        the VPNs kept, and which is on
--   vpn status                 what is on, and how it is going
--   vpn on NAME                that one on, and any other off
--   vpn off                    the VPN off
--   vpn import FILE [NAME]     a provider's `.conf` kept: its private key in
--                              the keyring, the rest in /Home/Preferences/VPN
--   vpn new NAME SERVER:PORT KEY ADDRESS [NETWORKS]
--                              one for a server of your own: a key pair made
--                              here and its public half said, to give the
--                              server; KEY is the server's public key,
--                              ADDRESS this machine's inside it, NETWORKS
--                              what goes through it, everything unless said
--   vpn remove NAME            forgotten: its key and its file
--   vpn boot                   the one that was on, on again (the shell's, at boot)
--   vpn check PRIV PEER        a VPN to 10.9.0.1:51820 brought up and used, for
--                              `tools/run_vpn.py`: PRIV this machine's private
--                              key and PEER the server's public key, in base64
--                              as a `.conf` writes them (and as fits a boot
--                              command's 128 bytes, which hex would not)
--
-- A name with spaces in it is written in quotes: `vpn on "Provider - Amsterdam"`.
--
-- Through `/Network/VPN`, `wgd`'s door, which this program holds because
-- it declares it and the image serves it (`vpn.lua`, the library), and the
-- same door Network's VPN page uses: what is kept here is kept there.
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
local wgconf = use("/Kosmos/Libraries/wgconf.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local files = use("/Kosmos/Libraries/files.lua")

local words = files.words(args)

local function hex(s)
  return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

local key_of = wgconf.key_bytes

-- How long ago, in the words a person reads: "12 s", "3 min", "2 h 14 min".
local function ago(seconds)
  if seconds < 90 then return seconds .. " s" end
  if seconds < 3600 then return (seconds // 60) .. " min" end
  return ("%d h %d min"):format(seconds // 3600, seconds % 3600 // 60)
end

local function show(st)
  if st.state == "off" then
    print("vpn: off")
    return
  end

  local now = (fs.read("/Devices/clock") or {}).epoch or 0

  print(("vpn: %s is %s%s, server %s:%d, this machine %s inside"):format(
    st.name, st.state, st.since_unix > 0 and now >= st.since_unix
      and (" " .. ago(now - st.since_unix)) or "",
    ipv4.text(st.endpoint), st.port, ipv4.text(st.address)))
  print(("vpn: %d handshakes%s, %s out, %s in, %d refused%s"):format(
    st.handshakes, st.handshake_unix > 0 and now >= st.handshake_unix
      and (", the last " .. ago(now - st.handshake_unix) .. " ago") or "",
    files.size(st.tx_bytes), files.size(st.rx_bytes), st.refused,
    st.kill_switch and (", the kill switch on, " .. st.killed .. " blocked") or ""))

  if st.problem then print("vpn: " .. st.problem) end
end

local function said(ok, why, line)
  print(ok and ("vpn: " .. line) or ("vpn: " .. tostring(why)))
end

local command = words[1]

if command == nil then
  local kept = vpn.list()
  local st = vpn.status()

  if #kept == 0 then print("vpn: none kept - vpn import FILE, or vpn new") end

  for _, v in ipairs(kept) do
    local state = (st and st.name == v.name) and st.state or "off"

    print(("vpn: %-24s %-22s %s"):format(v.name,
      v.broken and "a file that does not read"
        or (wgconf.full(v.conf) and "everything" or table.concat(wgconf.networks(v.conf), ", ")),
      v.broken and v.broken or state))
  end

  if st and st.state ~= "off" and not (function()
       for _, v in ipairs(kept) do if v.name == st.name then return true end end
     end)() then
    print(("vpn: %s is %s, and not kept here"):format(st.name, st.state))
  end
  return
end

if command == "status" then
  local st, why = vpn.status()

  if not st then print("vpn: " .. tostring(why)) return end
  show(st)
  return
end

if command == "off" then
  local st, why = vpn.off()

  said(st, why, "off")
  return
end

if command == "on" then
  if not words[2] then print("vpn: on NAME") return end

  local st, why = vpn.on(words[2])

  said(st, why, words[2] .. " asked on, " .. tostring(st and st.state))
  return
end

if command == "import" then
  local file = words[2] and files.abs(words[2], cwd)

  if not file then print("vpn: import FILE [NAME]") return end

  local text = fs.read(file)

  if type(text) ~= "string" then print("vpn: " .. file .. " could not be read") return end

  local name = words[3] or vpn.name_from(file)
  local conf, public = vpn.import(text, name)

  if not conf then print("vpn: not kept: " .. tostring(public)) return end

  print(("vpn: kept %s, %s through %s:%d; its private key is in the keyring, "
         .. "and the file can be thrown away"):format(name,
    wgconf.full(conf) and "everything" or table.concat(wgconf.networks(conf), ", "),
    conf.host, conf.port))
  print("vpn: this machine's public key " .. wgconf.key(public))
  for _, what in ipairs(conf.ignored) do print("vpn: left out " .. what) end
  return
end

if command == "new" then
  local name, server, key, address = words[2], words[3], words[4], words[5]
  local host, port = tostring(server):match("^(.-):(%d+)$")

  if not (name and host and key_of(key) and address) then
    print("vpn: new NAME SERVER:PORT KEY ADDRESS [NETWORKS]")
    return
  end

  local text = table.concat({
    "[Interface]", "Address = " .. address,
    "[Peer]", "PublicKey = " .. key, "Endpoint = " .. host .. ":" .. port,
    "AllowedIPs = " .. (words[6] or "0.0.0.0/0"),
  }, "\n")
  local conf, why = wgconf.read(text)

  if not conf then print("vpn: not kept: " .. tostring(why)) return end

  local made, public = vpn.make(name, conf)

  if not made then print("vpn: not kept: " .. tostring(public)) return end

  print("vpn: kept " .. name .. "; give the server this machine's public key:")
  print("vpn: " .. wgconf.key(public))
  return
end

if command == "remove" then
  if not words[2] then print("vpn: remove NAME") return end

  local ok, why = vpn.remove(words[2])

  said(ok, why, words[2] .. " forgotten, its key and its file")
  return
end

-- At boot, from the shell (`init.lua`): the VPN that was on, on again.
if command == "boot" then
  local name, st, why = vpn.at_boot()

  if name then said(st, why, "on again at start: " .. name)
  else print("vpn: none was on, and none is on at start") end
  return
end

if command ~= "check" then
  print("vpn: on, off, status, import, new, remove - or nothing, for the list")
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

-- **The network changed under it** (V6): `run_vpn.py` cuts the wire for
-- two seconds on this line, and brings this machine back to the server from
-- another port, as a NAT that forgot it or another network does. WireGuard
-- has no connection to lose: the next packet sealed in the session is the
-- server's news of where this machine is now.
print("vpn: change the network")
sys.sleep(3000)

do
  local t0 = sys.ticks()
  local before = st and st.handshakes or 0
  local reply, why = http.get("http://10.7.0.1/")

  st = vpn.status()

  if reply and reply:find("kosmos through wireguard", 1, true) then
    print(("vpn: the network changed, and the page came through in %d ms, %d handshake%s since"):format(
      (sys.ticks() - t0) * 1000 // hz, st.handshakes - before,
      st.handshakes - before == 1 and "" or "s"))
  else
    fail("the network changed, and no page came through: " .. tostring(why))
  end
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

-- **Held, and `wgd` stopped** (V6): on once more, with the kill switch, to
-- the server that is gone, and left on. `run_vpn.py` ends `wgd` at the
-- prompt on reading this; the stack's life line takes `tun0` down with it,
-- and its hold keeps what is tried after off the card.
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

if not st or not st.tunnel_open then fail("held, tun0 was never opened") end

sys.sleep(100)
print(("vpn: check done, %d failed"):format(failed))
print("vpn: held, stop wgd")
