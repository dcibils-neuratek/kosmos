-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A sandbox's screen in a window** (`docs/androidapp.md` 2.3): the
-- guest's frames drawn from its screen region, the picture following the
-- window's size, and keys, the pointer and the wheel carried into the guest
-- through the region's input ring (`user/include/vmmscreen.h`). The Linux
-- window and Android on Kosmos both draw their guest with it.
--
--   local screen = sandboxscreen.new{ w = 1024, h = 768, top = L.head,
--                                     most_w = 1920, most_h = 1080,
--                                     touch = false, name = "linux" }
--   screen:attach(region)            once the sandbox has started
--   screen:tick()                    every pass, before the events
--   screen:show(win, draw_all)       every pass: the frames that changed
--   screen:event(ev)                 a mouse, wheel or key event; true if taken
--   screen:follow(w, h)              the window resized
--   screen:blit(surface)             the whole picture, for a whole frame

local sandboxscreen = {}
local Screen = {}
Screen.__index = Screen

local INPUT_AT, KEYBOARD, TABLET = 1024, 0, 1
local EV_SYN, EV_KEY, EV_REL, EV_ABS = 0, 1, 2, 3
local BUTTON = { left = 0x110, right = 0x111, middle = 0x112 }
local BTN_TOUCH = 0x14a

-- A wheel's notch on a touchscreen: a drag of NOTCH pixels, STEP a pass.
local NOTCH, STEP = 96, 16

local hz = (sys.info() or {}).counter_hz or 62500000

-- A screen for a picture `w` by `h` at `top` in its window. `most_w` and
-- `most_h` are the largest it may grow to, `touch` makes the pointer a
-- finger, and `name` begins what it says: with `tell`, where the picture
-- is and each second's frames, and with `keys`, each key it is given.
function sandboxscreen.new(o)
  return setmetatable({
    sw = o.w, sh = o.h, top = o.top or 0,
    most_w = math.max(o.w, o.most_w or o.w), most_h = math.max(o.h, o.most_h or o.h),
    touch = o.touch == true, name = o.name or "screen",
    tell = o.tell == true, keys = o.keys == true,
    region = nil, picture = nil, live = false, sized = 0,
    last = -1, whole = 2, drew_at = 0, prev = { 0, 0, 0, 0 },
    -- Events the ring had no room for, in order: [first, after).
    waiting = {}, first = 1, after = 1, held = 0,
    touching = false, swipe = nil,
    meter = { seen = -1, frames = 0, last_at = nil, gap = 0, key_at = nil,
              keys = {}, second_at = 0 },
  }, Screen)
end

-- Takes the sandbox's screen region once it has started.
function Screen:attach(region)
  self.region, self.live = region, true
  self.picture = gfx.wrap{ at = region.at + 4096, w = region.width, h = region.height,
                           region = region.cap, offset = 4096 }
  self.last, self.whole = -1, 2
end

-- The sandbox stopped: nothing more goes into the ring.
function Screen:stopped()
  self.live = false
  self.waiting, self.first, self.after = {}, 1, 1
end

-- Gives the region back, before a new sandbox makes another.
function Screen:release()
  if self.region then sys.release(self.region.cap) end
  self.region, self.picture = nil, nil
  self:stopped()
end

-- The whole picture drawn twice more, once into each surface.
function Screen:redraw()
  self.whole = 2
end

--------------------------------------------------------------------------
-- Keys and the pointer, into the ring.
--------------------------------------------------------------------------

-- **Held, not lost, when the ring is full** (`testing.md` 18.655): the ring
-- holds 128 events and a key is four, so text typed at full speed filled it
-- and the rest was dropped. What does not fit waits here and goes as the
-- ring empties.
function Screen:drain()
  while self.first < self.after do
    if not (self.region and self.live) then
      self.waiting, self.first, self.after = {}, 1, 1
      return
    end

    if not sys.ring_push(self.region.cap, INPUT_AT, self.waiting[self.first]) then return end

    self.waiting[self.first] = nil
    self.first = self.first + 1
  end

  self.waiting, self.first, self.after = {}, 1, 1
end

function Screen:push(device, type, code, value)
  if not (self.region and self.live) then return end

  local event = string.pack("<I2I2I2I2I4I4", device, type, code, 0, value & 0xffffffff, 0)

  if self.first < self.after or not sys.ring_push(self.region.cap, INPUT_AT, event) then
    self.waiting[self.after] = event
    self.after = self.after + 1
    self.held = self.held + 1
  end
end

-- A key going down or up, in evdev's numbering.
function Screen:key(code, down)
  if down and self.region and self.live and not self.meter.key_at then
    self.meter.key_at = sys.ticks()
  end

  self:push(KEYBOARD, EV_KEY, code, down and 1 or 0)
  self:push(KEYBOARD, EV_SYN, 0, 0)
end

-- Places the pointer at a window position, as the tablet's 0 to 32767.
-- Returns false outside the picture.
function Screen:point(x, y)
  local px, py = x, y - self.top

  if px < 0 or py < 0 or px >= self.sw or py >= self.sh then return false end

  self:push(TABLET, EV_ABS, 0, px * 32767 // (self.sw - 1))
  self:push(TABLET, EV_ABS, 1, py * 32767 // (self.sh - 1))
  return true
end

-- **The wheel as a finger** (`docs/android.md`): a touchscreen has no
-- wheel, so a notch is a drag over a few passes, held still a tenth of a
-- second before the finger lifts, which Android scrolls by without a fling.
function Screen:lift()
  self:push(TABLET, EV_KEY, BTN_TOUCH, 0)
  self:push(TABLET, EV_SYN, 0, 0)
  self.swipe = nil
end

function Screen:wheel(x, y, n)
  if not self.swipe then
    if not self:point(x, y) then return end
    self:push(TABLET, EV_KEY, BTN_TOUCH, 1)
    self:push(TABLET, EV_SYN, 0, 0)
    self.swipe = { x = x, y = y, left = 0, at = 0 }
  end

  -- A turn away from the person moves the finger down, which scrolls up.
  self.swipe.left, self.swipe.still = self.swipe.left + n * NOTCH, nil
end

-- A step of the drag every sixtieth of a second, then the finger lifted.
function Screen:swiping()
  local swipe, t = self.swipe, sys.ticks()

  if not swipe or t - swipe.at < hz // 60 then return end
  swipe.at = t

  if swipe.left ~= 0 then
    local d = math.max(-STEP, math.min(STEP, swipe.left))

    swipe.left = swipe.left - d
    if self:point(swipe.x, swipe.y + d) then
      swipe.y = swipe.y + d
      self:push(TABLET, EV_SYN, 0, 0)
    else
      swipe.left = 0
    end
  elseif not swipe.still then
    swipe.still = t
  elseif t - swipe.still >= hz // 10 then
    self:lift()
  end
end

-- A mouse, wheel or key event of the window's, carried into the guest.
-- Returns true if it was one of those.
function Screen:event(ev)
  if ev.type == "mouse" and not ev.menu and self.touch then
    -- A left press is a finger down, a move while it is held a drag.
    if ev.action == "press" and self.swipe then self:lift() end

    if ev.action == "press" and (ev.button or "left") == "left" and self:point(ev.x or 0, ev.y or 0) then
      self.touching = true
      self:push(TABLET, EV_KEY, BTN_TOUCH, 1)
      self:push(TABLET, EV_SYN, 0, 0)
    elseif self.touching and ev.action == "release" then
      self.touching = false
      self:point(ev.x or 0, ev.y or 0)
      self:push(TABLET, EV_KEY, BTN_TOUCH, 0)
      self:push(TABLET, EV_SYN, 0, 0)
    elseif self.touching and self:point(ev.x or 0, ev.y or 0) then
      self:push(TABLET, EV_SYN, 0, 0)
    end
  elseif ev.type == "mouse" and not ev.menu then
    if self:point(ev.x or 0, ev.y or 0) and (ev.action == "press" or ev.action == "release") then
      self:push(TABLET, EV_KEY, BUTTON[ev.button or "left"] or BUTTON.left,
                ev.action == "press" and 1 or 0)
    end
    self:push(TABLET, EV_SYN, 0, 0)
  elseif ev.type == "wheel" and self.touch then
    if not self.touching then self:wheel(ev.x or 0, ev.y or 0, ev.n or 0) end
  elseif ev.type == "wheel" then
    if self:point(ev.x or 0, ev.y or 0) then
      self:push(TABLET, EV_REL, 8, ev.n or 0)
      self:push(TABLET, EV_SYN, 0, 0)
    end
  elseif ev.type == "rawkey" and ev.code then
    if self.keys then
      print(("%s: key %d %s, %d held so far"):format(self.name, ev.code,
            ev.down and "down" or "up", self.held))
    end
    self:key(ev.code, ev.down)
  else
    return false
  end

  return true
end

--------------------------------------------------------------------------
-- The picture.
--------------------------------------------------------------------------

-- The picture for a window `w` by `h`: its width a multiple of 16, inside
-- the room the region has. The monitor tells the guest its display changed.
-- Returns true if the picture's size changed.
function Screen:follow(w, h)
  local nw = math.max(64, math.min(self.most_w, w // 16 * 16))
  local nh = math.max(64, math.min(self.most_h, h - self.top))

  self.whole = 2
  if nw == self.sw and nh == self.sh then return false end

  self.sw, self.sh = nw, nh

  if self.region then
    local cap = self.region.cap

    sys.region_write(cap, 4, string.pack("<I4I4I4", nw, nh, nw * 4))
    self.sized = self.sized + 1
    sys.region_write(cap, 48, string.pack("<I4", self.sized))
    self.picture = gfx.wrap{ at = self.region.at + 4096, w = nw, h = nh, region = cap, offset = 4096 }
  end

  if self.tell then print(("%s: size %dx%d"):format(self.name, nw, nh)) end
  return true
end

-- How many frames the monitor has laid in, or -1 with no region.
function Screen:frames()
  local head = self.region and sys.region_read(self.region.cap, 16, 4)

  return head and string.unpack("<I4", head) or -1
end

-- The whole picture into `surface`, under the header.
function Screen:blit(surface)
  if self.picture then surface:blit(self.picture, 0, 0, self.sw, self.sh, 0, self.top) end
end

-- **How the guest feels, measured** (`docs/linux.md` L6a): each second, the
-- frames handed over, the longest wait between two while it drew, and the
-- time from each key to the next frame - said with `tell`. A frame after a
-- key may be a cursor's blink, so the key's time is an upper bound.
local function measure(self, now)
  local meter, t = self.meter, sys.ticks()

  if self.live and meter.seen >= 0 and now > meter.seen then
    if meter.last_at and t - meter.last_at < hz then
      meter.gap = math.max(meter.gap, t - meter.last_at)
    end

    if meter.key_at then
      if t - meter.key_at < 2 * hz then
        meter.keys[#meter.keys + 1] = (t - meter.key_at) * 1000 // hz
      end
      meter.key_at = nil
    end

    meter.frames, meter.last_at = meter.frames + (now - meter.seen), t
  end

  meter.seen = self.live and now or -1

  if t - meter.second_at >= hz then
    if self.tell and (meter.frames > 0 or #meter.keys > 0) then
      table.sort(meter.keys)
      print(("%s: meter fps=%d gap=%d keys=%s"):format(self.name, meter.frames,
            meter.gap * 1000 // hz, table.concat(meter.keys, ",")))
    end

    meter.frames, meter.gap, meter.keys, meter.second_at = 0, 0, {}, t
  end
end

-- A pass's work before the events: the wheel's drag, the held events, and
-- the meter. Returns the monitor's count of frames.
function Screen:tick()
  local now = self.live and self:frames() or self.last

  self:swiping()
  self:drain()
  measure(self, now)
  return now
end

-- **At most sixty times a second, and only what changed** (the M700, 15
-- October 2026: the whole 3 MB handed over at every flush held a core). The
-- monitor keeps the rectangle flushed since the window last cleared it; this
-- draws that and the one drawn before, since a commit flips two surfaces.
-- `whole` draws the window entire, header and all, when it is owed.
function Screen:show(win, whole)
  local now = self.live and self:frames() or self.last

  if not self.region or (now == self.last and self.whole == 0)
     or sys.ticks() - self.drew_at < hz // 60 then
    return
  end

  if self.tell and self.last <= 0 and now > 0 then
    print(("%s: picture at %d,%d, %dx%d; frames %d"):format(self.name, win.origin_x,
          win.origin_y + self.top, self.sw, self.sh, now))
  end

  local cap = self.region.cap
  local _, _, x, y, w, h = string.unpack("<I4I4I4I4I4I4", sys.region_read(cap, 16, 24))

  sys.region_write(cap, 52, string.pack("<I4", now))
  self.last, self.drew_at = now, sys.ticks()

  if self.whole > 0 or w == 0 then
    self.whole = math.max(0, self.whole - 1)
    whole()
  else
    local prev = self.prev
    local ux, uy = math.max(0, math.min(x, prev[1])), math.max(0, math.min(y, prev[2]))
    local ur = math.min(self.sw, math.max(x + w, prev[1] + prev[3]))
    local ub = math.min(self.sh, math.max(y + h, prev[2] + prev[4]))

    if ur > ux and ub > uy then
      win:surface():blit(self.picture, ux, uy, ur - ux, ub - uy, ux, self.top + uy)
      win:commit{ x = ux, y = self.top + uy, w = ur - ux, h = ub - uy }
    end
  end

  self.prev = { x, y, w, h }
end

return sandboxscreen
