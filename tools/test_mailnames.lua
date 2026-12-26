-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A mail account's folders by name (`user/lib/mailnames.lua`): where a new or a
-- renamed one goes, what is in one, and the names that are refused.

local names = dofile("user/lib/mailnames.lua")
local checks = 0

local function same(got, want, what)
  if got ~= want then error(("%s: %s, and not %s"):format(what, tostring(got), tostring(want)), 2) end
  checks = checks + 1
end

local list = {
  { title = "INBOX", use = "inbox", delimiter = "/" }, { title = "Trash", use = "trash", delimiter = "/" },
  { title = "Work", delimiter = "/" }, { title = "Work/2026", delimiter = "/" },
  { title = "Work/2026/June", delimiter = "/" }, { title = "Workshop", delimiter = "/" },
}

same(#names.below(list, list[3]), 3, "a folder and what is in it, and not one that begins alike")
same(names.leaf(list, list[5]), "June", "its own name")
same(names.inside(list, nil, " Bills "), "Bills", "one at the top")
same(names.inside(list, list[3], "2027"), "Work/2027", "one inside")
same(names.beside(list, list[4], "Last year"), "Work/Last year", "one called something else")
same(names.beside(list, list[3], "work"), "work", "its own name in another case")

for _, bad in ipairs({ "", "  ", "a/b", "a*", "50%", "a\nb", "\xff", "Index", "account", "..",
                       ("x"):rep(101), "workshop" }) do
  local got, why = names.inside(list, nil, bad)

  same(got, nil, "refused: " .. bad)
  same(type(why), "string", "and why")
end

same((names.beside(list, list[4], "Workshop")), "Work/Workshop", "taken at the top and free inside")

-- A server that keeps every folder in the Inbox, with a dot between them.
local dots = { { title = "INBOX", use = "inbox", delimiter = "." }, { title = "INBOX.Sent", use = "sent", delimiter = "." },
               { title = "INBOX.Work", delimiter = "." }, { title = "INBOX.Work.2026", delimiter = "." } }

same(names.inside(dots, nil, "Bills"), "INBOX.Bills", "the top is inside the Inbox")
same(names.inside(dots, dots[3], "2027"), "INBOX.Work.2027", "one inside, with dots")
same(names.leaf(dots, dots[4]), "2026", "its own name, with dots")
same((names.inside(dots, nil, "a.b")), nil, "the server's dot refused")
same((names.inside(dots, nil, "a/b")), nil, "and the disk's slash")
same(names.inside({ dots[1] }, nil, "Bills"), "Bills", "an account with an Inbox alone")

print(("PASS: %d checks on the names of a mail account's folders"):format(checks))
