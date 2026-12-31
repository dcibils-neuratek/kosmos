-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs desktop
-- kosmos: folders Captures
-- record-screen: the whole screen, as a film in /Home/Captures.
--
--   record-screen               start, after a count of three
--   record-screen half          half the screen's size each way
--   record-screen 60            sixty frames a second, not thirty
--   record-screen now           no count of three
--   record-screen for 5         stop by itself after five seconds
--   record-screen stop          stop the one that is recording
--
-- Diego, 1 December 2026, choosing to build it to film Kosmos for the
-- website (`docs/screenrecord.md`). An MP4 of H.264, named by the moment it
-- started - `screen-2026-12-01-201500.mp4` - beside the screenshots in
-- Tracker's Captures.
--
-- **A program with no window, at the priority of an ordinary one.** Every
-- program with a window is in the display band, and an encoder there would
-- take the cores the desktop composes on; this one is what it films, and
-- must not slow it. The screen is borrowed as `screenshot` and `vncd`
-- borrow it (`wmproto.lua`): a copy in a region of this process, which the
-- window manager fills as it composes, beside theirs. Each frame, only the
-- rectangles it says changed are converted, in C, by the Record Kit; the
-- file is put together in memory (`recording.lua`) and written once, when
-- it stops.
--
-- **Timed by the counter**: a frame is shown for as long as it was on the
-- screen, so a machine too busy to take every frame makes a film with
-- fewer frames that still plays at the speed things happened.

local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local files = use("/Kosmos/Libraries/files.lua")
local words = files.words(args)
local NAME = "record-screen"

-- Started from `wm`'s list, `record-screen:"now for 5"` arrives as one word
-- in quotes - what follows the colon is kept as written, so that a path with
-- spaces stays one - and none of this program's words has a space in it.
if #words == 1 and words[1]:find("%s") then words = files.words(words[1]) end

local function said(text) print(NAME .. ": " .. text) end

local want = { fps = 30 }
local i = 1

while words[i] do
  local w = words[i]

  if w == "stop" then want.stop = true
  elseif w == "half" then want.half = true
  elseif w == "now" then want.now = true
  elseif w == "60" or w == "30" then want.fps = tonumber(w)
  elseif w == "for" and tonumber(words[i + 1]) then
    want.seconds = tonumber(words[i + 1])
    i = i + 1
  else
    said("record-screen [half] [30|60] [now] [for <seconds>] | stop")
    return
  end

  i = i + 1
end

--------------------------------------------------------------------------
-- Stop: asked of the one recording, which answers once its film is written.
--------------------------------------------------------------------------

if want.stop then
  if not fs.getattr("/Running/" .. NAME) then
    said("there is no recording to stop")
    return
  end

  local reply, why = fs.send("/Running/" .. NAME, { type = "stop" })

  if type(reply) == "table" and reply.ok then
    said(("%s, %d frames, %d bytes"):format(reply.path, reply.frames, reply.bytes))
  else
    said("it did not stop: " .. tostring(type(reply) == "table" and reply.error or why))
  end

  return
end

if fs.getattr("/Running/" .. NAME) then
  said("a recording is already running - record-screen stop ends it")
  return
end

--------------------------------------------------------------------------
-- Typed at a prompt: started again by the window manager, which lends the
-- screen only to what it starts - as `open` starts an application.
--------------------------------------------------------------------------

if not fs.getattr(wmproto.REMOTE) then
  if not fs.getattr("/Running/wm") then
    said("the desktop is not running, so there is no screen to record")
    return
  end

  local reply, why = fs.send("/Running/wm", { type = "launch", program = NAME,
                                              args = args })

  if type(reply) ~= "table" or reply.ok == false then
    said("the desktop couldn't start it: "
         .. tostring(type(reply) == "table" and reply.error or why))
    return
  end

  said("started on the desktop - record-screen stop to end it")
  return
end

--------------------------------------------------------------------------
-- The screen, the encoder, and a name in /Running to be stopped by.
--------------------------------------------------------------------------

local screen, why = wmproto.screen()

if not screen then
  said(why)
  return
end

local w = (want.half and screen.w // 2 or screen.w) & ~1
local h = (want.half and screen.h // 2 or screen.h) & ~1
local pitch = gfx.bytes(screen.w, 1)

local rec
rec, why = use("/Kosmos/Libraries/recording.lua").open{
  width = w, height = h, fps = want.fps, most_mb = 1024 }

if not rec then
  said("could not start: " .. tostring(why))
  return
end

local control = sys.endpoint()

if control then
  fs.send("/Running", { type = "register", name = NAME }, control)
end

local COUNTER_HZ = math.max(1, ((fs.read("/Devices/cpu") or {}).counter_hz or 1))
local TICK_HZ = (sys.info() or {}).tick_hz or 250
local FRAME = COUNTER_HZ // want.fps

-- A wait, in the scheduler's ticks, on the control endpoint: a stop
-- arriving ends it early. At least one tick, so it never spins.
local function wait_until(at)
  local left = at - sys.ticks()

  if left <= 0 then return sys.receive(control, true) end

  return sys.receive(control, false, math.max(1, left * TICK_HZ // COUNTER_HZ))
end

-- The count of three, said on the screen as the recording's first frames
-- would not be: the film starts after it.
if not want.now then
  local note = use("/Kosmos/Libraries/notify.lua")

  note.post{ title = "Recording the screen in 3 seconds",
             body = "record-screen stop, or the same key, ends it" }

  local from = sys.ticks()

  while sys.ticks() - from < 3 * COUNTER_HZ do
    local req, who = wait_until(from + 3 * COUNTER_HZ)

    -- Stopped before it started: nothing is kept.
    if type(req) == "table" and who then
      local stop = req.type == "stop"

      pcall(sys.reply, who, stop and { ok = false, error = "stopped before it began" }
                             or { ok = false, error = NAME .. " understands only stop" })

      if stop then
        rec:stop()
        said("stopped before it began")
        return
      end
    end
  end
end

local ok
ok, why = wmproto.watch(screen)

if not ok then
  rec:stop()
  said(why)
  return
end

local clock = use("/Kosmos/Libraries/clock.lua")
local t = clock.now()
local stamp = t and clock.stamp(t) or tostring(sys.ticks())
local folder = "/Home/Captures"
local path = folder .. "/screen-" .. stamp .. ".mp4"
local started = sys.ticks()
local next_at = started
local stopping, asker, reason = false, nil, nil
local behind = 0

said(("recording %dx%d of a %dx%d screen, %d a second, into %s")
     :format(w, h, screen.w, screen.h, want.fps, path))

while not stopping do
  -- A stop asked for, from the prompt or the key; answered once the film
  -- is on the disk.
  local req, who = wait_until(next_at)

  if type(req) == "table" and req.type == "stop" then
    stopping, asker, reason = true, who, "asked to stop"
  elseif type(req) == "table" and who then
    pcall(sys.reply, who, { ok = false, error = NAME .. " understands only stop" })
  end

  local now = sys.ticks()

  if not stopping and now >= next_at then
    -- What changed since the frame before; nil when the copy was let go,
    -- and then watched again - which converts the whole screen.
    local list = wmproto.watched(screen)

    if not list then
      wmproto.watch(screen)
      list = nil
    end

    local frames, fwhy = rec.r:screen(screen.at, pitch, screen.w, screen.h, list)

    if not frames then
      stopping, reason = true, fwhy
    end

    -- On time, or the next frame from now: a frame missed is not made up.
    next_at = next_at + FRAME

    if next_at <= now then
      behind = behind + 1
      next_at = now + FRAME
    end
  end

  if want.seconds and now - started >= want.seconds * COUNTER_HZ then
    stopping, reason = true, ("%d seconds"):format(want.seconds)
  end
end

wmproto.unwatch(screen)

local seconds = (sys.ticks() - started) / COUNTER_HZ
local _, frames = rec:progress()

files.make_folder(folder)

local bytes
bytes, why = rec:stop(path)

if bytes then
  said(("%s, %d frames in %.1f s, %d bytes, %d frames late (%s)")
       :format(path, frames, seconds, bytes, behind, reason))
  use("/Kosmos/Libraries/notify.lua").post{
    title = "Screen recording saved",
    body = ("%s is in Captures. Press to open it."):format(path:match("([^/]+)$") or path),
    open = path }
else
  -- Why the recording ended too: "no frame was recorded" alone hid the
  -- encoder refusing the M700's first frame (7 December 2026).
  said("couldn't save the film: " .. tostring(why) .. " (" .. tostring(reason) .. ")")
end

if asker then
  pcall(sys.reply, asker, bytes and { ok = true, path = path, frames = frames, bytes = bytes }
                          or { ok = false, error = tostring(why) })
end
