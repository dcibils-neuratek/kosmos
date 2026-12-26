-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The People Kit held on the Mac with no machine booted (`docs/office.md`):
-- people kept as files with attributes, found, grouped, and as vCards.
--
--   build/host/lua tools/test_people.lua

local checks, failed = 0, 0

local function ok(what, cond, got)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what .. (got ~= nil and (": " .. tostring(got)) or ""))
  end
end

local files = {}

fs = {
  write = function(p) files[p] = files[p] or {} return true end,
  send = function(p, req) if req.type == "delete" then files[p] = nil return true end end,
  getattr = function(p) return files[p] end,
  setattr = function(p, t)
    local n = 0
    for k, v in pairs(t) do n = n + #k + #v end
    if n > 1000 then return nil, "too much" end
    for k, v in pairs(t) do files[p][k] = v ~= "" and v or nil end
    return true
  end,
  list = function(d)
    local out = {}
    for p in pairs(files) do out[#out + 1] = p:match("^" .. d .. "/(.+)$") end
    return out
  end,
}

function use() return { make_folder = function() return true end } end

local people = dofile(arg and arg[1] or "user/lib/people.lua")

-- Kept, and read back.
local ana = { name = "Ana Kowalski", email = { { label = "home", address = "Ana@example.org" },
                                               { label = "work", address = "ana@north.example" } },
              phone = { { label = "mobile", number = "+598 99 123 456" } }, company = "Northbank",
              birthday = "1990-04-02", groups = { "Family", "Cycling club" } }
local path = people.save(ana)

ok("the file is named after the person", path == "/Home/People/Ana Kowalski.person", path)
ok("another of the same name has a file of its own",
   people.save({ name = "Ana Kowalski", email = { { label = "", address = "other@example.org" } } })
     == "/Home/People/Ana Kowalski 2.person")
ok("a name with a slash in it", people.save({ name = "AC/DC", groups = { "family" } }) == "/Home/People/AC-DC.person")
ok("nobody is refused", people.save({ name = "  ", email = {} }) == nil)

local long = people.save({ name = ("ñ"):rep(40) })
ok("a long name is cut between characters", utf8.len(long) and #long < 80, long)
files[long] = nil

local too = people.save({ name = "Big", company = ("x"):rep(2000) })
ok("one too big leaves no file behind", too == nil and files["/Home/People/Big.person"] == nil)

local back = people.read(path)
ok("read back", back.name == "Ana Kowalski" and back.email[2].address == "ana@north.example"
   and back.email[1].label == "home" and back.phone[1].number == "+598 99 123 456"
   and back.company == "Northbank" and back.birthday == "1990-04-02" and back.groups[2] == "Cycling club")

back.phone = {}
people.save(back)
ok("saved again in its own file", people.read(path).phone[1] == nil and files[path].phone == nil)

files["/Home/People/notes.person"] = { type = "text" }
local list = people.all()
ok("all of them, by name, and nothing else", #list == 3 and list[1].name == "AC/DC", #list)

-- Found.
ok("by an address, whatever its capitals", people.of_address(list, " ANA@example.org").path == path)
ok("control: an address nobody has", people.of_address(list, "ana@example.com") == nil)
ok("no address is nobody", people.of_address(list, "") == nil)

local found = people.find(list, "kow", 6)
ok("by a word of the name, an answer for each address", #found == 3 and found[1].address == "ana@example.org", #found)
ok("control: the middle of a word finds nothing", #people.find(list, "owal") == 0)
found = people.find(list, "cyc")
ok("a group is an answer", #found == 1 and found[1].group and found[1].people == 1)
ok("at most as many as asked", #people.find(list, "ana", 2) == 2)

local groups = people.groups(list)
ok("groups by name, whatever their capitals", #groups == 2 and groups[2].name:lower() == "family"
   and groups[2].people == 2, #groups)
ok("the people of a group", #people.in_group(list, "FAMILY") == 2)

-- vCard.
local text = people.vcard_write(ana)
local card = people.vcard_read(text)
ok("a card written is read back whole", #card == 1 and card[1].name == ana.name and card[1].email[1].label == "home"
   and card[1].phone[1].label == "mobile" and card[1].company == "Northbank" and card[1].groups[2] == "Cycling club"
   and card[1].birthday == "1990-04-02", text)

local odd = { name = "Pérez; Juan, \\ " .. ("ñandú "):rep(20), email = {}, phone = {}, groups = { "a,b" } }
text = people.vcard_write(odd)
local longest = 0
for line in text:gmatch("(.-)\r\n") do
  longest = math.max(longest, #line)
  ok("a folded line is whole characters", utf8.len(line) ~= nil, line)
end
ok("no line over 75 bytes", longest <= 75, longest)
card = people.vcard_read(text)[1]
ok("marks and long names come back", card.name == odd.name:gsub("%s+$", "") and card.groups[1] == "a,b", card.name)

-- As a phone writes one: 3.0 with grouped properties, and 2.1.
card = people.vcard_read("BEGIN:VCARD\r\nVERSION:3.0\r\nN:Nair;Priya;;Dr.;\r\nitem1.EMAIL;type=INTERNET;type=pref:priya@example.org\r\n"
  .. "TEL;type=CELL;type=VOICE:+44 20 7946 0000\r\nORG:Harbour Clinic;Reception\r\nPHOTO;ENCODING=b;TYPE=JPEG:AAAA\r\n BBBB\r\nEND:VCARD\r\n")
ok("without FN, the name is N's", card[1].name == "Dr. Priya Nair", card[1].name)
ok("a grouped property, and only the company of ORG", card[1].email[1].address == "priya@example.org"
   and card[1].company == "Harbour Clinic" and card[1].phone[1].label == "mobile")

card = people.vcard_read("BEGIN:VCARD\nVERSION:2.1\nFN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Jos=C3=A9 =\nPe=C3=B1a\nTEL;HOME:123\nEND:VCARD\n")
ok("2.1 with quoted-printable over two lines", card[1].name == "José Peña" and card[1].phone[1].label == "home", card[1].name)

card = people.vcard_read('BEGIN:VCARD\nVERSION:4.0\nFN:Sam\nTEL;VALUE=uri;TYPE="voice,home":tel:+1-555-0100\nEND:VCARD\nBEGIN:VCARD\nFN:Ida\nEND:VCARD\n')
ok("4.0, and two cards in a file", #card == 2 and card[1].phone[1].number == "+1-555-0100"
   and card[1].phone[1].label == "home" and card[2].name == "Ida")
ok("control: what is not a card is nobody", #people.vcard_read("Hello\nFN:Sam\n") == 0 and #people.vcard_read("") == 0)
ok("a card cut short is nobody", #people.vcard_read("BEGIN:VCARD\nFN:Sam\n") == 0)

if failed > 0 then
  print(("FAIL: %d of %d checks on the People Kit"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on the People Kit: people kept, found and grouped, and vCard 2.1, 3.0 and 4.0"):format(checks))
