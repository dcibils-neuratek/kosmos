-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Saved hosts and known server keys, held on the Mac with no machine
-- booted (`docs/sshclient.md`, T1): `user/lib/remotehosts.lua` and
-- `user/lib/knownhosts.lua`, the two libraries Remote Terminal, the `ssh`
-- program and the file transfer client share.
--
-- The files they keep are a table here standing for the disk, so what is
-- checked is what each writes and reads back - and that no password ever
-- reaches a host's file.
--
--   build/host/lua tools/test_remotehosts.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

--------------------------------------------------------------------------
-- A disk in a table: what `fs` answers the libraries with.
--------------------------------------------------------------------------

local disk = {}
local written = {}           -- every write, in order, for what reached a file

local function copy(v)
  if type(v) ~= "table" then return v end

  local out = {}

  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end

fs = {
  read = function(path) return copy(disk[path]) end,
  write = function(path, v)
    disk[path] = copy(v)
    written[#written + 1] = { path = path, value = copy(v) }
    return true
  end,
  list = function(dir)
    local out = {}

    for path in pairs(disk) do
      local name = path:match("^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)$")

      if name then out[#out + 1] = name end
    end

    table.sort(out)
    return out
  end,
  send = function(path, req)
    if req.type == "delete" and disk[path] ~= nil then
      disk[path] = nil
      return true
    end

    return nil, "no such file"
  end,
}

use = function(path)
  if path == "/Kosmos/Libraries/files.lua" then
    return { make_folder = function() return true end }
  end

  error("the test has no " .. path)
end

local hosts = dofile("user/lib/remotehosts.lua")
local known = dofile("user/lib/knownhosts.lua")

--------------------------------------------------------------------------
-- An address, as typed in the connect field.
--------------------------------------------------------------------------

local function said(text)
  local p, why = hosts.parse(text)

  if not p then return "nil: " .. tostring(why) end
  return ("%s|%s|%d"):format(tostring(p.user), p.address, p.port)
end

ok("a user and a name: " .. said("diego@m700"), said("diego@m700") == "diego|m700|22")
ok("a port: " .. said(" diego@192.168.1.40:2222 "), said(" diego@192.168.1.40:2222 ") == "diego|192.168.1.40|2222")
ok("no user: " .. said("m700"), said("m700") == "nil|m700|22")
ok("IPv6 in brackets: " .. said("pi@[fe80::1]:2200"), said("pi@[fe80::1]:2200") == "pi|fe80::1|2200")
ok("nothing is no address", hosts.parse("   ") == nil)
ok("port 0 refused", hosts.parse("diego@m700:0") == nil)
ok("port 70000 refused", hosts.parse("diego@m700:70000") == nil)
ok("a space in the address refused", hosts.parse("diego@m 700") == nil)

ok("said with the port only when not 22",
   hosts.said({ user = "deploy", address = "203.0.113.20", port = 2222 }) == "deploy@203.0.113.20:2222"
   and hosts.said({ user = "diego", address = "m700", port = 22 }) == "diego@m700")

--------------------------------------------------------------------------
-- A host's table: what is written, and what never is.
--------------------------------------------------------------------------

ok("a name is needed", hosts.clean({ name = " ", address = "m700" }) == nil)
ok("a slash in a name refused", hosts.clean({ name = "a/b", address = "m700" }) == nil)
ok("a leading dot refused", hosts.clean({ name = ".recent", address = "m700" }) == nil)
ok("an address is needed", hosts.clean({ name = "M700", address = "" }) == nil)
ok("a bad port refused", hosts.clean({ name = "M700", address = "m700", port = "x" }) == nil)

local c = hosts.clean({ name = " M700 ", address = "192.168.1.40", port = "2222", user = "diego",
                        password = "hunter2", secret = "x", sign_in = "telepathy",
                        backspace = "control-h", keepalive = -5 })

ok("cleaned: name trimmed, port a number", c and c.name == "M700" and c.port == 2222)
ok("no password, no field it does not know", c and c.password == nil and c.secret == nil)
ok("a sign-in it does not know is the default", c and c.sign_in == "password")
ok("backspace kept, a keepalive below 0 the default",
   c and c.backspace == "control-h" and c.keepalive == 30)
ok("no text size is the window's own, and 2000 lines kept",
   c and c.text_px == 0 and c.lines == 2000)

local t = hosts.clean({ name = "a", address = "m700", text_px = 99, lines = 5 })

ok("a text size past the ends is the window's own; lines held to the least",
   t and t.text_px == 0 and t.lines == hosts.LINES_LEAST)
t = hosts.clean({ name = "a", address = "m700", text_px = "14", lines = "5000" })
ok("a text size and lines kept as typed", t and t.text_px == 14 and t.lines == 5000)

--------------------------------------------------------------------------
-- The folder: saved, listed, renamed, removed.
--------------------------------------------------------------------------

local good, kept = hosts.save({ name = "M700", address = "192.168.1.40", user = "diego",
                                password = "never-written" })

ok("saved", good == true and kept.name == "M700")
ok("a file a host, under its name", type(disk[hosts.DIR .. "/M700"]) == "table")

for _, w in ipairs(written) do
  local function has_secret(t)
    for k, v in pairs(t) do
      if k == "password" or v == "never-written" then return true end
    end
    return false
  end

  ok("no password written to " .. w.path, type(w.value) ~= "table" or not has_secret(w.value))
end

hosts.save({ name = "home server", address = "nas.local", user = "diego" })
hosts.save({ name = "Web server", address = "203.0.113.20", port = 2222, user = "deploy" })
disk[hosts.DIR .. "/notes"] = "a person's note, not a host"

local names = {}

for _, h in ipairs(hosts.list()) do names[#names + 1] = h.name end

ok("listed by name, without regard to case, notes passed over: " .. table.concat(names, ","),
   table.concat(names, ",") == "home server,M700,Web server")

ok("a second host of one name refused",
   hosts.save({ name = "M700", address = "elsewhere" }) == nil)

local renamed = hosts.save({ name = "Thinkcentre", address = "192.168.1.40", user = "diego" }, "M700")

ok("renamed: the new file kept, the old one gone",
   renamed and hosts.get("Thinkcentre") ~= nil and hosts.get("M700") == nil)

ok("changed in place under the same name",
   hosts.save({ name = "Thinkcentre", address = "192.168.1.41", user = "diego" }, "Thinkcentre")
   and hosts.get("Thinkcentre").address == "192.168.1.41")

ok("a file renamed by hand is the host renamed", (function()
  disk[hosts.DIR .. "/Pi"] = { name = "Something else", address = "192.168.1.77", user = "pi" }
  local h = hosts.get("Pi")
  return h and h.name == "Pi"
end)())

ok("removed", hosts.remove("Pi") == true and hosts.get("Pi") == nil)
ok("removing what is not there says so", hosts.remove("Pi") == nil)

local found = hosts.search(hosts.list(), "DEPLOY")

ok("searched by user, without regard to case", #found == 1 and found[1].name == "Web server")
ok("searched by address", #hosts.search(hosts.list(), "nas.") == 1)
ok("nothing typed is every host", #hosts.search(hosts.list(), "") == 3)

--------------------------------------------------------------------------
-- Recent connections.
--------------------------------------------------------------------------

local list = {}

for i = 1, 12 do
  list = hosts.recent_add(list, { address = "10.0.0." .. i, port = 22, user = "u" }, 1000 + i)
end

ok("ten at most", #list == hosts.RECENT_MOST)
ok("newest first, the oldest gone", list[1].address == "10.0.0.12" and list[10].address == "10.0.0.3")

local before = list
list = hosts.recent_add(list, { address = "10.0.0.5", port = 22, user = "u", name = "Five" }, 2000)

ok("once each, moved to the top with its name",
   #list == hosts.RECENT_MOST and list[1].address == "10.0.0.5" and list[1].name == "Five"
   and list[1].at == 2000)
ok("the given list is not changed", before[1].address == "10.0.0.12")
ok("another port is another place",
   #hosts.recent_add({ { address = "a", port = 22 } }, { address = "a", port = 2222 }, 1) == 2)

disk["/Devices/clock"] = { epoch = 1764672000 }
hosts.touch(hosts.get("Web server"))

ok("touched: recent kept, the host's last set",
   hosts.recent()[1].name == "Web server" and hosts.get("Web server").last == 1764672000)

--------------------------------------------------------------------------
-- Known server keys, in the file `ssh` has always written.
--------------------------------------------------------------------------

local A = ("ab"):rep(32)
local B = ("CD"):rep(32)

ok("named host:port", known.name("m700", 2222) == "m700:2222" and known.name("m700") == "m700:22")

-- A file an older `ssh` wrote, with a person's note and a broken line in it.
local text = "# kept by hand\n10.0.2.2:5000 " .. A .. "\nbroken line\nm700:22 " .. B .. "\n"

ok("found", known.find(text, "10.0.2.2:5000") == A)
ok("found, read in lower case", known.find(text, "m700:22") == B:lower())
ok("not found", known.find(text, "m700:2222") == nil)
ok("a key that is not 64 hex digits passed over",
   known.find("x:22 abcd\n", "x:22") == nil)

local out = known.without(text, "10.0.2.2:5000")

ok("without: that line gone, the note and the rest kept",
   known.find(out, "10.0.2.2:5000") == nil and out:find("# kept by hand", 1, true)
   and out:find("broken line", 1, true) and known.find(out, "m700:22") == B:lower())

out = known.with(text, "10.0.2.2:5000", B)

ok("with: a changed key replaces the old line, once",
   known.find(out, "10.0.2.2:5000") == B:lower() and select(2, out:gsub("10%.0%.2%.2:5000", "")) == 1)

disk[known.FILE] = nil
ok("nothing kept, nothing known", known.key("m700:22") == nil)
ok("remembered", known.remember("m700:22", A) == true and known.key("m700:22") == A)
ok("a key that is not one refused", known.remember("m700:22", "xyz") == nil)
ok("remembered as ssh wrote it", disk[known.FILE] == "m700:22 " .. A .. "\n")
ok("forgotten", known.forget("m700:22") == true and known.key("m700:22") == nil)
ok("forgetting what is not kept is fine", known.forget("m700:22") == true)

--------------------------------------------------------------------------
-- The fingerprint of a kept key: the blob OpenSSH hashes, base64 unpadded.
--------------------------------------------------------------------------

local hashed

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local kits = {
  crypto = { sha256 = function(blob) hashed = blob return ("00"):rep(31) .. "ff" end },
  compress = {
    base64 = function(bytes)
      return ((bytes:gsub(".", function(ch)
        local r, b = "", ch:byte()
        for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
        return r
      end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
        if #x < 6 then return "" end
        local n = 0
        for i = 1, 6 do n = n + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
        return B64:sub(n + 1, n + 1)
      end) .. ({ "", "==", "=" })[#bytes % 3 + 1])
    end,
  },
}

local fp = known.fingerprint(A, kits)

ok("the blob: the type's name and the key, each with its length",
   hashed == "\0\0\0\11ssh-ed25519\0\0\0\32" .. ("\171"):rep(32))
ok("SHA256: and base64 with no padding: " .. tostring(fp),
   fp == "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP8")
ok("a key that is not one has none", known.fingerprint("nope", kits) == nil)

if failed > 0 then
  print(("FAIL: %d of %d checks on saved hosts and known keys"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on saved hosts and known keys (an address as typed; a host's file "
       .. "with no secret in it; listed, searched, renamed and removed; recent connections; "
       .. "known_hosts as ssh wrote it, a key changed and forgotten; a kept key's fingerprint)")
      :format(checks))
