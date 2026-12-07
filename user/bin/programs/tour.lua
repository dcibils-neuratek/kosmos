-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- tour: Kosmos showing itself, one application after another - and, with
-- `record`, filmed while it does.
--
--   tour                       the tour below, on the screen
--   tour record                the same, filmed into /Home/Captures
--   tour record /Home/tour.lua a tour of your own, filmed
--
-- Diego, 7 December 2026, for the website's film: "What if we program a
-- script in Lua which opens programs one by one and showcase and we record
-- them", "This way we can repeat the video over and over", "And keep tweak
-- it" (`docs/website.md`). It runs on the machine itself, so its timing is
-- the machine's and not a network's, and the same tour makes the same film.
--
-- **A tour is a list of scenes**, each a title and what happens in it. To
-- change the film, copy this file into /Home, edit its TOUR, and run
-- `tour record /Home/tour.lua`: a file named on the line is run in place of
-- the one here, and returns its own list. Each scene is handed `show`, the
-- verbs below, and nothing more is needed:
--
--   show.open("JetSki", "https://...")   an application, and its argument;
--                                        it waits for the window
--   show.press(app, "Play")              a control, by the name a person sees
--   show.type(app, "Search", "Uruguay")  text into a field
--   show.wait(3)                         seconds
--   show.close(app)                      its windows closed
--   show.close_all()                     every application's window closed
--
-- **The titles go on the film afterwards.** Each scene's start is written,
-- in seconds from the film's first frame, beside the film as
-- `<film>.txt`; `tools/site_film.py finish` puts each title over its scene
-- and the music under the whole, on the Mac.

local auto = use("/Kosmos/Libraries/automate.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local files = use("/Kosmos/Libraries/files.lua")

local COUNTER_HZ = math.max(1, ((fs.read("/Devices/cpu") or {}).counter_hz or 1))

--------------------------------------------------------------------------
-- The tour. Edit it here, or in a copy of this file named on the line.
--------------------------------------------------------------------------

local TOUR = {
  { title = "The desktop", run = function(show)
      show.close_all()
      show.wait(4)
    end },

  { title = "The web, in JetSki", run = function(show)
      show.open("JetSki", "https://en.wikipedia.org/wiki/Operating_system")
      show.wait(10)
    end },

  { title = "Music and films", run = function(show)
      show.open("Music")
      show.wait(6)
      show.open("Video")
      show.wait(8)
    end },

  { title = "Files in Tracker", run = function(show)
      show.close_all()
      show.open("Tracker", "/Home")
      show.wait(7)
    end },

  { title = "Writing", run = function(show)
      show.open("Kosmos Write")
      show.wait(6)
    end },

  { title = "Under the hood", run = function(show)
      show.open("System Monitor")
      show.wait(10)
    end },
}

--------------------------------------------------------------------------
-- The verbs a scene is handed.
--------------------------------------------------------------------------

local function say(text) print("tour: " .. text) end

local show = {}

function show.wait(seconds)
  local t0 = sys.ticks()

  while (sys.ticks() - t0) / COUNTER_HZ < seconds do
    sys.sleep(1)
  end
end

-- Started by the window manager with its argument, as `open` does, then
-- waited for by name: an argument (a page, a folder) is what `auto.open`
-- cannot pass, so the launch is this one's and the waiting `auto`'s.
function show.open(name, argument)
  local program = auto.program_for and auto.program_for(name)

  if argument == nil then
    local app, why = auto.open(name)
    if not app then say(why) end
    return app
  end

  local reply, why = fs.send("/Running/wm", { type = "launch", program = program or name,
                                               args = files.quote(argument), quiet = true })

  if not reply or reply.ok == false then
    say(("%s did not start: %s"):format(name, tostring(why or (reply and reply.error))))
    return nil
  end

  local app
  app, why = auto.wait_for(name, 20)
  if not app then say(why) end
  return app
end

function show.press(app, label)
  if not app then return end
  local ok, why = app:press(label)
  if not ok then say(why) end
end

function show.type(app, label, text)
  if not app then return end
  local ok, why = app:type(label, text)
  if not ok then say(why) end
end

-- Every window but the desktop's own pieces, closed as its close button
-- would, so the next scene starts on a clear desk.
local function close_where(keep)
  local list = (wmproto.windows() or {}).windows or {}

  for _, w in ipairs(list) do
    if not w.chrome and w.title ~= "Deskbar" and keep(w) then
      fs.send("/Running/wm", { type = "close", window = w.handle })
    end
  end
end

function show.close_all()
  close_where(function() return true end)
  show.wait(1)
end

function show.close(app)
  if not app then return end
  close_where(function(w) return auto.names(tostring(w.title or ""), app.name) end)
  show.wait(1)
end

--------------------------------------------------------------------------
-- The tour run, filmed or not.
--------------------------------------------------------------------------

local words = files.words(args)

-- Started from `wm`'s list, `tour:"record /Home/tour.lua"` arrives as one
-- word in quotes, as `record-screen`'s words do; none of this program's
-- words has a space in it.
if #words == 1 and words[1]:find("%s") then words = files.words(words[1]) end
local filming = words[1] == "record"
local file = filming and words[2] or words[1]
local tour = TOUR

if file then
  local text = fs.read(files.abs(file, cwd))

  if type(text) ~= "string" then
    say("there is no tour in " .. file)
    return
  end

  local chunk, why = load(text, "=" .. file, "t", setmetatable({}, { __index = _ENV }))

  if not chunk then
    say(why)
    return
  end

  local ok, result = pcall(chunk)

  if not ok or type(result) ~= "table" then
    say(file .. " must return a list of scenes: " .. tostring(result))
    return
  end

  tour = result
end

if filming then
  local ok, why = auto.run("record-screen", "now")
  if not ok then
    say("the recorder did not start: " .. tostring(why))
    return
  end
  show.wait(1)
end

local started = sys.ticks()
local marks = {}

for i, scene in ipairs(tour) do
  local at = (sys.ticks() - started) / COUNTER_HZ
  marks[#marks + 1] = ("%.2f %s"):format(at, scene.title or ("Scene " .. i))
  say(("%5.1f s  %s"):format(at, scene.title or ("Scene " .. i)))

  local ok, why = pcall(scene.run, show)
  if not ok then say(("scene %d stopped: %s"):format(i, tostring(why))) end
end

if not filming then
  say("done")
  return
end

-- The recorder answers once its film is written; its name is then the
-- newest film in Captures, and the scenes' times go beside it.
auto.run("record-screen", "stop")
show.wait(2)

local newest

for _, entry in ipairs(fs.list("/Home/Captures") or {}) do
  local name = tostring(type(entry) == "table" and entry.name or entry)
  if name:match("^screen%-.*%.mp4$") and (not newest or name > newest) then newest = name end
end

if not newest then
  say("the film was not found in /Home/Captures")
  return
end

local marks_at = "/Home/Captures/" .. newest:gsub("%.mp4$", ".txt")
fs.write(marks_at, table.concat(marks, "\n") .. "\n")
say("filmed: /Home/Captures/" .. newest .. ", scenes in " .. marks_at)
