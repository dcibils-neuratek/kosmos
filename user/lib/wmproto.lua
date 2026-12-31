-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- The shape of a `poll` to the window manager, in one place.
--
-- `design.md` §17's argument, one protocol at a time: what crosses into a
-- server is a *declared shape* rather than whatever somebody put in a
-- table. `user/include/audioproto.h` is that for `/Devices/audio` and this is
-- the same idea where both sides are Lua - a module both of them name,
-- rather than a header both of them compile against. It cannot make a
-- wrong field a compile error the way the C headers can. What it can do is
-- put the field's *unit in its name* and leave exactly one place where the
-- message is built.
--
-- **Which is the whole reason it exists.** The field was `wait`, and this
-- system has two clocks: `sys.ticks()` is the counter, tens of megahertz,
-- and every timeout - `sys.sleep`, `sys.receive`, `fs.wait_input` - is in
-- scheduler ticks at 250 Hz. Eight call sites built the message by hand
-- and all eight wrote `wait = 1` meaning one scheduler tick. The window
-- manager added that 1 to `sys.ticks()`. A factor of a quarter of a
-- million, so every animating window asked to be woken in sixteen
-- nanoseconds, which is to say immediately, and was answered whenever the
-- window manager's own loop next came round.
--
-- What that looked like: the cube ran *faster while the mouse was moving*,
-- because pointer events cut the manager's sleep short and it passed more
-- often. And `music`, which hands over an audio period when its poll
-- returns, stuttered - a feed later than 23 ms is a hole you can hear.
--
-- Every other place in the tree that does arithmetic on `sys.ticks()` is
-- correct, and correct for one reason: it reads `counter_hz` from
-- `/Devices/cpu` three lines above, where the unit is visible. This was the
-- only one where the number was *mailed to another process*, and a message
-- carries no units.
--
-- So `wait_ticks` says what it is, and `poll` below is the only place that
-- writes it.
--
local wmproto = {}

-- The window manager's path in the namespace. Named once so a caller does
-- not repeat a string the server could rename.
wmproto.WM = "/Running/wm"

-- How each application stands in the update at login (`docs/updating.md`),
-- gathered from the window manager's pages: { running, progress, updating }
-- with a row an application, or nil and why.
function wmproto.updating()
  local all, from, running, progress = {}, 1, nil, nil

  while from do
    local reply, why = fs.send(wmproto.WM, { type = "updating", from = from })

    if not reply then return nil, why end
    if not reply.ok then return nil, reply.error end

    table.move(reply.updating or {}, 1, #(reply.updating or {}), #all + 1, all)
    running, progress = reply.running, reply.progress
    from = tonumber(reply.more)
  end

  return { running = running, progress = progress, updating = all }
end

--
-- **Every window, as one list**, from the pages the window manager answers
-- `windows` in: a list of seventeen did not fit in one message, and its
-- reply was dropped (`wm.lua`, `handlers.windows`). `watch` is passed on
-- the first page, as it always was. Answers what one reply used to - `ok`
-- and `windows` - or nil and why.
--
-- A window that opens or closes between two pages moves the rest by one;
-- the caller may then see one twice or miss one, until it asks again - and
-- the Deskbar, the one that watches, is told to.
--
function wmproto.windows(watch)
  local all, from, starting, updating, progress = {}, 1, nil, nil, nil

  while from do
    local reply, why = fs.send(wmproto.WM, { type = "windows", from = from,
                                             watch = (from == 1) and watch or nil })

    if not reply then return nil, why end
    if not reply.ok then return nil, reply.error end

    for _, w in ipairs(reply.windows or {}) do all[#all + 1] = w end

    -- What is starting (`docs/launching.html`), the same on every page.
    starting = starting or reply.starting
    -- And whether there is an update at login, the same on every page.
    updating = updating or reply.updating
    progress = progress or reply.update_progress
    from = tonumber(reply.more)
  end

  local update = updating and wmproto.updating()

  return { ok = true, windows = all, starting = starting or {},
           updating = update and update.updating or nil,
           update_progress = progress }
end

--
-- Every key the window manager answers, and a person's own (`docs/shortcuts.md`):
-- each row its chord, words, group, and for a Super key its action, its
-- default and whether it can be moved. Gathered from pages, as `windows` is.
--
function wmproto.shortcuts()
  local all, from = {}, 1

  while from do
    local reply, why = fs.send(wmproto.WM, { type = "shortcuts", from = from })

    if not reply then return nil, why end
    if not reply.ok then return nil, reply.error end

    for _, r in ipairs(reply.rows or {}) do all[#all + 1] = r end

    from = tonumber(reply.more)
  end

  return all
end

--
-- The pointer's movement with no button held, while `on` - for an
-- operation that follows the pointer until a click, as Blender's G does.
--
function wmproto.track(handle, on)
  return fs.send(wmproto.WM, { type = "track", window = handle, on = on and true or false })
end

--
-- **The pointer to this window alone, or given back** (`docs/quake3e.md`,
-- Q1): while it is had, the arrow stays still and the mouse's movement
-- comes as `{ type = "motion", dx, dy }` events, in screen pixels and with
-- no edge to stop it. The window manager grants it only to the window in
-- front and gives it back on Super, on a focus change and on close; each
-- way, a `{ type = "capture", on = ... }` event says which.
--
function wmproto.capture(handle, on)
  return fs.send(wmproto.WM, { type = "capture", window = handle, on = on and true or false })
end

--
-- Ask for events, blocking up to `wait_ticks` *scheduler* ticks.
--
-- Zero means "answer immediately, empty if there is nothing", which is what
-- `doom` wants: it drives its own frame clock and a block would be a stall.
-- Anything above zero is a real block, and the manager holds the reply -
-- the caller is a descheduled thread until then, costing nothing.
--
-- Returns whatever the manager replied, or nil when it has gone away, which
-- is the ordinary end of an application here.
--
--
-- **Windows whose band the kit draws** (one window chrome, step 2): a
-- direct window's header is drawn into the top of its surface by `ui.lua`,
-- which registers it here, and its events go through `band_events` - the
-- pointer moved up past the band, a press on it taken - before the
-- application, which polls with this as it always has, sees them.
--
wmproto.banded = {}

--
-- **Windows whose requests `poll` answers** (`ui.window`): every window the
-- kit made, so one that runs its own loop around `poll` - Mail, Groove,
-- Cafesa3D - answers `/Running/<name>` as one in `win:run` does, rather
-- than leaving whoever asked waiting for good.
--
wmproto.served = {}

--
-- **Events a script makes** (`window:click_at`), handed over with the next
-- the window polls for.
--
local injected = {}

function wmproto.inject(handle, ev)
  injected[handle] = injected[handle] or {}
  table.insert(injected[handle], ev)
end

local remember

function wmproto.poll(handle, wait_ticks)
  if handle then remember(handle) end
  if injected[handle] then wait_ticks = 0 end

  local reply = fs.send(wmproto.WM, {
    type = "poll",
    window = handle,
    wait_ticks = wait_ticks or 0,
  })

  for _, ev in ipairs(fs.confined and reply and reply.events or {}) do
    if ev.type == "drop" and ev.kind == "files" then use("/Kosmos/Libraries/panel.lua").given() end
  end

  local win = wmproto.banded[handle]

  if win and reply and reply.events then win:band_events(reply.events) end

  if injected[handle] and reply then
    reply.events = reply.events or {}
    for _, ev in ipairs(injected[handle]) do table.insert(reply.events, ev) end
    injected[handle] = nil
  end

  local asked = wmproto.served[handle]

  if asked and asked.control and asked.serve then asked:serve() end

  return reply
end

--
-- The clipboard.
--
-- **Held by the window manager**, for the reason it holds the screen: a
-- clipboard is shared between programs that cannot reach each other, so it
-- belongs to the one process both of them already talk to. No global name
-- and no shared page - an application that was not given `/Running/wm` has
-- no clipboard, which is the right answer rather than a missing feature.
--
-- **The bytes travel in a region** (`docs/clipboard.md` C1), whatever the
-- size: a copy hands the window manager a region to copy from, and a paste
-- asks the size, makes a region that fits and hands it over to be filled.
-- There is no cap but the machine's - the message-shaped clipboard held
-- 1900 bytes, because a message holds 2048.
--
-- **A request names this process's windows**, every one it has polled, so
-- the window manager can tell a paste a person made from a program in the
-- background reading what was copied (`wm.lua`, *The clipboard.*).
-- `wmproto.CLIPBOARD`, the door lent to `kosmos: needs clipboard`, is used
-- when this process was lent it.
--
-- `copy(text)` and `paste()` are what they always were: text in, text out.
-- `copy` says how many bytes were taken and that none were left behind -
-- `#text, 0` - or nil and why. `paste` is "" when nothing is copied, and
-- nil and why when the window manager would not let this process read.
--
wmproto.CLIPBOARD = "/Running/wm/clipboard"

local mine = {}                -- the handles this process has polled, newest last

remember = function(handle)
  for i = #mine, 1, -1 do
    if mine[i] == handle then return end
  end

  mine[#mine + 1] = handle

  if #mine > 32 then table.remove(mine, 1) end
end

-- Where a clipboard request goes: the lent door, or the window manager.
local function clip_door()
  -- Asked once: only the lent door answers `clip_door`, and without the
  -- door the name falls to `/Running/wm`, which does not.
  if wmproto.lent == nil then
    local ok, r = pcall(fs.send, wmproto.CLIPBOARD, { type = "clip_door" })

    wmproto.lent = ok and type(r) == "table" and r.door == true
  end

  return wmproto.lent and wmproto.CLIPBOARD or wmproto.WM
end

local function regions() return use("/Kosmos/Libraries/regions.lua") end

--
-- `copy_kinds{ text = "...", picture = surface, files = { paths } or "a\nb",
-- cut = true }`: one copy holding each kind given, laid out in one region -
-- the picture first, at the start of a page, as gfx's pixels; then the text;
-- then the files, a path a line. The bytes taken, or nil and why.
--
function wmproto.copy_kinds(what)
  local kinds, finish = {}, 0
  local picture, pw, ph = what.picture, nil, nil

  if picture then
    pw, ph = picture:size()
    kinds[#kinds + 1] = { kind = "picture", at = 0, bytes = pw * ph * 4, w = pw, h = ph }
    finish = pw * ph * 4
  end

  local text = what.text ~= nil and tostring(what.text) or nil
  local files = what.files

  if type(files) == "table" then files = table.concat(files, "\n") end

  if text then
    kinds[#kinds + 1] = { kind = "text", at = finish, bytes = #text }
    finish = finish + #text
  end

  if files then
    files = tostring(files)
    kinds[#kinds + 1] = { kind = "files", at = finish, bytes = #files, cut = what.cut == true }
    finish = finish + #files
  end

  if #kinds == 0 then return nil, "nothing to copy" end

  local R = regions()
  local r, why = (picture and R.make or R.unmapped)(math.max(1, finish))

  if not r then return nil, why end

  if picture then
    gfx.wrap{ at = r.at, w = pw, h = ph }:blit(picture, 0, 0, pw, ph, 0, 0)
  end

  if text and #text > 0 then sys.region_write(r.cap, kinds[picture and 2 or 1].at, text) end
  if files and #files > 0 then sys.region_write(r.cap, kinds[#kinds].at, files) end

  -- The capability goes with the message and is the window manager's from
  -- there; this process's own is given back either way.
  -- `fs.send` answers a refusal with nil and the window manager's why.
  local ok, reply, refused = pcall(fs.send, clip_door(),
                               { type = "clip_put", kinds = kinds, windows = mine,
                                 secret = what.secret or nil }, r.cap)

  R.free(r)

  if not ok then return nil, tostring(reply) end
  if not reply then return nil, refused or "the window manager did not answer" end

  return reply.bytes, reply.serial
end

function wmproto.copy(text)
  text = tostring(text or "")

  local bytes, why = wmproto.copy_kinds{ text = text }

  if not bytes then return nil, why end

  return #text, 0
end

--
-- What the clipboard holds now: `{ kinds = "text picture", sizes = { text =
-- n, ... }, serial = n }`, the same as the `clipboard` event a window is
-- posted when it changes. For a window that opened after the last copy.
--
function wmproto.clip_kinds()
  local ok, reply = pcall(fs.send, clip_door(), { type = "clip_kinds" })

  return ok and reply and reply.ok and reply or nil
end

--
-- `paste_into(kind)`: a kind of what was copied. Text and files as a string,
-- "" when there is none; a picture as `{ surface, region, w, h }`, its
-- pixels in a region of this process's to free with `regions.free` when the
-- surface is done with - or nil when there is none. Nil and why when the
-- window manager would not let this process read.
--
function wmproto.paste_into(kind)
  kind = kind or "text"

  local R = regions()

  -- Twice at most: a copy can land between the size and the bytes.
  for _ = 1, 2 do
    local ok, size, refused = pcall(fs.send, clip_door(), { type = "clip_size", kind = kind })

    if not ok then return nil, tostring(size) end
    if not size then return nil, refused or "the window manager did not answer" end

    if not size.bytes then
      if kind == "picture" then return nil end
      return ""
    end

    local r, why = (kind == "picture" and R.make or R.unmapped)(math.max(1, size.bytes))

    if not r then return nil, why end

    local sent, got, failed = pcall(fs.send, clip_door(),
                                    { type = "clip_get", kind = kind, windows = mine }, r.cap)

    if not sent or not got then
      R.free(r)

      -- A copy landed between the size and the bytes: asked again.
      if sent and tostring(failed):find("more than that region", 1, true) then goto again end

      return nil, sent and (failed or "the window manager did not answer") or tostring(got)
    end

    if got.ok and kind == "picture" and got.bytes and got.bytes > 0 then
      return { surface = gfx.wrap{ at = r.at, w = got.w, h = got.h },
               region = r, w = got.w, h = got.h }
    end

    if got.ok then
      local text = (got.bytes or 0) > 0 and sys.region_read(r.cap, 0, got.bytes) or ""

      R.free(r)

      if kind == "picture" then return nil end
      if kind == "files" and fs.confined then use("/Kosmos/Libraries/panel.lua").given() end
      return text, got.cut
    end

    R.free(r)

    ::again::
  end

  return nil, "the clipboard kept changing"
end

-- A picture from `paste_into`, as a PNG's bytes, its region freed; or nil
-- and why. It takes a moment: from `win:soon`, never in the key's handler.
function wmproto.picture_png(got)
  local ok, png = pcall(gfx.encode_png, got.surface)

  regions().free(got.region)

  if not ok then return nil, tostring(png) end
  return png
end

-- Whether the clipboard holds a picture and no text beside it.
function wmproto.only_picture()
  local held = wmproto.clip_kinds()
  local kinds = " " .. tostring(held and held.kinds or "") .. " "

  return kinds:find(" picture ", 1, true) ~= nil and not kinds:find(" text ", 1, true)
end

function wmproto.paste()
  return wmproto.paste_into("text")
end

--------------------------------------------------------------------------
-- **The screen, lent** (`wm.lua`, `remote`): `/Running/wm/remote`, which
-- the window manager mounts only in a program it launches whose header says
-- `kosmos: needs desktop`. The window manager owns every pixel, so the
-- screen is asked of it, never read from the framebuffer: a region of this
-- process the screen's size, handed over, and filled with each frame as it
-- is composed. `screenshot` and `vncd` each made that handshake by hand.
--------------------------------------------------------------------------

wmproto.REMOTE = "/Running/wm/remote"

-- What a press is refused with while a person is asked whether it may be
-- made (`wm/consent.lua`); `automate.lua` waits and tries again.
wmproto.ASKING = "Kosmos is waiting for a person's answer"

--
-- A copy of the screen, not yet watched: `{ w, h, cap, at, surface }` -
-- `surface` the region's pixels to read - or nil, why, and whether the
-- desktop lent its screen at all, which is when a caller has something to
-- add about where it must be started from. The window manager says the
-- size first, and the region is made to it.
--
--
-- **The clipboard's notice over a window that runs its own loop**
-- (`docs/clipboard.md`): the window manager draws the kit's plate over
-- `handle`, saying `text`, for a second and a half. Taken only for a window
-- just sent an edit intent, or pressed in, within the second - so nobody
-- writes over another program's window.
--
function wmproto.notice(handle, text)
  return fs.send(wmproto.WM, { type = "clip_notice", window = handle,
                               text = tostring(text):sub(1, 80) })
end

function wmproto.screen()
  local size = fs.send(wmproto.REMOTE, { type = "watch" })

  if type(size) ~= "table" or not size.w then
    return nil, "the desktop did not lend its screen", false
  end

  local copy, why = use("/Kosmos/Libraries/regions.lua").make(size.bytes)

  if not copy then return nil, "no memory for a copy of the screen: " .. tostring(why), true end

  return { w = size.w, h = size.h, cap = copy.cap, at = copy.at, watching = false,
           surface = gfx.wrap{ at = copy.at, w = size.w, h = size.h } }
end

--
-- **Watched**: the copy handed to the window manager, which fills it whole
-- at once and then with every frame. True, or nil and why. It lets the copy
-- go by itself when nobody has asked `watched` for five seconds, and then
-- this is asked again with the same copy. Others may watch at the same
-- time (`docs/screenrecord.md`, R2); the number the window manager answers
-- with, kept in `screen.number`, says which copy is this one.
--
function wmproto.watch(screen, opts)
  local r = fs.send(wmproto.REMOTE, { type = "watch", arrow = opts and opts.arrow },
                    screen.cap)

  if type(r) ~= "table" or not r.ok then
    return nil, "the desktop would not share its screen: "
                .. tostring(type(r) == "table" and r.error or r)
  end

  screen.watching = true
  screen.number = r.number
  screen.clean = r.clean ~= false
  return true
end

--
-- Waits until a copy asked for without the arrow has its pass without it:
-- a frame or two. True when it is clean.
--
function wmproto.settle(screen)
  for _ = 1, 100 do
    if screen.clean then return true end

    local r = fs.send(wmproto.REMOTE, { type = "watched", number = screen.number })

    if type(r) ~= "table" or not r.ok then return false end
    screen.clean = r.clean ~= false
    if not screen.clean then sys.sleep(1) end
  end

  return screen.clean
end

--
-- **Let go**, by a watcher done with the screen - `screenshot`, once it has
-- its picture - so the window manager stops copying into it now rather
-- than five seconds on. The copy itself is still this process's.
--
function wmproto.unwatch(screen)
  if screen.watching then
    fs.send(wmproto.REMOTE, { type = "unwatch", number = screen.number })
  end

  screen.watching = false
end

--
-- **A part of the screen chosen by a person** over `screen`'s copy, which
-- is frozen while they choose (`wm/choose.lua`). Call it after `unwatch`,
-- so the copy is the screen at the key. `opts.mode` is "region" or
-- "window"; `opts.x`, `y`, `w`, `h` offer a region to start from. Waits
-- for the choice: `{ mode, x, y, w, h }`, or nil and why.
--
function wmproto.choose(screen, opts)
  opts = opts or {}

  local r, why = fs.send(wmproto.REMOTE, { type = "choose", mode = opts.mode, x = opts.x, y = opts.y,
                                           w = opts.w, h = opts.h }, screen.cap)

  if type(r) ~= "table" or not r.ok then
    return nil, tostring(why or (type(r) == "table" and r.error) or r)
  end

  return r
end

--
-- The rectangles that changed since last asked, each `{ x, y, w, h }`; nil
-- when the window manager has let the copy go, which `screen.watching`
-- then says too.
--
function wmproto.watched(screen)
  local r, why = fs.send(wmproto.REMOTE, { type = "watched", number = screen.number })

  --
  -- **Let go only when the window manager says so.** Any failure used to
  -- mean "watch again", and watching again is the whole screen copied: when
  -- `watched` itself failed (a rectangle it could not pack, the M700, 8
  -- October), every pass became a full copy. Now only "nobody is watching"
  -- is a copy let go; anything else is said once and the copy kept.
  --
  if type(r) ~= "table" or type(r.rects) ~= "string" then
    if why == "nobody is watching" or not screen.watching then
      screen.watching = false
      return nil
    end

    if screen.said ~= why then
      screen.said = why
      print("wmproto: couldn't get the screen's changes: " .. tostring(why))
    end

    return {}
  end

  screen.copy = r.copy                  -- the clipboard's number, for `vncd`

  local list = {}

  for at = 1, #r.rects - 7, 8 do
    local x, y, w, h = string.unpack(">I2I2I2I2", r.rects, at)
    list[#list + 1] = { x, y, w, h }
  end

  return list
end

return wmproto
