-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon clock
-- kosmos: name Clock
-- kosmos: section none
-- kosmos: about The time, in a window or as a replicant on the desktop
-- A window with a clock in it, and an offer to give the clock away.
--
-- Run this, then `adopt.lua` beside it.
--
-- The clock is a replicant: source, state, and a list of what it needs.
-- This publishes it in /Temporary, and another process picks it up there.
-- `clock-replicant.lua` is its source.

local ui = use("/Kosmos/Libraries/ui.lua")

local source = fs.read(sys.program:match("^.*/") .. "clock-replicant.lua")

if not source then
  print("clock: clock-replicant.lua is not beside it")
  return
end

local description = {
  source = source,
  state  = { label = "up" },
  needs  = { "/Devices/cpu" },
}

-- Whoever wants it reads it from there.
local ok, err = fs.write("/Temporary/replicants/clock", description)

if not ok then
  print("clock: could not publish it: " .. tostring(err))
  return
end

local win = ui.window{ title = "Clock", w = 260, h = 64, x = 70, y = 90 }

if not win then
  print("clock: no window")
  return
end

local view, why = ui.replicant{ x = 12, y = 12, w = 236, h = 40,
                                source = description.source,
                                state = description.state,
                                needs = description.needs }

if not view then
  print("clock: " .. tostring(why))
  return
end

win:add(view)
win:run()
