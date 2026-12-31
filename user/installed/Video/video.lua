-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies picture
-- kosmos: icon video
-- kosmos: name Video Player
-- kosmos: section Media & Graphics
-- kosmos: opens mp4 m4v mov webm mkv
-- kosmos: needs audio
-- kosmos: image media
-- kosmos: depends media
-- kosmos: about Films in every format the Media Kit reads
-- kosmos: folders Movies read
--
-- Video: a window that plays a film.
--
--   wm video:/Home/magicword-mjpeg.mp4
--   video /Home/magicword-mjpeg.mp4          (from a Terminal)
--
-- Drawn before it was written (`docs/video.html`, `roadmap.md` 4e) and
-- built to that drawing: the picture at its own size with **the controls
-- under it rather than over it**, so the film is never covered and nothing
-- has to fade. Since 4 December 2026 the menu bar above it is gone, as
-- every menu bar is (`hig.md`, decision 2): the window's header says the
-- film's name, with Full Screen and the three dots (`docs/video.html`,
-- redrawn that day).
--
-- **Nothing in this file knows what an MP4 is.** It opens a film through
-- `media.open` and asks it for the frame at a moment; which decoder is
-- behind that is the kit's business and not this program's (`CLAUDE.md`,
-- on kits). When H.264 arrives, this file does not change.
--
-- **The sound plays** (`roadmap.md` 4e): AAC and MP3, and the picture
-- follows what is heard - the kit keeps the time. The volume items in the
-- Play menu work; where a film cannot be heard they stay, greyed, saying
-- why, the way the Drives app shows `Format...`: an item that is missing
-- teaches nothing, and one that refuses says what it would do.
--
local ui = use("/Kosmos/Libraries/ui.lua")
local media = use("/Kosmos/Libraries/media.lua")
local panel = use("/Kosmos/Libraries/panel.lua")
local files = use("/Kosmos/Libraries/files.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local theme = ui.theme

--------------------------------------------------------------------------
-- What this was asked for.
--
-- `--size` and `--at` exist because a window that draws its own pixels
-- cannot be resized - its buffers are a region this process allocated, and
-- the compositor cannot make them bigger (`wm.lua`). So View starts the
-- program again at the new size, which is what the Super Nintendo does for
-- Double Size, and `--at` carries the moment across so the film picks up
-- where it was rather than starting over.
--------------------------------------------------------------------------

local path, want_size, start_at, debugging = nil, "1", 0, false
local report = nil                      -- `--report N`: say how the sound held
local words = files.words(args)

local i = 1

while i <= #words do
  local word = words[i]

  if word == "--size" then
    i = i + 1
    want_size = words[i] or "1"
  elseif word == "--at" then
    i = i + 1
    start_at = tonumber(words[i]) or 0
  elseif word == "--debug" or word == "-d" then
    debugging = true
  elseif word == "--report" then
    i = i + 1
    report = tonumber(words[i])
  elseif not path then
    path = word
  end

  i = i + 1
end

local FILM_TYPES = { mp4 = true, m4v = true, mov = true, webm = true, mkv = true }

local function film_endings()
  local out = {}

  for ext in pairs(FILM_TYPES) do out[#out + 1] = ext end
  return out
end

--------------------------------------------------------------------------
-- A window with something to say, for the two cases that are not a film.
--
-- `docs/video.html`: "Never a black rectangle with nothing to say." One is
-- opening the program with no film, and the other is a film this system
-- cannot decode - and the second must say *what it is* and what would
-- play, because "cannot play" on its own is a dead end for somebody who
-- has a perfectly ordinary file.
--------------------------------------------------------------------------

--
-- Where the Open window starts: Movies, the place in Tracker's sidebar for
-- films (`roadmap.md` 6w), when it is there, and `/Home` when it is not.
--
local FILMS_FOLDER = fs.getattr("/Home/Movies") and "/Home/Movies" or "/Home"

local function say_instead(lines, title)
  local W, H = 540, 280
  local L = ui.layout
  local win = ui.window{ title = title or "Video", w = W, h = H,
                         x = 220, y = 160,
                         header = true }

  if not win then return end

  --
  -- **As `docs/apps.html` draws it** (`roadmap.md` 5zp): the header with
  -- Open as the one verb, and the sentence centred in what is left - the
  -- first line as the thing that happened, the rest dim under it. It was a
  -- column of labels at 18 with Open at the bottom left and a Quit at the
  -- bottom right, beside a window's own close box.
  --
  local function open_one()
    local chooser = panel.open{
      start = FILMS_FOLDER, title = "Open a film", endings = film_endings(),
      on_choose = function(chosen)
        fs.send("/Running/wm", { type = "launch", program = "video",
                             args = files.quote(chosen) })
        win:close()
      end,
    }

    if chooser then chooser:run() end
  end

  win:add(ui.header{
    x = 0, y = 0, w = W, title = "Video",
    -- The film's name, when there is one: the tab already says "Video".
    sub = title and (title:gsub("^Video:%s*", "")) or nil,
    right = {
      ui.button{ text = "Open\u{2026}", go = true, on_click = open_one },
      -- The three dots, as every window has (`hig.md` 4): Open and Quit.
      ui.iconbutton{ icon = "more", name = "more", menu = function()
        return {
          { heading = true, text = "File" },
          { text = "Open\u{2026}", line = "open", on_choose = open_one },
          { text = "Quit", on_choose = function() win:close() end },
          { foot = "right", text = "Shortcuts", line = "keyboard",
            on_choose = function()
              fs.send("/Running/wm", { type = "launch", program = "shortcuts",
                                       wait = false })
            end },
        }
      end },
    },
    title_bar = true,
  })

  -- Blank lines were spacing in the old column; the block centres itself.
  local shown = {}

  for _, line in ipairs(lines) do
    if line ~= "" then shown[#shown + 1] = line:match("^%s*(.-)%s*$") end
  end

  local step = gfx.height("text") + 6
  local y = L.head + (H - L.head - #shown * step) // 2

  for i, line in ipairs(shown) do
    local face = (i == 1) and "label" or "text"
    local w = gfx.measure(line, face)

    win:add(ui.label{ x = (W - w) // 2, y = y, w = w + 2, text = line,
                      role = face, color = (i == 1) and "text" or "text_dim" })
    y = y + step
  end

  win:run()
end

if not path then
  say_instead({
    "Nothing open",
    "Open a film to watch it.",
  })
  return
end

local film, why = media.open(path, { debuginfo = debugging })

if not film then
  --
  -- One line in the window; the kit's own sentence, which names the codec
  -- when that is the trouble, on the console.
  --
  print("video: " .. tostring(why))
  say_instead({
    "Kosmos can't play this kind of video.",
  }, "Video: " .. (path:match("([^/]+)$") or path))
  return
end

--------------------------------------------------------------------------
-- The window: a picture, and the controls under it.
--------------------------------------------------------------------------

local name = path:match("([^/]+)$") or path
local screen_w, screen_h = gfx.screen():size()

--
-- Three sizes, as drawn: its own, twice it, and as large as the screen
-- will take with its shape kept. `Fit` is the kit's `fit`, so the
-- arithmetic that keeps a face from being squashed lives in one place and
-- every application that scales a film gets it.
--
--
-- **And full screen, which Diego asked for on 20 September** - "the video
-- player needs a switch to fullscreen mode, as most video players do".
--
-- The window *is* the screen: no header, no controls, the film
-- centred on black with its shape kept. The flag is the window manager's
-- and every application that draws its own pixels can ask for it, which is
-- why it is not a thing this file invented for itself.
--
-- Escape comes back, as it does in every player - and "comes back" is
-- another start of this program, because the buffers of a window that
-- draws its own pixels are the size they were made.
--
local full = (want_size == "full")
local scale_w, scale_h = film.width, film.height

if want_size == "2" then
  scale_w, scale_h = film.width * 2, film.height * 2
elseif want_size == "fit" then
  local room_w, room_h = ui.screen()
  local _, _, fw, fh = film:fit(room_w - 40, room_h - 160)

  scale_w, scale_h = fw, fh
elseif full then
  local _, _, fw, fh = film:fit(screen_w, screen_h)

  scale_w, scale_h = fw, fh
end

-- The controls sit under the picture, and full screen has none: there is
-- nowhere under the picture to put them that is not over it.
local BAR_H = full and 0 or (gfx.height() * 2 + 26)

-- And the header above it (`docs/video.html`): the film's name, Full
-- Screen and the three dots, `TOP` rows; the picture starts under them.
local TOP = full and 0 or ui.layout.head
--
-- **Never narrower than its header.** A film smaller than the name, Full
-- Screen, the dots and the lights would make a window they do not fit -
-- `x86-film`'s is 16 pixels square - so the window is at least `NARROWEST`
-- wide and a smaller picture sits in the middle of it, on black.
--
local NARROWEST = 360
local W, H = math.max(scale_w, full and 0 or NARROWEST), TOP + scale_h + BAR_H

if full then W, H = screen_w, screen_h end

--
-- **The film keeps the time**, and it is the sound's: frames heard, or the
-- counter when there is no sound to hear (`/Kosmos/Libraries/video.lua`). This file
-- kept its own clock once, from the counter, and it had a fault the kit's
-- does not: pausing showed the frame of the last seek rather than the one
-- on screen, because the moment it paused at was never written down.
--
film:play(start_at)

local function now_at()
  local when = film:position()

  -- At the end it goes round again, as it always has.
  if when >= film.duration then
    film:seek(0)
    return 0
  end

  return when
end

local function seek_to(when)
  film:seek(when)
end

local function play_or_pause()
  if film:playing() then film:pause() else film:play() end
end

-- 3:07, as every player writes a time (`clock.duration`).
local clock = use("/Kosmos/Libraries/clock.lua").duration

--
-- Starting again at another size, with the moment carried over. The window
-- goes when the new one has been asked for, not before: if the launch is
-- refused there is still a film on screen and a line saying why.
--
local win

local function again(size)
  local at = now_at()
  local reply, sent = fs.send("/Running/wm", {
    type = "launch", program = "video",
    args = ("--size %s --at %.2f %s%s"):format(size, at,
            debugging and "--debug " or "", files.quote(path)),
  })

  if reply and reply.ok then
    win:close()
    return
  end

  print("video: could not start again at " .. size .. ": "
        .. tostring(reply and reply.error or sent))
end

local function open_another()
  local chooser = panel.open{
    start = FILMS_FOLDER, title = "Open a film", endings = film_endings(),
    on_choose = function(chosen)
      local reply = fs.send("/Running/wm", { type = "launch", program = "video",
                                         args = files.quote(chosen) })

      if reply and reply.ok then win:close() end
    end,
  }

  if chooser then chooser:run() end
end

--
-- **The volume**, a tenth at a time, and mute - which remembers the level
-- it came from. Refused, and saying why, when the film cannot be heard:
-- it has no sound, the machine has no device, or its sound is a codec
-- this system does not play.
--
local audible, silent = film:audible()
local level, muted = 1.0, false

local function set_volume(to)
  level = math.max(0, math.min(1, to))
  muted = false
  film:volume(level)
end

local function toggle_mute()
  muted = not muted
  film:volume(muted and 0 or level)
end

local quiet_why = silent and (" (" .. silent .. ")") or ""

win = ui.window{
  title = name, w = W, h = H, x = 140, y = 90, direct = true,
  fullscreen = full or nil,
  header = (not full) or nil,
}

if not win or not win:surface() then
  print("video: no window")
  return
end

print(("video: %s, %s, %dx%d at %dx%d, %.1f a second, sound %s%s")
      :format(name, film.codec, film.width, film.height, scale_w, scale_h,
              film.fps, film.sound and film.sound.codec or "none",
              audible and ", heard" or (film.sound and (", not heard: "
                                                         .. tostring(silent))
                                                    or "")))

--------------------------------------------------------------------------
-- The controls, under the picture.
--------------------------------------------------------------------------

local MARK = 34                         -- the play/pause button's width

--
-- **A window that draws its own pixels has a surface, not a context.**
--
-- `win:surface()` is a `gfx` surface - `fill`, `text`, `blit`, `stretch` -
-- and not the `gc` the widget kit hands a view, so there is no `frame` and
-- no `raised` on it: those are the kit's, and they are drawn from fills.
-- Four fills is what a frame is anyway, and the alternative is the kit's
-- whole view tree for a strip with three things in it.
--
local function frame(s, x, y, w, h, colour)
  s:fill(x, y, w, 1, colour)
  s:fill(x, y + h - 1, w, 1, colour)
  s:fill(x, y, 1, h, colour)
  s:fill(x + w - 1, y, 1, h, colour)
end

local function bar_rect()
  return MARK + 12, TOP + scale_h + 10, W - MARK - 24, gfx.height() + 4
end

local function draw_controls(s)
  local y = TOP + scale_h

  s:fill(0, y, W, BAR_H, theme.window)
  s:fill(0, y, W, 1, theme.edge_dark)

  -- Play or pause, drawn rather than lettered: a triangle or two bars.
  local bx, by = 8, y + 8
  local bh = gfx.height() + 8

  s:fill(bx, by, MARK - 4, bh, theme.raised)
  frame(s, bx, by, MARK - 4, bh, theme.line)

  if film:playing() then
    s:fill(bx + 10, by + 4, 4, bh - 8, theme.text)
    s:fill(bx + 18, by + 4, 4, bh - 8, theme.text)
  else
    for i = 0, bh - 9 do
      local half = (bh - 8) // 2
      local wide = half - math.abs(i - half + 1)

      s:fill(bx + 11, by + 4 + i, math.max(1, wide), 1, theme.text)
    end
  end

  -- How far through, as a bar that can be clicked.
  local rx, ry, rw, rh = bar_rect()
  local at = now_at()
  local through = (film.duration > 0) and (at / film.duration) or 0

  s:fill(rx, ry, rw, rh, theme.sunken)
  frame(s, rx, ry, rw, rh, theme.line)
  s:fill(rx + 1, ry + 1, math.floor((rw - 2) * through), rh - 2, theme.accent)

  -- Where it is, of how long.
  local said = clock(at) .. " of " .. clock(film.duration)
  local ty = ry + rh + 5

  s:text(rx, ty, said, theme.text)
end

--------------------------------------------------------------------------
-- Playing.
--------------------------------------------------------------------------

local picture_x, picture_y = (W - scale_w) // 2, TOP

if full then
  picture_x = (screen_w - scale_w) // 2
  picture_y = (screen_h - scale_h) // 2
end

--
-- **The black around the picture, on whichever buffer is in hand.**
--
-- Filling it once was wrong and would have shown as a flicker on alternate
-- frames: a window that draws its own pixels has *two* buffers and `commit`
-- swaps them, so anything drawn once is on one of them. The bars are the
-- four strips the film does not cover - usually nothing at all, a 16:9 film
-- on a 16:9 screen scaling exactly - so this costs what it needs to.
--
local function letterbox(s)
  -- Above and below only in full screen: in the window the header is
  -- above the picture and the controls under it.
  if full and picture_y > 0 then
    s:fill(0, 0, W, picture_y, 0xff000000)
    s:fill(0, picture_y + scale_h, W, H - picture_y - scale_h, 0xff000000)
  end

  if picture_x > 0 then
    s:fill(0, picture_y, picture_x, scale_h, 0xff000000)
    s:fill(picture_x + scale_w, picture_y,
           W - picture_x - scale_w, scale_h, 0xff000000)
  end
end

local showing, controls_at = nil, -1

--
-- **A click is a press and a release** (Diego, 9 October 2026: "mouse click
-- is working in mouse down not in a real click which is mouse down+mouse
-- up"). The seek bar answers the press, as a bar does; the play button, the
-- info badge and the picture are remembered on the press and done on the
-- release, if the button comes up over the same one.
--
local function pressable_at(x, y)
  local rx, ry, rw, rh = bar_rect()

  if y >= ry - 4 and y <= ry + rh + 4 and x >= rx and x <= rx + rw then
    return "bar"
  elseif not full and y >= TOP + scale_h and x < MARK + 8 then
    return "play"
  elseif full or (y >= TOP and y < TOP + scale_h) then
    if film:badge_at(x, y, picture_x, picture_y, scale_w, scale_h) then
      return "badge"
    end

    return "picture"
  end
end

local held = nil                        -- what the press landed on

--
-- **The header** (`docs/video.html`): the film's name, "Paused" beside it
-- while it is, then Full Screen and the three dots before the window's
-- lights. Drawn with the picture, into whichever buffer is in hand, so it
-- is on both; a change to it asks for one whole pass into each
-- (`header_owed`). Full screen has none.
--
local full_button = { icon = "fullscreen" }
local dots = { icon = "more" }
local header_owed = 2
local lights_said = nil
local dots_said = false

local function draw_header(s)
  if full then return end

  local L = ui.layout
  local right = W - L.head_edge

  if win.headed and win.lights then right = W - L.lights_in - win.lights.w - 12 end

  local cy = (L.head - 1 - 26) // 2

  dots.x, dots.y = right - 26, cy
  full_button.x, full_button.y = dots.x - 4 - 26, cy

  pk.header(s, 0, 0, W, ui.fitted(name, math.max(20, full_button.x - 30 - L.head_in), "title"),
            (not film:playing()) and "Paused" or nil, full_button.x - 8)
  pk.iconbutton(s, full_button)

  if win.menus and #win.menus > 0 then
    s:fill_round(dots.x, dots.y, 26, 26, theme.line_soft, 6)
  end

  pk.iconbutton(s, dots)

  -- Where the dots are on the screen, once: for `run_film.py`'s click.
  if not dots_said then
    dots_said = true
    print(("video: the dots at %d,%d"):format((win.origin_x or 0) + dots.x + 13,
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

--
-- **The three dots**: Play, View and File, as the menu bar had them, and
-- Shortcuts at the foot - made when they open, so Play says Pause while
-- the film plays. The volume refuses with the reason when the film cannot
-- be heard.
--
local function dots_items()
  local playing = film:playing()
  local quiet = (not audible) or nil

  return {
    { heading = true, text = "Play" },
    { text = playing and "Pause" or "Play", line = playing and "pause" or "play",
      hint = "Space", on_choose = function() play_or_pause() end },
    { text = "Back 10 s", line = "back", hint = "Left",
      on_choose = function() seek_to(now_at() - 10) end },
    { text = "Forward 10 s", line = "forward", hint = "Right",
      on_choose = function() seek_to(now_at() + 10) end },
    { text = "Louder" .. (audible and "" or quiet_why), line = "sound",
      disabled = quiet, on_choose = function() set_volume(level + 0.1) end },
    { text = "Quieter" .. (audible and "" or quiet_why),
      disabled = quiet, on_choose = function() set_volume(level - 0.1) end },
    { text = (muted and "Unmute" or "Mute") .. (audible and "" or quiet_why),
      line = "muted", disabled = quiet, on_choose = function() toggle_mute() end },
    { heading = true, text = "View" },
    { text = "Actual Size", hint = "1", on_choose = function() again("1") end },
    { text = "Double Size", hint = "2", on_choose = function() again("2") end },
    { text = "Fit to Screen", hint = "F", on_choose = function() again("fit") end },
    { text = "Full Screen", line = "fullscreen", hint = "F11",
      on_choose = function() again("full") end },
    { heading = true, text = "File" },
    { text = "Open\u{2026}", line = "open", on_choose = function() open_another() end },
    { text = "Quit", on_choose = function() win:close() end },
    { foot = "right", text = "Shortcuts", line = "keyboard",
      on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "shortcuts", wait = false })
      end },
  }
end

-- Published by name (`window:controls`), as the menu bar's items were:
-- `menu/more/Full Screen` pressed from outside as by a click.
win:publish_controls(function()
  local out = {}

  for _, it in ipairs(dots_items()) do
    if it.text and not it.heading and not it.foot and it.on_choose and not it.disabled then
      out[#out + 1] = { kind = "menu", label = "more/" .. it.text,
                        press = function() it.on_choose(it) end }
    end
  end

  return out
end)

local decode = keys.decoder()

--
-- **`--report N`**: after N seconds, how the film's sound held, said on the
-- console - what `x86-film`'s loaded run reads (`docs/playback.md`, step
-- 3), in Groove's words (`groove.lua`). What decides a skip is whether each
-- party came back in time: the Playback Kit's thread between two passes,
-- against the film's ring and the device together, and the audio server
-- between two turns, against the device. The machine's own part - an
-- emulator's host stopping it - is said beside them, by its own ticks.
--
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
local report_at = report and (sys.ticks() + report * hz)
local held_off = report and use("/Kosmos/Libraries/audio.lua").held_off_since()

local function report_sound()
  local h = film:heard() or {}
  local holds, stats = use("/Kosmos/Libraries/audio.lua").device_holds()

  print(("video: after %d s: the device holds %.1f ms, the film's ring %d periods; "
         .. "the kit's worst pass %.1f ms, the audio server's worst turn %.1f ms; "
         .. "the kit %s, %d periods written, its input ran dry %d times")
        :format(report, holds, 32, (h.worst_pass or 0) / hz * 1000,
                (stats.late or 0) / 1000,
                h.audio_band and "in the audio band" or "not in the audio band",
                h.periods or 0, h.dry or 0))
  print(("video: the machine stopped for %.1f ms in the %d s, by its own ticks")
        :format(held_off(), report))
end

-- Copy takes the frame on the screen, at the film's own size.
win.pastes = ""

function win:edit_can(kind) return kind == "copy" and film ~= nil and film.vi ~= nil end

function win:on_edit(kind)
  if not self:edit_can(kind) then return false end

  local got, why = wmproto.copy_kinds{ picture = film:picture_at(now_at()) }

  print("video: copied the frame, " .. (got and "done" or tostring(why)))
  return got ~= nil
end

while win.running do
  if report_at and sys.ticks() >= report_at then
    report_at = nil
    report_sound()
  end

  -- The sound first: it has a ring to keep full, and the picture waits
  -- for it rather than the other way round.
  film:tick()

  local when = now_at()
  local frame = film:index_at(when)
  local drew = false

  -- A pass owed to the header draws the whole window again, picture and
  -- controls with it, into the buffer in hand.
  if header_owed > 0 then
    header_owed = header_owed - 1
    showing, controls_at = nil, -1
  end

  --
  -- The picture when the frame changes, and the controls when the *second*
  -- changes: redrawing a progress bar sixty times a second to move it a
  -- pixel every thirty is work nobody sees.
  --
  if frame ~= showing then
    showing = frame

    -- Centred on black, full screen: a film's shape is almost never the
    -- screen's, and stretching it to fit would be the one thing a player
    -- must not do.
    letterbox(win:surface())
    drew = film:draw(win:surface(), when, picture_x, picture_y,
                     scale_w, scale_h)
  end

  if not full and (drew or math.floor(when) ~= controls_at) then
    controls_at = math.floor(when)
    draw_controls(win:surface())
    draw_header(win:surface())
    drew = true
  end

  if drew and not win:commit{ x = 0, y = 0, w = W, h = H } then break end

  --
  -- A tick's wait when nothing was drawn, and none when something was: the
  -- sound's ring holds 186 ms, so a 4 ms wait costs it nothing, and a loop
  -- that never waits is a process at a hundred per cent between frames.
  --
  local reply = wmproto.poll(win.handle,
                             (film:playing() and not drew) and 1
                             or (film:playing() and 0 or 4))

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
      -- An open menu has the keys: the arrows move in it, Escape closes
      -- it. The film's own keys are the raw ones, below.
      local a, b = decode(ev.code)

      for _, c in ipairs({ a, b }) do
        if c and win.menus and #win.menus > 0 and win:menu_key(c) then
          header_owed = 2
        end
      end
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press"
           and not full and (ev.y or 0) < TOP then
      local x, y = ev.x or 0, ev.y or 0

      if (ev.button or "left") == "left" then
        if pk.inside(full_button, x, y) then
          pk.hold(full_button, function() again("full") end)
        elseif pk.inside(dots, x, y) then
          win:open_app_menu(dots, dots_items())
        elseif win.headed then
          win:take_hold(x, y)
        end
      end

      header_owed = 2
    elseif ev.type == "mouse" and not ev.menu and ev.action == "release"
           and pk.release(ev.x or 0, ev.y or 0) then
      header_owed = 2
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" then
      held = pressable_at(ev.x, ev.y)

      if held == "bar" then
        local rx, _, rw = bar_rect()

        seek_to(film.duration * (ev.x - rx) / rw)
        showing = nil
        held = nil
      end

      controls_at = -1
    elseif ev.type == "mouse" and not ev.menu and ev.action == "release" then
      local was = held

      held = nil

      if was and pressable_at(ev.x, ev.y) == was then
        if was == "play" then
          play_or_pause()
        elseif was == "badge" then
          film:pointer(ev.x, ev.y, picture_x, picture_y, scale_w, scale_h)
        elseif was == "picture" then
          -- A click on the picture pauses, as the drawing says.
          play_or_pause()
        end
      end

      controls_at, header_owed = -1, 2
    elseif ev.type == "media" then
      -- A keyboard's play and stop (`wm.lua`, `media_key`); a film has no
      -- next or previous, so those move ten seconds as the arrows do.
      if ev.action == "play" then play_or_pause()
      elseif ev.action == "stop" then if film:playing() then film:pause() end
      elseif ev.action == "next" then seek_to(now_at() + 10)
      elseif ev.action == "previous" then seek_to(now_at() - 10)
      end

      print("video: " .. tostring(ev.action) .. ", from the keyboard")
      showing, controls_at, header_owed = nil, -1, 2
    elseif ev.type == "rawkey" and ev.down
           and not (win.menus and #win.menus > 0) then
      local c = ev.code

      if c == 57 then                             -- space
        play_or_pause()
      elseif c == 105 then seek_to(now_at() - 10) -- left
      elseif c == 106 then seek_to(now_at() + 10) -- right
      elseif c == 2 then again("1")               -- 1
      elseif c == 3 then again("2")               -- 2
      elseif c == 33 then again("fit")            -- f
      elseif c == 87 or c == 88 then again("full")  -- F11, F12
      elseif c == 1 then                            -- escape
        if full then again("1") else win:close() end
      end

      showing, controls_at = nil, -1
      header_owed = 2
    end
  end

  -- An Escape held to see whether it starts a sequence, given to a menu.
  local held_key = decode(nil)

  if held_key and win.menus and #win.menus > 0 and win:menu_key(held_key) then
    header_owed = 2
  end
end

film:close()
