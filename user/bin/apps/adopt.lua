-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon clock
-- kosmos: name Adopt Test
-- kosmos: section none
-- Adopts whatever replicant was left in /Temporary, and runs it.
--
-- Called `tracker` until it was pointed out that Tracker is BeOS's *file
-- manager* and this is nothing of the kind. Adopting a replicant is what
-- Tracker did on the desktop, which is where the name came from and why it
-- was wrong: it named the borrowed behaviour rather than the program.
--
--   wm clock,adopt
--
-- This program knows nothing about clocks. It reads a description - source,
-- state, and a list of what that source may reach - and instantiates it. In
-- BeOS this was a binary add-on loaded into this address space with the full
-- run of it; here it is Lua source loaded into an environment built from the
-- `needs` list, so a replicant that asked for /Devices/cpu has no name for
-- anything else.

local ui = use("/Kosmos/Libraries/ui.lua")

local win = ui.window{ title = "Adopt", w = 300, h = 150, x = 420, y = 260 }

if not win then
  print("adopt: no window")
  return
end

win:add(ui.label{ x = 12, y = 10, text = "adopted from /Temporary:" })

-- The publisher may not have got there yet: `wm` starts everything at once
-- and there is no ordering between them.
local hz = fs.read("/Devices/cpu").counter_hz
local until_ = sys.ticks() + hz * 5
local description

repeat
  description = fs.read("/Temporary/replicants/clock")
  if description then break end
  sys.sleep(1)    -- a tick between asks, not a spin (`cleanup.md` 54)
until sys.ticks() > until_

if type(description) ~= "table" then
  win:add(ui.label{ x = 12, y = 40, text = "nothing was offered",
                    color = "bad" })
  win:run()
  return
end

local view, why = ui.replicant{ x = 12, y = 40, w = 276, h = 40,
                                source = description.source,
                                state  = { label = "adopted" },
                                needs  = description.needs }

if not view then
  win:add(ui.label{ x = 12, y = 40, text = tostring(why),
                    color = "bad" })
  win:run()
  return
end

win:add(view)

--
-- What it reached, as reported by it.
--
-- The replicant tries both paths itself, from inside its own environment,
-- and leaves the answers on the instance. This program does not repeat the
-- experiment, because it cannot: building the same restricted namespace and
-- probing that measures the function and not the environment - which was the
-- first version, and it went on reporting a refusal with the sandbox
-- deliberately opened.
--
local inside = view.instance

win:add(ui.label{ x = 12, y = 92,
                  text = "/Devices/cpu, which it declared:  "
                         .. (inside.declared and "reached" or "MISSING"),
                  color = inside.declared and ui.theme.text_dim
                                          or "bad" })

win:add(ui.label{ x = 12, y = 108,
                  text = "/Temporary, which it did not:  "
                         .. (inside.escaped and "REACHED IT" or "no such path"),
                  color = inside.escaped and ui.theme.bad or "good" })

win:run()
