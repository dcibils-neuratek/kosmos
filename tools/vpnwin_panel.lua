-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The person at Network's Open panel, for `tools/run_vpnwin.py`: started
-- with the desktop beside `vpnwin_probe.lua`, it waits for the panel that
-- Add from file... opens and presses its Cancel. A panel answers by its
-- own loop, so the press answers only if somebody runs that loop - which
-- Network did not, on the M700 on 2 December 2026: the panel never drew,
-- took no events, and was closed as not responding, Network with it.

local auto = use("/Kosmos/Libraries/automate.lua")

local function say(...) print("vpnwin: " .. table.concat({ ... }, " ")) end

local panel, why = auto.wait_for("Add a VPN from its file", 180)

if not panel then
  say("FAIL", "the panel opened", tostring(why))
  return
end

-- A press that closes its own window is not answered: the endpoint goes
-- with the window before the reply does, so the press says it failed
-- (`roadmap.md`, *A press that closes its window*). What counts is that
-- the panel is gone after it.
local _, no = panel:press("Cancel")
local gone = false

for _ = 1, 50 do
  if not auto.app("Add a VPN from its file") then gone = true break end
  sys.sleep(10)
end

say(gone and "done" or "FAIL", "press Cancel in the panel", gone and "" or tostring(no))
