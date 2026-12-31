-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies picture
-- kosmos: icon camera
-- kosmos: name Camera
-- kosmos: section Media & Graphics
-- kosmos: about A USB camera's live picture
-- kosmos: needs camera
-- kosmos: folders Captures
-- A USB camera's live picture (`roadmap.md` 6d), as `docs/camera.html`
-- draws it: the header with the camera and its size, the size as a
-- dropdown and the rest behind the three dots; the picture at one pixel to
-- one, black around it; and under it how fast frames really arrive.
--
-- Diego, 24 September 2026: "i want to have a simple app that shows the
-- live feed of the camera", and on the drawing - "yes but put an option to
-- mirror or not", "size dropdown", "yes is perfect".
--
-- **A window that draws its own pixels**, as the video player is: a frame
-- is a surface's worth of pixels thirty times a second, which a widget -
-- a list of commands the window manager draws - cannot carry. So the header
-- and its controls come from `pixelkit`, at the kit's numbers, and the
-- picture comes from `surface:camera`, in C, straight out of the region the
-- driver writes (`/Kosmos/Libraries/camera.lua`). No pixel passes through this file.
--
-- **Record** records to H.264 in an MP4 in `/Home/Captures` (step 8f), and
-- R does it from the keyboard, as M mirrors.
--
--   camera                 the first camera, at 640x480
--   camera 320x240         at that size, or the largest inside it

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme
local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local camera = use("/Kosmos/Libraries/camera.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local L = ui.layout

local want_w, want_h = 640, 480

do
  local w, h = tostring(args or ""):match("(%d+)x(%d+)")

  if w then want_w, want_h = tonumber(w), tonumber(h) end
end

-- The drawing's window: 680 by 596 for a 640 by 480 picture - the header,
-- 520 of picture with 20 of black round it, and a 30-pixel foot.
local W, FOOT = 680, 30
local PICTURE_H = 520
local H = L.head + PICTURE_H + FOOT
local PICTURE_Y = L.head

-- Its own header (`pk.header`) is its title bar: no band of the kit's.
local win = ui.window{ title = "Camera", w = W, h = H, x = 120, y = 90,
                       direct = true, header = true }

if not win or not win:surface() then
  print("camera: no window")
  return
end

--------------------------------------------------------------------------
-- What is showing, and what could be.
--------------------------------------------------------------------------

local cameras, why_none = camera.all()
local chosen = 1                        -- in `cameras`

-- Where a camera's frames come from (`CAMERA_SOURCE_*`), in the log line.
local FROM = { usb = "over USB", pattern = "drawn by the driver" }
local stream, size, picture = nil, nil, nil
local mirror = true                     -- as a Mac's own preview is
local recording = nil                   -- { path, name, started } while it is
local notice = nil                      -- { text, until } after one stops
local trouble = nil                     -- a sentence when there is no picture
local fps, counted, counted_at = 0, 0, sys.ticks()
local counter_hz = (sys.info() or {}).counter_hz or 62500000
local retry_at = 0

local function sub_line()
  local cam = cameras[chosen]

  if not cam then return nil end

  if not size then return cam.name end

  return ("%s \u{b7} %d \u{d7} %d"):format(cam.name, size.width, size.height)
end

--------------------------------------------------------------------------
-- **Recording** (`roadmap.md` 6d 8f), as `docs/camera.html` draws it:
-- Record becomes Stop, filled red; the picture carries how long; the foot
-- where the file is going. Into `/Home/Captures` - a place in Tracker's
-- sidebar since 28 September (`roadmap.md` 6w), `/Home/videos` before -
-- named by the date and the
-- time, H.264 in an MP4 by the Record Kit - and never mirrored, since the
-- kit takes the camera's bytes and the mirror is only this window's.
--------------------------------------------------------------------------

local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")
local VIDEOS = "/Home/Captures"

-- A size as a person reads it, as Tracker writes one: 21.8 KB, not "0.0 MB"
-- for nothing kept - the test pattern is five kilobytes a second.
local amount = files.size

-- 2026-10-05 14.23.mp4, and " 2" for a second one in the same minute
-- rather than the first one gone.
local function recording_name()
  local now = clock.now()
  local base = now and clock.minute_stamp(now) or "recording"

  return files.free_name(VIDEOS, base .. ".mp4") or (base .. ".mp4")
end

local function stop_recording()
  if not recording or not stream then
    recording = nil
    return
  end

  local rec = recording
  local frames = select(2, stream:record_progress()) or 0
  local bytes, why = stream:record_stop(rec.path)

  recording = nil

  if bytes then
    notice = { text = ("Saved %s \u{b7} %s"):format(rec.name, amount(bytes)),
               until_ = sys.ticks() + 6 * counter_hz }
    print(("camera: recorded %d frames, %d bytes to %s"):format(frames, bytes,
                                                                rec.path))
  else
    notice = { text = "Not saved: " .. tostring(why),
               until_ = sys.ticks() + 8 * counter_hz }
    print("camera: couldn't save the recording: " .. tostring(why))
  end
end

local function start_recording()
  if recording or not stream or not size then return end

  fs.send(VIDEOS, { type = "mkdir" })

  local ok, why = stream:record_start()

  if not ok then
    notice = { text = "Can't record: " .. tostring(why),
               until_ = sys.ticks() + 6 * counter_hz }
    print("camera: cannot record: " .. tostring(why))
    return
  end

  local name = recording_name()

  recording = { path = VIDEOS .. "/" .. name, name = name,
                started = sys.ticks() }
  notice = nil
  print("camera: recording to " .. recording.path)
end

local function close_stream()
  -- A recording in progress is kept, whatever closes the stream under it.
  if recording then stop_recording() end
  if stream then stream:close() end
  stream, picture = nil, nil
end

local function open_at(new_size)
  local cam = cameras[chosen]

  close_stream()
  trouble = nil

  if not cam or not new_size then
    trouble = { "No camera", "Plug in a USB camera." }
    return false
  end

  local s, why = camera.open(cam.index, new_size)

  if not s then
    if why == camera.IN_USE then
      trouble = { "In use", "Another Camera window has it." }
    else
      trouble = { "The camera didn't start", tostring(why) }
    end

    return false
  end

  stream, size = s, new_size
  picture = gfx.surface{ w = new_size.width, h = new_size.height }
  picture:fill(0, 0, new_size.width, new_size.height, 0xff000000)
  counted, counted_at, fps = 0, sys.ticks(), 0

  print(("camera: %s at %dx%d, %s, picture at %d,%d, %s"):format(
    cam.name, size.width, size.height, FROM[cam.source] or "from somewhere",
    0, PICTURE_Y,
    mirror and "mirrored" or "as the camera sees it"))
  return true
end

--------------------------------------------------------------------------
-- The header's three controls, from the right: the dots, the size, Record.
--------------------------------------------------------------------------

local more = { icon = "more" }
local size_box = { h = 31 }
local record = { text = "Record", disabled = true, h = 31 }

local function place_controls()
  -- Left of the three, which its header holds now it is the title bar.
  local three = (win and win.lights and win.lights.w) or 68
  local right = W - L.lights_in - three - L.head_edge

  more.x, more.y, more.w, more.h = right - 26, (L.head - 1 - 26) // 2, 26, 26
  right = more.x - L.head_gap

  local label = size and ("%d \u{d7} %d"):format(size.width, size.height)
                or "Size"

  size_box.label = label
  size_box.w = gfx.measure(label) + 12 + 8 + 7 + 11
  size_box.x, size_box.y = right - size_box.w, (L.head - 1 - 31) // 2
  right = size_box.x - L.head_gap

  -- Said once a place, for a harness to aim at rather than to work out.
  local at = ("%d,%d, its dots at %d,%d"):format(size_box.x, size_box.y,
                                                 more.x, more.y)

  if at ~= size_box.said then
    size_box.said = at
    print("camera: size box at " .. at)
  end

  record.text = recording and "Stop" or "Record"
  record.disabled = not (stream and size and size.pixels == "yuy2")
  record.w = pk.button_width(record.text) + 16
  record.x, record.y = right - record.w, (L.head - 1 - 31) // 2
end

-- The drawings' chevron: a "v" seven across and three down.
local function chevron(s, cx, cy)
  s:fill(cx - 3, cy,     2, 1, theme.text_dim)
  s:fill(cx + 2, cy,     2, 1, theme.text_dim)
  s:fill(cx - 2, cy + 1, 2, 1, theme.text_dim)
  s:fill(cx + 1, cy + 1, 2, 1, theme.text_dim)
  s:fill(cx - 1, cy + 2, 3, 1, theme.text_dim)
end

local function draw_header(s)
  place_controls()
  pk.header(s, 0, 0, W, "Camera", sub_line(), record.x - 8)

  -- Record: a red dot and the word; Stop, filled red, while it records.
  local ty = record.y + (31 - gfx.height()) // 2

  if recording then
    s:fill_round(record.x, record.y, record.w, 31, 0xffe5484d, 7)
    s:fill_round(record.x + 12, record.y + (31 - 9) // 2, 9, 9, 0xffffffff, 2)
    s:text(record.x + 12 + 9 + 7, ty, record.text, 0xffffffff, 0xffe5484d, "ui")
  else
    local dim = record.disabled

    pk.button(s, { x = record.x, y = record.y, w = record.w, text = "",
                   disabled = dim, pressed = record.pressed })
    s:fill_round(record.x + 12, record.y + (31 - 9) // 2, 9, 9,
                 dim and theme.mix(theme.sunken, 0xffe5484d, 450)
                     or 0xffe5484d, 4)
    s:text(record.x + 12 + 9 + 7, ty, record.text,
           dim and theme.mix(theme.sunken, theme.text_dim, 500) or theme.text,
           nil, "ui")
  end

  -- The size, as a dropdown - greyed while recording: a file is one size
  -- from its start to its end.
  s:fill_round(size_box.x, size_box.y, size_box.w, 31, theme.sunken, 7)
  s:frame_round(size_box.x, size_box.y, size_box.w, 31, theme.line_soft, 7)
  s:text(size_box.x + 12, size_box.y + (31 - gfx.height()) // 2,
         size_box.label, recording and theme.text_dim or theme.text, nil, "ui")
  chevron(s, size_box.x + size_box.w - 11 - 3, size_box.y + 14)

  pk.iconbutton(s, more)
end

local function draw_foot(s)
  local y = PICTURE_Y + PICTURE_H

  s:fill(0, y, W, FOOT, theme.window)
  s:fill(0, y, W, 1, theme.line_soft)

  local ty = y + (FOOT - gfx.height()) // 2
  local x = 18

  if stream and size then
    -- Where a recording is going, and how big it is so far; the folder is
    -- always /Home/Captures, so the name is what is said. The rates stay
    -- off the window (`docs/uireview.md`, rule 8) and in the log.
    local b

    if recording then
      local bytes = stream:record_progress() or 0

      b = ("Recording %s \u{b7} %s"):format(recording.name, amount(bytes))
    elseif notice and sys.ticks() < notice.until_ then
      b = notice.text
    end

    if b then s:text(x, ty, b, theme.text_dim, nil, "ui") end
  end

  if mirror then
    local m = "Mirrored"

    s:text(W - 18 - gfx.measure(m), ty, m, theme.text_dim, nil, "ui")
  end
end

-- The picture, centred in its area: at one to one when it fits, and scaled
-- down - never up, never stretched - when it does not.
local function picture_rect()
  local pw, ph = size.width, size.height
  local room_w, room_h = W - 40, PICTURE_H - 40

  if pw > room_w or ph > room_h then
    local k = math.min(room_w / pw, room_h / ph)

    pw, ph = math.floor(pw * k), math.floor(ph * k)
  end

  return (W - pw) // 2, PICTURE_Y + (PICTURE_H - ph) // 2, pw, ph
end

local function draw_picture(s)
  s:fill(0, PICTURE_Y, W, PICTURE_H, 0xff000000)

  if trouble then
    s:fill(0, PICTURE_Y, W, PICTURE_H, theme.window)
    pk.empty(s, 0, PICTURE_Y, W, PICTURE_H, trouble)
    return
  end

  if not picture then return end

  local x, y, pw, ph = picture_rect()

  if pw == size.width and ph == size.height then
    s:blit(picture, 0, 0, pw, ph, x, y)
  else
    s:stretch(picture, 0, 0, size.width, size.height, x, y, pw, ph, nil, true)
  end

  -- How long it has been recording: a red dot and minutes and seconds, on a
  -- dark pill in the picture's corner.
  if recording then
    local secs = (sys.ticks() - recording.started) // counter_hz
    local t = clock.duration(secs)
    local bw = 10 + 8 + gfx.measure(t) + 20

    s:fill_round(x + 12, y + 12, bw, 28, 0xff1b1c20, 28 // 2)
    s:fill_round(x + 22, y + 12 + 9, 10, 10, 0xffff453a, 5)
    s:text(x + 22 + 10 + 8, y + 12 + (28 - gfx.height()) // 2, t, 0xffffffff,
           0xff1b1c20, "ui")
  end
end

local function draw_all()
  local s = win:surface()

  draw_header(s)
  draw_picture(s)
  draw_foot(s)
  return win:commit{ x = 0, y = 0, w = W, h = H }
end

--------------------------------------------------------------------------
-- Menus: the size, and the dots - every command, in groups.
--------------------------------------------------------------------------

-- The sizes the camera sends that this window draws, as menu rows: the
-- size box's menu, and the dots' Size.
local function size_items()
  local cam = cameras[chosen]
  local items = {}

  if not cam then return items end

  for _, s in ipairs(cam.sizes) do
    if s.pixels == "yuy2" then
      local here = size and s.index == size.index

      items[#items + 1] = {
        text = ("%d \u{d7} %d"):format(s.width, s.height),
        mark = here and true or false,
        on_choose = function()
          if not here then open_at(s) draw_all() end
        end,
      }
    end
  end

  return items
end

local function size_menu()
  if not cameras[chosen] then return end

  win:open_menu(win.origin_x + size_box.x, win.origin_y + L.head, size_items())
end

--
-- **The dots** (`hig.md` 4; `docs/camera.html`, redrawn 4 December 2026):
-- Picture - Mirror and the size; Camera - which one; Recording - the round
-- button's Record or Stop; Shortcuts at the foot. It was Mirror and the
-- cameras, under a separator, until then.
--
local function more_menu()
  local sizes = size_items()
  local items = {
    { heading = true, text = "Picture" },
    { text = "Mirror", hint = "M", mark = mirror,
      on_choose = function() mirror = not mirror draw_all() end },
    { text = "Size", submenu = sizes, disabled = recording ~= nil or #sizes == 0 },
  }

  if #cameras > 0 then items[#items + 1] = { heading = true, text = "Camera" } end

  for i, cam in ipairs(cameras) do
    items[#items + 1] = {
      text = cam.name, mark = (i == chosen),
      on_choose = function()
        if i ~= chosen then
          chosen = i
          open_at(camera.pick(cameras[chosen], want_w, want_h))
          draw_all()
        end
      end,
    }
  end

  items[#items + 1] = { heading = true, text = "Recording" }
  items[#items + 1] = {
    text = recording and "Stop" or "Record", hint = "R", disabled = record.disabled,
    on_choose = function()
      if recording then stop_recording() else start_recording() end
      draw_all()
    end,
  }
  items[#items + 1] = ui.shortcuts_foot()
  win:open_app_menu(more, items)
end

-- Copy takes the frame on the screen, mirrored as it is shown.
win.pastes = ""

function win:edit_can(kind) return kind == "copy" and stream ~= nil and picture ~= nil end

function win:on_edit(kind)
  if not self:edit_can(kind) then return false end

  local got, why = wmproto.copy_kinds{ picture = picture }

  print("camera: copied the frame, " .. (got and "done" or tostring(why)))
  return got ~= nil
end

--------------------------------------------------------------------------
-- The loop: a frame when there is one, the foot once a second, events.
--------------------------------------------------------------------------

if #cameras > 0 then
  open_at(camera.pick(cameras[chosen], want_w, want_h))
else
  trouble = { "No camera", "Plug in a USB camera." }
  print("camera: no camera - " .. tostring(why_none))
end

if not draw_all() then return end

while win.running do
  local now = sys.ticks()
  local drew = false

  if stream then
    local got, why = stream:draw(picture, mirror)

    if recording then
      local took, rwhy = stream:record_take()

      if not took and rwhy ~= "same" and rwhy ~= "waiting" then
        -- Full, or refused: stopped, and what there is kept.
        print("camera: recording stopped: " .. tostring(rwhy))
        stop_recording()
      end
    end

    if got then
      --
      -- **The whole window, every frame.** A window that draws its own
      -- pixels has two surfaces and a commit flips them, so drawing only
      -- the picture left the header in one of the two and black in the
      -- other - which is what the first screenshot showed. `win:surface()`
      -- is asked again each time for the same reason.
      --
      counted = counted + 1
      drew = draw_all()
    elseif why == "stopped" then
      -- Ended by the driver: the camera pulled out, or a pause long enough
      -- to lose the lease. Asked for again, once a second.
      stream:close()
      stream = nil

      if now >= retry_at then
        retry_at = now + counter_hz
        cameras = camera.all()
        chosen = math.min(chosen, math.max(#cameras, 1))

        if cameras[chosen] then
          open_at(camera.pick(cameras[chosen], want_w, want_h))
        else
          trouble = { "No camera", "Plug in a USB camera." }
        end
      end

      drew = draw_all()
    end
  end

  if now - counted_at >= counter_hz then
    fps = counted * counter_hz // (now - counted_at)
    counted, counted_at = 0, now
    if stream then
      print(("camera: %d frames a second, %d in all"):format(fps,
                                                           stream.frames))
    end

    if not stream then draw_all() end
  end

  local reply = wmproto.poll(win.handle, 1)

  if not reply then break end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      -- a menu's own
    elseif ev.type == "close" then
      close_stream()
      win:close()
    elseif ev.type == "mouse" and not ev.menu and ev.action == "release" then
      -- Record or Stop, done if the button comes up over it (`pk.hold`).
      if pk.release(ev.x, ev.y) then draw_all() end
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press" then
      -- The size and the dots open their menus on the press, as a menu
      -- does; Record and Stop are held, and done on the release over them
      -- (Diego, 9 October 2026: "a real click which is mouse down+mouse up").
      if pk.inside(size_box, ev.x, ev.y) then
        if not recording then size_menu() end
      elseif pk.inside(more, ev.x, ev.y) then
        more_menu()
      elseif pk.inside(record, ev.x, ev.y) and not record.disabled then
        pk.hold(record, function()
          if record.disabled then return end
          if recording then stop_recording() else start_recording() end
        end)
        draw_all()
      elseif ev.y < L.head then
        -- The header's empty part is the title bar's: the window moved,
        -- or maximised on a second press.
        win:take_hold(ev.x, ev.y)
      end
    elseif ev.type == "rawkey" and ev.down and ev.code == 50 then
      -- M: the mirror, without the menu.
      mirror = not mirror
      print("camera: " .. (mirror and "mirrored" or "as the camera sees it"))
      draw_all()
    elseif ev.type == "rawkey" and ev.down and ev.code == 19
           and not record.disabled then
      -- R: Record and Stop, without the pointer.
      if recording then stop_recording() else start_recording() end
      draw_all()
    end
  end
end

close_stream()
