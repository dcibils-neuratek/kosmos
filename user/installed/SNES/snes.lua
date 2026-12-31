-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Super Nintendo.
-- kosmos: application
-- kosmos: copies keys
-- kosmos: icon snes
-- kosmos: name Super Nintendo
-- kosmos: section Games
-- kosmos: kind emulator
-- kosmos: about Plays Super Nintendo games from /Home/roms/snes
-- kosmos: opens sfc smc
-- kosmos: image snes.elf
-- kosmos: folders neighbours, roms/snes
--
--   wm snes                        the first ROM in /Home/roms/snes
--   wm snes:Top Gear 2.sfc         that one, from the same directory
--   wm snes:/Temporary/other.smc   anywhere else
--   wm snes:--scale 2              the first ROM, in a window twice the size
--   wm snes:--scale 2 Top Gear 2.sfc
--
-- A launcher carries the same words, so the bigger window is a launcher of
-- its own: `launcher /Home/Desktop/Mario snes --scale 2 Super Mario World.sfc`.
--
-- **An installed application**, in `/Home/Apps/SNES` with its image. The
-- core is LakeSnes; `runtime/upstream/lakesnes/README.kosmos.md` is the
-- account.
--
-- **This file is the loop, the way `doom.lua` is Doom's.** The core does
-- the console; `snes_kosmos.c` hands it a ROM, a surface, a ring and a pad;
-- and what is left - which ROM, which window, when a frame happens, when to
-- stop - is policy, so it is here.
--
-- ROMs live on the drive, in /Home/roms/snes: they are a person's games,
-- as photographs are theirs, where Doom's WAD is part of Doom. None is in
-- the repository, and none will be:
--
--   make image FILES="game.sfc:/Home/roms/snes/game.sfc"

local ui = use("/Kosmos/Libraries/ui.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local audio = use("/Kosmos/Libraries/audio.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local files = use("/Kosmos/Libraries/files.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local theme = ui.theme

--
-- The core is in this program's own image, `snes.elf` beside it in
-- `/Home/Apps/SNES` (`docs/elf.md` step 5), reached by the file. It was a
-- global once, and a global named `snes` hid this program from the prompt:
-- the shell gives a word that already names something to Lua.
--
local have, snes = pcall(use, "snes.elf")

if not have or type(snes) ~= "table" then
  print("snes: " .. tostring(snes))
  return
end

local ROMS = "/Home/roms/snes"

--
-- **A missing ROM, said in a window** as well as printed
-- (`docs/uireview.md`, item 8): started from the dock, a print reaches
-- nobody. Without a desktop there is no window, and the print is all.
--
local function tell(sentence) ui.notice("Super Nintendo", sentence) end

local function is_rom(name)
  local ext = name:lower():match("%.(%w+)$")

  return ext == "sfc" or ext == "smc"
end

--
-- Which ROM.
--
-- One word, quoted when it has a space, because ROMs are named the way
-- No-Intro names them - `"Super Mario World (USA).sfc"`. This took the whole
-- rest of the line instead, which was the one application here that could
-- open a name with a space in it, by a rule of its own; it reads its words
-- with `files.words` now, as every program does, and Tracker and the
-- Deskbar quote what they hand it (`testing.md` 18.414).
--
local said = files.words(args)
local wanted = said[1] or ""
local path

--
-- **`--scale 2`, before the ROM, for a window twice the size.**
--
-- The one option, and written first, as it was when the ROM was the whole
-- rest of the line: the option is something no file is called, and it comes
-- off the front. Anything else starting `--` is refused rather than looked
-- for as a file.
--
-- Twice and no more: 1024 by 960 fits under the bar on a 1080-line screen,
-- and three times would fit on no screen this system has run on. Each of the
-- console's pixels becomes a block, in C (`snes_blit.c`). The window manager
-- then composes four times the pixels; what that costs in frames is a
-- measurement, not a guess, and has not been made yet.
--
local scale = 1

do
  local given = (wanted == "--scale") and (said[2] or "") or nil

  if given then
    local number = tonumber(given)

    scale = number and math.tointeger(number)

    if scale ~= 1 and scale ~= 2 then
      print(("snes: --scale is 1 or 2, and %s is neither"):format(given))
      return
    end

    wanted = said[3] or ""
  elseif wanted:sub(1, 2) == "--" then
    print("snes: the one option is --scale 1 or --scale 2, before the ROM")
    return
  end
end

if wanted == "" then
  local names, why = fs.list(ROMS)

  if not names then
    print("snes: no " .. ROMS .. ": " .. tostring(why))
    print("      put ROMs there: make image FILES=\"game.sfc:" .. ROMS .. "/game.sfc\"")
    tell("The Super Nintendo needs a ROM in " .. ROMS .. ".")
    return
  end

  local roms = {}

  for _, name in ipairs(names) do
    if is_rom(name) then roms[#roms + 1] = name end
  end

  table.sort(roms)

  if #roms == 0 then
    print("snes: " .. ROMS .. " holds no .sfc or .smc")
    tell("The Super Nintendo needs a ROM in " .. ROMS .. ".")
    return
  end

  path = ROMS .. "/" .. roms[1]

  if #roms > 1 then
    print(("snes: %d ROMs in %s; wm snes:<name> opens another"):format(#roms, ROMS))
  end
elseif wanted:sub(1, 1) == "/" then
  path = wanted
else
  path = ROMS .. "/" .. wanted
end

local attrs, why = fs.getattr(path)

if not attrs then
  print("snes: no " .. path .. ": " .. tostring(why))
  tell("The Super Nintendo can't find " .. path .. ".")
  return
end

--
-- A file into a region, a window at a time through a scratch region - for
-- the reason `doom.lua` gives: `fs.read_into` has no offset into the region
-- it fills. The ROM comes in this way, by `regions.read_whole`, and the
-- saves below by `regions.fill`, the same loop into a region already made.
-- This file had its own copy of it, which made a Lua string of every window.
--
local size = attrs.size or 0
local rom, oops = regions.read_whole(path)

if not rom then
  print("snes: " .. tostring(oops))
  return
end

local at = rom.at

-- What the core printed, onto this program's console. See `doom.lua`.
local function drained()
  local said = snes.log()

  while said do
    print(said)
    said = snes.log()
  end
end

--
-- `fps` is the console's rate as the core keeps it - 60, or 50 for a PAL
-- cartridge - and it comes from the core rather than from here, because the
-- core's sound is pitched to it and a second copy of the number would be a
-- second thing to get wrong.
--
local ok, started, fps = pcall(snes.start, at, size)

drained()

if not ok or not started then
  print("snes: " .. tostring(ok and fps or started))
  return
end

--
-- **The header above the picture** (`docs/snes.html`, `hig.md` 3): `TOP`
-- rows of the window are the game's name, Pause and the three dots, and the
-- picture is under them - the console's pixels start `TOP` rows down.
--
local TOP = ui.layout.head
local W, H = snes.width * scale, snes.height * scale + TOP
local title = path:match("([^/]+)$"):gsub("%.%w+$", "")

--
-- **Kept when it closes, and continued when it opens** - Diego's "Yes" on 19
-- September to continuing a game after quitting (`roadmap.md` 4g).
--
-- Beside the ROM, where most emulators keep them. `Name.srm` is the
-- cartridge's own save, its battery-backed RAM, which is where a game writes
-- its save slots; `Name.state` is the whole machine at the moment it was
-- closed. The state is what continues a game where it was. The cartridge's
-- save is read first, so a state that will not load - from another version
-- of the core, or of the cartridge - still leaves the game's own saves.
--
-- Written when the console stops rather than on a timer: Quit, the close
-- box, `Super + Q`, and before Open ROM or View starts another Super
-- Nintendo - which is what lets Double Size keep your place, because the
-- new one reads what this one has just written. A console killed from
-- Processes is not kept; it never got the chance.
--
-- Through one region, as big as a state, held for the whole run: a mapped
-- region keeps its pages until the process ends (`regions.free` says why),
-- so one is made and used for every read and write.
--
local base = path:gsub("%.%w+$", "")

-- Where to write a file kept with this game, and where to read it: beside the
-- ROM, or in this program's own folder when it may not write there.
local function kept_with(ending)
  local beside = base .. ending

  if not fs.confined or not beside:lower():match("^/home/")
     or fs.reaches(fs.confined, beside) == "w" then
    return beside, beside
  end

  local own = "/Home/Library/snes/" .. beside:match("([^/]+)$")

  return own, fs.getattr(own) and own or beside
end

local SRM, OLD_SRM = kept_with(".srm")
local STATE, OLD_STATE = kept_with(".state")
local state_bytes = snes.size("state")
local keep = regions.make(state_bytes)
local keep_at = keep and keep.at
local kept_at                           -- the frame last kept, or read

-- "loaded" and its size, "refused" and why, or nil when there is none.
local function read_kept(file, kind)
  local attrs = fs.getattr(file)

  if not attrs or (attrs.size or 0) == 0 then return nil end

  if attrs.size > state_bytes then
    return "refused", "larger than anything this cartridge keeps"
  end

  local ok, oops = regions.fill(file, keep, attrs.size)

  if not ok then return "refused", oops end

  if not snes.load(kind, keep_at, attrs.size) then
    return "refused", "the emulator refused it: it is from another "
                      .. "cartridge, or another version of the emulator"
  end

  return "loaded", attrs.size
end

if not keep_at then
  print("snes: no memory to save this game, so it won't keep your progress")
else
  local had, why = read_kept(OLD_SRM, "battery")

  if had == "refused" then
    print("snes: couldn't read the cartridge's save in " .. OLD_SRM .. ": " .. why)
  end

  local got, detail = read_kept(OLD_STATE, "state")

  if got == "loaded" then
    kept_at = snes.frames()
    print(("snes: continuing %s from frame %d, a state of %d KB")
          :format(title, kept_at, detail // 1024))
  else
    if got == "refused" then
      print("snes: couldn't continue from " .. OLD_STATE .. ": " .. detail)
    end

    print(("snes: starting %s fresh%s"):format(title, had == "loaded"
          and ", with the cartridge's own save" or ""))
  end
end

-- The game into its two files. Nothing when no frame has run since the
-- last time, which is every second call on the way out of a relaunch.
local function keep_game()
  if not keep_at or snes.frames() == kept_at then return end

  local frame = snes.frames()
  local cart = ""

  if snes.size("battery") > 0 then
    local n, why = snes.save("battery", keep_at, state_bytes)
    local ok, oops = n and fs.write_from(SRM, keep.cap, n)

    cart = ok and (", and the cartridge's own save of %d KB"):format(n // 1024)
           or ("; couldn't write the cartridge's save: "
               .. tostring(oops or why))
  end

  local n, why = snes.save("state", keep_at, state_bytes)
  local ok, oops = n and fs.write_from(STATE, keep.cap, n)

  if ok then
    kept_at = frame
    print(("snes: kept %s at frame %d, a state of %d KB%s")
          :format(title, frame, n // 1024, cart))
  else
    print(("snes: couldn't save %s: %s%s"):format(title,
          tostring(oops or why), cart))
  end
end

--
-- **The commands**, Diego's on 18 September: "we should add a menu to that
-- app as well to open roms and exit the app". They were a menu bar the
-- window manager drew above the picture; since 4 December they are behind
-- the three dots in the window's header, as in every window (`hig.md` 4,
-- decision 2), and the kit opens the menu (`window:open_app_menu`).
--
-- **Open ROM... starts another Super Nintendo** on the chosen file, at the
-- same scale, and closes this one, rather than putting a second ROM into a
-- console that is running the first: the core is started once per process,
-- and a fresh one is the reset a cartridge swap is anyway. The game pauses
-- while the Open window is up, because it is a window this loop waits on.
--
-- **View changes the size the same way**, Diego's choice on 19 September:
-- "Do the 2x option in snes emulator app menu and it will restart the app".
-- A window that draws its own pixels cannot be resized - its buffers are
-- this process's region, sized when it opened - so the other size is a
-- fresh Super Nintendo on the same ROM, and the game starts again. One item,
-- naming the size it goes to.
--
-- **Game pauses and resumes** - "so I can pause a game and restart it later
-- on" - as does P. A paused console runs no frames, so its sound stops with
-- them, and "Paused" is drawn over the last picture. **Reset** is the
-- console's button: the game starts again from its title, with its own
-- saves where they were - which is how to start again, now that closing
-- keeps your place.
--
local win
local paused = false
local ran = 0                           -- frames run, for the log and the test

local function relaunch(at_scale, rom)
  local words = (at_scale > 1 and ("--scale " .. at_scale .. " ") or "")
                .. files.quote(rom)

  -- Kept before the other one starts, because it reads what this writes.
  keep_game()

  local reply, why = fs.send("/Running/wm", { type = "launch",
                                          program = "snes", args = words })

  if reply and reply.ok then
    win:close()
    return true
  end

  print("snes: could not start " .. rom .. ": "
        .. tostring(reply and reply.error or why))
  return false
end

local function open_rom()
  local chooser = panel.open{
    start = ROMS, title = "Open ROM",
    endings = { "sfc", "smc" },
    on_choose = function(chosen) relaunch(scale, chosen) end,
  }

  if chooser then chooser:run() end
end

local other = (scale == 1) and 2 or 1
local size_item = {
  text = ((other == 2) and "Double Size (%d x %d)" or "Normal Size (%d x %d)")
         :format(snes.width * other, snes.height * other),
  on_choose = function()
    print(("snes: restarting at %dx, %d by %d"):format(other,
          snes.width * other, snes.height * other))
    relaunch(other, path)
  end,
}

--
-- "Paused", over the picture that was showing.
--
-- The buffer this draws into is the one *not* on the screen, which holds the
-- frame before last - so the frame on the screen is copied into it first,
-- and the box goes over that. Committed whole, because the copy changed
-- every pixel of the buffer even where it changed nothing a person can see.
--
--
-- **The header**: the game's name, "Paused" beside it while it is, then
-- Pause or Resume and the three dots before the window's lights. Drawn into
-- the buffer about to be shown; the buffers take turns, so a change is
-- drawn into each of the next two (`header_owed`).
--
local pause_button = { icon = "pause" }
local dots = { icon = "more" }
local header_owed = 2
local lights_said = nil
local dots_said = false

local function draw_header(s)
  local L = ui.layout
  local right = W - L.head_edge

  if win.headed and win.lights then right = W - L.lights_in - win.lights.w - 12 end

  local cy = (L.head - 1 - 26) // 2

  dots.x, dots.y = right - 26, cy
  pause_button.x, pause_button.y = dots.x - 4 - 26, cy
  pause_button.icon = paused and "play" or "pause"

  pk.header(s, 0, 0, W, ui.fitted(title, math.max(20, pause_button.x - 30 - L.head_in), "title"),
            paused and "Paused" or nil, pause_button.x - 8)
  pk.iconbutton(s, pause_button)

  if win.menus and #win.menus > 0 then
    s:fill_round(dots.x, dots.y, 26, 26, theme.line_soft, 6)
  end

  pk.iconbutton(s, dots)

  -- Where the dots are on the screen, once: for `run_snes.py`'s click.
  if not dots_said then
    dots_said = true
    print(("snes: the dots at %d,%d"):format((win.origin_x or 0) + dots.x + 13,
                                            (win.origin_y or 0) + dots.y + 13))
  end

  -- The three, at the header's right end: said only when where changes.
  local l = win.headed and win.lights or nil

  if l then
    local x = W - L.lights_in - l.w
    local y = (L.head - 1 - l.h) // 2

    if lights_said ~= x * 65536 + y then
      lights_said = x * 65536 + y
      fs.send("/Running/wm", { type = "lights", window = win.handle, x = x, y = y })
    end
  else
    lights_said = nil
  end
end

local function show_paused()
  local s = win:surface()
  local region = win.region

  if not s or not region then return end

  local shown = region[(region.draw_into == 1) and 2 or 1]

  if shown then s:blit(shown, 0, 0, W, H, 0, 0) end

  local label = "Paused"
  local bw, bh = gfx.measure(label) + 48, gfx.height("ui") + 20
  local bx, by = (W - bw) // 2, TOP + (H - TOP - bh) // 2

  s:fill(bx, by, bw, bh, 0xff000000)
  s:fill(bx + 1, by + 1, bw - 2, bh - 2, 0xff303030)
  s:text(bx + 24, by + 10, label, 0xffffffff)

  draw_header(s)
  win:commit{ x = 0, y = 0, w = W, h = H }
end

local pause_item = { text = "Pause" }
local due                               -- the clock's next frame, set below

local function set_paused(on)
  paused = on
  pause_item.text = on and "Resume" or "Pause"
  header_owed = 2

  if on then
    print(("snes: paused at frame %d"):format(ran))
    show_paused()
  else
    print(("snes: resumed at frame %d"):format(ran))
    due = sys.ticks()                   -- no frames owed for the pause
  end
end

pause_item.on_choose = function() set_paused(not paused) end

local reset_item = {
  text = "Reset",
  on_choose = function()
    print(("snes: reset at frame %d"):format(snes.frames()))
    snes.reset()
    if paused then set_paused(false) end
  end,
}

local err

win, err = ui.window{ title = title, w = W, h = H, x = 60, y = 60,
                      direct = true, header = true }

--
-- **The three dots** (`docs/snes.html`): Game, File and View, and
-- Shortcuts at the foot - made when they open, so Pause says Resume while
-- the game is paused.
--
local function dots_items()
  return {
    { heading = true, text = "Game" },
    { text = pause_item.text, line = paused and "play" or "pause", hint = "P",
      on_choose = pause_item.on_choose },
    { text = "Reset", line = "reload", on_choose = reset_item.on_choose },
    { heading = true, text = "File" },
    { text = "Open ROM\u{2026}", line = "open", on_choose = open_rom },
    { text = "Quit", on_choose = function() win:close() end },
    { heading = true, text = "View" },
    { text = size_item.text, on_choose = size_item.on_choose },
    { foot = "right", text = "Shortcuts", line = "keyboard",
      on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "shortcuts", wait = false })
      end },
  }
end

-- Published by name (`window:controls`), as the menu bar's items were:
-- `menu/more/Reset` pressed from outside as by a click.
local function publish()
  win:publish_controls(function()
    local out = { { kind = "button", label = pause_item.text,
                    press = function() pause_item.on_choose() end } }

    for _, it in ipairs(dots_items()) do
      if it.text and not it.heading and it.on_choose then
        out[#out + 1] = { kind = "menu", label = "more/" .. it.text,
                          press = function() it.on_choose(it) end }
      end
    end

    return out
  end)
end

if not win then
  print("snes: " .. tostring(err))
  return
end

win.takes_keys = true         -- every key is the game's

if not win:surface() then
  print("snes: this window did not get a shared surface")
  return
end

publish()

print(("snes: %s, %d KB, %g Hz, a %d by %d window"):format(path, size // 1024,
                                                        fps, W, H))

--
-- Sound, when the machine has a device - and then the device decides when a
-- frame runs.
--
-- **The device keeps time, so nothing else has to.** Each frame the core
-- makes one frame's worth of samples and the device takes them at its own
-- rate. Running a frame whenever less than one frame's worth is waiting holds
-- the console at exactly the rate its sound needs: no clock arithmetic, and no
-- second clock for the picture to drift against. Without a device, the
-- counter paces it as it always did.
--
-- The ring is sized from the numbers rather than left at the default: a frame
-- is run when under one frame of sound is waiting, so no more than two are
-- ever queued, and two slots of slack cover the period being filled.
--
local out
local per_frame = 0

do
  local fmt = audio.format()

  if fmt.period == 0 then
    print("snes: no sound device, so the clock paces it")
  else
    per_frame = fmt.rate / fps

    local depth = math.ceil(2 * per_frame / fmt.frames) + 2
    local stream, oops = audio.open(title, depth)

    if stream then
      snes.sound(stream.ring, stream.rate)
      out = stream
      print(("snes: sound, %d Hz, in a ring of %d periods")
            :format(stream.rate, stream.ring_periods))
    else
      print("snes: no sound (" .. tostring(oops) .. "), so the clock paces it")
    end
  end
end

--
-- The pad, from the Linux keycodes virtio-input speaks. The layout is
-- LakeSnes's own: arrows, Enter for Start, Shift for Select, and the face
-- buttons where they sit on a pad - Y and X above B and A - on A S Z X.
--
-- C is R, which is why Control-C does not close this window the way it
-- closes Doom's. `Super + Q` does, as it does every window.
--
local B = snes.buttons

local KEYS = {
  [103] = B.up,     [108] = B.down,   [105] = B.left,  [106] = B.right,
  [28]  = B.start,  [96]  = B.start,                     -- enter, keypad enter
  [42]  = B.select, [54]  = B.select,                    -- either shift
  [30]  = B.y,      [31]  = B.x,                         -- a s
  [44]  = B.b,      [45]  = B.a,                         -- z x
  [32]  = B.l,      [46]  = B.r,                         -- d c

  --
  -- **And a game controller** - the USB driver's keys (`pad_decode.h`),
  -- evdev's gamepad codes, which name a button by where it sits. An 8BitDo
  -- SN30 Pro has a Super Nintendo's buttons in a Super Nintendo's places,
  -- so the bottom one is B, the right A, the left Y and the top X - and on
  -- an Xbox pad the same four places are the same four buttons.
  --
  [0x130] = B.b,    [0x131] = B.a,                       -- south, east
  [0x134] = B.y,    [0x133] = B.x,                       -- west, north
  [0x136] = B.l,    [0x137] = B.r,                       -- the shoulders
  [0x13a] = B.select, [0x13b] = B.start,
  [0x220] = B.up,   [0x221] = B.down,                    -- the D-pad, and
  [0x222] = B.left, [0x223] = B.right,                   -- the left stick
}

-- P, and the key marked Pause, as the Game menu's item.
local PAUSE_KEYS = { [25] = true, [119] = true }

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local period = counter_hz / fps
due = sys.ticks()

-- Whether the console owes the device, or the clock, a frame.
local function owed(now)
  if out then
    return out:queued() * out.frames < per_frame
  end

  return now >= due
end

--
-- How fast it is really going, every ten seconds.
--
-- The question this port was started to answer: whether an emulator's core
-- keeps up under QEMU's TCG, which is at its worst on exactly this kind of
-- code. `emulating` is the frame and the copy into the surface. Dropped sound
-- is frames the ring had no room for, which pacing by the ring should keep at
-- none; a core too slow for its device shows up instead as the server's
-- `starved`, and as silence between the frames.
--
local REPORT = counter_hz * 10
local decode = keys.decoder()
local report_at = sys.ticks()
local frames, busy, lost = 0, 0, 0
local broken = false                    -- the core failed: nothing to keep

while win.running do
  local now = sys.ticks()

  if not paused and owed(now) then
    local s = win:surface()
    local fine, dropped = pcall(snes.frame, s, scale, TOP)
    local after = sys.ticks()

    drained()

    if not fine then
      print("snes: " .. tostring(dropped))
      broken = true
      break
    end

    -- The header into this buffer when it is owed one; otherwise only
    -- the picture changed.
    local whole = header_owed > 0

    if whole and s then
      draw_header(s)
      header_owed = header_owed - 1
    end

    if not win:commit(whole and { x = 0, y = 0, w = W, h = H }
                      or { x = 0, y = TOP, w = W, h = H - TOP }) then
      break
    end

    frames = frames + 1
    ran = ran + 1
    busy = busy + (after - now)
    lost = lost + dropped

    if not out then
      due = due + period

      -- Behind by more than a few frames: stop owing them. Racing to repay
      -- a debt the machine cannot pay is a game that never answers a key.
      if now - due > 4 * period then
        due = now
      end
    end
  end

  if now - report_at >= REPORT then
    local seconds = (now - report_at) / counter_hz

    print(("snes: %.1f frames a second of %g, %.1f ms emulating each, "
           .. "%d frames of sound dropped")
          :format(frames / seconds, fps,
                  frames > 0 and busy / frames / counter_hz * 1000 or 0, lost))

    report_at, frames, busy, lost = now, 0, 0, 0
  end

  --
  -- Wait for the next frame without spinning, and without oversleeping it.
  --
  -- One scheduler tick when nothing is owed - a tick is shorter than a
  -- period of sound and than half a frame, which is all that is assumed
  -- about it - and none when a frame is.
  --
  local idle

  if out then
    idle = not owed(sys.ticks())
  else
    idle = due - sys.ticks() > period / 2
  end

  -- Paused, the loop has nothing to do until somebody presses something,
  -- so it waits for that rather than for a frame; an event ends the wait.
  local reply = wmproto.poll(win.handle, paused and 25 or (idle and 1 or 0))

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      -- A menu's: the dots are lit while it is open, and not after.
      header_owed = 2
    elseif ev.type == "theme" then
      header_owed = 2
    elseif ev.type == "close" then
      win:close()
    elseif ev.type == "key" then
      -- An open menu has the keys: the arrows move in it, Escape closes it.
      -- The game reads the pad from the raw keys, below, and never these.
      local a, b = decode(ev.code)

      for _, c in ipairs({ a, b }) do
        if c and win.menus and #win.menus > 0 then win:menu_key(c) end
      end
    elseif ev.type == "mouse" and not ev.menu then
      local x, y = ev.x or 0, ev.y or 0

      if ev.action == "press" and (ev.button or "left") == "left" and y < TOP then
        if pk.inside(pause_button, x, y) then
          pk.hold(pause_button, function() set_paused(not paused) end)
        elseif pk.inside(dots, x, y) then
          win:open_app_menu(dots, dots_items())
        elseif win.headed then
          win:take_hold(x, y)
        end

        header_owed = 2
      elseif ev.action == "release" then
        if pk.release(x, y) then header_owed = 2 end
      end
    elseif ev.type == "rawkey" then
      local b = KEYS[ev.code]

      if PAUSE_KEYS[ev.code] then
        if ev.down then set_paused(not paused) end
      elseif b then
        snes.button(b, ev.down)
      end
    end
  end

  local held = decode(nil)

  if held and win.menus and #win.menus > 0 then
    win:menu_key(held)
    header_owed = 2
  end

  -- Paused, no frame runs to carry the header: drawn here instead.
  if paused and header_owed > 0 then
    show_paused()
    header_owed = 0
  end

  if not paused and not out and due - sys.ticks() > 0
     and due - sys.ticks() <= period / 2 then
    sys.yield()
  end
end

if out then out:close() end

-- However it stopped - Quit, the close box, Super + Q - unless the core
-- itself failed, when the machine is not worth continuing from.
if not broken then keep_game() end

win:close()
