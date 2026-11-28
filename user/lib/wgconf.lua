-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- WireGuard's `.conf`, read and written (`docs/vpn.md` V5).
--
--   local wgconf = use("/Kosmos/Libraries/wgconf.lua")
--   local conf, why = wgconf.read(text)     -- a provider's file, or ours
--   local text = wgconf.write(conf)         -- ours: never the private key
--   local cfg = wgconf.config(conf, name)   -- what `vpn.up` is handed
--   wgconf.key(bytes) / wgconf.key_bytes(text)   -- a key in base64, and back
--
-- **One reader**, for Network's *Add from file*, `vpn import` at the prompt
-- and a `.conf` opened from Tracker: the format is `wg-quick`'s, lines of
-- `Key = value` under `[Interface]` and `[Peer]`, and a provider writes it
-- as `wg-quick` reads it. What is read:
--
--   [Interface]  PrivateKey, Address, DNS, MTU
--   [Peer]       PublicKey, PresharedKey, Endpoint, AllowedIPs,
--                PersistentKeepalive
--   [Kosmos]     BlockWhenDown, OnAtStart - this machine's own two choices,
--                in the copy kept in `/Home/Preferences/VPN`
--
-- **IPv6 is noted and left out**, as the stack has none (`vpn.md`, *The
-- stack*): a provider's `Address = 10.64.0.2/32, fc00:bbbb::2/128` and
-- `AllowedIPs = 0.0.0.0/0, ::/0` are read for their IPv4 halves, and what
-- was left is in `conf.ignored`, for the window to say. Nothing leaks over
-- IPv6 because nothing here speaks it.
--
-- What it does not read - `PostUp`, `Table`, `FwMark`, a second `[Peer]` -
-- is a `wg-quick` instruction for Linux or a second server, and the first
-- is ignored and said, the second refused: one server a VPN, as `wgd` has.
--
-- A `conf`: { private = 32 bytes or nil, address = 4 bytes, prefix,
-- dns = 4 bytes or nil, mtu, peer = 32 bytes, psk = 32 bytes or nil,
-- host, port, allowed = { { 4 bytes, prefix }, ... }, keepalive,
-- kill_switch, at_start, ignored = { "words", ... } }.

local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local M = {}

M.ALLOWED_MAX = 8           -- `vpnproto.h`'s VPN_ALLOWED_MAX
M.HOST_MAX = 63             -- VPN_HOST_MAX, less its terminator

local compress = nil

local function kit()
  compress = compress or use("/Kosmos/Kits/compress")
  return compress
end

-- A key as a `.conf` writes it: 32 bytes in base64, 44 characters.
function M.key(bytes)
  if type(bytes) ~= "string" or #bytes ~= 32 then return nil end
  return kit().base64(bytes)
end

function M.key_bytes(text)
  text = tostring(text or ""):match("^%s*(.-)%s*$")

  if #text ~= 44 or text:find("[^%w%+/=]") then return nil end

  local ok, bytes = pcall(kit().unbase64, text)

  return ok and type(bytes) == "string" and #bytes == 32 and bytes or nil
end

-- "a.b.c.d/n" as four bytes and n; "a.b.c.d" alone is /32.
local function network(text)
  local a, n = tostring(text):match("^%s*([%d%.]+)/(%d+)%s*$")

  if not a then a, n = tostring(text):match("^%s*([%d%.]+)%s*$"), "32" end

  local bytes = a and ipv4.bytes(a)
  n = tonumber(n)

  if not bytes or not n or n > 32 then return nil end

  return bytes, n
end

local function list(value)
  local out = {}

  for item in tostring(value):gmatch("[^,]+") do
    item = item:match("^%s*(.-)%s*$")
    if item ~= "" then out[#out + 1] = item end
  end

  return out
end

local function yes(value)
  value = tostring(value):lower()
  return value == "true" or value == "yes" or value == "on" or value == "1"
end

--
-- A `.conf`'s text, as a `conf`; or nil and why, in a sentence a window
-- can show as it is.
--
function M.read(text)
  if type(text) ~= "string" then return nil, "that is not a WireGuard file" end

  local conf = { allowed = {}, ignored = {}, kill_switch = true, at_start = false }
  local section, peers, line_no = nil, 0, 0

  local function ignore(what) conf.ignored[#conf.ignored + 1] = what end

  for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
    line_no = line_no + 1

    local line = raw:gsub("\r$", ""):gsub("%s*#.*$", ""):match("^%s*(.-)%s*$")

    if line ~= "" then
      local head = line:match("^%[%s*([%a]+)%s*%]$")

      if head then
        section = head:lower()
        if section == "peer" then peers = peers + 1 end
        if peers > 1 then return nil, "the file names more than one server" end
        if section ~= "interface" and section ~= "peer" and section ~= "kosmos" then
          return nil, ("line %d: a section WireGuard does not have, [%s]"):format(line_no, head)
        end
      else
        local key, value = line:match("^([%a]+)%s*=%s*(.-)$")

        if not key then
          return nil, ("line %d is not Key = value"):format(line_no)
        end
        if not section then
          return nil, ("line %d comes before [Interface]"):format(line_no)
        end

        key = key:lower()

        if section == "interface" and key == "privatekey" then
          conf.private = M.key_bytes(value)
          if not conf.private then return nil, "its PrivateKey is not a key" end
        elseif section == "interface" and key == "address" then
          for _, a in ipairs(list(value)) do
            local bytes, n = network(a)

            if bytes and not conf.address then
              conf.address, conf.prefix = bytes, n
            elseif not bytes and a:find(":", 1, true) then
              ignore("its IPv6 address " .. a)
            elseif not bytes then
              return nil, "its Address " .. a .. " is not an address"
            end
          end
        elseif section == "interface" and key == "dns" then
          for _, d in ipairs(list(value)) do
            local bytes = ipv4.bytes(d)

            if bytes and not conf.dns then conf.dns = bytes
            elseif bytes or d:find(":", 1, true) then ignore("its DNS " .. d)
            else ignore("its search domain " .. d) end
          end
        elseif section == "interface" and key == "mtu" then
          conf.mtu = tonumber(value)
          if not conf.mtu or conf.mtu < 576 or conf.mtu > 1500 then
            return nil, "its MTU is not between 576 and 1500"
          end
        elseif section == "interface" and key == "listenport" then
          ignore("its ListenPort: this machine picks its own")
        elseif section == "interface" then
          ignore(("its %s, which is for Linux"):format(key))
        elseif section == "peer" and key == "publickey" then
          conf.peer = M.key_bytes(value)
          if not conf.peer then return nil, "the server's PublicKey is not a key" end
        elseif section == "peer" and key == "presharedkey" then
          conf.psk = M.key_bytes(value)
          if not conf.psk then return nil, "its PresharedKey is not a key" end
        elseif section == "peer" and key == "endpoint" then
          if value:find("^%[") then return nil, "its server is an IPv6 address" end

          local host, port = value:match("^(.-):(%d+)$")

          port = tonumber(port)
          if not host or host == "" or not port or port < 1 or port > 65535 then
            return nil, "its Endpoint is not host:port"
          end
          if #host > M.HOST_MAX or host:find("[^%w%.%-]") then
            return nil, "its Endpoint's name is not a name"
          end
          conf.host, conf.port = host, port
        elseif section == "peer" and key == "allowedips" then
          for _, a in ipairs(list(value)) do
            local bytes, n = network(a)

            if bytes then
              if #conf.allowed >= M.ALLOWED_MAX then
                return nil, ("more than %d networks through it"):format(M.ALLOWED_MAX)
              end
              conf.allowed[#conf.allowed + 1] = { bytes, n }
            elseif a:find(":", 1, true) then
              ignore("IPv6 through it, " .. a)
            else
              return nil, "its AllowedIPs " .. a .. " is not a network"
            end
          end
        elseif section == "peer" and key == "persistentkeepalive" then
          conf.keepalive = value:lower() == "off" and 0 or tonumber(value)
          if not conf.keepalive or conf.keepalive > 65535 then
            return nil, "its PersistentKeepalive is not a number of seconds"
          end
        elseif section == "kosmos" and key == "blockwhendown" then
          conf.kill_switch = yes(value)
        elseif section == "kosmos" and key == "onatstart" then
          conf.at_start = yes(value)
        else
          ignore(("its %s"):format(key))
        end
      end
    end
  end

  if not conf.address then return nil, "it gives this machine no IPv4 Address" end
  if not conf.peer then return nil, "it has no [Peer] with the server's PublicKey" end
  if not conf.host then return nil, "it does not say where the server is: no Endpoint" end
  if #conf.allowed == 0 then return nil, "nothing goes through it: no IPv4 AllowedIPs" end

  return conf
end

-- Whether everything goes through it: 0.0.0.0/0 among its networks.
function M.full(conf)
  for _, a in ipairs(conf.allowed or {}) do
    if a[2] == 0 then return true end
  end

  return false
end

-- Its networks, as a person writes them.
function M.networks(conf)
  local out = {}

  for _, a in ipairs(conf.allowed or {}) do
    out[#out + 1] = ipv4.text(a[1]) .. "/" .. a[2]
  end

  return out
end

--
-- The text of the copy this machine keeps. **Never the private key**: that
-- is the keyring's, under the VPN's name, and a file in `/Home` with it in
-- would be a key anyone who reads `/Home` has (`keyring.md`).
--
function M.write(conf)
  local out = {
    "# Kept by Kosmos. The private key is in the keyring, not here.",
    "[Interface]",
    ("Address = %s/%d"):format(ipv4.text(conf.address), conf.prefix or 32),
  }

  if conf.dns then out[#out + 1] = "DNS = " .. ipv4.text(conf.dns) end
  if conf.mtu then out[#out + 1] = "MTU = " .. conf.mtu end

  out[#out + 1] = ""
  out[#out + 1] = "[Peer]"
  out[#out + 1] = "PublicKey = " .. M.key(conf.peer)
  if conf.psk then out[#out + 1] = "PresharedKey = " .. M.key(conf.psk) end
  out[#out + 1] = ("Endpoint = %s:%d"):format(conf.host, conf.port)
  out[#out + 1] = "AllowedIPs = " .. table.concat(M.networks(conf), ", ")
  if conf.keepalive and conf.keepalive > 0 then
    out[#out + 1] = "PersistentKeepalive = " .. conf.keepalive
  end

  out[#out + 1] = ""
  out[#out + 1] = "[Kosmos]"
  out[#out + 1] = "BlockWhenDown = " .. tostring(conf.kill_switch ~= false)
  out[#out + 1] = "OnAtStart = " .. tostring(conf.at_start == true)

  return table.concat(out, "\n") .. "\n"
end

--
-- What `vpn.up` is handed for it: `vpn.lua`'s config. The kill switch is
-- for a full tunnel alone, as the design has it - a split tunnel that is
-- down leaves the rest of the network as it was, which is all it ever
-- touched.
--
function M.config(conf, name)
  return {
    name = name, host = conf.host, port = conf.port, peer = conf.peer, psk = conf.psk,
    address = conf.address, dns = conf.dns, mtu = conf.mtu or 0,
    keepalive = conf.keepalive or 0, allowed = conf.allowed,
    kill_switch = conf.kill_switch ~= false and M.full(conf),
  }
end

return M
