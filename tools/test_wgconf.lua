-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- WireGuard's `.conf`, read and written, checked on this computer with no
-- machine booted (`user/lib/wgconf.lua`, `docs/vpn.md` V5).
--
--   build/host/lua tools/test_wgconf.lua
--
-- A provider's file as the providers write them - IPv6 halves, a DNS list,
-- `wg-quick`'s Linux lines - read for what Kosmos uses, and what it left
-- said; the copy kept written without the private key and read back the
-- same; and every file that cannot be a VPN refused with its reason.

-- Base64 for the host, where the Compress Kit is C inside a process. The
-- kit's own is held to RFC 4648 by its own suite; this is only the stand-in.
local ABC = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function b64(s)
  return ((s:gsub(".", function(c)
    local r, b = "", c:byte()
    for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return ABC:sub(c + 1, c + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

local function unb64(s)
  s = s:gsub("[^%w%+/=]", "")
  return (s:gsub(".", function(x)
    if x == "=" then return "" end
    local r, f = "", (ABC:find(x, 1, true) - 1)
    for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end):gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
    if #x ~= 8 then return "" end
    local c = 0
    for i = 1, 8 do c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0) end
    return string.char(c)
  end))
end

use = function(path)
  if path == "/Kosmos/Kits/compress" then return { base64 = b64, unbase64 = unb64 } end
  return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
end

local wgconf = dofile("user/lib/wgconf.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then
    failed = failed + 1
    print("FAIL: " .. what)
  end
end

-- Made up, every one: keys of 32 bytes each, addresses from the ranges
-- kept for documentation.
local PRIV = b64(("\1"):rep(32))
local PEER = b64(("\2"):rep(32))
local PSK = b64(("\3"):rep(32))

local PROVIDER = table.concat({
  "# A provider's file, as they come",
  "[Interface]",
  "PrivateKey = " .. PRIV,
  "Address = 10.64.18.203/32, fc00:bbbb:bbbb:bb01::1:12ca/128",
  "DNS = 10.64.0.1, fc00:bbbb:bbbb:bb01::1",
  "PostUp = iptables -I OUTPUT ! -o %i -j REJECT",
  "",
  "[Peer]",
  "PublicKey = " .. PEER,
  "PresharedKey = " .. PSK,
  "AllowedIPs = 0.0.0.0/0, ::/0",
  "Endpoint = nl-ams-wg-004.example.net:51820",
  "PersistentKeepalive = 25",
}, "\r\n")

do
  local c, why = wgconf.read(PROVIDER)

  check(c ~= nil, "a provider's file refused: " .. tostring(why))
  c = c or {}
  check(c.private == ("\1"):rep(32), "its private key not read")
  check(c.peer == ("\2"):rep(32), "the server's key not read")
  check(c.psk == ("\3"):rep(32), "the preshared key not read")
  check(c.address == ipv4.bytes("10.64.18.203") and c.prefix == 32, "the address not read")
  check(c.dns == ipv4.bytes("10.64.0.1"), "the DNS not read")
  check(c.host == "nl-ams-wg-004.example.net" and c.port == 51820, "the server not read")
  check(c.keepalive == 25, "the keepalive not read")
  check(#c.allowed == 1 and c.allowed[1][2] == 0 and wgconf.full(c), "not a full tunnel")
  check(c.kill_switch == true and c.at_start == false, "the defaults are not block on, start off")

  local said = table.concat(c.ignored or {}, " | ")
  check(said:find("IPv6 address", 1, true) and said:find("::/0", 1, true)
        and said:find("postup", 1, true) and said:find("its DNS fc00", 1, true),
        "what was left out not said: " .. said)

  -- The copy kept: no private key in it, and read back the same.
  local text = wgconf.write(c)
  check(not text:find(PRIV, 1, true), "the copy kept has the private key in it")
  check(not text:lower():find("privatekey", 1, true), "the copy kept names a PrivateKey")

  local back, bwhy = wgconf.read(text)
  check(back ~= nil, "the copy kept does not read back: " .. tostring(bwhy))
  back = back or {}
  check(back.private == nil, "the copy kept read back with a key")
  check(back.peer == c.peer and back.psk == c.psk and back.address == c.address
        and back.dns == c.dns and back.host == c.host and back.port == c.port
        and back.keepalive == c.keepalive and #back.allowed == 1
        and back.kill_switch == true and back.at_start == false,
        "the copy kept read back different")
  check(#back.ignored == 0, "the copy kept has what it does not read: "
        .. table.concat(back.ignored, " | "))

  -- This machine's two choices survive the copy.
  c.kill_switch, c.at_start = false, true
  local again = wgconf.read(wgconf.write(c)) or {}
  check(again.kill_switch == false and again.at_start == true, "the two choices not kept")

  -- What `vpn.up` is handed.
  local cfg = wgconf.config(back, "Provider")
  check(cfg.name == "Provider" and cfg.kill_switch == true and cfg.host == back.host
        and cfg.peer == back.peer and cfg.allowed == back.allowed, "the config is not the file's")
end

-- A split tunnel: only these networks, and no kill switch for it.
do
  local c = wgconf.read(table.concat({
    "[Interface]", "PrivateKey = " .. PRIV, "Address = 10.8.0.2",
    "[Peer]", "PublicKey = " .. PEER, "Endpoint = 203.0.113.7:51820",
    "AllowedIPs = 192.168.1.0/24,10.8.0.0/24",
  }, "\n"))

  check(c and not wgconf.full(c) and #c.allowed == 2 and c.prefix == 32,
        "a split tunnel not read as two networks")
  check(c and table.concat(wgconf.networks(c), ", ") == "192.168.1.0/24, 10.8.0.0/24",
        "its networks not written as a person writes them")
  check(c and wgconf.config(c, "Home").kill_switch == false,
        "a split tunnel given the kill switch")
end

-- Refused, each with its reason.
local function refused(text, words)
  local c, why = wgconf.read(text)
  check(c == nil and tostring(why):find(words, 1, true),
        ("%q not refused for %q: %s"):format(text:sub(1, 40), words, tostring(why)))
end

local GOOD_PEER = "[Peer]\nPublicKey = " .. PEER .. "\nEndpoint = a.example:1\nAllowedIPs = 0.0.0.0/0\n"
refused("[Interface]\nPrivateKey = nope\n", "PrivateKey is not a key")
refused("PrivateKey = " .. PRIV .. "\n", "before [Interface]")
refused("[Interface]\nAddress = 10.0.0.2\n" .. GOOD_PEER .. GOOD_PEER, "more than one server")
refused("[Interface]\nAddress = fc00::2/128\n" .. GOOD_PEER, "no IPv4 Address")
refused("[Interface]\nAddress = 10.0.0.2\n", "no [Peer]")
refused("[Interface]\nAddress = 10.0.0.2\n[Peer]\nPublicKey = " .. PEER .. "\nAllowedIPs = 0.0.0.0/0\n",
        "no Endpoint")
refused("[Interface]\nAddress = 10.0.0.2\n[Peer]\nPublicKey = " .. PEER .. "\nEndpoint = [fc00::1]:51820\n",
        "IPv6 address")
refused("[Interface]\nAddress = 10.0.0.2\n[Peer]\nPublicKey = " .. PEER .. "\nEndpoint = a.example:1\nAllowedIPs = ::/0\n",
        "no IPv4 AllowedIPs")
refused("[Interface]\nAddress = 10.0.0.2\n[Peer]\nPublicKey = " .. PEER .. "\nEndpoint = a.example:1\nAllowedIPs = "
        .. ("10.0.0.0/24, "):rep(9) .. "\n", "more than 8 networks")
refused("[Interface]\nAddress = 10.0.0.2\nMTU = 9000\n" .. GOOD_PEER, "MTU")
refused("[Wireguard]\n", "a section WireGuard does not have")
refused("[Interface]\njust words\n", "is not Key = value")
refused("not a conf at all", "is not Key = value")

-- A key both ways.
check(wgconf.key_bytes(wgconf.key(("\7"):rep(32))) == ("\7"):rep(32), "a key not the same both ways")
check(wgconf.key_bytes("too short") == nil, "a short key taken")

if failed == 0 then
  print(("PASS: %d checks on wgconf: a provider's file, the copy kept without its key, "
         .. "a split tunnel, and %d refusals"):format(checks, 13))
else
  print(("FAIL: %d of %d checks on wgconf"):format(failed, checks))
  os.exit(1)
end
