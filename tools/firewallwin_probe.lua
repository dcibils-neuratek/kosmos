-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The person at the Firewall window, for `tools/run_firewallwin.py`:
-- started with the desktop, it uses each control by its name (`automate.lua`)
-- and says `fwwin: at STEP`, then waits while the harness knocks and looks.

local auto = use("/Kosmos/Libraries/automate.lua")
local w, why

local function try(what, ok, no)
  print(("fwwin: %s %s %s"):format(ok and "done" or "FAIL", what, ok and "" or tostring(no)))
end

local function at(step)
  auto.wait(1)
  print("fwwin: at " .. step)
  auto.wait(4)
end

auto.wait(2)
w, why = auto.open("Firewall")
try("open Firewall", w, why)
if not w then return end

at("public")
try("choose Home", w:choose("Network", "Home"))
at("home")
try("press Show", w:press("Show"))
auto.wait(1)
try("the neighbour is listed", w:find("Allow\u{2026} 10.9.0.7") or w:find("Block 10.9.0.7"))
at("activity")
try("choose Incoming", w:choose("Pages", "Incoming"))
at("incoming")
try("choose Nobody", w:choose("Web", "Nobody"))
at("nobody")

try("choose Chosen computers", w:choose("Web", "chosen"))
auto.wait(1)
try("type an address", w:type("Address", "10.9.0.7"))
try("press Add", w:press("Add"))
at("sheet")
try("press Save", w:press("Save"))
at("chosen")

try("press Blocked Addresses", w:press("Blocked Addresses\u{2026}"))
auto.wait(1)
try("type an address to block", w:type("Address", "10.9.0.7"))
try("press Block", w:press("Block"))
at("blocked")
try("press Unblock", w:press("Unblock 10.9.0.7"))
auto.wait(1)
try("press Done", w:press("Done"))
at("unblocked")

try("choose Overview", w:choose("Pages", "Overview"))
auto.wait(1)
try("disconnect everything", w:set("Disconnect everything", "on"))
at("cut")
try("connect again", w:set("Disconnect everything", "off"))
at("back")

-- Changed at the prompt, which the window hears of by itself.
try("fw public", fs.send("/Running/wm", { type = "launch", program = "fw", args = "public" }))
at("prompt")

for _, app in ipairs{ "Network", "Preferences", "Servers" } do
  try("open " .. app, auto.open(app))
  at(app)
end

local servers = auto.app("Servers")

try("press Servers' Change", servers and servers:press("Who may connect"))
print("fwwin: over")
