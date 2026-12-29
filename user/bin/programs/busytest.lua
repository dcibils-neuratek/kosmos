-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- How long a program waits for the disk, for a server and to be woken,
-- while others keep every processor busy.
--
--   busytest [programs] [turn in ticks]     two a processor, the turn as set
--
-- kosmos: needs scheduler
local files = use("/Kosmos/Libraries/files.lua")
local hz = tonumber(fs.read("/Devices/cpu").counter_hz)
local info = sys.info()
local SECONDS = 4             -- for each measurement

-- Started by this program: calculates for `SECONDS` and says how much it did.
local slot = args:match("^work (%d+)")
if slot then
  local stop, rounds, x = sys.ticks() + hz * (3 * SECONDS + 1), 0, 1
  while sys.ticks() < stop do
    for i = 1, 20000 do x = (x * 1103515245 + i) & 0x7fffffff end
    rounds = rounds + 1
  end
  fs.write("/Temporary/busytest." .. slot, tostring(rounds))
  return
end

local FILE, MB = "/Home/busytest.bin", 1048576
local n = tonumber(args:match("^%s*(%d+)")) or 2 * (info.cpus or 1)
local turn = tonumber(args:match("^%s*%d+%s+(%d+)"))
local before = sys.scheduler().quantum

local buf = sys.memory(256)
local whole = sys.memory(4096)
assert(fs.write_from(FILE, whole, 16 * MB))
if turn then sys.set_quantum(turn) end
for i = 1, n do run(sys.program, "work " .. i, true) end
sys.sleep(info.tick_hz // 2)

local function measure(name, wanted, fn)
  local times, stop, i = {}, sys.ticks() + hz * SECONDS, 0
  repeat
    local t = sys.ticks()
    fn(i)
    times[#times + 1], i = (sys.ticks() - t) * 1000 / hz - wanted, i + 1
  until sys.ticks() > stop
  table.sort(times)
  local sum = 0
  for _, t in ipairs(times) do sum = sum + t end
  print(("%-14s mean %8.3f ms  99%% %8.3f  worst %8.3f  (%d)"):format(name, sum / #times,
        times[math.max(1, #times * 99 // 100)], times[#times], #times))
end

print(("%d programs calculating, turns of %d ms"):format(n, (turn or before) * 1000 // info.tick_hz))
measure("disk 1 MB", 0, function(i) assert(fs.read_into(FILE, buf, i % 16 * MB, MB)) end)
measure("round trip", 0, function() fs.getattr("/Temporary") end)
measure("woken late", 1000 / info.tick_hz, function() sys.sleep(1) end)

sys.sleep(info.tick_hz * 2)
local done = 0
for i = 1, n do
  done = done + (tonumber(fs.read("/Temporary/busytest." .. i)) or 0)
  files.remove("/Temporary/busytest." .. i)
end
print(("work done      %d"):format(done))
if turn then sys.set_quantum(before) end
files.remove(FILE)
