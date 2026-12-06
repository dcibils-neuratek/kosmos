-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The address book held on the Mac with no machine booted
-- (`docs/mailrework.md` R2): `user/lib/addresses.lua`, which gathers who a
-- person writes to from the attributes `maild` keeps on each message, and
-- makes a book again from the list alone - what crosses back from Mail's
-- window's worker, where the gathering is done. Each check has a control
-- that fails it alone, marked "control".
--
--   build/host/lua tools/test_addresses.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

-- A made-up /Home/Mail: one account, an Inbox and a Sent inside Gmail's
-- [Gmail], every message a name with its attributes.
local tree = {
  ["/Home/Mail"] = { "lena@example.com" },
  ["/Home/Mail/lena@example.com"] = { "account", "INBOX", "[Gmail]" },
  ["/Home/Mail/lena@example.com/INBOX"] = { "1.eml", "2.eml", "3.eml", "index" },
  ["/Home/Mail/lena@example.com/[Gmail]"] = { "Sent Mail" },
  ["/Home/Mail/lena@example.com/[Gmail]/Sent Mail"] = { "7.eml" },
}

local attrs = {
  ["/Home/Mail/lena@example.com/account"] = { address = "lena@example.com" },
  ["/Home/Mail/lena@example.com/INBOX/1.eml"] =
    { type = "mail", from = "Priya", from_address = "Priya.Nair@example.org",
      to = "Lena Moreau\tlena@example.com" },
  ["/Home/Mail/lena@example.com/INBOX/2.eml"] =
    { type = "mail", from = "Priya Nair", from_address = "priya.nair@example.org",
      to = "Lena Moreau\tlena@example.com\nTomás Ferreira\ttomas@example.net" },
  ["/Home/Mail/lena@example.com/INBOX/3.eml"] =
    { type = "mail", from = "not an address", from_address = "nobody" },
  ["/Home/Mail/lena@example.com/[Gmail]/Sent Mail/7.eml"] =
    { type = "mail", from = "Lena Moreau", from_address = "lena@example.com",
      to = "Marta Ruiz\tmarta@example.org" },
}

fs = { list = function(p) return tree[p] end,
       getattr = function(p) return attrs[p] end }

local addresses = dofile("user/lib/addresses.lua")

-- Gathered.
local book = addresses.gather({ "lena@example.com" })
local priya = book.by["priya.nair@example.org"]

ok("Priya gathered under her address in small letters", priya ~= nil)
ok("her longest name kept", priya and priya.name == "Priya Nair")
ok("seen twice", priya and priya.count == 2)
ok("Tomás, who was only copied in", book.by["tomas@example.net"] ~= nil)
ok("Marta, from Sent inside [Gmail]", book.by["marta@example.org"] ~= nil)
ok("not an address is left out", book.by["nobody"] == nil)
ok("the account's own address is left out", book.by["lena@example.com"] == nil)
ok("control: without it named, it is in", addresses.gather().by["lena@example.com"] ~= nil)

-- Made again from the list, as it comes back from the worker: a copy, so
-- `by` and `list` are not the same tables any more.
local copy = {}

for i, e in ipairs(book.list) do copy[i] = { name = e.name, address = e.address, count = e.count } end

local again = addresses.book(copy)

ok("the book again has Priya", again.by["priya.nair@example.org"] ~= nil)
ok("by and list name one entry",
   (function()
     for _, e in ipairs(again.list) do
       if e == again.by["marta@example.org"] then return true end
     end
     return false
   end)())
ok("the account's own stays out", again.by["lena@example.com"] == nil)
ok("matched as the gathered book is",
   addresses.match(again, "pri", 6)[1].address == addresses.match(book, "pri", 6)[1].address)
ok("a name's word matches: tom", #addresses.match(again, "tom", 6) == 1)
ok("its own address never offered", #addresses.match(again, "lena", 6) == 0)
ok("control: the list that crossed still holds it, marked",
   (function()
     for _, e in ipairs(copy) do
       if e.address == "lena@example.com" then return e.count == -1 end
     end
     return false
   end)())
ok("nothing, or something else, is an empty book", #addresses.book(nil).list == 0
                                                     and #addresses.book({ 1, "x", {} }).list == 0)

if failed > 0 then
  print(("addresses: %d of %d checks failed"):format(failed, checks))
  os.exit(1)
end

print(("addresses: %d checks"):format(checks))
