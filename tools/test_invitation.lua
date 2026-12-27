-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A chat server's invitation, written and read (`docs/irc.md` S3).
local I = dofile("user/lib/invitation.lua")
local n, bad = 0, 0
local function is(a, b, what) n = n + 1 if a ~= b then bad = bad + 1 print("FAIL", what, a, b) end end
local c = ("ab"):rep(32)
local line = I.make{ host = "192.168.1.40", port = 7000, name = "Ana & Bob", certificate = c, rooms = { "#día", "#office" }, people = true }
is(line:find("%s"), nil, "a space in the line")
local t = I.read("Join us: " .. line .. "\n")
is(t.name, "Ana & Bob", "name") is(t.host, "192.168.1.40", "host") is(t.port, 7000, "port")
is(t.certificate, c, "certificate") is(t.people, true, "people") is(table.concat(t.rooms, " "), "#día #office", "rooms")
is(#I.read(I.make{ host = "h", name = "x", certificate = c }).rooms, 0, "no rooms")
is(I.read("hello"), nil, "not one") is(I.read(line:sub(1, 80)), nil, "cut short")
is(I.read((line:gsub("7000", "70000"))), nil, "a port too high") is(I.read((line:gsub("/Ana", "/%%2FAna"))), nil, "a slash in the name")
print(bad == 0 and ("PASS: " .. n .. " checks on a chat invitation") or "FAIL: invitation") os.exit(bad == 0 and 0 or 1)
