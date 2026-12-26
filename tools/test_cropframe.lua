-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- cropframe.lua on this Mac (`docs/photos.md` V6): the frame stays inside
-- the picture through thousands of drags, moves and turns; a ratio is kept;
-- turns come back round; and what is cut begins on a pixel.

local cropframe = assert(loadfile(arg[1] or "user/lib/cropframe.lua"))()
local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then failed = failed + 1 print("FAIL: " .. what) end
end

local function near(a, b, by) return math.abs(a - b) <= (by or 1e-3) end

local f = cropframe.new(600, 400)
check(not f:changed() and f:inside(), "a new frame is the whole picture")

-- The largest frame at an angle, worked out by hand for a square: a square
-- turned a in a square of side 1 has side 1 / (cos a + sin a).
local q = cropframe.new(1000, 1000)
q:turn_to(30)
check(near(q.w, 1000 / (math.cos(math.rad(30)) + math.sin(math.rad(30)))), "30 degrees: " .. q.w)
q:turn_to(0)
check(q.w == 1000 and not q:changed(), "back at 0 the frame is whole again")
q:turn_to(90)
check(q.angle == 45, "45 degrees at most")

-- Drags.
f:drag("br", 100, 50)
check(near(f.w, 400) and near(f.h, 250) and near(f.x, -100) and near(f.y, -75), "a corner taken in")
f:drag("tl", -900, -20)
check(near(f.x - f.w / 2, -300) and near(f.y - f.h / 2, -20), "past the edge it slides along it")
f:drag("r", -299, 0)
check(near(f.w, cropframe.LEAST), "never smaller than the least: " .. f.w)

-- Moves stop at the picture's edge.
f = cropframe.new(600, 400)
f:drag("br", 0, 0)
f:move(5000, 30)
check(near(f.x, 150) and near(f.y, -70), "a move past the edge: " .. f.x .. ", " .. f.y)

-- Ratios.
f = cropframe.new(600, 400)
f:keep_ratio(1, "Square")
check(near(f.w, 400) and near(f.h, 400), "square")
f:drag("br", 50, 120)
check(near(f.w, f.h) and near(f.h, 320), "a square's corner takes the longer side: " .. f.h)
f:keep_ratio(16 / 9)
check(near(f.w / f.h, 16 / 9), "wide")
f:turn_ratio()
check(near(f.w / f.h, 9 / 16), "wide on its side")

-- The parts.
f = cropframe.new(600, 400)
f:drag("br", 100, 100)
check(f:part(-300, -200, 8) == "tl" and f:part(100, 100, 8) == "br" and f:part(-100, 104, 8) == "b"
      and f:part(-295, 0, 8) == "l" and f:part(0, 0, 8) == "in" and f:part(200, 0, 8) == nil, "the parts")

-- Turns come back, and carry the frame with them.
f:turn_to(5)
local x, y, w, h, a = f.x, f.y, f.w, f.h, f.angle
f:turn("right")
check(f.pw == 400 and f.orientation == 6 and near(f.x, -y) and near(f.y, x) and near(f.w, h), "right")
f:turn("left")
check(f.orientation == 1 and near(f.x, x) and near(f.y, y) and near(f.w, w), "right and left")
f:turn("across")
check(f.orientation == 2 and near(f.x, -x) and f.angle == -a, "across")
f:turn("across")
f:turn("over")
check(f.orientation == 4 and near(f.y, -y) and near(f.x, x) and f.angle == -a, "over")
f:turn("over")
check(f.orientation == 1 and f.angle == a, "over twice")

-- A frame in a corner, straightened and back: the same frame.
f = cropframe.new(600, 400)
f:drag("br", -200, -100)
x, y, w, h = f.x, f.y, f.w, f.h
f:turn_to(20)
check(f:inside() and f.w > w / 2, "a corner's frame straightened: " .. f.w)
f:turn_to(0)
check(near(f.x, x) and near(f.y, y) and near(f.w, w) and near(f.h, h), "and back")

-- What is cut, at whole pixels: a frame 21 by 12 at 5, 9.
f = cropframe.new(61, 40)
f.x, f.y, f.w, f.h = 5.2 + 21 / 2 - 61 / 2, 8.8 + 12 / 2 - 40 / 2, 21.1, 11.9
local c = f:cut()
check(c.w == 21 and c.h == 12 and c.x == 5 + 10.5 - 30.5 and c.y == 9 + 6 - 20, "cut at a pixel")

-- Anything a hand can do, and never outside.
math.randomseed(7)
local PARTS = { "tl", "t", "tr", "r", "br", "b", "bl", "l" }
local out, thin, off = 0, 0, 0

for round = 1, 200 do
  local g = cropframe.new(math.random(40, 5000), math.random(40, 5000))

  for _ = 1, 40 do
    local n = math.random(7)

    if n <= 3 then g:drag(PARTS[math.random(8)], math.random(-6000, 6000), math.random(-6000, 6000))
    elseif n == 4 then g:move(math.random(-900, 900), math.random(-900, 900))
    elseif n == 5 then g:turn_to(math.random(-450, 450) / 10)
    elseif n == 6 then g:turn(({ "left", "right", "across", "over" })[math.random(4)])
    else g:keep_ratio(({ 1, 0.8, 1.5, 16 / 9 })[math.random(5)]) end

    if not g:inside() then out = out + 1 end
    if not (g.w > 0 and g.h > 0) then thin = thin + 1 end
    if g.ratio and not near(g.w / g.h, g.ratio, 1e-6) then off = off + 1 end
  end
end

check(out == 0, out .. " frames left the picture")
check(thin == 0, thin .. " frames of no size")
check(off == 0, off .. " frames lost their ratio")

-- A cut loaded again cuts the same, to the two decimals it is kept with.
math.randomseed(11)
local lost = 0

for _ = 1, 500 do
  local pw, ph = math.random(40, 5000), math.random(40, 5000)
  local g, back = cropframe.new(pw, ph), cropframe.new(pw, ph)

  g:turn(({ "left", "right", "across", "over" })[math.random(4)])
  g:turn_to(math.random(3) == 1 and 0 or math.random(-450, 450) / 10)
  g:drag(PARTS[math.random(8)], math.random(-900, 900), math.random(-900, 900))

  local a = g:cut()

  a.x, a.y = tonumber(("%.2f"):format(a.x)), tonumber(("%.2f"):format(a.y))

  local ok = back:load(a)
  local b = back:cut()

  if not ok or not back:inside() or a.orientation ~= b.orientation or a.angle ~= b.angle
     or math.abs(a.w - b.w) > 1 or math.abs(a.h - b.h) > 1 or math.abs(a.x - b.x) > 0.02
     or (a.angle == 0 and (a.w ~= b.w or a.h ~= b.h or a.x ~= b.x or a.y ~= b.y)) then lost = lost + 1 end
end

check(lost == 0, lost .. " cuts were not the same when loaded")

local g = cropframe.new(100, 80)

check(not g:load{ orientation = 1, angle = 0, x = 0, y = 0, w = 300, h = 80 } and not g:changed(),
      "a frame larger than the picture was loaded")
check(not g:load{ orientation = 9, angle = 0, x = 0, y = 0, w = 10, h = 10 }, "an orientation of 9 was loaded")
check(not g:load{ orientation = 1, angle = 0 / 0, x = 0, y = 0, w = 10, h = 10 }, "an angle of no number was loaded")
check(not g:load{ orientation = 1 }, "a frame with nothing in it was loaded")

print(("test_cropframe: %d checks, %d failed"):format(checks, failed))
os.exit(failed == 0)
