-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Drawing commands at every scale from 100 to 200 per cent (`paint.scale`).
--
--   lua tools/test_paintscale.lua
--
-- A line has one thickness wherever it lands, neighbouring rectangles meet,
-- a frame's far lines end where the frame does, and an icon or a part of one
-- has a pixel for each of the screen's and never reads past its own edge.

function use(path)
  if path:match("pictures.lua$") or path:match("paint.lua$") then
    return dofile("user/lib/" .. path:match("[^/]+$"))
  end

  return {}
end

local paint = use("/Kosmos/Libraries/paint.lua")
local checks, fails = 0, {}

local function check(ok, what, ...)
  checks = checks + 1
  if not ok and #fails < 10 then fails[#fails + 1] = what:format(...) end
end

for pct = 100, 200 do
  local function px(v) return math.floor(v * pct / 100 + 0.5) end
  local thick = px(1)

  for at = 0, 60 do
    local line = { op = "fill", x = at, y = 3, w = 1, h = 20 }
    local far = { op = "fill", x = 3, y = at, w = 20, h = 1, far_y = true }
    local a = { op = "fill", x = at, y = 0, w = 7, h = 5 }
    local b = { op = "fill", x = at + 7, y = 0, w = 9, h = 5 }

    for _, o in ipairs({ line, far, a, b }) do paint.scale(o, pct) end

    check(line.w == thick and line.x == px(at), "at %d%% a line at %d is %d thick at %d", pct, at, line.w, line.x)
    check(far.h == thick and far.y + far.h == px(at + 1), "at %d%% a far line at %d ends at %d", pct, at, far.y + far.h)
    check(a.x + a.w == b.x, "at %d%% two rectangles at %d leave a gap", pct, at)

    for _, size in ipairs({ 16, 26, 32, 64 }) do
      for cut = 0, 12, 4 do
        local o = { op = "image", asset = "icon:" .. size .. ":mail", alpha = true,
                    sx = cut, sy = 0, w = size - cut, h = size, x = at + cut, y = at }

        paint.scale(o, pct)

        local want = px(size)

        check(o.asset == ("icon:%d:mail"):format(want), "at %d%% a %d icon is %s", pct, size, o.asset)
        check(not o.dw and o.sx >= 0 and o.sx + o.w <= want and o.sy + o.h <= want,
              "at %d%% a %d icon cut by %d reads %d+%d of %d", pct, size, cut, o.sx, o.w, want)
        check(o.x - o.sx == px(at), "at %d%% a cut icon moved", pct)
      end
    end
  end

  local t = { op = "tint", asset = "line:15:search", x = 7, y = 9, w = 15, h = 15 }

  paint.scale(t, pct)
  check(t.asset == ("line:%d:search"):format(px(15)) and t.w == px(15), "at %d%% a line icon is %s", pct, t.asset)
end

if #fails > 0 then
  print(("FAIL: drawing at a scale, %d checks:"):format(checks))
  for _, f in ipairs(fails) do print("  " .. f) end
  os.exit(1)
end

print(("PASS: %d checks on drawing at every scale from 100%% to 200%%"):format(checks))
