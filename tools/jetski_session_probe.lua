-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki opened twice, for `tools/run_jetski_session.py`: started with the
-- desktop, it opens JetSki on the suite's first page through the window
-- manager, as the Deskbar does, waits while the suite browses and closes
-- it, and opens it again with nothing named - so it opens on the tabs it
-- had, as its settings say. The address is `/Home/jetski_session.txt`.

local ADDRESS = (fs.read("/Home/jetski_session.txt") or ""):match("[^\n]+")

local function running()
  for _, p in ipairs(sys.processes()) do
    if p.name == "jetski" and not p.exited then return true end
  end
  return false
end

local function open(args)
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/JetSki/jetski.lua",
                           args = args, wait = false })
  for _ = 1, 300 do
    sys.sleep(100)
    if running() then return true end
  end
  return false
end

sys.sleep(1000)
if not open(ADDRESS) then print("SESSION FAIL JetSki did not open") return end
print("SESSION opened")

-- Until the suite has closed it, for up to three minutes.
for _ = 1, 1800 do
  sys.sleep(100)
  if not running() then break end
end
if running() then print("SESSION FAIL JetSki was never closed") return end
print("SESSION closed")

sys.sleep(1000)
if not open("") then print("SESSION FAIL JetSki did not open again") return end
print("SESSION opened again")
