-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The marks' geometry (`user/lib/annotate.lua`, `docs/backlog.md` B6),
-- checked on this computer: a box from either pair of corners, a stroke's
-- width for the picture, an arrow's head 30 degrees off its shaft, a pen's
-- points thinned, and Undo taking the last mark only. The pixels are
-- checked in the guest by `x86-backlog`.
--
--   build/host/lua tools/test_annotate.lua [straight]
--
-- Control, `straight`: the head is drawn along the shaft, so the angle
-- checks fail.

local A = dofile("user/lib/annotate.lua")
local fails, checks = 0, 0

local function check(ok, what)
  checks = checks + 1
  if not ok then
    fails = fails + 1
    print("  FAIL: " .. what)
  end
end

local function near(a, b) return math.abs(a - b) < 1e-6 end

if arg and arg[1] == "straight" then
  local head = A.head
  A.head = function(x0, y0, x1, y1, len)
    local ax, ay = head(x0, y0, x1, y1, len)
    if not ax then return nil end
    local d = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
    return x1 - (x1 - x0) / d * len, y1 - (y1 - y0) / d * len, x1 - (x1 - x0) / d * len, y1 - (y1 - y0) / d * len
  end
end

-- A box: the same rectangle whichever corner the drag began at.
local r1 = { A.rect(10, 20, 110, 70) }
local r2 = { A.rect(110, 70, 10, 20) }
check(r1[1] == 10 and r1[2] == 20 and r1[3] == 100 and r1[4] == 50, "a box from its top left corner")
check(r2[1] == 10 and r2[2] == 20 and r2[3] == 100 and r2[4] == 50, "a box from its bottom right corner")

-- The stroke: 4 on a 1080-line screen, never under 3.
check(A.width_for(1920, 1080) == 4, "the stroke on 1920x1080 is " .. A.width_for(1920, 1080))
check(A.width_for(200, 100) == 3, "the stroke on a small picture is under 3")

-- An arrow pointing right: its head's ends behind its tip, 30 degrees off,
-- one each side.
local ax, ay, bx, by = A.head(0, 0, 100, 0, 10)
check(near(ax, 100 - 10 * math.cos(math.pi / 6)) and near(bx, ax), "the head's ends are not 10 back at 30 degrees")
check(near(math.abs(ay), 5) and near(ay, -by), "the head's ends are not 5 either side of the shaft")
check(A.head(5, 5, 5, 5, 10) == nil, "an arrow with no length has a head")

-- An arrow pointing down and left: the head still 10 from its tip.
local cx, cy = A.head(100, 0, 0, 100, 10)
check(near(math.sqrt((cx - 0) ^ 2 + (cy - 100) ^ 2), 10), "the head's end is not 10 from a diagonal tip")

-- A pen: points closer than the gap left out, the first always kept.
local thin = A.thin({ 0, 0, 1, 0, 2, 0, 5, 0, 6, 0, 10, 0 }, 3)
check(#thin == 6 and thin[3] == 5 and thin[5] == 10, "a pen's points thinned to " .. table.concat(thin, ","))

-- Undo takes the last mark and nothing else.
local a = A.new({})
for i = 1, 3 do a:add{ kind = "box", colour = A.COLOURS[i], points = { i, i, i + 9, i + 9 } } end
check(a:undo() and #a.marks == 2 and a.marks[2].colour == A.COLOURS[2], "Undo after three marks")
a:undo()
a:undo()
check(a:undo() == false, "Undo with no marks says so")

print(("annotate: %d checks, %d failed"):format(checks, fails))
if fails > 0 then os.exit(1) end
