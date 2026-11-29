-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The machine read around JetSki, for `tools/run_jetski_memory.py`:
-- started with the desktop, it opens JetSki on the suite's page through
-- the window manager, as the Deskbar does, waits while the suite closes it
-- with Control-W, and says what the machine has once WebKit's processes
-- have gone - three times. Then it opens JetSki once more and takes memory
-- until the share of the machine the suite asked for is in use, holds it
-- for ten seconds, and lets it go. The address and the share are the two
-- lines of `/Home/jetski_memory.txt`.

local words = {}
for line in (fs.read("/Home/jetski_memory.txt") or ""):gmatch("[^\n]+") do
  words[#words + 1] = line
end
local ADDRESS, SHARE = words[1], tonumber(words[2]) or 0.92
local ROUNDS = 3

-- WebKit's processes still running, by name, and the pages held by those
-- that have ended and not yet been collected - which an ended process
-- should not be holding at all.
local function webkits()
  local names, ended = {}, 0
  for _, p in ipairs(sys.processes()) do
    if p.name == "jetski" or p.name == "web" or p.name == "network" then
      if p.exited then
        ended = ended + (p.held or 0)
      else
        names[#names + 1] = p.name
      end
    end
  end
  return names, ended
end

local function machine(tag)
  collectgarbage()
  local i = sys.info()
  local w, ended = webkits()
  print(("MACHINE %s %d %d %d %s ended-holding %d"):format(tag, i.pages_free, i.pages_total, #w,
                                                         table.concat(w, ","), ended))
end

local function open()
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/JetSki/jetski.lua",
                           args = ADDRESS, wait = false })
  for _ = 1, 600 do
    sys.sleep(100)
    if #webkits() >= 3 then return true end
  end
  return false
end

-- Until every WebKit process has gone, for up to forty seconds.
local function gone()
  for n = 1, 40 do
    local left = webkits()
    if #left == 0 then return true end
    if n % 10 == 0 then print("MACHINE waiting " .. n .. " s on " .. table.concat(left, ",")) end
    sys.sleep(1000)
  end
  return false
end

sys.sleep(1000)
machine("before")

for r = 1, ROUNDS do
  if not open() then print("MACHINE FAIL JetSki did not open") return end
  print("MACHINE opened " .. r .. " " .. table.concat(webkits(), ","))
  gone()
  machine("round" .. r)
end

if not open() then print("MACHINE FAIL JetSki did not open") return end
sys.sleep(8000)
local i = sys.info()
local take = math.max(0, i.pages_free - math.floor(i.pages_total * (1 - SHARE))) * 4096 // 1048576
local t = {}
for n = 1, take do t[n] = string.rep(string.char(n % 200 + 1), 1048576) end
print(("MACHINE taken %d MB, %d pages free"):format(#t, sys.info().pages_free))
sys.sleep(10000)
t = nil
collectgarbage()
print(("MACHINE letgo %d pages free"):format(sys.info().pages_free))
gone()
machine("after")
