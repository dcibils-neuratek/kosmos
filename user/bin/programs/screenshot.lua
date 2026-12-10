-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs desktop
-- screenshot: the whole screen, as a PNG in /Home/Captures.
--
--   Print Screen, Control Alt 1, or Super Shift 3 - or `screenshot` at the
--   prompt of a machine whose desktop is running
--   screenshot --pointer       with the arrow in the picture
--   screenshot --backlog       Super B: the picture into a new Backlog item
--   screenshot region          a rectangle chosen over the frozen screen
--   screenshot region X Y W H  that rectangle, chosen by nobody
--   screenshot window          a window chosen with the pointer or Tab
--   screenshot --timer 5       a count of five seconds first
--
-- Show Pointer and Save to are the capture bar's Options, kept in
-- `/Home/Preferences/screenshot`.
--
-- It prints how long each stage took (`docs/screenshot.md` 2.8).
--
-- Diego, 22 September 2026: "like ctrl+alt+1 full screen screenshots", and
-- on 3 October "what is the shortcut in kosmos to grab a screenshot and save
-- it in captures dir?", "so i can send you screenshots without taking photos
-- from my mobile". Named by the moment it was taken, where you are -
-- `screenshot-2026-10-03-224512.png` - with no spaces, so a prompt can name
-- it, beside the camera's and the recorder's files in Tracker's Captures.
--
-- **A program of its own, not the window manager's work.** Encoding a
-- screen and writing a few megabytes to a stick is time, and nothing on the
-- desktop may wait on a server (`CLAUDE.md`): so the key starts this, and
-- the window manager goes on drawing. The screen is borrowed the way `vncd`
-- borrows it - `/Running/wm/remote`, which only a program in the image that
-- `needs desktop` is lent - into a region of this process, which the window
-- manager fills with the frame as it answers. It lets the copy go by itself
-- five seconds after nobody asks.

local began = sys.ticks()
local clock = use("/Kosmos/Libraries/clock.lua")
local files = use("/Kosmos/Libraries/files.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local opts = use("/Kosmos/Libraries/prefs.lua").open("screenshot", { save_to = "Captures",
                                                                       pointer = false,
                                                                       thumbnail = true })
local THUMB = "/Running/Screenshot Thumbnail"

local FOLDERS = { Captures = "/Home/Captures", Desktop = "/Home/Desktop", Photos = "/Home/Photos" }

-- The screen asked for as `vncd` asks for it (`wmproto.lua`): its size,
-- a region that size, and the region handed over and filled.
local screen, why, lent = wmproto.screen()

if not screen then
  print("screenshot: " .. why .. (lent and "" or " - the desktop has to be running"))
  return
end

local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local stages, last = {}, began

-- The milliseconds since the stage before, named.
local function stage(name)
  local now = sys.ticks()

  stages[#stages + 1] = ("%s %.1f ms"):format(name, (now - last) * 1000 / hz)
  last = now
end

local pointer = tostring(args or ""):find("%-%-pointer") ~= nil or opts.pointer == true
local for_backlog = tostring(args or ""):find("%-%-backlog") ~= nil
local timer = tonumber(tostring(args or ""):match("%-%-timer%s+(%d+)")) or 0
local words = files.words((tostring(args or ""):gsub("%-%-timer%s+%d+", ""):gsub("%-%-%a+", "")))
local mode = (words[1] == "region" or words[1] == "window") and words[1] or "screen"
local given = mode == "region" and tonumber(words[5])
              and { x = tonumber(words[2]), y = tonumber(words[3]), w = tonumber(words[4]),
                    h = tonumber(words[5]) }

-- The count, in a window of its own that is closed before the copy; the
-- copy waits for a pass composed after it.
if timer > 0 then
  local ui = use("/Kosmos/Libraries/ui.lua")
  local S = 150
  local count = ui.window{ title = "Screenshot timer", w = S, h = S, x = (screen.w - S) // 2,
                           y = (screen.h - S) // 2, popup = true }

  if count then
    local left = timer
    local face = ui.view{ x = 0, y = 0, w = S, h = S }

    function face:draw(g)
      g:fill(0, 0, S, S, "window")
      local text, face = tostring(left), ui.type("display", "bold")
      g:text((S - gfx.measure(text, face)) // 2, (S - gfx.height(face)) // 2, text, ui.theme.text, nil, face)
    end

    count:add(face)
    print("screenshot: counting " .. timer)

    local second = sys.ticks()

    count.on_frame = function()
      if sys.ticks() - second >= hz then
        second = second + hz
        left = left - 1
        if left <= 0 then count:close() return end
        count.dirty = true
      end
    end

    count:run()
  else
    sys.sleep(timer * ((sys.info() or {}).tick_hz or 250))
  end

  stage("counted")
end

-- The thumbnail of the capture before, put away so it is not in this one.
if fs.getattr(THUMB) then
  pcall(fs.write, THUMB .. "/close", "1")
  print("screenshot: the thumbnail before put away")
end

stage("started")
lent, why = wmproto.watch(screen, { arrow = pointer })

if not lent then
  print("screenshot: " .. why)
  return
end

if not wmproto.settle(screen) then
  print("screenshot: the arrow could not be left out; it is in the picture")
end

stage("copied")

-- A region or a window: chosen now, over the copy, or given in numbers.
local picture = screen.surface

if mode ~= "screen" then
  wmproto.unwatch(screen)

  local chosen = given

  if not chosen then
    chosen, why = wmproto.choose(screen, { mode = mode })

    if not chosen then
      print("screenshot: nothing taken, " .. why)
      return
    end

    stage("chosen")

    -- A covered window was raised: the screen is copied again, whole.
    if chosen.raised then
      lent, why = wmproto.watch(screen, { arrow = pointer })
      if lent then wmproto.settle(screen) end
      wmproto.unwatch(screen)
      stage("raised")
    end
  end

  local x, y = math.max(0, math.floor(chosen.x)), math.max(0, math.floor(chosen.y))
  local w, h = math.min(math.floor(chosen.w), screen.w - x), math.min(math.floor(chosen.h), screen.h - y)

  if w < 1 or h < 1 then
    print(("screenshot: %d,%d %dx%d is not on the screen"):format(chosen.x, chosen.y, chosen.w, chosen.h))
    return
  end

  picture = screen.surface:view(x, y, w, h)
  print(("screenshot: %s %d,%d %dx%d"):format(chosen.mode or mode, x, y, w, h))

  -- A window's corners made clear, so it sits on any page.
  if chosen.mode == "window" then picture:cut_round(math.floor(tonumber(chosen.corner) or 0)) end
end

local save_to = for_backlog and "Captures" or tostring(opts.save_to or "Captures")

-- Into the clipboard and no file.
if save_to == "Clipboard" then
  local copied, refused = wmproto.copy_kinds{ picture = picture }

  wmproto.unwatch(screen)
  if not copied then
    print("screenshot: not copied: " .. tostring(refused))
    return
  end

  local pw, ph = picture:size()

  print(("screenshot: copied, %dx%d"):format(pw, ph))
  use("/Kosmos/Libraries/notify.lua").post{ title = "Screenshot copied",
                                            body = ("%d by %d, in the clipboard"):format(pw, ph) }
  return
end

local png = gfx.encode_png(picture, { alpha = mode == "window" })

stage("encoded")

-- The picture is had; the copy is let go now, so the window manager stops
-- filling it while a viewer or a recording goes on watching.
wmproto.unwatch(screen)

local t = clock.now()
local stamp = t and clock.stamp(t) or tostring(sys.ticks())
local folder = FOLDERS[save_to] or FOLDERS.Captures

files.make_folder(folder)

local path = folder .. "/screenshot-" .. stamp .. ".png"
local ok

ok, why = fs.write(path, png)

if not ok then
  print("screenshot: " .. path .. " was not written: " .. tostring(why))
  return
end

stage("written")
local pw, ph = picture:size()

print(("screenshot: %s, %dx%d, %d bytes"):format(path, pw, ph, #png))
print("screenshot: " .. table.concat(stages, ", "))

-- Super B: a new Backlog item with the picture, and no banner.
if for_backlog then
  fs.send("/Running/wm", { type = "launch", program = "backlog", args = "new " .. files.quote(path),
                           wait = false })
  return
end

local place = FOLDERS[save_to] and save_to or "Captures"

-- With Show Thumbnail off: a banner that opens the file, and Add to Backlog.
if opts.thumbnail == false then
  local name = path:match("([^/]+)$") or path

  use("/Kosmos/Libraries/notify.lua").post{
    title = "Screenshot saved", body = name .. " in " .. place .. " - press to open it", open = path,
    actions = { { "Add to Backlog", "backlog new " .. files.quote(path) } } }
  print("screenshot: the banner posted")
  return
end

use("/Kosmos/Libraries/screenthumb.lua").show{ picture = picture, path = path, place = place,
                                                screen_w = screen.w, screen_h = screen.h }
