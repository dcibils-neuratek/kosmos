#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""`user/lib/tzif.lua` held to Python's zoneinfo (`docs/timesync.md` T5).

Both read the zones the build's `zic` wrote, in `build/tzcode/zoneinfo`:
Python each file as it is, `tzif.lua` the same files packed into
`build/zoneinfo/zones`. For every zone in `zone1970.tab`, at moments from
1970 to 2060 stepping through every hour of the day, the offsets have to
agree - which covers each zone's transitions and, after the last of them,
the summer-time rule a slim file ends with. Then the rule reader alone, on
rules no zone has today, and the city list.

Usage: test_tzif.py LUA
"""

import datetime
import os
import subprocess
import sys
import zoneinfo

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ZONES = os.path.join(ROOT, "build", "tzcode", "zoneinfo")
PACK = os.path.join(ROOT, "build", "zoneinfo", "zones")
TAB = os.path.join(ROOT, "assets", "tzdata", "zone1970.tab")
END = 2840140800                    # 1 January 2060
STEP = 86400 * 23 + 3601            # a day and an hour later each time round

CHECK = r'''
local tzif = dofile(arg[1] .. "/user/lib/tzif.lua")
local f = io.open(arg[2], "rb")
assert(tzif.read_pack(f:read("a")))
f:close()

local bad, n, cur, zone = {}, 0, nil, nil

for line in io.lines(arg[3]) do
  local name, e, off = line:match("^(%S+) (%-?%d+) (%-?%d+)$")

  if name ~= cur then cur, zone = name, tzif.zone(name) end
  n = n + 1

  local got = zone and tzif.offset(zone, tonumber(e))

  if got ~= tonumber(off) and #bad < 5 then
    bad[#bad + 1] = ("%s at %s: %s, wanted %s"):format(name, e, tostring(got), off)
  end
end

print(("checked %d"):format(n))
for _, b in ipairs(bad) do print("BAD " .. b) end

-- Rules no zone has today: a southern summer across the new year, a
-- Julian day, a negative time, minutes, and two that are not rules.
local function at(rule, y, m, d, h)
  local p = assert(tzif.rule(rule), rule)
  local zone = { times = {}, index = {}, types = {}, posix = p }
  local yy = m <= 2 and y - 1 or y
  local era = yy // 400
  local yoe = yy - era * 400
  local doy = (153 * (m > 2 and m - 3 or m + 9) + 2) // 5 + d - 1
  local day = era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468

  return (tzif.offset(zone, day * 86400 + h * 3600))
end

local rules = {
  { "AEST-10AEDT,M10.1.0,M4.1.0/3", 2030, 1, 15, 0, 39600 },
  { "AEST-10AEDT,M10.1.0,M4.1.0/3", 2030, 7, 15, 0, 36000 },
  { "XST3XDT,J60/1,J300/-1", 2031, 3, 2, 12, -7200 },
  { "XST3XDT,J60/1,J300/-1", 2031, 1, 2, 12, -10800 },
  { "<+0545>-5:45", 2030, 6, 1, 0, 20700 },
  { "<-03>3<-02>,M10.1.0/0,M3.3.0/0", 2040, 12, 25, 0, -7200 },
  { "<-03>3<-02>,M10.1.0/0,M3.3.0/0", 2040, 6, 25, 0, -10800 },
}

for _, r in ipairs(rules) do
  local got = at(r[1], r[2], r[3], r[4], r[5])

  if got ~= r[6] then
    print(("BAD rule %s on %d-%d-%d: %s, wanted %d"):format(r[1], r[2], r[3], r[4],
          tostring(got), r[6]))
  end
end

for _, r in ipairs({ "", "UTC", "EST5EDT,M3.2.0", "<-03" }) do
  if tzif.rule(r) then print("BAD rule read that is not one: " .. r) end
end

local cities = tzif.cities(io.open(arg[4]):read("a"))
local mvd

for _, c in ipairs(cities) do
  if c.name == "America/Montevideo" then mvd = c end
end

print(("cities %d %s %s"):format(#cities, mvd and mvd.countries or "-",
      tostring(tzif.known("America/Montevideo") and not tzif.known("Mars/Olympus"))))
'''


def main():
    lua = sys.argv[1]
    zoneinfo.reset_tzpath([ZONES])
    names = [line.split("\t")[2].strip() for line in open(TAB)
             if not line.startswith("#")]
    work = os.path.join(ROOT, "build", "tzcode")
    expect = os.path.join(work, "expect.txt")

    with open(expect, "w") as f:
        for name in names:
            zone = zoneinfo.ZoneInfo(name)
            t = 0

            while t < END:
                for d in (0, 3599, 3600, 7199, 7200):
                    e = t + d
                    off = datetime.datetime.fromtimestamp(e, zone).utcoffset()
                    f.write("%s %d %d\n" % (name, e, int(off.total_seconds())))
                t += STEP

    check = os.path.join(work, "check.lua")

    with open(check, "w") as f:
        f.write(CHECK)

    out = subprocess.run([lua, check, ROOT, PACK, expect, TAB],
                         capture_output=True, text=True)
    said = out.stdout + out.stderr
    fails = [line[4:] for line in said.splitlines() if line.startswith("BAD ")]
    checked = int((said.split("checked ")[1].split()[0]) if "checked " in said else 0)
    cities = said.split("cities ")[1].split() if "cities " in said else ["0", "-", "false"]

    if out.returncode != 0:
        fails.append("the check did not run: " + said[-600:])
    if checked < 500000:
        fails.append("only %d offsets checked" % checked)
    if int(cities[0]) != len(names) or cities[1] != "UY" or cities[2] != "true":
        fails.append("the city list: %s cities, Montevideo in %s, known %s"
                     % tuple(cities[:3]))

    if fails:
        print("FAIL: tzif.lua:")
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d offsets in %d zones from 1970 to 2060 agree with Python's "
          "zoneinfo; seven rules no zone has (a summer across the new year, "
          "Julian days, a negative time, minutes) and four that are not rules; "
          "%s cities, Montevideo in UY." % (checked, len(names), cities[0]))
    return 0


sys.exit(main())
