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
-- **A window opening: from 96% and transparent to 100% and opaque**, in
-- 150 ms, from the moment it is first shown. It has the keys from that
-- moment: only its picture catches up. The scene draws it stretched to
-- the smaller rectangle at the opacity (`sc:fade`), letting what is under
-- it show, and its shadow fades in with it; its lights and inset come
-- once it is all there.
--
-- **A window closing: the reverse, from its last picture**, in 120 ms. It
-- has left the window list at once - nothing clicks into it - and its
-- picture is kept, drawn above the other windows, until it has faded;
-- then what it held is let go.
--
-- **A menu fades in** in 80 ms; **a popup - the launcher pad, quick
-- settings - and the switcher fade in and rise 8 px** in 120 ms. Drawn at
-- the opacity with no glass until they are all there (`sc_menu.opacity`,
-- the panel's alpha, a window's `sc:fade`), and like everything here
-- they take a press from the first frame.
--
-- **A banner slides in from the right** in 160 ms, from past the edge of
-- the screen, opaque all the way, so its glass travels with it.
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
    OPEN_S = 0.150,            -- a window opening
    OPEN_FROM = 0.96,          -- the size it opens from
    CLOSE_S = 0.120,           -- a window closing
    MENU_S = 0.080,            -- a menu fading in
    PANEL_S = 0.120,           -- a popup or the switcher: fading and rising
    RISE = 8,                  -- how far they rise, in pixels
    BANNER_S = 0.160,          -- a banner sliding in from the right
    EDGE = 2,                  -- the outline's thickness, as a drag's

    reduce = false,            -- Appearance's Reduce motion
    places = {},               -- handle -> { bar, x, y, w, h }, from the bar
    run = nil,                 -- { from, to, at, s, last }

    -- Windows opening: win -> { at, frames }. Weak, so a window that goes
    -- while it opens takes its entry with it.
    opening = setmetatable({}, { __mode = "k" }),

    -- Windows closing: { win, at, x, y, w, h, frames, done }, drawn above
    -- the rest until they have faded, then let go.
    ghosts = {},

    -- Menus, popups and the switcher's panel fading in: key -> { at, s,
    -- rise, rect, frames, why }. Weak, as `opening` is.
    fades = setmetatable({}, { __mode = "k" }),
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
    return motion.run ~= nil or next(motion.opening) ~= nil or #motion.ghosts > 0
           or next(motion.fades) ~= nil
  end

  -- A window first shown: it opens, unless motion is reduced.
  function motion.open(win)
    if motion.reduce then return false end

    motion.opening[win] = { at = sys.ticks(), frames = 0, keys = 0 }
    print(("wm: motion open %s"):format(tostring(win.title)))
    return true
  end

  --
  -- Something fading in: `key` a table it is known by - a menu, a popup's
  -- window, the switcher - over `rect`, which the pass repaints with
  -- `rise` pixels below it.
  --
  function motion.fade_in(key, s, rise, rect, why, slide)
    if motion.reduce then return false end

    motion.fades[key] = { at = sys.ticks(), s = s, rise = rise or 0, rect = rect,
                          frames = 0, why = why, slide = slide or 0 }
    print(("wm: motion fade %s"):format(tostring(why)))
    return true
  end

  -- How it is drawn now: its opacity, how far below its place and how far
  -- right of it, or nil.
  function motion.faded(key)
    local f = motion.fades[key]

    if not f then return nil end

    local t = (sys.ticks() - f.at) / (f.s * motion.HZ)

    if t >= 1 then return nil end

    local k = ease(math.max(0, t))

    f.frames = f.frames + 1
    return math.max(1, math.min(254, math.floor(255 * k))),
           math.floor(f.rise * (1 - k) + 0.5), math.floor(f.slide * (1 - k) + 0.5)
  end

  -- A key delivered to a window while it opens, counted.
  function motion.keyed(win)
    local o = motion.opening[win]

    if o then o.keys = o.keys + 1 end
  end

  --
  -- A window closing: kept as a ghost until it has faded, then `done(win)`
  -- lets it go. False under Reduce motion, and the caller lets it go now.
  --
  function motion.close(win, done)
    if motion.reduce then return false end

    motion.opening[win] = nil
    motion.ghosts[#motion.ghosts + 1] = { win = win, at = sys.ticks(), frames = 0,
                                          x = win.x, y = win.y, w = win.w, h = win.h,
                                          done = done }
    print(("wm: motion close %s"):format(tostring(win.title)))
    return true
  end

  -- How a ghost is drawn now: its rectangle and opacity.
  function motion.ghost_look(g)
    local t = math.min(1, (sys.ticks() - g.at) / (motion.CLOSE_S * motion.HZ))
    local k = ease(math.max(0, t))
    local s = 1 - (1 - motion.OPEN_FROM) * k
    local w, h = math.floor(g.w * s + 0.5), math.floor(g.h * s + 0.5)

    g.frames = g.frames + 1
    return g.x + (g.w - w) // 2, g.y + (g.h - h) // 2, w, h,
           math.max(1, math.min(254, math.floor(255 * (1 - k))))
  end

  --
  -- How a window opening is drawn now: its rectangle and opacity, or nil
  -- when it is not opening. Counted as a frame, since the scene asks once
  -- a pass.
  --
  function motion.look(win)
    local o = motion.opening[win]

    if not o then return nil end

    local t = (sys.ticks() - o.at) / (motion.OPEN_S * motion.HZ)

    if t >= 1 then return nil end

    local k = ease(math.max(0, t))
    local s = motion.OPEN_FROM + (1 - motion.OPEN_FROM) * k
    local w, h = math.floor(win.w * s + 0.5), math.floor(win.h * s + 0.5)

    o.frames = o.frames + 1
    return win.x + (win.w - w) // 2, win.y + (win.h - h) // 2, w, h,
           math.max(1, math.min(254, math.floor(255 * k)))
  end

  -- Each pass: the windows opening repainted, and the outline moved on.
  function motion.tick()
    local now = sys.ticks()

    for win, o in pairs(motion.opening) do
      ctx.damage_window(win)

      if now - o.at >= motion.OPEN_S * motion.HZ then
        motion.opening[win] = nil
        print(("wm: motion open %s done, %d frames in %d ms, %d keys"):format(
              tostring(win.title), o.frames, (now - o.at) * 1000 // motion.HZ, o.keys))
      end
    end

    for key, f in pairs(motion.fades) do
      local r = f.rect

      ctx.add_damage(r.x, r.y, r.w + f.slide, r.h + f.rise)

      -- A window's shadow is outside its rectangle, at its place and lower.
      if key.handle then
        local x, y, w, h = ctx.shadowed(key)

        ctx.add_damage(x, y, w, h + f.rise)
      end

      if now - f.at >= f.s * motion.HZ then
        motion.fades[key] = nil
        print(("wm: motion fade %s done, %d frames in %d ms"):format(tostring(f.why),
              f.frames, (now - f.at) * 1000 // motion.HZ))
      end
    end

    for i = #motion.ghosts, 1, -1 do
      local g = motion.ghosts[i]

      ctx.add_damage(ctx.shadowed(g))

      if now - g.at >= motion.CLOSE_S * motion.HZ then
        table.remove(motion.ghosts, i)
        print(("wm: motion close %s done, %d frames in %d ms"):format(tostring(g.win.title),
              g.frames, (now - g.at) * 1000 // motion.HZ))
        g.done(g.win)
      end
    end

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
