-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Host test of `user/lib/wm/consent.lua`: which programs the person is asked
-- about before they press another's controls.

local processes = {
  { id = 1, parent = 0 },
  { id = 2, parent = 1, from = "/Kosmos/Apps/tracker.lua" },
  { id = 3, parent = 1, from = "/Kosmos/Apps/weather.lua" },
  { id = 4, parent = 3, from = "/Kosmos/Programs/cp.lua" },
  { id = 5, parent = 1, from = "/Home/stranger.lua" },
  { id = 6, parent = 1, from = "/Kosmos/Programs/autod.lua" },
}

local held = { [3] = true }

sys = { processes = function() return processes end, ticks = function() return 0 end }
fs = { getattr = function() return {} end, read = function() return nil end }
use = function() return { ASKING = "asking" } end

local consent = dofile("user/lib/wm/consent.lua"){
  same = function() return true end, remember = function() end, asks = function() return false end,
  counter_hz = 1, launch = function() end,
  held = function(pid) return held[pid] or false end,
  only_a_person = function(program)
    return program == "/Kosmos/Apps/appaccess.lua" and "always" or program == "/Kosmos/Apps/filepanel.lua"
  end,
}

local function check(pid, want, what)
  local driver = consent.driver(pid)

  assert((driver and driver.id) == want, ("%s: %s"):format(what, tostring(driver and driver.id)))
end

check(2, nil, "a program of the system's")
check(3, "/Kosmos/Apps/weather.lua", "one held to its folders")
check(4, "/Kosmos/Apps/weather.lua", "what it started")
check(5, "/Home/stranger.lua", "one from outside /Kosmos")
check(6, "automations", "the automations' runner")
check(9, "?", "one that has ended")

-- The Open and Save window: a system program may press it, no other.
local panel = { id = 40, name = "filepanel", from = "/Kosmos/Apps/filepanel.lua" }

assert(consent.may(panel, 2, "press", "button/Open").ok, "a program of the system's was refused the panel")
assert(consent.may(panel, 3, "press", "button/Open").error == "only a person answers this", "a held one pressed it")
assert(consent.may(panel, 5, "press", "button/Open").error == "only a person answers this", "a stranger pressed it")

-- App Access: a person, and no automation.
local access = { id = 41, name = "appaccess", from = "/Kosmos/Apps/appaccess.lua" }

assert(consent.may(panel, 6, "press", "button/Open").error ~= "only a person answers this", "an automation's panel")
for _, who in ipairs{ 3, 5, 6 } do
  assert(consent.may(access, who, "press", "switch/Photos").error == "only a person answers this", "App Access was pressed")
end

print("PASS: 13 checks of whom the person is asked about, and who may press the Open and Save window")
