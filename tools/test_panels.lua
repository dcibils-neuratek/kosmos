-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Host test of `user/lib/wm/panels.lua`: who may show a panel, answer it and
-- get the answer, and what becomes of one whose program ends.

local now, running, replies, released, tell = 0, {}, {}, {}, nil

sys = {
  ticks = function() return now end,
  processes = function() return running end,
  reply = function(who, reply, cap) replies[#replies + 1] = { who = who, reply = reply, cap = cap } end,
  release = function(cap) released[#released + 1] = cap end,
}

local panels = dofile("user/lib/wm/panels.lua"){
  counter_hz = 10, launch = function(_, t) tell = t end,
  reaches = function(list, path)
    for _, p in ipairs(list) do if path:sub(1, #p - 1) == p:sub(2) then return p:sub(1, 1) end end
  end,
}

local checks = 0

local function check(ok, what)
  checks = checks + 1
  assert(ok, what)
end

local app = { id = 5, from = "/Home/a.lua" }
local shown = { id = 6, from = "/Kosmos/Apps/filepanel.lua" }
local other = { id = 7, from = "/Kosmos/Apps/filepanel.lua" }

running = { { id = 5 }, { id = 6 }, { id = 7 } }

check(not panels.ask(app, { mode = "delete" }).ok, "a mode there is not")
check(not panels.wait(app, "w", "held").ok, "waited for no panel")

check(panels.ask(app, { mode = "open", title = "Open\nmore", start = "/Home", endings = { "txt", 3 } }).ok, "asked")
check(not panels.asked(shown).ok, "shown before it started")
tell(true, 6)

local q = panels.asked(shown)

check(q.ok and q.asker == 5 and q.start == "/Home" and q.title == nil and #q.endings == 1, "what was asked")
check(not panels.asked(other).ok and not panels.asked(app).ok, "another heard what was asked")
check(panels.wait(app, "w", "held") == "held" and #replies == 0, "it waits")
check(not panels.answered(other, { chosen = "/Home/x" }, 31).ok and released[1] == 31, "another answered")
check(panels.answered(shown, { chosen = "/Home/x", given = "w/Home/x" }, 30).ok, "answered")
check(#replies == 1 and replies[1].who == "w" and replies[1].reply.chosen == "/Home/x" and replies[1].cap == 30,
      "the asker got it")
check(released[2] == 30 and not panels.wait(app, "w", "held").ok, "and it is over")

-- Closed with nothing chosen.
panels.ask(app, { mode = "save" })
tell(true, 6)
panels.wait(app, "w2", "held")
check(panels.deadline() == 10, "when to look")
running = { { id = 5 }, { id = 6, exited = true } }
now = 9
panels.step()
check(#replies == 1, "looked too soon")
now = 10
panels.step()
check(#replies == 2 and replies[2].reply.ok and replies[2].reply.chosen == nil, "closed with nothing chosen")

-- The program that asked ends.
panels.ask(app, { mode = "open" })
tell(true, 6)
running = { { id = 6 } }
check(not panels.asked(shown).ok, "a panel for a program that ended")

-- It answers before the asker waits, and one that does not start.
running = { { id = 5 }, { id = 6 } }
panels.ask(app, { mode = "open" })
tell(true, 6)
panels.answered(shown, { chosen = "/Home/y" }, -1)
panels.wait(app, "w3", "held")
check(replies[3].reply.chosen == "/Home/y" and replies[3].cap == nil, "answered early")
panels.ask(app, { mode = "open" })
tell(false, "why")
panels.wait(app, "w4", "held")
check(not replies[4].reply.ok, "one that did not start")
check(panels.deadline() == nil, "nothing left to look at")

-- One that remembers a file stands beside the panel, and nobody waits.
running = { { id = 5 }, { id = 6 }, { id = 7 } }
panels.ask(app, { mode = "open", title = "Beside" })
tell(true, 6)
panels.ask(app, { mode = "keep", start = "/Home/x" })
tell(true, 7)
check(panels.asked(shown).title == "Beside" and panels.asked(other).mode == "keep", "a file kept beside a panel")
running = { { id = 5 }, { id = 6 } }
now = now + 20
panels.step()
running[3] = { id = 7 }
check(panels.asked(shown).ok and not panels.asked(other).ok, "the one that remembered is over")

-- Files a person dropped or pasted: only what their source reaches.
check(not panels.ask(app, { mode = "given" }).ok, "files nobody dropped")
panels.offer(5, "/Home/in/a\n/Home/out/b\n/Home/read/c\n/Home/in/../out/b", { "w/Home/in", "r/Home/read" })
check(panels.ask(app, { mode = "given" }).ok and not panels.ask(shown, { mode = "given" }).ok, "asked by another")
tell(true, 6)
check(table.concat(panels.asked(shown).paths, " ") == "w/Home/in/a r/Home/read/c", "what the source reaches")
check(not panels.ask(app, { mode = "given" }).ok, "given twice")

local many = {}
for i = 1, 40 do many[i] = ("/Home/in/a picture with a long name %d.jpg"):format(i) end
panels.offer(5, table.concat(many, "\n"), false)

local seen, more = 0, true

while more do
  more = panels.ask(app, { mode = "given" }).more
  tell(true, 6)
  local paths = panels.asked(shown).paths
  check(#table.concat(paths, " ") < 1000, "too many at once")
  seen = seen + #paths
end

check(seen == 40, "all of them went over")

print(("PASS: %d checks of the Open and Save window's requests"):format(checks))
