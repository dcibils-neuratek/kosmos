-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Why an application did not start, as its window says it
-- (`user/lib/launchwhy.lua`, `docs/launchfail.html`), checked on this
-- computer: every row of the mockup's table to its words and its buttons,
-- and the facts through their file and back.
--
--   build/host/lua tools/test_launchwhy.lua

local why = dofile("user/lib/launchwhy.lua")

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

local function actions(e)
  local out = {}

  for _, b in ipairs(e.buttons) do
    out[#out + 1] = b.action .. (b.go and "*" or "") .. (b.left and "<" or "")
  end

  return table.concat(out, " ")
end

local STALE = "quake3 was built for another Kosmos (protocols 321fc6c40cb14c40, and this "
              .. "system's 3d276f54b10042e1): build it again - make install-apps"

-- Made for another Kosmos, with a server: Update and Open, and its size.
local e = why.explain{ program = "/Home/Apps/Quake3/quake3.lua", title = "Quake III Arena",
                       kind = "start", said = STALE, package = "quake3",
                       server = "192.168.1.34:47701", bytes = 103567360 }
check(e.title == "Quake III Arena did not start", "stale: title " .. e.title)
check(e.why == "This app needs an update (98 MB).",
      "stale: why " .. e.why)
check(actions(e) == "close update*", "stale: buttons " .. actions(e))
check(e.said == STALE, "stale: the system's words kept")

-- The same with nowhere to update from: OK alone, and what fixes it.
e = why.explain{ title = "Flight", kind = "start", said = STALE }
check(e.why:find("no package server", 1, true),
      "stale, no server: why " .. e.why)
check(actions(e) == "close*", "stale, no server: buttons " .. actions(e))

-- A program that is gone: Show in Tracker at the left.
e = why.explain{ program = "/Home/Apps/Notes/notes.lua", kind = "start",
                 said = "/Home/Apps/Notes/notes.lua: no such program" }
check(e.title == "notes did not start", "gone: a name from the file when there is no title: " .. e.title)
check(e.why == "Its program is not on this machine any more.", "gone: why " .. e.why)
check(actions(e) == "tracker< close*", "gone: buttons " .. actions(e))

e = why.explain{ program = "/Home/Apps/Gone/gone.lua", kind = "start",
                 said = "/Home/Apps/Gone/gone.lua: no such file" }
check(actions(e) == "tracker< close*", "gone, as the loader says it: buttons " .. actions(e))

-- One that stopped before its window: Show Log.
e = why.explain{ title = "Flight", kind = "stopped", code = 1,
                 said = "process 61 (flight) ended, code 1" }
check(e.title == "Flight stopped while starting", "stopped: title " .. e.title)
check(actions(e) == "log< close*", "stopped: buttons " .. actions(e))

-- Anything else: the system's sentence, as it is.
e = why.explain{ title = "Camera", kind = "start", said = "could not spawn (-12)" }
check(e.why == "could not spawn (-12)", "else: the sentence as it is: " .. e.why)
check(actions(e) == "close*", "else: buttons " .. actions(e))

-- Not brought (install on request): Try again, and the server's silence said.
e = why.explain{ title = "JetSki", kind = "install", server = "192.168.1.34:47701",
                 said = "the package server at 192.168.1.34:47701 did not answer: refused" }
check(e.title == "JetSki could not be installed", "install: title " .. e.title)
check(e.why == "Couldn't reach the package server.", "install: why " .. e.why)
check(actions(e) == "close retry*", "install: buttons " .. actions(e))

e = why.explain{ title = "JetSki", kind = "install", server = "192.168.1.34:47701",
                 said = "webkit - not installed: it would not open: bad zip" }
check(e.why == "Couldn't download it from the package server.", "install, other: why " .. e.why)

e = why.explain{ title = "Android on Kosmos", kind = "install", server = "192.168.1.34:47701",
                 said = "android - not installed: it was made for other protocols (58dae127f1f5f89d; "
                        .. "this is 19bf38a8d0fe1901) - build its package again from this tree" }
check(e.why == "The package server has a version made for another Kosmos.",
      "install, other protocols: why " .. e.why)

-- The facts through their file: a newline in what was said stays one line.
local facts = { program = "/Home/Apps/Quake3/quake3.lua", title = "Quake III Arena",
                icon = "App_Quake", kind = "start", said = "line one\nline two",
                package = "quake3", server = "192.168.1.34:47701", bytes = 103567360 }
local back = why.parse(why.text(facts))
check(back.said == "line one line two", "file: said on one line: " .. tostring(back.said))
check(back.bytes == 103567360 and back.package == "quake3" and back.icon == "App_Quake"
      and back.title == "Quake III Arena", "file: the rest back as they went")
check(back.code == nil, "file: nothing for what was not given")

if failed > 0 then
  print(("FAIL: %d of %d checks on why an application did not start"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on why an application did not start"):format(checks))
