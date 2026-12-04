-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- remotehosts: the machines a person reaches by a name they gave them -
-- saved hosts and recent connections - for Remote Terminal, the `ssh`
-- program and the file transfer client alike (`docs/sshclient.md`,
-- *`remotehosts.lua`*, decisions 3 and 8).
--
--   local hosts = use("/Kosmos/Libraries/remotehosts.lua")
--   hosts.list()                         -- every saved host, by name
--   hosts.get("M700")                    -- one, or nil
--   hosts.save(host [, was])             -- kept; true, or nil and why
--   hosts.remove("M700")
--   hosts.recent()                       -- the last connections, newest first
--   hosts.touch(host)                    -- a connection made, at the top
--   hosts.parse("diego@m700:2222")       -- { user =, address =, port = }
--   hosts.parse_url("ftps://files.org")  -- the same, and { protocol = "ftps" }
--   hosts.url(host)                      -- "ftps://files.org", as smbfs is handed it
--
-- **A host is a file**, one per host in `/Home/Settings/Hosts/`, named by
-- the name a person gave it, so Tracker can show them (decision 3). It is
-- a table as text, which a person can open and read:
--
--   { name = "M700", protocol = "sftp", address = "192.168.1.40", port = 22,
--     user = "diego", sign_in = "password", command = "", colours = "Nord",
--     backspace = "delete", keepalive = 30, text_px = 0, lines = 2000,
--     last = 1764672000 }
--
-- **No secret is ever in it.** A password a person asks to keep lives in
-- the keyring; a key's private half lives in the keyring and never leaves
-- it. `clean` below writes only the fields it knows, so a caller that hands
-- in a table with a password in it does not get the password written.
--
-- **Which protocol a host is reached by is in its file**, `protocol`:
-- "sftp" - SSH, which is Remote Terminal's and SFTP's - "ftps" or "ftp".
-- A file written before the field existed has none and reads as "sftp",
-- which is what every host was then. Transfer reads the same file for the
-- address, port, user and sign-in, and passes over the terminal's settings;
-- Remote Terminal writes the protocol back as it read it. It was kept by
-- Transfer beside the hosts, under its own settings, until 3 December 2026
-- (`docs/transfer.md`, *T6 and T7, the rest*).
--
-- **An address with its protocol in front** (`parse_url`, `url`): what
-- Transfer and Connect to Server read a typed `sftp://`, `ftps://` or
-- `ftp://` as, and what the file server is handed, so the two windows
-- cannot read one address two ways. So are the name a server's key is
-- kept under (`key_name`) and the name its place has under `/Network`
-- (`label`).
--
-- **Known server keys are not here**: they are `knownhosts.lua`'s, in the
-- file the `ssh` program has always kept.
--
-- **Recent connections**, the last ten, newest first, in one file beside
-- the hosts, `.recent`, which `list` passes over.
--
-- The text functions take and give tables and touch nothing, so the host
-- test holds them without a machine (`tools/test_remotehosts.lua`).

local hosts = {}

hosts.DIR = "/Home/Settings/Hosts"
hosts.RECENT = hosts.DIR .. "/.recent"
hosts.RECENT_MOST = 10
hosts.NAME_MOST = 64

-- What a host holds, and what it holds when nobody chose.
hosts.DEFAULTS = {
  protocol = "sftp",          -- "sftp", "ftps" or "ftp"
  port = 22,
  sign_in = "password",       -- "password", or "key": this computer's, the keyring signing
  command = "",               -- run on connecting instead of a shell
  colours = "",               -- a scheme in `termschemes.lua`; "" the look's own
  backspace = "delete",       -- "delete" sends 127, "control-h" sends 8
  keepalive = 30,             -- seconds; 0 is off
  text_px = 0,                -- a session's text size; 0 the window's own
  lines = 2000,               -- lines of scrollback a session keeps
}

hosts.LINES_LEAST, hosts.LINES_MOST = 100, 100000

local SIGN_IN = { password = true, key = true }

-- The protocols a host is reached by, each with the port it has when none
-- is typed, and how a window says it.
hosts.PORTS = { sftp = 22, ftps = 990, ftp = 21 }
hosts.WORDS = { sftp = "SFTP", ftps = "FTPS", ftp = "FTP" }

-- A number from a number or its digits, else nil: `tonumber(nil)` is an
-- error, and a field that is missing is not one.
local function num(x)
  if type(x) == "number" then return x end
  if type(x) == "string" then return tonumber(x) end
  return nil
end

local function int(x)
  x = num(x)
  return x and math.tointeger(x) or nil
end
local BACKSPACE = { delete = true, ["control-h"] = true }

--------------------------------------------------------------------------
-- Names and addresses.
--------------------------------------------------------------------------

-- A host's name as a file's: anything but a slash, a control character, a
-- leading dot (the recent list's) or nothing. The name, trimmed, or nil
-- and why.
function hosts.valid_name(name)
  name = tostring(name or ""):match("^%s*(.-)%s*$")

  if name == "" then return nil, "a host needs a name" end
  if name:find("[/%c]") then return nil, "a host's name cannot have / in it" end
  if name:sub(1, 1) == "." then return nil, "a host's name cannot start with a dot" end
  if #name > hosts.NAME_MOST then return nil, "a host's name is 64 letters at most" end

  return name
end

--
-- **An address as typed in the connect field**: `diego@m700`,
-- `diego@192.168.1.40:2222`, `m700`, or `diego@[fe80::1]:22`. The user is
-- nil when none was typed. Nil and why for nothing, or a port that is not
-- one.
--
function hosts.parse(text)
  text = tostring(text or ""):match("^%s*(.-)%s*$")

  if text == "" then return nil, "type an address, such as diego@192.168.1.40" end

  local user, rest = text:match("^([^@]+)@(.+)$")

  if not user then rest = text end

  local address, port = rest:match("^%[([^%]]+)%]:?(%d*)$")

  if not address then
    address, port = rest:match("^([^:]+):(%d+)$")
    if not address then address, port = rest, "" end
  end

  if address == "" or address:find("[%s/@]") then
    return nil, ("%s is not an address"):format(text)
  end

  port = port ~= "" and int(port) or 22

  if not port or port < 1 or port > 65535 then
    return nil, "a port is a number from 1 to 65535"
  end

  return { user = user, address = address, port = port }
end

-- How a host is said in a list: `diego@192.168.1.40`, with `:port` only
-- when it is not 22.
function hosts.said(h)
  local where = tostring(h.address or "")

  if where:find(":", 1, true) then where = "[" .. where .. "]" end
  if (num(h.port) or 22) ~= 22 then where = where .. ":" .. h.port end
  if h.user and h.user ~= "" then where = h.user .. "@" .. where end

  return where
end

--
-- **An address as typed with its protocol**: `sftp://diego@m700:2222`,
-- `ftps://files.org`, `ftp://anonymous@mirror`, and `diego@m700`, which is
-- SFTP. `user` is the one typed in a field of its own, used when the
-- address names none. `{ protocol, user, address, port }`, the port the
-- protocol's own when none was typed; or nil and why.
--
function hosts.parse_url(text, user)
  text = tostring(text or ""):match("^%s*(.-)%s*$")

  local protocol, rest = text:match("^(%a+)://(.*)$")

  protocol = protocol and protocol:lower() or "sftp"
  rest = (rest or text):gsub("/+$", "")

  if not hosts.PORTS[protocol] then
    return nil, ("%s:// is not a protocol for a server's files: sftp://, ftps:// or ftp://")
                :format(protocol)
  end

  local h, why = hosts.parse(rest)

  if not h then return nil, why end

  -- `parse` says 22 when no port was typed; the protocol decides here.
  if not rest:match(":%d+$") then h.port = hosts.PORTS[protocol] end

  h.protocol = protocol
  h.user = (h.user and h.user ~= "") and h.user or ((user and user ~= "") and user or nil)
  return h
end

-- **What the file server is handed**: the protocol, the host, and the port
-- only when it is not the protocol's own - `sftp://m700`,
-- `ftp://10.0.2.2:2121`, `sftp://[fe80::1]:2222`.
function hosts.url(h)
  local protocol = hosts.PORTS[h.protocol] and h.protocol or "sftp"
  local where = tostring(h.address)

  if where:find(":", 1, true) then where = "[" .. where .. "]" end
  if (num(h.port) or hosts.PORTS[protocol]) ~= hosts.PORTS[protocol] then
    where = where .. ":" .. h.port
  end

  return protocol .. "://" .. where
end

--
-- **What a server's key is kept under in `known_hosts`**: an SSH host key
-- as `ssh` keeps it, `host:port`; a TLS certificate's key with `ftps://` in
-- front, whichever FTP it was met by, so `ssh` never reads one as a host
-- key. `known` is `knownhosts.lua`, handed in.
--
function hosts.key_name(h, known)
  local name = known.name(h.address, num(h.port) or hosts.PORTS[h.protocol] or 22)

  if (h.protocol or "sftp") == "sftp" then return name end
  return "ftps://" .. name
end

--
-- **A kept key as a person reads it**: an SSH key as `ssh` prints it, a
-- certificate's as the file server prints it - its SHA-256, in base64.
-- `known` is `knownhosts.lua`; `compress` the Compress Kit, for the second.
--
function hosts.key_fingerprint(h, kept, known, compress)
  if (h.protocol or "sftp") == "sftp" then return known.fingerprint(kept) or "?" end
  if type(kept) ~= "string" or kept:find("%X") then return "?" end

  local bytes = kept:gsub("%x%x", function(two) return string.char(tonumber(two, 16)) end)

  return "SHA256:" .. (compress.base64(bytes):gsub("=+$", ""))
end

--
-- **Its place under `/Network`**, out of the folder's `listing`: the host as
-- typed, or that told apart by its protocol or its address when another
-- server has the same name (`smbfs.c`'s `server_label`). The told-apart
-- names are looked for first: beside `m700 (SFTP)`, `m700` is another
-- server's. Nil when it is not there.
--
function hosts.label(h, listing)
  local host = tostring(h.address)
  local word = (h.protocol or "sftp") == "sftp" and "SFTP" or "FTP"
  local bare = hosts.url(h):match("://(.*)$")
  local names = {}

  for _, n in ipairs(listing or {}) do
    names[tostring(type(n) == "table" and n.name or n)] = true
  end

  for _, n in ipairs({ host .. " (" .. word .. ")", host .. " (" .. bare .. ")", host }) do
    if names[n] then return n end
  end

  return nil
end

--------------------------------------------------------------------------
-- A host's table.
--------------------------------------------------------------------------

--
-- **What is written: the known fields, each checked, and nothing else.**
-- A field at its default is still written, so a person reading the file
-- sees every setting the host has; a field of the wrong kind falls back to
-- the default rather than reaching the file. Nil and why when the name,
-- address or port cannot be a host's.
--
function hosts.clean(h)
  if type(h) ~= "table" then return nil, "a host is a table" end

  local name, why = hosts.valid_name(h.name)

  if not name then return nil, why end

  local address = tostring(h.address or ""):match("^%s*(.-)%s*$")

  if address == "" or address:find("[%s/@]") then
    return nil, "a host needs an address, such as 192.168.1.40"
  end

  local protocol = hosts.PORTS[h.protocol] and h.protocol or hosts.DEFAULTS.protocol
  local port = int(h.port or hosts.PORTS[protocol])

  if not port or port < 1 or port > 65535 then
    return nil, "a port is a number from 1 to 65535"
  end

  local user = tostring(h.user or ""):match("^%s*(.-)%s*$")

  if user:find("[%s@:/]") then return nil, ("%s cannot be a user's name"):format(user) end

  local keepalive = int(h.keepalive or hosts.DEFAULTS.keepalive)

  if not keepalive or keepalive < 0 then keepalive = hosts.DEFAULTS.keepalive end

  -- The Terminal tab's text size and lines kept (`docs/sshclient.html`): a
  -- size from 8 to 48, or 0 for the window's own; the lines held inside
  -- what a session can sensibly keep.
  local text_px = int(h.text_px or 0) or 0

  if text_px ~= 0 and (text_px < 8 or text_px > 48) then text_px = 0 end

  local lines = int(h.lines or hosts.DEFAULTS.lines) or hosts.DEFAULTS.lines

  lines = math.max(hosts.LINES_LEAST, math.min(hosts.LINES_MOST, lines))

  return {
    name = name,
    protocol = protocol,
    address = address,
    port = port,
    user = user,
    sign_in = SIGN_IN[h.sign_in] and h.sign_in or hosts.DEFAULTS.sign_in,
    command = type(h.command) == "string" and h.command or hosts.DEFAULTS.command,
    colours = type(h.colours) == "string" and h.colours or hosts.DEFAULTS.colours,
    backspace = BACKSPACE[h.backspace] and h.backspace or hosts.DEFAULTS.backspace,
    keepalive = keepalive,
    text_px = text_px,
    lines = lines,
    last = int(h.last),
  }
end

-- Hosts sorted by name, without regard to case.
function hosts.sorted(list)
  table.sort(list, function(a, b)
    local x, y = a.name:lower(), b.name:lower()

    if x ~= y then return x < y end
    return a.name < b.name
  end)

  return list
end

--
-- **The list as a search narrows it**: every host whose name, address or
-- user has `words` in it, without regard to case. Nothing typed is every
-- host.
--
function hosts.search(list, words)
  words = tostring(words or ""):lower():match("^%s*(.-)%s*$")

  if words == "" then return list end

  local out = {}

  for _, h in ipairs(list) do
    local hay = (h.name .. " " .. tostring(h.address) .. " " .. tostring(h.user or "")):lower()

    if hay:find(words, 1, true) then out[#out + 1] = h end
  end

  return out
end

--------------------------------------------------------------------------
-- Recent connections, as a list.
--------------------------------------------------------------------------

local function same_place(a, b)
  return tostring(a.address) == tostring(b.address)
         and (num(a.port) or 22) == (num(b.port) or 22)
         and tostring(a.user or "") == tostring(b.user or "")
end

--
-- `list` with a connection to `h` at the top: once each by user, address
-- and port, the oldest past `RECENT_MOST` falling off. `h.name` is kept
-- when the connection was to a saved host, so the list can say it. A new
-- list; the given one is not changed.
--
function hosts.recent_add(list, h, at)
  local entry = { address = tostring(h.address), port = int(h.port) or 22,
                  user = h.user ~= "" and h.user or nil, name = h.name,
                  at = int(at) }
  local out = { entry }

  for _, e in ipairs(type(list) == "table" and list or {}) do
    if type(e) == "table" and e.address and not same_place(e, entry)
       and #out < hosts.RECENT_MOST then
      out[#out + 1] = e
    end
  end

  return out
end

--------------------------------------------------------------------------
-- The folder.
--------------------------------------------------------------------------

local function path_of(name) return hosts.DIR .. "/" .. name end

-- Seconds since 1970 by the machine's clock, or nil when it has none.
function hosts.now()
  local dev = fs.read("/Devices/clock")

  return type(dev) == "table" and int(dev.epoch) or nil
end

-- Every saved host, sorted by name. A file that is not a host's is passed
-- over: a person may keep a note in the folder.
function hosts.list()
  local out = {}

  for _, entry in ipairs(fs.list(hosts.DIR) or {}) do
    local name = tostring(type(entry) == "table" and entry.name or entry)

    if name:sub(1, 1) ~= "." then
      local h = hosts.get(name)

      if h then out[#out + 1] = h end
    end
  end

  return hosts.sorted(out)
end

-- The host saved as `name`, or nil. Its name is the file's, whatever the
-- table inside says, so a file renamed in Tracker is the host renamed.
function hosts.get(name)
  if not hosts.valid_name(name) then return nil end

  local got = fs.read(path_of(name))

  if type(got) ~= "table" then return nil end

  got.name = name
  return hosts.clean(got)
end

--
-- **`h` kept**, under its name. `was` is the name it had when it was being
-- changed: a host renamed is its old file taken away once the new one is
-- written. A name another host already has is refused rather than written
-- over. True and the host as kept, or nil and why.
--
function hosts.save(h, was)
  local clean, why = hosts.clean(h)

  if not clean then return nil, why end

  if clean.name ~= was and hosts.get(clean.name) then
    return nil, ("there is a host called %s already"):format(clean.name)
  end

  use("/Kosmos/Libraries/files.lua").make_folder(hosts.DIR)

  local ok, bad = fs.write(path_of(clean.name), clean)

  if not ok then return nil, tostring(bad) end

  if was and was ~= clean.name and hosts.get(was) then
    fs.send(path_of(was), { type = "delete" })
  end

  return true, clean
end

-- The host saved as `name` taken away. True, or nil and why.
function hosts.remove(name)
  if not hosts.get(name) then return nil, ("there is no host called %s"):format(tostring(name)) end

  local ok, why = fs.send(path_of(name), { type = "delete" })

  if not ok then return nil, tostring(why) end

  return true
end

-- The recent connections, newest first.
function hosts.recent()
  local got = fs.read(hosts.RECENT)
  local out = {}

  for _, e in ipairs(type(got) == "table" and type(got.recent) == "table" and got.recent or {}) do
    if type(e) == "table" and e.address then out[#out + 1] = e end
  end

  return out
end

--
-- **A connection made to `h`**: at the top of the recent list, and the
-- host's `last` set when it is a saved one. Called once the server has
-- let the person in, so the list holds places that answered.
--
function hosts.touch(h)
  local at = hosts.now()

  use("/Kosmos/Libraries/files.lua").make_folder(hosts.DIR)
  fs.write(hosts.RECENT, { recent = hosts.recent_add(hosts.recent(), h, at) })

  if h.name and hosts.get(h.name) and at then
    local kept = hosts.get(h.name)

    kept.last = at
    fs.write(path_of(h.name), kept)
  end
end

return hosts
