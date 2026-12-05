-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The window manager's motion (`docs/astra.md` 4.4, A5), a part of
-- `wm.lua` in a file of its own, as the level bar is (`osd.lua`).
--
-- **Minimise and restore: the outline.** A window put away is gone from
-- the first frame - `win.hidden` is set at once and a key goes wherever it
-- goes next without waiting - and a thin rectangle travels from where the
-- window was to its button in the dock or the Deskbar, in 200 ms (Diego,
-- 3 October: under half a second). Restoring is the same run backwards,
-- with the window already up. Four edges of two pixels, damaged where the
-- rectangle was and where it is: nothing to compose.
--
-- **Where the button is** comes from the bar, which is the only thing
-- that knows: it sends `places` (`wm.lua`) when its buttons move - each
-- window's handle and the rectangle of its button in the bar's own window,
-- as text. A window the bar has no button for goes to the middle of the
-- bottom edge of the screen.
--
-- **Reduce motion** (Appearance) makes every one of them a cut: nothing
-- starts, and the window is simply gone or back.
--
-- Handed what it reads of the rest: `add_damage`, the screen's size, and
-- the counter's rate.
--

return function(ctx)
  local motion = {
    HZ = ctx.hz,
    OUTLINE_S = 0.200,         -- minimise and restore
    EDGE = 2,                  -- the outline's thickness, as a drag's

    reduce = false,            -- Appearance's Reduce motion
    places = {},               -- handle -> { bar, x, y, w, h }, from the bar
    run = nil,                 -- { from, to, at, s, last }
  }

  local function damage(o)
    if not o then return end

    local e = motion.EDGE

    ctx.add_damage(o.x, o.y, o.w, e)
    ctx.add_damage(o.x, o.y + o.h - e, o.w, e)
    ctx.add_damage(o.x, o.y, e, o.h)
    ctx.add_damage(o.x + o.w - e, o.y, e, o.h)
  end

  -- Fast at first and settling: a cubic out.
  local function ease(t)
    local u = 1 - t

    return 1 - u * u * u
  end

  -- The button a window shrinks into: its place in the bar, on the
  -- screen, or the middle of the bottom edge.
  function motion.target(win)
    local p = motion.places[win.handle]
    local bar = p and p.bar

    if bar and not bar.closed and not bar.hidden then
      return { x = bar.x + p.x, y = bar.y + p.y, w = p.w, h = p.h }
    end

    local W, H = ctx.size()

    return { x = W // 2 - 24, y = H - 48, w = 48, h = 48 }
  end

  -- The bar's list, as it sent it: `handle x y w h`, a comma between.
  function motion.take_places(bar, list)
    local places = {}
    local n = 0

    for h, x, y, w, ht in tostring(list or ""):gmatch("(%-?%d+) (%-?%d+) (%-?%d+) (%d+) (%d+)") do
      h, x, y, w, ht = tonumber(h), tonumber(x), tonumber(y), tonumber(w), tonumber(ht)

      if n < 64 and w > 0 and ht > 0 then
        places[h] = { bar = bar, x = x, y = y, w = w, h = ht }
        n = n + 1
      end
    end

    motion.places = places
    return n
  end

  --
  -- An outline from one rectangle to another, or nothing under Reduce
  -- motion. A run already going is replaced where it is: a second minimise
  -- a moment after the first has no business waiting for it.
  --
  function motion.outline(from, to, why)
    if motion.reduce then return false end

    if motion.run then damage(motion.run.last) end

    motion.run = { from = from, to = to, at = sys.ticks(), s = motion.OUTLINE_S,
                   last = nil, why = why, frames = 0 }
    print(("wm: motion %s from %d,%d %dx%d to %d,%d %dx%d"):format(tostring(why),
          from.x, from.y, from.w, from.h, to.x, to.y, to.w, to.h))
    return true
  end

  -- The outline as it is now, for the scene, or nil.
  function motion.rect()
    return motion.run and motion.run.last or nil
  end

  -- Whether a pass should come soon: something is moving.
  function motion.busy()
    return motion.run ~= nil
  end

  -- Each pass: the outline moved on, the old place and the new damaged.
  function motion.tick()
    local r = motion.run

    if not r then return end

    local t = (sys.ticks() - r.at) / (r.s * motion.HZ)

    damage(r.last)

    if t >= 1 then
      motion.run = nil
      print(("wm: motion %s done, %d frames in %d ms"):format(tostring(r.why), r.frames,
            (sys.ticks() - r.at) * 1000 // motion.HZ))
      return
    end

    local k = ease(math.max(0, t))
    local a, b = r.from, r.to

    local function mix(p, q) return math.floor(p + (q - p) * k + 0.5) end

    local o = { x = mix(a.x, b.x), y = mix(a.y, b.y),
                w = math.max(4, mix(a.w, b.w)), h = math.max(4, mix(a.h, b.h)) }

    r.last = o
    r.frames = r.frames + 1
    damage(o)
  end

  return motion
end
