-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Kosmos Backlog's items (`user/lib/backlog.lua`, `docs/backlog.md` B1),
-- checked on this computer against a folder held in memory:
--
--   - an item and its answers written, read back, and listed with their
--     files and sizes, newest first;
--   - a key the library does not know kept through a read and a write,
--     byte for byte;
--   - where an item stands: Diego's Still Broken a minute after Claude's
--     Built reads Open, a minute before reads Built;
--   - an answer with the state `finished`, an answer for an item that is
--     not there and one over 64 KB refused with a sentence, the answers
--     file untouched.
--
--   build/host/lua tools/test_backlog.lua [trusting]
--
-- Control, `trusting`: the answer's state is not checked, so `finished`
-- is written and the refusal checks fail.

local backlog = dofile("user/lib/backlog.lua")
local trusting = arg and arg[1] == "trusting"

if trusting then
  backlog.CLAUDES = setmetatable({}, { __index = function() return true end })
end

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

-- A folder in memory, and a clock that says what it is told.
local files, clock = {}, "2026-12-10 14:32"
local store = {
  read = function(p) return files[p] end,
  write = function(p, t) files[p] = t return true end,
  list = function(dir)
    local out = {}
    for p in pairs(files) do
      local name = p:match("^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)$")
      if name then out[#out + 1] = name end
    end
    table.sort(out)
    return out
  end,
  size = function(p) return files[p] and #files[p] end,
  mkdir = function() return true end,
  now = function() return clock end,
}

local b = backlog.open("/Home/Backlog", store)

-- ---- writing and reading ------------------------------------------------

local n = b:add{ kind = "bug", title = "The clock covers the Wi-Fi arcs", about = "Deskbar",
                 soon = "now", machine = "Lenovo ThinkCentre M700", version = "0.12.329",
                 screen = "1280x800", body = "At 1280 by 800 the clock sits over the arcs.",
                 pictures = "1-1.png", log = "1.log" }
check(n == 1, "the first item was not number 1")
files["/Home/Backlog/1-1.png"] = ("\0"):rep(300)
files["/Home/Backlog/1.log"] = "line\n"

clock = "2026-12-10 15:00"
check(b:add{ kind = "idea", title = "A second item" } == 2, "the second item was not number 2")
check(b:add{ kind = "chore", title = "No such kind" } == nil, "a kind the library does not know was taken")
check(b:add{ kind = "bug", title = "  " } == nil, "an item with no title was taken")

local item = b:read(1)
check(item.head.kind == "bug" and item.head.soon == "now" and item.head.state == "new",
      "the item's head did not read back")
check(item.body == "At 1280 by 800 the clock sits over the arcs.", "the item's text did not read back")
check(backlog.format(backlog.parse(files["/Home/Backlog/1.md"])) == files["/Home/Backlog/1.md"],
      "an item did not round-trip byte for byte")

-- A key the library does not know, kept.
local odd = "kind: bug\ntitle: Odd\nflavour: strawberry\nstate: new\n\nText.\n## 2026-12-10 16:00\nA note.\n"
check(backlog.format(backlog.parse(odd)) == odd, "a key the library does not know was not kept byte for byte")

-- ---- answers and where an item stands ------------------------------------

clock = "2026-12-10 16:02"
check(b:answer(1, "state: read\n\n") == true, "a Read answer was refused")
clock = "2026-12-11 08:40"
check(b:answer(1, "state: built\nversion: 0.12.341\n\nBuilt in 0.12.341.\n") == true, "a Built answer was refused")

local i1, a1 = b:read(1)
check(backlog.state(i1, a1) == "built", "an item answered Built does not read Built")
check(a1.head.version == "0.12.341" and #a1.notes == 2, "the answers file did not keep both answers")

local before = files["/Home/Backlog/1.answers.md"]
local ok, why = b:answer(1, "state: finished\n\nAll done.\n")
check(ok == nil and type(why) == "string" and why:find("finished"),
      "an answer with the state finished was not refused with a sentence")
check(files["/Home/Backlog/1.answers.md"] == before, "a refused answer changed the answers file")
ok, why = b:answer(99, "state: read\n\n")
check(ok == nil and files["/Home/Backlog/99.answers.md"] == nil, "an answer for item 99 was not refused")
ok = b:answer(1, "state: read\n\n" .. ("x"):rep(70000))
check(ok == nil and files["/Home/Backlog/1.answers.md"] == before, "an answer over 64 KB was not refused")

-- Still Broken a minute after Built: Open. A minute before: Built.
clock = "2026-12-11 08:41"
check(b:note(1, "Still there.", "open") == true, "Diego's note was refused")
local i2, a2 = b:read(1)
check(backlog.state(i2, a2) == "open", "Still Broken a minute after Built does not read Open")
i2.notes[#i2.notes].time = "2026-12-11 08:39"
check(backlog.state(i2, a2) == "built", "Still Broken a minute before Built does not read Built")
i2.notes[#i2.notes].time = "2026-12-11 08:40"
check(backlog.state(i2, a2) == "open", "at the same minute Diego's state does not win")
do
  local fresh = { head = { written = "2026-12-11 08:40" }, notes = {} }
  local said = { notes = { { time = "2026-12-11 08:40", state = "planned" } } }
  check(backlog.state(fresh, said) == "planned", "an answer in the minute an item was written is not counted")
  said.notes[2] = { time = "2026-12-11 08:40", state = "built" }
  check(backlog.state(fresh, said) == "built", "the second answer of a minute does not replace the first")
end
check(b:note(1, "x", "built") == nil, "Diego was let write Claude's state")

-- ---- the list --------------------------------------------------------------

local list = b:list()
check(#list == 2 and list[1].number == 2 and list[2].number == 1, "the list is not newest first")
local names = {}
for _, f in ipairs(list[2].files) do names[#names + 1] = f.name .. "=" .. f.size end
check(table.concat(names, " "):find("1%-1%.png=300") and table.concat(names, " "):find("1%.log=5")
      and #list[2].files == 4, "item 1's files and sizes were not listed: " .. table.concat(names, " "))
check(list[2].state == "open" and list[1].state == "new", "the list's states are wrong")
check(b:next_number() == 3, "the next number is not 3")

if failed > 0 then
  print(("FAIL: %d of %d checks on the Backlog library"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on the Backlog library (items written and read back byte for byte, an "
       .. "unknown key kept, answers checked and refused whole, where an item stands by time, "
       .. "the list with its files)"):format(checks))
