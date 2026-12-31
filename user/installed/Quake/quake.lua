-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Quake.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon quake
-- kosmos: name Quake
-- kosmos: section Games
-- kosmos: kind game
-- kosmos: about id Software's Quake, the shareware episode
-- kosmos: image quake.elf
-- kosmos: folders none
--
--   wm quake                       the id1/pak0.pak beside this file
--   wm quake:/Temporary/pak0.pak   somewhere else
--
-- **An installed application** (`docs/elf.md` step 5), as Doom is: this
-- file, `quake.elf` - Chocolate Quake and `quake_kosmos.c`, linked with the
-- runtime into an image of their own - and `id1/pak0.pak`, in one folder,
-- `/Home/Apps/Quake`. No system image carries it.
--
-- **This file is the loop, the way `doom.lua` is Doom's.** Chocolate Quake
-- does the game; `quake_kosmos.c` is the platform under it; and what is left
-- - which window, which pak, when a frame happens, when to stop - is policy,
-- so it is here in Lua where policy goes.
--
-- The pak does not pass through Lua. The shareware `pak0.pak` is eighteen
-- megabytes and the Lua heap starts at two, so it goes into a region the way
-- Doom's WAD does, and the libc is told that region is `pak0.pak`.

local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local files = use("/Kosmos/Libraries/files.lua")
local regions = use("/Kosmos/Libraries/regions.lua")

-- The engine this program's own image carries, reached by its file.
local have, quake = pcall(use, "quake.elf")

if not have or type(quake) ~= "table" then
  print("quake: " .. tostring(quake))
  return
end

-- **The pak beside this file**, in `id1/` as Quake keeps it, unless another
-- is named: part of the game, as Doom's WAD is.
local here = tostring(sys.program or ""):match("^(.*)/[^/]+$") or "/Home/Apps/Quake"
local path = files.words(args)[1] or (here .. "/id1/pak0.pak")

--
-- **A missing pak, said in a window** as well as printed
-- (`docs/uireview.md`, item 8): started from the dock, a print reaches
-- nobody. Without a desktop there is no window, and the print is all.
--
local function tell(sentence) ui.notice("Quake", sentence) end

local attrs, why = fs.getattr(path)

if not attrs then
  print("quake: no " .. path .. ": " .. tostring(why))
  print("       put one beside quake.lua: " .. here .. "/id1/pak0.pak")
  tell(files.words(args)[1] and ("Quake can't find " .. path .. ".")
       or ("Quake needs pak0.pak in " .. here .. "/id1."))
  return
end

local size = attrs.size or 0

if size < 12 then
  print("quake: " .. path .. " is " .. size .. " bytes, which is not a pak")
  tell(path .. " is not a Quake pak.")
  return
end

--
-- The pak, in a region of its own, a window at a time through a scratch
-- region - `regions.read_whole`, for the reason `doom.lua` gives:
-- `fs.read_into` has no offset into the region it fills. Region to region,
-- where this copy of the loop made a Lua string of every window.
--
local pak, oops = regions.read_whole(path)

if not pak then
  print("quake: " .. tostring(oops))
  return
end

local at = pak.at

-- A pak starts with "PACK". Checked here, because what goes wrong on this
-- system is the transfer, and Quake's own complaint would be about the file.
if sys.region_read(pak.cap, 0, 4) ~= "PACK" then
  print(("quake: %s does not start with PACK - the read did not land"):format(path))
  return
end

local W, H = quake.width, quake.height

local win, err = ui.window{ title = "Quake", w = W, h = H, x = 60, y = 60,
                            direct = true }

if not win then
  print("quake: " .. tostring(err))
  return
end

if not win:surface() then
  print("quake: this window did not get a shared surface")
  return
end

print(("quake: %s, %d KB"):format(path, size // 1024))

-- What Quake printed, onto this program's console. See `doom.lua`.
local function drained()
  local said = quake.log()

  while said do
    print(said)
    said = quake.log()
  end
end

--
-- **Its sound** (11 October 2026): a stream from the audio server, whose
-- ring Quake's own mixer fills from C as it asks where its sound card has
-- got to (`quake_kosmos.c`) - eight periods, the six it keeps ahead and two
-- of slack. Before Quake starts, since that is where it looks for a card.
--
local audio = use("/Kosmos/Libraries/audio.lua")
local sound

do
  local fmt = audio.format()

  if fmt.period == 0 then
    print("quake: no sound device, so silent")
  else
    local stream, oops = audio.open("Quake", 8)

    if stream then
      quake.sound(stream.ring, stream.rate)
      sound = stream
      print(("quake: sound, %d Hz, in a ring of %d periods"):format(stream.rate, stream.ring_periods))
    else
      print("quake: no sound (" .. tostring(oops) .. ")")
    end
  end
end

local ok, started, reason = pcall(quake.start, at, size)

drained()

if not ok or not started then
  print("quake: " .. tostring(ok and reason or started))
  win:close()
  return
end

--
-- Keys, as transitions, from the Linux codes virtio-input speaks to Quake's
-- own numbers in `keys.h`: a letter or a digit is its lower-case character,
-- the rest are Quake's `K_` constants.
--
local KEYS = {
  [1]   = 27,  [14]  = 127, [15]  = 9,   [28]  = 13,  [96]  = 13,  [57] = 32,
  [103] = 128, [108] = 129, [105] = 130, [106] = 131,             -- arrows
  [56]  = 132, [100] = 132,                                       -- alt
  [29]  = 133, [97]  = 133,                                       -- ctrl
  [42]  = 134, [54]  = 134,                                       -- shift
  [87]  = 145, [88]  = 146,                                       -- F11, F12
  [110] = 147, [111] = 148, [109] = 149, [104] = 150,             -- ins del pgdn pgup
  [102] = 151, [107] = 152, [119] = 255,                          -- home end pause

  -- **A game controller**, the USB driver's keys (`pad_decode.h`): evdev's
  -- gamepad codes, a button named by where it sits. The D-pad and the left
  -- stick are the arrows; the rest are the keys Quake binds by default -
  -- Control fires, Space jumps, Shift runs, `,` and `.` step aside.
  [0x220] = 128, [0x221] = 129, [0x222] = 130, [0x223] = 131,     -- arrows
  [0x130] = 133, [0x139] = 133,                     -- bottom, right trigger: fire
  [0x131] = 32,                                     -- the right one: jump
  [0x134] = 134,                                    -- the left one: run
  [0x133] = 13,                                     -- the top one: enter
  [0x136] = 44,  [0x137] = 46,                      -- L and R: step aside
  [0x13b] = 27,  [0x13a] = 9,                       -- Start: menu; Select: scores
}

local function row(first, chars)
  for i = 1, #chars do
    KEYS[first + i - 1] = chars:byte(i)
  end
end

row(2, "1234567890-=")
row(16, "qwertyuiop[]")
row(30, "asdfghjkl;'`")
row(43, "\\zxcvbnm,./")

for i = 0, 9 do
  KEYS[59 + i] = 135 + i                                          -- F1 to F10
end

local K_MOUSE1 = 200

-- Control-C closes the window - not the way the rest of the system uses
-- that key, which is copy, but because this reads `rawkey` keycodes on a
-- path the window manager does not take characters from. `Super + Q` is
-- the consistent way and works as well. Closing here is done by
-- keycode, so it does not depend on the character path.
local CTRL = { [29] = true, [97] = true }
local ctrl_down = false

-- **Looking about with the mouse, as Quake is played** (`docs/quake3e.md`
-- Q1): the first click in the window asks the window manager for the
-- pointer, and while Quake has it every movement turns the view, with no
-- edge to stop at and no button held. Super gives it back, and so does
-- the window losing the focus; the next click asks again. Until it is
-- given - or where it is refused - looking about is a drag, as it was.
local mouse_x, mouse_y
local captured = false

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local last = sys.ticks()

while win.running do
  local now = sys.ticks()
  local dt = (now - last) / counter_hz

  last = now

  -- Asked for on every pass: `commit` flips which buffer is live.
  local fine, running, drawn = pcall(quake.frame, win:surface(), dt)

  drained()

  if not fine then
    print("quake: " .. tostring(running))
    break
  end

  if not running then
    if drawn then print("quake: " .. drawn) end
    break
  end

  if drawn and not win:commit{ x = 0, y = 0, w = W, h = H } then
    break
  end

  -- One scheduler tick of waiting: Quake holds itself to its own frame rate
  -- and a frame that draws nothing new should not spin the processor.
  local reply = wmproto.poll(win.handle, 1)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if ev.type == "close" then
      win:close()
    elseif ev.type == "rawkey" then
      if CTRL[ev.code] then ctrl_down = ev.down end

      if ctrl_down and ev.code == 46 and ev.down then
        win:close()
      else
        local k = KEYS[ev.code]

        if k then quake.key(k, ev.down) end
      end
    elseif ev.type == "capture" then
      captured = ev.on == true
      mouse_x, mouse_y = nil, nil
      print("quake: the pointer " .. (captured and "is Quake's" or "given back"))
    elseif ev.type == "motion" then
      if captured then quake.mouse(ev.dx, ev.dy) end
    elseif ev.type == "mouse" and not ev.menu then
      if ev.action == "press" and not captured then
        -- This click takes the pointer, and fires nothing.
        wmproto.capture(win.handle, true)
        mouse_x, mouse_y = ev.x, ev.y
      elseif ev.action == "press" then
        quake.key(K_MOUSE1, true)
      elseif ev.action == "release" then
        quake.key(K_MOUSE1, false)
        mouse_x, mouse_y = nil, nil
      elseif ev.action == "move" and mouse_x then
        quake.mouse(ev.x - mouse_x, ev.y - mouse_y)
        mouse_x, mouse_y = ev.x, ev.y
      end
    end
  end
end

win:close()

if sound then sound:close() end
