-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- picturezoom: a picture zoomed and moved in a view.
--
--   local zoom = use("/Kosmos/Libraries/picturezoom.lua")
--   local z = zoom.new(function() return view.w, view.h end)
--   z:set(4032, 3024)          -- a picture's size; it is shown to fit
--   z:step(1, x, y)            -- in once, about a point of the view
--   z:draw(g, "/Home/a.jpg")   -- the part in view, one command
--
-- `scale` is 1 at a pixel for a pixel, `fit` whether the whole picture is
-- shown, and `cx`, `cy` the picture's pixel at the view's middle. The sums
-- are `photos.lua`'s. Photo Viewer and Preview use it.

local photos = use("/Kosmos/Libraries/photos.lua")

local picturezoom = {}

local Zoom = {}
Zoom.__index = Zoom

-- `box` answers the view's width and height now. `margin` is kept clear around
-- a picture shown to fit.
function picturezoom.new(box, margin)
  return setmetatable({ box = box, margin = margin or 0, iw = 0, ih = 0, scale = 1, fit = true, cx = 0, cy = 0 }, Zoom)
end

function Zoom:set(iw, ih)
  self.iw, self.ih = iw, ih
  self:to_fit()
end

function Zoom:to_fit()
  local vw, vh = self.box()

  self.fit = true
  self.scale = photos.fit_scale(self.iw, self.ih, vw - 2 * self.margin, vh - 2 * self.margin)
  self.cx, self.cy = self.iw / 2, self.ih / 2
end

function Zoom:clamp(cx, cy)
  self.cx, self.cy = photos.clamp(cx, cy, self.scale, self.iw, self.ih, self.box())
end

-- To `to`, about the view's point (px, py), or its middle.
function Zoom:to(to, px, py)
  local cx, cy = self.cx, self.cy

  to = math.max(photos.ZOOMS[1], math.min(photos.ZOOMS[#photos.ZOOMS], to))
  if px then cx, cy = photos.zoom_about(cx, cy, self.scale, to, px, py, self.box()) end

  self.scale, self.fit = to, false
  self:clamp(cx, cy)
end

function Zoom:step(way, px, py) self:to(photos.zoom_step(self.scale, way), px, py) end

function Zoom:percent() return math.floor(self.scale * 100 + 0.5) end

-- Whether the picture is larger than the view, and so can be moved.
function Zoom:pannable()
  local vw, vh = self.box()

  return self.iw * self.scale > vw or self.ih * self.scale > vh
end

function Zoom:pan(dx, dy) self:clamp(self.cx - dx / self.scale, self.cy - dy / self.scale) end

-- After the view changed size.
function Zoom:settle()
  if self.fit then self:to_fit() else self:clamp(self.cx, self.cy) end
end

-- A press, and the drag after it. True when the picture can be moved.
function Zoom:press(x, y)
  self.from = { x, y, self.cx, self.cy }
  return self:pannable()
end

function Zoom:drag(x, y)
  local f = self.from

  if f and self:pannable() then
    self:clamp(f[3] - (x - f[1]) / self.scale, f[4] - (y - f[2]) / self.scale)
  end
end

function Zoom:release() self.from = nil end

-- The part of `asset` in view, and where it was drawn (`photos.visible`), or
-- nil. `other` draws another picture instead, `{ iw, ih, scale, cx, cy }`;
-- `fade`, 1 to 255, draws it that solid. With `clear` set, what is under the
-- picture shows through its clear parts.
function Zoom:draw(g, asset, fade, other)
  local p = other or self
  local v = photos.visible(p.cx, p.cy, p.scale, p.iw, p.ih, self.box())

  if not v then return nil end

  local op = { op = "image", asset = asset, sx = v.sx, sy = v.sy, w = v.sw, h = v.sh,
               x = g.ox + v.dx, y = g.oy + v.dy }

  -- At any scale but one it is a stretch, averaged when it shrinks.
  if p.scale ~= 1 then
    op.dw, op.dh, op.smooth = v.dw, v.dh, p.scale < 1 or nil
  end

  if fade then op.alpha, op.fade = true, fade end
  if self.clear then op.alpha = true end

  g.ops[#g.ops + 1] = op
  return v
end

return picturezoom
