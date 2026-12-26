-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- cropframe: the frame laid over a picture to crop it (`docs/photos.md` V6).
--
-- The picture is turned about its middle by `angle` degrees and the frame
-- stays upright over it. `x`, `y` is the frame's middle from the picture's,
-- in the picture's pixels. The frame is always wholly inside the picture.
-- Sums only: `tools/test_cropframe.lua` holds them on the Mac.

local cropframe = {}

cropframe.LEAST = 16             -- the smallest side of a frame

local Frame = {}
Frame.__index = Frame

local ACROSS = { 2, 1, 4, 3, 6, 5, 8, 7 }
local RIGHT = { 6, 7, 8, 5, 2, 3, 4, 1 }

-- A frame around the whole of a picture `w` by `h`.
function cropframe.new(w, h)
  local f = setmetatable({ pw = w, ph = h, was_w = w, was_h = h, orientation = 1 }, Frame)

  f:reset()
  return f
end

-- As it began: the whole picture, not turned, no ratio kept.
function Frame:reset()
  self.pw, self.ph, self.orientation = self.was_w, self.was_h, 1
  self.angle, self.x, self.y = 0, 0, 0
  self.w, self.h = self.pw, self.ph
  self.full_w, self.full_h = self.w, self.h
  self.ratio, self.kept = nil, nil
end

-- The frame a `cut` said, which may have been rounded a little past the
-- picture. False, and the frame as it began, when it is not one of this
-- picture's.
function Frame:load(cut)
  local numbers = true

  for _, k in ipairs{ "angle", "x", "y", "w", "h" } do
    local v = tonumber(cut[k])

    numbers = numbers and v ~= nil and v == v and math.abs(v) < 1e6
  end

  self:reset()

  if not numbers or not RIGHT[cut.orientation] or cut.w < 1 or cut.h < 1 or math.abs(cut.angle) > 45 then
    return false
  end

  if cut.orientation >= 5 then self.pw, self.ph = self.ph, self.pw end

  self.orientation, self.angle, self.x, self.y = cut.orientation, cut.angle, cut.x, cut.y

  local k = self:share(cut.w, cut.h, 1)

  if k * math.min(cut.w, cut.h) < math.min(cut.w, cut.h) - 2 then
    self:reset()
    return false
  end

  self.w, self.h = cut.w * k, cut.h * k
  self.full_w, self.full_h = self.w, self.h
  return true
end

-- Whether anything would be cut or turned.
function Frame:changed()
  return self.angle ~= 0 or self.orientation ~= 1 or self.w ~= self.pw or self.h ~= self.ph
end

local function sums(f)
  local a = math.rad(f.angle)

  return math.cos(a), math.sin(a)
end

-- A point of the turned picture in the picture before its turn.
local function unturned(f, x, y)
  local c, s = sums(f)

  return c * x + s * y, c * y - s * x
end

-- How far a frame `w` by `h` reaches along the picture's own sides.
local function reach(f, w, h)
  local c, s = sums(f)

  c, s = math.abs(c), math.abs(s)
  return (w * c + h * s) / 2, (w * s + h * c) / 2
end

local NEAR = 1e-6

local function inside(f, x, y, w, h)
  local px, py = unturned(f, x, y)
  local rx, ry = reach(f, w, h)

  return math.abs(px) + rx <= f.pw / 2 + NEAR and math.abs(py) + ry <= f.ph / 2 + NEAR
end

function Frame:inside() return inside(self, self.x, self.y, self.w, self.h) end

-- The largest share, at most `most`, of `w` by `h` that fits about the
-- frame's middle.
local function share(f, w, h, most)
  local px, py = unturned(f, f.x, f.y)
  local rx, ry = reach(f, w, h)

  return math.max(0, math.min(most, (f.pw / 2 - math.abs(px)) / rx, (f.ph / 2 - math.abs(py)) / ry))
end

Frame.share = share

-- A point of the picture before its turn, in the turned one.
local function turned(f, px, py)
  local c, s = sums(f)

  return c * px - s * py, s * px + c * py
end

-- The picture turned to `angle`, -45 to 45, with the frame's middle on the
-- same spot of it. The frame shrinks when it has to, and grows back to the
-- size it was drawn at when it can.
function Frame:turn_to(angle)
  local px, py = unturned(self, self.x, self.y)

  self.angle = math.max(-45, math.min(45, angle))
  self.x, self.y = turned(self, px, py)

  local k = share(self, self.full_w, self.full_h, 1)

  self.w, self.h = self.full_w * k, self.full_h * k
end

-- The frame moved, as far as the picture goes.
function Frame:move(dx, dy)
  local px, py = unturned(self, self.x + dx, self.y + dy)
  local rx, ry = reach(self, self.w, self.h)
  local mx, my = math.max(0, self.pw / 2 - rx), math.max(0, self.ph / 2 - ry)

  px, py = math.max(-mx, math.min(mx, px)), math.max(-my, math.min(my, py))
  self.x, self.y = turned(self, px, py)
end

-- A ratio kept from now on, or nil for none. The frame becomes the largest
-- of that ratio about its middle.
function Frame:keep_ratio(ratio, name)
  self.ratio, self.kept = ratio, name

  if ratio then
    local k = share(self, ratio, 1, math.huge)

    self.w, self.h = ratio * k, k
    self.full_w, self.full_h = self.w, self.h
  end
end

-- The ratio on its side.
function Frame:turn_ratio()
  if self.ratio then self:keep_ratio(1 / self.ratio, self.kept) end
end

-- Which part of the frame is at `x`, `y`, within `near`: "tl", "t", "tr",
-- "r", "br", "b", "bl", "l", "in", or nil outside it.
function Frame:part(x, y, near)
  local l, r = self.x - self.w / 2, self.x + self.w / 2
  local t, b = self.y - self.h / 2, self.y + self.h / 2

  if x < l - near or x > r + near or y < t - near or y > b + near then return nil end

  local v = math.abs(y - t) <= near and "t" or math.abs(y - b) <= near and "b" or ""
  local h = math.abs(x - l) <= near and "l" or math.abs(x - r) <= near and "r" or ""

  return v .. h ~= "" and v .. h or "in"
end

-- The largest step from the frame towards the sides l, t, r, b that is still
-- inside the picture. The picture has no hollows, so halving finds it.
local function towards(f, l, t, r, b)
  local l0, r0 = f.x - f.w / 2, f.x + f.w / 2
  local t0, b0 = f.y - f.h / 2, f.y + f.h / 2

  local function at(k)
    local nl, nr = l0 + (l - l0) * k, r0 + (r - r0) * k
    local nt, nb = t0 + (t - t0) * k, b0 + (b - b0) * k

    return (nl + nr) / 2, (nt + nb) / 2, nr - nl, nb - nt
  end

  local low, high = 0, 1

  if not inside(f, at(1)) then
    for _ = 1, 40 do
      local mid = (low + high) / 2

      if inside(f, at(mid)) then low = mid else high = mid end
    end
  else
    low = 1
  end

  f.x, f.y, f.w, f.h = at(low)
end

-- A corner or a side of the frame taken to `x`, `y`; the ones across from it
-- stay. A kept ratio is kept.
function Frame:drag(part, x, y)
  local l, r = self.x - self.w / 2, self.x + self.w / 2
  local t, b = self.y - self.h / 2, self.y + self.h / 2
  local least = cropframe.LEAST
  local left, right = part:find("l") ~= nil, part:find("r") ~= nil
  local top, bottom = part:find("^t") ~= nil, part:find("^b") ~= nil

  if left then l = math.min(x, r - least) elseif right then r = math.max(x, l + least) end
  if top then t = math.min(y, b - least) elseif bottom then b = math.max(y, t + least) end

  if self.ratio then
    local w, h = r - l, b - t

    -- A side sets the other side's length; a corner takes the longer.
    if not (left or right) or ((top or bottom) and h * self.ratio > w) then
      w = h * self.ratio
    end

    w = math.max(w, least, least * self.ratio)
    h = w / self.ratio

    if left then l = r - w elseif right then r = l + w else
      l, r = self.x - w / 2, self.x + w / 2
    end

    if top then t = b - h elseif bottom then b = t + h else
      t, b = self.y - h / 2, self.y + h / 2
    end

    towards(self, l, t, r, b)
  else
    -- One way and then the other, so a corner at the picture's edge still
    -- slides along it.
    towards(self, l, self.y - self.h / 2, r, self.y + self.h / 2)
    towards(self, self.x - self.w / 2, t, self.x + self.w / 2, b)
  end

  self.full_w, self.full_h = self.w, self.h
end

-- The picture and its frame turned a quarter "left" or "right", or flipped
-- "across" or "over".
function Frame:turn(how)
  if how == "left" then
    for _ = 1, 3 do self:turn("right") end
  elseif how == "over" then
    self:turn("across")
    self:turn("right")
    self:turn("right")
  elseif how == "across" then
    self.orientation = ACROSS[self.orientation]
    self.x, self.angle = -self.x, -self.angle
  elseif how == "right" then
    self.orientation = RIGHT[self.orientation]
    self.x, self.y = -self.y, self.x
    self.pw, self.ph = self.ph, self.pw
    self.w, self.h = self.h, self.w
    self.full_w, self.full_h = self.full_h, self.full_w
    self.ratio = self.ratio and 1 / self.ratio
  end
end

-- What to cut, in whole pixels: the size, rounded down when the picture is
-- straightened so that it stays inside, and the middle placed so that at an
-- angle of 0 the frame begins on a pixel.
function Frame:cut()
  local up = self.angle == 0 and 0.5 or 1e-6
  local w = math.max(1, math.min(self.pw, math.floor(self.w + up)))
  local h = math.max(1, math.min(self.ph, math.floor(self.h + up)))
  local x, y = self.x, self.y

  if self.angle == 0 then
    local l = math.floor(self.pw / 2 + x - w / 2 + 0.5)
    local t = math.floor(self.ph / 2 + y - h / 2 + 0.5)

    l, t = math.max(0, math.min(self.pw - w, l)), math.max(0, math.min(self.ph - h, t))
    x, y = l + w / 2 - self.pw / 2, t + h / 2 - self.ph / 2
  end

  return { orientation = self.orientation, angle = self.angle, x = x, y = y,
           w = math.tointeger(w), h = math.tointeger(h) }
end

return cropframe
