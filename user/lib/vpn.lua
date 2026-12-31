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
--   vpn.on(name), vpn.off()        a kept one on, and off; remembered
--   vpn.last()                     the one on last, still kept, or the first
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
  [2] = "Kosmos can't connect to that VPN",
  [3] = "there is no private key for that VPN",
  [4] = "the keyring did not save the key",
  [5] = "this machine has no network yet",
  [6] = "couldn't find the VPN's server",
  [7] = "the network couldn't make the tunnel",
  [8] = "there is no free port for the VPN",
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
    return nil, tostring(err or "this program has no access to the VPN")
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


--------------------------------------------------------------------------
-- The VPNs this machine knows (`docs/vpn.md` V5): each a `.conf` without
-- its private key in `/Home/Preferences/VPN`, `<name>.conf`, and its key
-- in the keyring under the same name. Network's VPN page, `vpn` at the
-- prompt and a `.conf` opened from Tracker all keep them here, through
-- these, so there is one place they are and one way they get there.
--------------------------------------------------------------------------

local wgconf = use("/Kosmos/Libraries/wgconf.lua")

-- The settings kit's folder, named by it: a `.conf` is text a person can
-- read, not a table, so it is written beside the settings rather than
-- through them.
M.DIR = use("/Kosmos/Libraries/prefs.lua").DIR .. "/VPN"

-- A VPN's name: its file's, and its key's account in the keyring - so
-- letters, digits, spaces, - _ and . as `wgd`'s `name_good` takes, under `vpnproto.h`'s 32 bytes.
function M.name_ok(name)
  name = tostring(name or "")
  return #name >= 1 and #name <= 31 and not name:find("[^%w %-_%.]")
         and not name:find("^[%s%.]") and not name:find("%s$")
end

local function path_of(name) return M.DIR .. "/" .. name .. ".conf" end

--
-- A name for what a file was called: `nl-ams-wg-004.conf` is
-- `nl-ams-wg-004`, cut to fit and with what a name cannot have taken out.
--
function M.name_from(file)
  local base = tostring(file or ""):match("([^/]+)$") or "VPN"

  base = base:gsub("%.conf$", ""):gsub("[^%w %-_%.]", "-"):gsub("^[%s%.]+", "")
  base = base:sub(1, 31):gsub("%s+$", "")

  return base ~= "" and base or "VPN"
end

-- Every VPN kept: { { name, conf }, ... } in name order. One whose file
-- no longer reads is listed with `broken`, its reason, so the window says
-- so rather than leaving it out.
function M.list()
  local out = {}

  for _, file in ipairs(fs.list(M.DIR) or {}) do
    local name = file:match("^(.+)%.conf$")

    if name then
      local conf, why = wgconf.read(fs.read(path_of(name)))

      out[#out + 1] = { name = name, conf = conf, broken = not conf and why or nil }
    end
  end

  table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)

  return out
end

function M.load(name)
  if not M.name_ok(name) then return nil, "that is not a VPN's name" end

  local text = fs.read(path_of(name))

  if text == nil then return nil, "there is no VPN called " .. name end

  return wgconf.read(text)
end

-- The copy kept, written again: after an edit, or a choice changed.
function M.save(name, conf)
  if not M.name_ok(name) then return nil, "that is not a VPN's name" end

  use("/Kosmos/Libraries/files.lua").make_folder(M.DIR)

  local ok, why = fs.write(path_of(name), wgconf.write(conf))

  if not ok then return nil, tostring(why) end

  return true
end

--
-- **A provider's file, kept**: read, its private key handed to the keyring
-- under `name`, and the rest written to `/Home/Preferences/VPN`. The key
-- first, so a file whose key the keyring would not keep leaves nothing
-- behind. Answers the `conf` as kept and the public key - which is all a
-- window ever shows of the pair.
--
function M.import(text, name)
  if not M.name_ok(name) then return nil, "that is not a VPN's name" end

  local conf, why = wgconf.read(text)

  if not conf then return nil, why end
  if not conf.private then return nil, "the file has no PrivateKey, so a VPN provider did not make it" end

  local public, kwhy = M.keep_key(name, conf.private)

  if not public then return nil, kwhy end

  conf.private = nil

  local ok, swhy = M.save(name, conf)

  if not ok then
    M.forget(name)
    return nil, "not kept: " .. tostring(swhy)
  end

  return conf, public
end

--
-- **One made here** (`vpn.md`, feature 2): the key pair is `wgd`'s - made
-- and kept by it, and only the public half answered, to be given to the
-- server - and `conf` is what the person said of the server.
--
function M.make(name, conf)
  if not M.name_ok(name) then return nil, "that is not a VPN's name" end

  local public, why = M.new_key(name)

  if not public then return nil, why end

  local ok, swhy = M.save(name, conf)

  if not ok then
    M.forget(name)
    return nil, "not kept: " .. tostring(swhy)
  end

  return conf, public
end

-- Forgotten: its key from the keyring and its file from `/Home`, and off
-- first if it is the one that is on.
function M.remove(name)
  if not M.name_ok(name) then return nil, "that is not a VPN's name" end

  local st = M.status()

  if st and st.name == name and st.state ~= "off" then M.off() end

  M.forget(name)

  local ok, why = fs.send(path_of(name), { type = "delete" })

  if not ok then return nil, tostring(why) end

  return true
end

-- On: the one kept under `name`, which turns off any other.
--
-- **Which one was on, remembered** (`docs/vpn.md` V6, decision 4): `on`
-- writes its name into the settings, `off` writes that none is, and at boot
-- `at_boot` brings that one back - so a machine that went down with a VPN
-- on, crashed or not, comes up with it on, and its kill switch holding from
-- the moment it is asked for. Without one remembered, a VPN whose file says
-- `OnAtStart` comes on instead.
--
-- `vpn-on`, not `vpn`: a name in `/Home` is a name whatever its case, and
-- `vpn` is the folder the VPNs are kept in (`testing.md` 18.1042).
--
-- **And the last one on, whatever is on now** (6 December 2026): the VPN
-- page's header switch turns on the one used last, so `last` stays when
-- `on` goes back to false.
--
local function remember(name)
  local prefs = use("/Kosmos/Libraries/prefs.lua")
  local saved = prefs.read("vpn-on")
  local last = name or (type(saved.last) == "string" and saved.last) or false

  return prefs.write("vpn-on", { on = name or false, last = last })
end

function M.on(name)
  local conf, why = M.load(name)

  if not conf then return nil, why end

  local st, uwhy = M.up(wgconf.config(conf, name))

  if st then remember(name) end

  return st, uwhy
end

-- Off, and remembered off: forgotten first, so a `wgd` that does not answer
-- still leaves the machine to come up without it.
function M.off()
  remember(false)
  return M.down()
end

-- The VPN the header switch turns on: the last one on, if it is still kept
-- and reads; else the first that does. Nil when none is kept.
function M.last()
  local saved = use("/Kosmos/Libraries/prefs.lua").read("vpn-on")
  local first = nil

  for _, v in ipairs(M.list()) do
    if not v.broken then
      if v.name == saved.last then return v.name end
      first = first or v.name
    end
  end

  return first
end

-- The VPN to bring back at boot, and the answer to asking for it; nil when
-- there is none to.
function M.at_boot()
  local saved = use("/Kosmos/Libraries/prefs.lua").read("vpn-on")
  local name = type(saved.on) == "string" and saved.on or nil

  if not name then
    for _, v in ipairs(M.list()) do
      if not v.broken and v.conf.at_start then name = v.name break end
    end
  end

  if not name or not M.load(name) then return nil end

  return name, M.on(name)
end

return M
