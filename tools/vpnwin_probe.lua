-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The person at Network's VPN page, for `tools/run_vpnwin.py`: started
-- with the desktop, it does what a person would, by each control's name,
-- through the automations' library (`automate.lua`) - so what it presses
-- is what a person presses, and nothing it does reaches `wgd` but through
-- the window.

local auto = use("/Kosmos/Libraries/automate.lua")

local function say(...) print("vpnwin: " .. table.concat({ ... }, " ")) end

local function try(what, ok, why)
  say(ok and "done" or "FAIL", what, ok and "" or tostring(why))
  return ok
end

sys.sleep(300)

local net, why = auto.open("Network", { file = "/Home/Downloads/provider.conf" })

if not try("open Network with the file", net, why) then return end

-- The page's own switch (6 December 2026, `docs/netsettings.html`): greyed
-- while no VPN is kept - the control for its turning one on below.
do
  local c, cwhy = net:find("VPN", { switch = true })

  try("the header's switch greyed with no VPN kept", c and c.disabled, c and "it answers" or cwhy)
end

sys.sleep(300)
try("press Add", net:press("Add"))
sys.sleep(300)
try("switch provider on", net:set("provider", "on"))

-- The window says when it is connected; the harness waits for it.
for _ = 1, 60 do
  sys.sleep(100)
  local state = net:read("provider")
  if state == "on" then break end
end

say("asked on")

-- **Add from file...** opens the Open panel. The press answers once the
-- panel is closed, which `vpnwin_panel.lua` does with Cancel - so this
-- line is said only if the panel's loop ran (the M700, 2 December 2026).
sys.sleep(200)
try("press Add from file... and the panel closed", net:press("Add from file..."))

-- **The header's switch**: off turns off the VPN that is on, and on turns
-- on the one used last - provider, the only one. Given a moment to be up
-- first, which the harness has waited for.
sys.sleep(1000)
try("switch the VPN off from the header", net:set("VPN", "off"))
sys.sleep(1000)
try("the row's switch off with it", net:read("provider") == "off", net:read("provider"))
try("switch the VPN on again from the header", net:set("VPN", "on"))
say("header done")
