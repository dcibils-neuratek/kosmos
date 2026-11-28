-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The VPN: `/Network/VPN`, `wgd` (`docs/vpn.md` V4, `user/include/vpnproto.h`).
--
--   local vpn = use("/Kosmos/Libraries/vpn.lua")
--   vpn.keep_key(name, key)        -> its public key: a private key kept
--   vpn.new_key(name)              -> the public key of one made here
--   vpn.public(name)               -> the public key of what is kept
--   vpn.forget(name)
--   vpn.up(config)                 -> the status: connecting
--   vpn.down()
--   vpn.status()                   -> { state, name, endpoint, ... }
--
-- Keys are 32 bytes, as strings; addresses four, as `ipv4.bytes` makes
-- them. `config` is what a `.conf` says but its private key, which is the
-- keyring's: { name, host, port, peer (the server's public key), psk,
-- address, dns, mtu, keepalive, kill_switch, allowed = { { addr, prefix },
-- ... } }.
--
-- Only a program that declares `kosmos: needs vpn` has the door, and only
-- one the image serves (`init.lua`, `keyring_grant`): a program that could
-- switch the VPN off could make what is meant to go through it leak.
--

local M = {}

local CONFIG = "<c32c64c32c32c4c4I2I2I2I2I4" .. ("c4Bxxx"):rep(8)
local REQUEST = "<I4I4c32"
local REPLY = "<I4I4c32c32c4c4I2I2I4I8I8I8I8I8I8I8I8I8"
local REPLY_BYTES = 160
local OP = { up = 1, down = 2, status = 3, keep_key = 4, new_key = 5, public = 6, forget = 7 }
local KILL_SWITCH, HAS_PSK, TUNNEL_OPEN = 1, 2, 4
local ZERO32 = ("\0"):rep(32)

M.STATES = { [0] = "off", [1] = "connecting", [2] = "up" }
M.ERRORS = {
  [1] = "the VPN did not understand that",
  [2] = "that is not a VPN this can connect to",
  [3] = "no private key is kept for that VPN",
  [4] = "the keyring would not keep the key",
  [5] = "this machine has no network yet",
  [6] = "the VPN's server could not be found",
  [7] = "the network would not make the tunnel",
  [8] = "no port for the VPN's datagrams",
}

local function fixed(s, n)
  s = s or ""
  if #s > n then return nil end
  return s .. ("\0"):rep(n - #s)
end

local function cut(s) return (s:gsub("%z.*$", "")) end

local function config_bytes(c)
  c = c or {}
  local name, host = fixed(c.name, 32), fixed(c.host, 64)

  if not name or not host then return nil, M.ERRORS[2] end

  local allowed = c.allowed or {}
  if #allowed > 8 then return nil, M.ERRORS[2] end

  local flags = (c.kill_switch and KILL_SWITCH or 0) | (c.psk and HAS_PSK or 0)
  local list = {}

  for i = 1, 8 do
    local a = allowed[i]

    list[#list + 1] = a and a[1] or "\0\0\0\0"
    list[#list + 1] = a and a[2] or 0
  end

  return string.pack(CONFIG, name, host, c.peer or ZERO32, c.psk or ZERO32,
                     c.address or "\0\0\0\0", c.dns or "\0\0\0\0", c.port or 0,
                     c.mtu or 0, c.keepalive or 0, flags, #allowed, table.unpack(list))
end

local function ask(op, config, key)
  local cfg, why = config_bytes(config)

  if not cfg then return nil, why end

  local bytes = string.pack(REQUEST, op, key and 32 or 0, key or ZERO32) .. cfg
  local ok, reply, err = pcall(fs.raw, "/Network/VPN", bytes, nil, "vpn")

  if not ok then return nil, tostring(reply) end
  if type(reply) ~= "string" or #reply < REPLY_BYTES then
    return nil, tostring(err or "this program was not handed the VPN")
  end

  local e, state, name, public, endpoint, address, port, flags, problem, since,
        handshake, handshakes, tx, rx, txp, rxp, refused, killed = string.unpack(REPLY, reply)

  if e ~= 0 then return nil, M.ERRORS[e] or ("error " .. e) end

  return {
    state = M.STATES[state] or tostring(state), name = cut(name), public = public,
    endpoint = endpoint, address = address, port = port,
    kill_switch = flags & KILL_SWITCH ~= 0, tunnel_open = flags & TUNNEL_OPEN ~= 0,
    problem = problem ~= 0 and (M.ERRORS[problem] or ("error " .. problem)) or nil,
    since_unix = since, handshake_unix = handshake, handshakes = handshakes,
    tx_bytes = tx, rx_bytes = rx, tx_packets = txp, rx_packets = rxp,
    refused = refused, killed = killed,
  }
end

function M.keep_key(name, key)
  if type(key) ~= "string" or #key ~= 32 then return nil, M.ERRORS[2] end

  local r, why = ask(OP.keep_key, { name = name }, key)

  return r and r.public, why
end

function M.new_key(name)
  local r, why = ask(OP.new_key, { name = name })

  return r and r.public, why
end

function M.public(name)
  local r, why = ask(OP.public, { name = name })

  return r and r.public, why
end

function M.forget(name)
  local r, why = ask(OP.forget, { name = name })

  return r ~= nil, why
end

function M.up(config) return ask(OP.up, config) end
function M.down() return ask(OP.down) end
function M.status() return ask(OP.status) end

return M
