-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: name Automations
-- kosmos: icon automations
-- kosmos: needs doors
-- autoscript: one run of an automation written as Lua, in a process of its
-- own (`docs/automations.md` A6). `autod` starts it with the automation's
-- name, answers what the trigger found, and is told each step and the end.

local auto = use("/Kosmos/Libraries/automate.lua")
local automations = use("/Kosmos/Libraries/automations.lua")
local autoscript = use("/Kosmos/Libraries/autoscript.lua")

local AUTOD = "/Running/autod"
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local name = tostring(args or "")

local start, no = fs.send(AUTOD, { type = "script_start" })

if not (start and start.ok) then
  print("autoscript: only autod can run this - " .. tostring(no or (start and start.error)))
  return
end

local function finish(ok, why, line)
  fs.send(AUTOD, { type = "script_done", ok = ok, line = line, why = why and tostring(why):sub(1, 600) })
end

local a, bad = automations.read(name)

if not a then return finish(false, bad) end

local script, why, line = autoscript.load(a.script)

if not script then return finish(false, why, line) end

auto.because = name

local ok
ok, why, line = script:run(start.found, function(step)
  fs.send(AUTOD, { type = "script_step", said = step.said:sub(1, 300), ok = step.ok,
                   why = step.why and step.why:sub(1, 600), ms = step.ticks * 1000 // counter_hz })
end)

finish(ok == true, why, line)
