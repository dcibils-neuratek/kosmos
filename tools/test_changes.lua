-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What's new held on the Mac with no machine booted (`docs/welcome.md`
-- 2.3, W1, and *What's New, redesigned*): `user/lib/changes.lua` over texts
-- standing in for the files - the plain lines and the kinds, headlines,
-- longer words and `[open ...]` - and then over the tree's own
-- `user/changes/`, which must parse whole: every version heading followed
-- by lines, newest first, each line saying what it is about, a date on
-- every heading, and every headline short and without a backtick.
--
--   build/host/lua tools/test_changes.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

local changes = dofile("user/lib/changes.lua")

changes.source = {
  ["0.12"] = "0.12.242\nLinux: Stop, Start and Show Downloads in its menu.\n\n"
             .. "0.12.241\r\nMaps: search from the top of the window.\r\n"
             .. "Maps: choose a region or the zoom from its menu.\r\n\n"
             .. "0.12.240\n\n0.12.9\nMail: send a message later.\n",
  ["0.11"] = "0.11.500\nTracker: a column for the kind.\n",
}

-- Parsing and order.
local all = changes.all()

ok("five versions with lines, the empty one dropped", #all == 4)
ok("newest first across files", all[1].version == "0.12.242" and all[4].version == "0.11.500")
ok("0.12.9 below 0.12.241, as numbers and not as text", all[3].version == "0.12.9")
ok("a CR at a line's end taken off, a plain line's headline starting large",
   changes.of("0.12.241")[1] == "Maps: Search from the top of the window.")
ok("two lines for 0.12.241", #changes.of("0.12.241") == 2)
ok("a version not written has no lines", #changes.of("0.12.100") == 0)
ok("the newest", changes.newest() == "0.12.242")

-- Since.
local since = changes.since("0.12.9")

ok("since 0.12.9: the two after it", #since == 2 and since[2].version == "0.12.241")
ok("since nothing: all", #changes.since(nil) == 4)
ok("since the newest: none", #changes.since("0.12.242") == 0)

-- About, and a line split.
local maps = changes.about("Maps")

ok("about Maps: one version, two lines without their name",
   #maps == 1 and maps[1].lines[2] == "Choose a region or the zoom from its menu.")
ok("about a name nobody has: none", #changes.about("Nobody") == 0)
ok("about Mai is not about Mail", #changes.about("Mai") == 0)

local what, rest = changes.split("Mail: send a message later.")

ok("a line split", what == "Mail" and rest == "send a message later.")
ok("comparing", changes.compare("0.12.10", "0.12.9") == 1 and changes.compare("1.0.0", "0.99.99") == 1
   and changes.compare("0.12.3", "0.12.3") == 0)

-- The kinds, headlines, longer words, `[open ...]` and dates.
changes.source = {
  ["0.12"] = "0.12.292\n\n"                                    -- make bump's empty heading
             .. "0.12.291  6 December 2026\n"
             .. "new Weather: The weather where you are\n"
             .. "    Right now, and the next ten days.\n"
             .. "    `forecast` prints it.\n"
             .. "better Mail: A new message opens at once\n"
             .. "better IDE: Weather as an example\n"
             .. "inside News: News is on its way\n"
             .. "inside Drives: Partition tables read more carefully\n\n"
             .. "0.12.290  6 December 2026\n"
             .. "better Appearance: The light look by default  [open preferences:appearance]\n"
             .. "Mail: an old line, with no kind word.\n\n"
             .. "0.12.285  5 December 2026\n"
             .. "better Music: Albums show their covers\n\n"
             .. "0.12.200  2 November 2026\n"
             .. "better Maps: Search\n\n"
             .. "0.12.199  1 November 2026\n"
             .. "better Tracker: A column\n",
}

local v291 = changes.all()[1]
local e = v291.entries

ok("an empty heading at the top dropped, the date read", v291.version == "0.12.291"
   and v291.date == "6 December 2026")
ok("five entries, each with its kind", #e == 5 and e[1].kind == "new" and e[2].kind == "better"
   and e[4].kind == "inside")
ok("what it is about and the headline", e[1].about == "Weather" and e[1].headline == "The weather where you are")
ok("the indented lines are the longer words, joined", e[1].words == "Right now, and the next ten days. `forecast` prints it.")
ok("lines keep the old shape", v291.lines[2] == "Mail: A new message opens at once")

local e290 = changes.all()[2].entries

ok("[open ...] taken off the headline", e290[1].open == "preferences:appearance"
   and e290[1].headline == "The light look by default")
ok("a line with no kind word reads as better, its headline starting large",
   e290[2].kind == "better" and e290[2].about == "Mail" and e290[2].headline == "An old line, with no kind word.")
ok("a date read as numbers", select(2, changes.date_parts("6 December 2026")) == 12
   and changes.day_number(1970, 1, 1) == 0 and changes.day_number(2000, 3, 1) == 11017)

local today = changes.day_number(2026, 12, 6)
local g = changes.grouped("0.12.285", { today = today })

ok("new since 0.12.285: two versions", #g.new.versions == 2 and g.new.newest == "0.12.291"
   and g.new.oldest == "0.12.290")
ok("Weather a new application, on a card of its own", #g.new.fresh == 1 and g.new.fresh[1].about == "Weather")
ok("a row per application, Mail's two changes in one, newest first", #g.new.rows == 3
   and g.new.rows[1].about == "Mail" and #g.new.rows[1].entries == 2
   and g.new.rows[2].about == "IDE" and g.new.rows[3].about == "Appearance")
ok("a row's open from its entry", g.new.rows[3].open == "preferences:appearance")
ok("under the hood folded: two, left out of the count", #g.new.hood == 2 and g.new.hood_count == 2
   and g.new.count == 5)

local hood = changes.grouped("0.12.285", { today = today, hood = true })

ok("Show Under the Hood: among the rows, none folded", #hood.new.rows == 5 and #hood.new.hood == 0
   and hood.new.count == 7)
ok("earlier: a day each for four weeks, then a month", #g.earlier == 2
   and g.earlier[1].key == "2026-12-05" and not g.earlier[1].by_month
   and g.earlier[2].key == "2026-11" and g.earlier[2].by_month and #g.earlier[2].versions == 2)

local first = changes.grouped("", { today = today })

ok("a first look: nothing new, everything earlier", #first.new.versions == 0 and first.new.count == 0
   and first.earlier[1].key == "2026-12-06")
ok("the newest since the newest: nothing new", changes.grouped("0.12.291").new.count == 0)

-- The tree's own files.
local seen = 0

for _, minor in ipairs({ "0.12" }) do
  local f = io.open("user/changes/" .. minor .. ".txt")

  ok("user/changes/" .. minor .. ".txt is there", f ~= nil)

  if f then
    local text = f:read("a")

    f:close()

    local versions = changes.parse(text)
    local headings = 0

    for line in text:gmatch("[^\n]+") do
      if line:match("^%d+%.%d+%.%d+") then headings = headings + 1 end
    end

    -- The newest may be empty: `make bump` writes it before its lines.
    local first = text:match("^(%d+%.%d+%.%d+)[^\n]*\n%s*\n")
    local empty_top = first and changes.parse(text)[1]
                      and changes.parse(text)[1].version ~= first and 1 or 0

    ok(minor .. ": every heading but a new one at the top has lines", #versions + empty_top == headings)

    local ordered, about, in_minor, dated, short, kinds = true, true, true, true, true, 0

    for i, v in ipairs(versions) do
      if i > 1 and changes.compare(versions[i - 1].version, v.version) <= 0 then ordered = false end
      if v.version:sub(1, #minor + 1) ~= minor .. "." then in_minor = false end

      if not changes.date_parts(v.date) then
        dated = false
        print("    no date: " .. v.version)
      end

      for _, line in ipairs(v.lines) do
        if not changes.split(line) then
          about = false
          print("    no subject: " .. v.version .. " " .. line)
        end
      end

      -- The kinds' headlines are what a row shows: one line, plain words.
      for _, en in ipairs(v.entries) do
        if text:find("\n" .. en.kind .. " " .. (en.about or ""), 1, true) and changes.compare(v.version, "0.12.249") >= 0 then
          kinds = kinds + 1
          if #en.headline > 90 or en.headline:find("`", 1, true) then
            short = false
            print("    a headline too long or with a backtick: " .. v.version .. " " .. en.headline)
          end
        end
      end
    end

    ok(minor .. ": newest first, no version twice", ordered)
    ok(minor .. ": every version is a " .. minor, in_minor)
    ok(minor .. ": every line says what it is about", about)
    ok(minor .. ": every version has its date", dated)
    ok(minor .. ": from 0.12.249 every change has a kind, and a headline under 90 characters with no backtick",
       short and kinds > 0)
    seen = seen + #versions
  end
end

if failed > 0 then
  print(("FAIL: %d of %d checks on the changes library"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on the changes library (parsed, newest first as numbers, since, about, "
       .. "a line split; kinds, headlines, longer words, open and dates; grouped by application, "
       .. "under the hood, by day and month; the tree's files whole, %d versions, dated)"):format(checks, seen))
