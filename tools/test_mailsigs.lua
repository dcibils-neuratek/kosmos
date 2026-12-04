-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's signatures held on the Mac with no machine booted
-- (`docs/mailrework.md` D4c): `user/lib/mailsigs.lua`, which reads an
-- account's `signatures` file into one shape whatever it held, and puts a
-- signature into what is written, or changes one for another. Each check
-- has a control that fails it alone, marked "control".
--
--   build/host/lua tools/test_mailsigs.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

local files = {}

fs = { read = function(p) return files[p] end,
       write = function(p, t) files[p] = t return true end }

local sigs = dofile("user/lib/mailsigs.lua")
local reply = "\n\nOn 3 December 2026, Priya Nair wrote:\n> Saturday?\n"
local forward = "\n\n---------- Forwarded message ----------\nFrom: Priya\n"

-- Put in, and changed.
ok("a new message's signature at its foot", sigs.swap("", nil, "Lena") == "\n\nLena")
ok("a reply's above the quote", sigs.swap(reply, nil, "Lena") == "\n\nLena" .. reply)
ok("a forward's above the forwarded message", sigs.swap("Look" .. forward, nil, "Lena") == "Look\n\nLena" .. forward)
ok("changed for another where it was",
   sigs.swap("Hi\n\nLena" .. reply, "Lena", "Lena Moreau\nNorthbank") == "Hi\n\nLena Moreau\nNorthbank" .. reply)
ok("taken away", sigs.swap("Hi\n\nLena", "Lena", nil) == "Hi")
ok("one written over is left alone", sigs.swap("Hi\n\nLna", "Lena", "X") == nil)
ok("control: the reply's signature is not under the quote", sigs.swap(reply, nil, "Lena") ~= reply .. "\n\nLena")

-- Read into one shape.
local P = "/Home/Mail/lena@example.com/signatures"

files[P] = { chosen = "Work", list = { { name = "Home", text = "Lena" }, { name = "Work", text = "L" },
                                       { name = "Home", text = "again" }, { name = "", text = "x" },
                                       "nonsense", { name = 7 } } }

local t = sigs.read("lena@example.com")

ok("names unique and none empty", #t.list == 2 and t.list[1].name == "Home" and t.list[2].name == "Work")
ok("chosen kept when it is one of them", t.chosen == "Work")
ok("named finds one", sigs.named(t, "Work").text == "L" and sigs.named(t, "Nope") == nil)

files[P].chosen = "Gone"
ok("chosen dropped when it is none of them", sigs.read("lena@example.com").chosen == nil)
ok("an account with no file has none", #sigs.read("nobody@example.com").list == 0)

files[P] = "a string"
ok("a file of the wrong shape is none", #sigs.read("lena@example.com").list == 0)

sigs.write("lena@example.com", { chosen = "Home", list = { { name = "Home", text = "Lena" } } })
ok("written and read back", sigs.read("lena@example.com").chosen == "Home")

if failed > 0 then
  print(("mailsigs: %d of %d checks failed"):format(failed, checks))
  os.exit(1)
end

print(("mailsigs: %d checks"):format(checks))
