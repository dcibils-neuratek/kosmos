-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What's new held on the Mac with no machine booted (`docs/welcome.md`
-- 2.3, W1): `user/lib/changes.lua` over texts standing in for the files,
-- and then over the tree's own `user/changes/`, which must parse whole -
-- every version heading followed by lines, newest first, each line saying
-- what it is about.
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
ok("a CR at a line's end taken off", changes.of("0.12.241")[1] == "Maps: search from the top of the window.")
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
   #maps == 1 and maps[1].lines[2] == "choose a region or the zoom from its menu.")
ok("about a name nobody has: none", #changes.about("Nobody") == 0)
ok("about Mai is not about Mail", #changes.about("Mai") == 0)

local what, rest = changes.split("Mail: send a message later.")

ok("a line split", what == "Mail" and rest == "send a message later.")
ok("comparing", changes.compare("0.12.10", "0.12.9") == 1 and changes.compare("1.0.0", "0.99.99") == 1
   and changes.compare("0.12.3", "0.12.3") == 0)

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
      if line:match("^%d+%.%d+%.%d+%s*$") then headings = headings + 1 end
    end

    -- The newest may be empty: `make bump` writes it before its lines.
    local first = text:match("^(%d+%.%d+%.%d+)%s*\n%s*\n")
    local empty_top = first and changes.parse(text)[1]
                      and changes.parse(text)[1].version ~= first and 1 or 0

    ok(minor .. ": every heading but a new one at the top has lines", #versions + empty_top == headings)

    local ordered, about, in_minor = true, true, true

    for i, v in ipairs(versions) do
      if i > 1 and changes.compare(versions[i - 1].version, v.version) <= 0 then ordered = false end
      if v.version:sub(1, #minor + 1) ~= minor .. "." then in_minor = false end

      for _, line in ipairs(v.lines) do
        if not changes.split(line) then
          about = false
          print("    no subject: " .. v.version .. " " .. line)
        end
      end
    end

    ok(minor .. ": newest first, no version twice", ordered)
    ok(minor .. ": every version is a " .. minor, in_minor)
    ok(minor .. ": every line says what it is about", about)
    seen = seen + #versions
  end
end

if failed > 0 then
  print(("FAIL: %d of %d checks on the changes library"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on the changes library (parsed, newest first as numbers, since, about, "
       .. "a line split; the tree's files whole, %d versions)"):format(checks, seen))
