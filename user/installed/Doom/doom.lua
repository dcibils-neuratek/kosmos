-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Doom.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon doom
-- kosmos: name Doom
-- kosmos: section Games
-- kosmos: kind game
-- kosmos: about id Software's Doom, the shareware episode, at the screen's size
-- kosmos: opens wad
-- kosmos: image doom.elf
-- kosmos: folders none
--
--   wm doom                        the doom1.wad beside this file
--   wm doom:/Temporary/other.wad   somewhere else
--
-- **An installed application** (`docs/elf.md` step 5): this file, the image
-- `doom.elf` its header names - id's engine and `doom_kosmos.c`, linked with
-- the runtime into an image of their own - and the WAD it plays, in one
-- folder, `/Home/Apps/Doom`. Deleting the folder is removing Doom. The
-- system's image carries none of it; `runtime/upstream/doom/README.md` says
-- what Doom makes of an image's licence, which is now only its own.
--
-- **This file is the loop, and that is the whole division.** id's code does
-- the game; `doom_kosmos.c` gives it six functions; and what is left - which
-- window, which WAD, when a frame happens, when to stop - is policy, so it
-- is here in Lua where policy goes. A port that owned its own loop would be
-- a window you could not close.
--
-- The WAD does not pass through Lua. `USER_HEAP_PAGES` is 512, so the Lua
-- heap is two megabytes and the smallest IWAD is four: it *cannot* be a
-- string here. It goes into a region instead, which `fs.read_into` fills
-- straight from the disk server, and Doom reads it where it lies. The limit
-- was pointing at the better design.

local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local files = use("/Kosmos/Libraries/files.lua")

-- The engine this program's own image carries, reached by its file; not a
-- global, for the reason `snes.lua` gives, and not a kit, since it is Doom's.
local have, doom = pcall(use, "doom.elf")

if not have or type(doom) ~= "table" then
  print("doom: " .. tostring(doom))
  return
end

--
-- **The WAD beside this file** - "WAD files are inherent parts of the game"
-- (Diego, 27 September) - unless another is named.
--
local here = tostring(sys.program or ""):match("^(.*)/[^/]+$") or "/Home/Apps/Doom"
local path = files.words(args)[1] or (here .. "/doom1.wad")

--
-- **A missing WAD, said in a window** as well as printed
-- (`docs/uireview.md`, item 8): started from the dock, a print reaches
-- nobody. Without a desktop there is no window, and the print is all.
--
local function tell(sentence) ui.notice("Doom", sentence) end

local attrs, why = fs.getattr(path)

if not attrs then
  print("doom: no " .. path .. ": " .. tostring(why))
  print("      put one beside doom.lua: " .. here .. "/doom1.wad")
  tell(files.words(args)[1] and ("Doom can't find " .. path .. ".")
       or ("Doom needs doom1.wad in " .. here .. "."))
  return
end

local size = attrs.size or 0

if size < 12 then
  print("doom: " .. path .. " is " .. size .. " bytes, which is not a WAD")
  tell(path .. " is not a Doom WAD.")
  return
end

--
-- The WAD, in a region of its own, a window at a time through a scratch
-- region - `regions.read_whole`, which Quake's pak and the Super
-- Nintendo's ROM come in by too.
--
-- `fs.read_into(path, region, offset, bytes)` takes a *file* offset and
-- always writes at the start of the region: there is no region offset in
-- the protocol. A loop that ignored that - which is what this was first -
-- writes every window over the last one, and what ends up at the front of
-- the WAD is its final megabyte. The check below caught it saying "02_8"
-- where "IWAD" belongs.
--
-- So each window lands in a scratch region and is copied from there into
-- the big one at the right offset - by `sys.region_copy`, region to region,
-- so not a byte of it becomes a Lua string. That is one extra copy per
-- window and it is the honest cost of the protocol as it stands. The
-- alternative is an `into_offset` in the read request, which is a change
-- to the filesystem protocol and to every server that implements it -
-- worth doing, and not worth doing in the middle of getting Doom to boot.
--
-- This file had the loop, and Quake's and the Super Nintendo's each had a
-- copy of it - two of them still making a Lua string of every window,
-- after this one had stopped. One copy now, in `regions.lua`.
--
local wad
wad, why = regions.read_whole(path)

if not wad then
  print("doom: " .. tostring(why))
  return
end

local at = wad.at

--
-- Is it actually a WAD?
--
-- Checked here rather than left to Doom, because Doom's answer - "Wad file
-- doom1.wad doesn't have IWAD or PWAD id" - is about the *file*, and the
-- thing that goes wrong on this system is the *transfer*. Reading the first
-- four bytes back out of the region says which: if they are IWAD then the
-- bytes arrived and anything after this is Doom's business.
--
do
  local magic = sys.region_read(wad.cap, 0, 4)

  if magic ~= "IWAD" and magic ~= "PWAD" then
    print(("doom: %s starts %q, not IWAD - the read did not land")
          :format(path, tostring(magic)))
    return
  end
end

local W, H = doom.width, doom.height

--
-- `direct` because a frame is 640x400 pixels thirty-five times a second.
--
-- Sending that as drawing commands is not a thing to consider: it is a
-- megabyte a frame through a 2048-byte message. A direct window is a
-- surface this process writes into and the compositor blits, which is the
-- bargain `gfx.md` 19.4 describes and exactly what a game wants.
--
local win, err = ui.window{ title = "Doom", w = W, h = H, x = 60, y = 60,
                            direct = true }

if not win then
  print("doom: " .. tostring(err))
  return
end

if not win:surface() then
  print("doom: this window did not get a shared surface")
  return
end

print(("doom: %s, %d KB"):format(path, size // 1024))

--
-- Anything Doom printed, onto this program's console.
--
-- `printf` in a process that does not own the console is refused by the
-- kernel and lands in a ring instead - see `stdio.c`. This is the only
-- thing that empties it, so it is called around the parts that talk and
-- once a frame after.
--
local function drained()
  local said = doom.log()

  while said do
    print(said)
    said = doom.log()
  end
end

--
-- **Its sound** (11 October 2026): a stream from the audio server, whose
-- ring Doom's own mixer writes into from C once a tic (`doom_kosmos.c`), as
-- the Super Nintendo's does - eight periods, the six it keeps ahead and two
-- of slack. Before Doom starts, since starting is where it asks for its
-- sound module. A machine with no sound device plays Doom silent, which is
-- what it did before.
--
local audio = use("/Kosmos/Libraries/audio.lua")
local sound

do
  local fmt = audio.format()

  if fmt.period == 0 then
    print("doom: no sound device, so silent")
  else
    local stream, oops = audio.open("Doom", 8)

    if stream then
      doom.sound(stream.ring, stream.rate)
      sound = stream
      print(("doom: sound, %d Hz, in a ring of %d periods"):format(stream.rate, stream.ring_periods))
    else
      print("doom: no sound (" .. tostring(oops) .. ")")
    end
  end
end

local ok, started
ok, started, why = pcall(doom.start, at, size)

-- Before the verdict, because whatever Doom said about it is in the ring
-- and is the part worth reading.
drained()

if not ok then
  print("doom: " .. tostring(started))
  return
end

if not started then
  print("doom: " .. tostring(why or "did not start"))
  return
end

--
-- Keys, as transitions.
--
-- The window manager sends two streams. `key` is characters - what a key
-- *meant*, shifted and mapped, with an arrow spread over three bytes - and
-- is what a terminal wants. `rawkey` is what the key *did*: a keycode and
-- whether it went down.
--
-- A game wants the second, and not as a preference. Holding a direction is
-- a question about the key itself, and no stream of characters can express
-- it: a character is a press with no release behind it, so walking forward
-- came out as a step per key-repeat. Reading transitions, Doom is told the
-- key went down and hears nothing more until it comes up, which is exactly
-- what it wants.
--
-- It also disposes of the escape-sequence problem rather than solving it.
-- The left arrow is keycode 105 whatever else is going on; it is only as a
-- *character* that it needs three bytes and a decoder.
--
-- The codes are Linux's `input-event-codes.h`, which is what virtio-input
-- speaks and what the HAL passes up undecoded. The Doom side is
-- `doomkeys.h`. This table is the whole of the translation.
--
local KEYS = {
  [103] = 0xad,       -- up      -> KEY_UPARROW
  [108] = 0xaf,       -- down    -> KEY_DOWNARROW
  [105] = 0xac,       -- left    -> KEY_LEFTARROW
  [106] = 0xae,       -- right   -> KEY_RIGHTARROW

  [1]   = 27,         -- escape  -> KEY_ESCAPE, the menu
  [28]  = 13,         -- enter   -> KEY_ENTER
  [15]  = 9,          -- tab     -> KEY_TAB, the automap
  [14]  = 127,        -- backspace

  [29]  = 0xa3,       -- left ctrl  -> KEY_FIRE
  [97]  = 0xa3,       -- right ctrl
  [57]  = 0xa2,       -- space      -> KEY_USE
  [42]  = 0xb6,       -- left shift -> KEY_RSHIFT, which is run
  [54]  = 0xb6,       -- right shift
  [56]  = 0xb8,       -- left alt   -> KEY_LALT, which is strafe

  -- The number row picks a weapon; y and n answer the prompts.
  [2] = 49, [3] = 50, [4] = 51, [5] = 52,
  [6] = 53, [7] = 54, [8] = 55,

  [21] = 121,         -- y
  [49] = 110,         -- n

  -- **A game controller**, the USB driver's keys (`pad_decode.h`): evdev's
  -- gamepad codes, a button named by where it sits. The D-pad and the left
  -- stick are the arrows; L and R strafe, as Doom's own `,` and `.` do.
  [0x220] = 0xad, [0x221] = 0xaf, [0x222] = 0xac, [0x223] = 0xae,
  [0x130] = 0xa3,     -- the bottom button -> fire
  [0x139] = 0xa3,     -- the right trigger -> fire
  [0x131] = 0xa2,     -- the right one     -> use, doors and switches
  [0x134] = 0xb6,     -- the left one      -> run
  [0x133] = 13,       -- the top one       -> enter, for the menus
  [0x136] = 44,       -- L                 -> strafe left
  [0x137] = 46,       -- R                 -> strafe right
  [0x13b] = 27,       -- Start             -> the menu
  [0x13a] = 9,        -- Select            -> the automap
}

--
-- The one key here that is not Doom's: Control-C closes the window.
--
-- By keycode, so it does not depend on the character path at all - left
-- control is 29 and `c` is 46.
--
local CTRL = { [29] = true, [97] = true }

local ctrl_down = false

--
-- The loop, which is cube3d's and plasma's shape rather than `win:run()`.
--
-- A direct window is not driven by widgets: there is nothing for a view to
-- paint, because the pixels arrive in the shared surface. So this is the
-- same three steps every direct application here does - render, commit the
-- damage, poll for events - and the only thing Doom adds is that the render
-- step is somebody else's forty thousand lines.
--
--
-- **Frames a second, said every ten seconds** - the Super Nintendo's
-- report, and the number `DG_SleepMs` is held to (`tools/run_doom.py`): a
-- game that stopped spinning while it waits has to keep its thirty-five.
--
local counter_hz = fs.read("/Devices/cpu").counter_hz
local report_at, frames = sys.ticks(), 0

while win.running do
  --
  -- Asked for on every pass, not captured once.
  --
  -- A direct window is double-buffered, and `commit` flips which of the two
  -- is live - so a surface fetched before the loop is the right one for
  -- exactly one frame and the wrong one for ever after. What that looks
  -- like is a game that runs at sixty frames a second onto a window that
  -- stays black, which is what this did. cube3d asks inside its loop for
  -- the same reason.
  --
  local fine, oops = pcall(doom.frame, win:surface())

  if not fine then
    print("doom: " .. tostring(oops))
    break
  end

  drained()

  if not win:commit{ x = 0, y = 0, w = W, h = H } then
    break
  end

  frames = frames + 1

  do
    local now = sys.ticks()

    if now - report_at >= 10 * counter_hz then
      print(("doom: %.1f frames a second"):format(
          frames * counter_hz / (now - report_at)))
      report_at, frames = now, 0
    end
  end

  --
  -- `wait_ticks = 0`: do not block.
  --
  -- cube3d asks for a tick of waiting so an idle desktop is idle, and that
  -- is right for a spinning cube, which has nowhere to be. Doom paces
  -- itself - `DG_SleepMs` holds it to thirty-five tics a second and sleeps
  -- while it waits - so waiting here as well would halve the frame rate
  -- for nothing.
  --
  local reply = wmproto.poll(win.handle, 0)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if ev.type == "close" then
      win:close()
    elseif ev.type == "rawkey" then
      if CTRL[ev.code] then ctrl_down = ev.down end

      -- Control-C, and this is now a *difference* from the rest of the
      -- system rather than a likeness. Elsewhere Control-C is copy, taken
      -- by the window manager from the character stream before any window
      -- sees it. This reads `rawkey`, which is a separate path carrying
      -- undecoded keycodes, so the combination still arrives here - and
      -- copy means nothing in a full-screen game anyway. `Super + Q` is
      -- the consistent way to close this, and works too.
      if ctrl_down and ev.code == 46 and ev.down then
        win:close()
      else
        local k = KEYS[ev.code]

        -- Down and up, each as it happens. This is the whole fix for
        -- holding a direction: Doom is told the key went down and hears
        -- nothing more until it comes up.
        if k then doom.key(k, ev.down) end
      end
    end
  end
end

win:close()

if sound then sound:close() end
