-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- knownhosts: the servers' keys this machine has met, one door for every
-- SSH client here (`docs/sshclient.md`, *Known server keys*; `transfer.md`).
--
--   local known = use("/Kosmos/Libraries/knownhosts.lua")
--   local here = known.name("m700", 22)        -- "m700:22"
--   known.key(here)                            -- its key in hex, or nil
--   known.remember(here, hex)                  -- kept; true, or nil and why
--   known.forget(here)                         -- the line taken out
--   known.fingerprint(hex)                     -- "SHA256:...", as ssh says it
--
-- **The file is `/Home/Settings/SSH/known_hosts`**, as the `ssh` program
-- wrote it before this library existed, and in the same shape: a line a
-- server, `host:port` and its Ed25519 key as 64 hex digits. A file written
-- by an older `ssh` reads here unchanged. A line that is not that shape is
-- passed over when reading and kept when writing, so a person's own notes
-- in it survive.
--
-- **Who uses it**: the `ssh` program, Remote Terminal, and the file
-- transfer client when it is built. Each asked the same question in its
-- own Lua before; a second copy of how a key is kept is the defect the
-- premise names (`CLAUDE.md`, *Kits, servers and drivers supply*).
--
-- The text functions (`parse`, `find`, `with`, `without`) take and give the
-- file's text and touch nothing, so the host test holds them without a
-- machine (`tools/test_remotehosts.lua`); `key`, `remember` and `forget`
-- read and write the file through `fs`.

local known = {}

known.DIR = "/Home/Settings/SSH"
known.FILE = known.DIR .. "/known_hosts"

-- How a server is named in the file: its host as typed and its port.
function known.name(host, port)
  return tostring(host) .. ":" .. tostring(tonumber(port) or 22)
end

--------------------------------------------------------------------------
-- The file's text.
--------------------------------------------------------------------------

-- Every well-formed line, in order: `{ name =, key = }` each.
function known.parse(text)
  local out = {}

  for line in tostring(type(text) == "string" and text or ""):gmatch("[^\n]+") do
    local name, key = line:match("^(%S+)%s+(%x+)%s*$")

    if name and #key == 64 then out[#out + 1] = { name = name, key = key:lower() } end
  end

  return out
end

-- The key kept for `name` in `text`, or nil. The first line wins, as it
-- did in `ssh`.
function known.find(text, name)
  for _, e in ipairs(known.parse(text)) do
    if e.name == name then return e.key end
  end

  return nil
end

-- `text` without the lines for `name`; every other line kept as it was.
function known.without(text, name)
  local out = {}

  for line in tostring(type(text) == "string" and text or ""):gmatch("[^\n]+") do
    if line:match("^(%S+)") ~= name then out[#out + 1] = line end
  end

  return #out > 0 and (table.concat(out, "\n") .. "\n") or ""
end

-- `text` with `name` kept as `key`: a line of its own at the end, any
-- older line for the same name taken out first.
function known.with(text, name, key)
  local rest = known.without(text, name)

  return rest .. name .. " " .. key:lower() .. "\n"
end

--------------------------------------------------------------------------
-- The file.
--------------------------------------------------------------------------

local function read()
  local text = fs.read(known.FILE)

  return type(text) == "string" and text or ""
end

local function write(text)
  use("/Kosmos/Libraries/files.lua").make_folder(known.DIR)

  local ok, why = fs.write(known.FILE, text)

  if not ok then return nil, tostring(why) end

  return true
end

-- The key kept for `name`, or nil.
function known.key(name)
  return known.find(read(), name)
end

-- `key`, 64 hex digits, kept for `name`. True, or nil and why.
function known.remember(name, key)
  if type(key) ~= "string" or #key ~= 64 or key:find("%X") then
    return nil, "a server's key is 64 hex digits"
  end

  return write(known.with(read(), name, key))
end

-- The key kept for `name` let go, for a machine that was set up again.
-- True, or nil and why; true as well when there was none.
function known.forget(name)
  local text = read()

  if not known.find(text, name) then return true end

  return write(known.without(text, name))
end

--------------------------------------------------------------------------
-- A key as a person reads it.
--------------------------------------------------------------------------

local function unhex(hex)
  return (hex:gsub("%x%x", function(two) return string.char(tonumber(two, 16)) end))
end

-- The SSH wire's string: four bytes of length, then the bytes.
local function wire(s)
  local n = #s

  return string.char(n >> 24 & 255, n >> 16 & 255, n >> 8 & 255, n & 255) .. s
end

--
-- **The fingerprint OpenSSH prints**, `SHA256:` and the base64 of the hash
-- of the key's blob, unpadded - the one the SSH Kit's `host` event carries
-- for a key the server showed. This is for a key that was *kept*, which
-- only this file has: the changed-key sheet shows both side by side. The
-- hashing and the base64 are the Crypto and Compress Kits'; `kits` is for
-- the host test, which hands its own.
--
function known.fingerprint(hex, kits)
  if type(hex) ~= "string" or #hex ~= 64 or hex:find("%X") then return nil end

  local crypto = kits and kits.crypto or use("/Kosmos/Kits/crypto")
  local compress = kits and kits.compress or use("/Kosmos/Kits/compress")
  local blob = wire("ssh-ed25519") .. wire(unhex(hex))
  local digest = unhex(crypto.sha256(blob))

  return "SHA256:" .. (compress.base64(digest):gsub("=+$", ""))
end

return known
