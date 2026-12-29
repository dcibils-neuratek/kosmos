-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The screenshot chooser (`docs/screenshot.md` 2.3): a region or a window
-- chosen over a frozen picture of the screen. `screenshot` asks with
-- `choose` on `/Running/wm/remote`, handing its copy of the screen; the
-- reply is held until a person has chosen or put it away.
--
-- While it shows, the chooser's picture is the whole screen and every key
-- and press is its own. Region: drag a rectangle, then move its edges,
-- corners or middle; the arrows move it a pixel, Shift and the arrows size
-- it; Return or a double click inside takes it. Space turns to windows:
-- the one under the pointer is lit, Tab steps through them, a click takes
-- it. Escape puts it away.

local KEY = { esc = 1, tab = 15, ret = 28, kpret = 96, space = 57, lshift = 42, rshift = 54,
              up = 103, left = 105, right = 106, down = 108 }

local DIM = 0x73000000          -- the screen outside the choice, about 45% dark
local HANDLE = 9                -- a handle's side
local GRAB = 6                  -- how near an edge a press takes it
local DOUBLE_S = 0.4            -- two presses this close are a double click

return function(env)
  local OUT, W, H, add_damage, theme = env.OUT, env.W, env.H, env.add_damage, env.theme
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local M = {}
  local S = nil                 -- what is being chosen, while it shows
  local last = nil              -- the region taken last, offered again
  local covered                -- below: whether a window above overlaps one
  local camera = env.picture_from and env.picture_from("line/camera-15.png") or nil

  -- The crosshair, as `screenshot.html` draws it: white arms with a dark
  -- line down each, a gap in the middle, its hot spot at 11,11. 64 by 64,
  -- the size a display's own pointer takes.
  local CROSS_HOT = 11
  local cross = gfx.surface{ w = 64, h = 64, shared = true }

  for _, arm in ipairs({ { 10, 0, 3, 9 }, { 10, 14, 3, 9 }, { 0, 10, 9, 3 }, { 14, 10, 9, 3 } }) do
    cross:fill(arm[1], arm[2], arm[3], arm[4], 0xffffffff)
  end

  for _, arm in ipairs({ { 11, 0, 1, 9 }, { 11, 14, 1, 9 }, { 0, 11, 9, 1 }, { 14, 11, 9, 1 } }) do
    cross:fill(arm[1], arm[2], arm[3], arm[4], 0xff111111)
  end

  -- The pointer while choosing: the crosshair for a region, the arrow for
  -- a window. On a display that draws the pointer, it is handed there.
  local function point_with(crosshair, x, y)
    if not OUT.hw_cursor then return end
    if crosshair then
      OUT.cursor_set(cross, CROSS_HOT, CROSS_HOT, x, y)
    else
      OUT.cursor_set(OUT.arrow, 0, 0, x, y)
    end
  end

  local function clamp(r)
    local x, y = math.max(0, math.min(r.x, W - 1)), math.max(0, math.min(r.y, H - 1))

    return { x = x, y = y, w = math.max(1, math.min(r.w, W - x)), h = math.max(1, math.min(r.h, H - y)) }
  end

  -- The rectangle shown: the region, or the window lit.
  local function shown()
    if S.mode == "window" then return S.wins[S.lit] end
    return S.r
  end

  -- The size and, for a region, the Capture button beside it, centred
  -- under the rectangle, or over it where there is no room below. The
  -- button's place is the last two numbers.
  local function label_of(r)
    local words = ("%d × %d"):format(r.w, r.h)
    local sw, h = gfx.measure(words) + 22, 29
    local cw = S.mode == "region" and (gfx.measure("Capture") + 43) or 0
    local w = sw + (cw > 0 and cw + 8 or 0)
    local x = math.max(0, math.min(r.x + (r.w - w) // 2, W - w))
    local y = r.y + r.h + 12

    if y + h > H then y = math.max(0, r.y - h - 12) end
    return words, x, y, w, h, sw, cw
  end

  -- What the choice covers on the screen, its handles and size included.
  local function bounds()
    local r = shown()

    if not r then return nil end

    local _, lx, ly, lw, lh = label_of(r)
    local x0, y0 = math.min(r.x - HANDLE, lx), math.min(r.y - HANDLE, ly)
    local x1, y1 = math.max(r.x + r.w + HANDLE, lx + lw), math.max(r.y + r.h + HANDLE, ly + lh)

    return { x0, y0, x1 - x0, y1 - y0 }
  end

  local function handles(r)
    local xs, ys = { r.x, r.x + r.w // 2, r.x + r.w }, { r.y, r.y + r.h // 2, r.y + r.h }
    local list = {}

    for j, y in ipairs(ys) do
      for i, x in ipairs(xs) do
        if not (i == 2 and j == 2) then
          list[#list + 1] = { x = x - HANDLE // 2, y = y - HANDLE // 2, i = i, j = j }
        end
      end
    end

    return list
  end

  -- The picture again inside a box of the screen: the frozen frame
  -- darkened, the choice clear, its frame, handles and size.
  local function draw(box)
    if not box then return end

    local bx, by = math.max(0, box[1]), math.max(0, box[2])
    local bw, bh = math.min(W, box[1] + box[3]) - bx, math.min(H, box[2] + box[4]) - by

    if bw <= 0 or bh <= 0 then return end

    local pic, r = S.pic, shown()

    pic:blit(S.frozen, bx, by, bw, bh, bx, by)
    pic:wash(bx, by, bw, bh, DIM)

    if r then
      local x0, y0 = math.max(bx, r.x), math.max(by, r.y)
      local x1, y1 = math.min(bx + bw, r.x + r.w), math.min(by + bh, r.y + r.h)

      if x1 > x0 and y1 > y0 then pic:blit(S.frozen, x0, y0, x1 - x0, y1 - y0, x0, y0) end

      pic:frame_round(r.x - 1, r.y - 1, r.w + 2, r.h + 2, theme.accent, 0)

      if S.mode == "region" and not S.drag_new then
        for _, h in ipairs(handles(r)) do
          pic:fill_round(h.x, h.y, HANDLE, HANDLE, theme.accent, 2)
          pic:fill_round(h.x + 1, h.y + 1, HANDLE - 2, HANDLE - 2, 0xffffffff, 1)
        end
      end

      local words, lx, ly, _, lh, sw, cw = label_of(r)
      local ty = ly + (lh - gfx.height()) // 2

      pic:fill_round(lx, ly, sw, lh, 0xd0202020, 7)
      pic:text(lx + 11, ty, words, 0xffffffff)

      if cw > 0 then
        local cx = lx + sw + 8

        pic:fill_round(cx, ly, cw, lh, theme.accent, 7)
        if camera then pic:tint(camera, 0, 0, 15, 15, cx + 11, ly + (lh - 15) // 2, 0xffffffff) end
        pic:text(cx + 32, ty, "Capture", 0xffffffff)
      end
    end

    add_damage(bx, by, bw, bh)
  end

  -- After a change: the old place and the new one drawn again.
  local function changed(before)
    draw(before)
    draw(bounds())
  end

  local function finish(reply)
    local s = S

    S = nil
    point_with(false, s.px, s.py)
    add_damage(s.px - CROSS_HOT, s.py - CROSS_HOT, 24, 24)
    pcall(sys.reply, s.who, reply)
    s.frozen = nil
    sys.release(s.cap)
    s.pic:free()
    add_damage(0, 0, W, H)
    print("wm: chooser put away, " .. (reply.ok and reply.mode or tostring(reply.error)))
  end

  local function take()
    local r = shown()

    if not r then return end
    print(("wm: chooser took %s %d,%d %dx%d"):format(S.mode, r.x, r.y, r.w, r.h))
    if S.mode == "window" then
      -- Raised when anything covers it, so the picture can be taken again whole.
      local under = covered(r)

      if under then env.raise(r.win) end

      local win = r.win
      local round = not (win.backdrop or win.strip or win.fullscreen or win.tip)

      finish({ ok = true, mode = "window", x = r.x, y = r.y, w = r.w, h = r.h, window = r.handle,
               corner = round and (OUT.corner or 0) or 0, raised = under })
    else
      last = { x = r.x, y = r.y, w = r.w, h = r.h }
      finish({ ok = true, mode = "region", x = r.x, y = r.y, w = r.w, h = r.h })
    end
  end

  -- The windows a person could mean, front to back, as they were at the key.
  local function windows_now()
    local list = {}

    for i = #env.windows, 1, -1 do
      local win = env.windows[i]

      if not (win.hidden or win.backdrop or win.tip or win.kind == "menu") then
        local x, y, w, h = env.frame_of(win)
        local r = clamp{ x = x, y = y, w = w, h = h }

        r.handle, r.win, r.at = win.handle, win, i
        list[#list + 1] = r
      end
    end

    return list
  end

  -- Whether a window above this one overlaps it.
  covered = function(r)
    for i = r.at + 1, #env.windows do
      local o = env.windows[i]

      if not (o.hidden or o.tip or o.kind == "menu") then
        local x, y, w, h = env.frame_of(o)

        if x < r.x + r.w and x + w > r.x and y < r.y + r.h and y + h > r.y then return true end
      end
    end

    return false
  end

  local function said_lit()
    local r = S.wins[S.lit or 0]

    if r then
      print(("wm: chooser lit %s, %dx%d, %s"):format(tostring(r.win.title), r.w, r.h,
            covered(r) and "covered" or "clear"))
    end
  end

  local function window_at(x, y)
    for i, r in ipairs(S.wins) do
      if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then return i end
    end
  end

  local function set_mode(mode)
    local before = bounds()

    S.mode = mode
    if mode == "window" then S.lit = window_at(S.px, S.py) or (#S.wins > 0 and 1 or nil) end
    point_with(mode == "region", S.px, S.py)
    if mode == "window" then said_lit() end
    env.add_damage(S.px - CROSS_HOT, S.py - CROSS_HOT, 64, 64)
    print("wm: chooser choosing a " .. mode)
    changed(before)
  end

  --
  -- `choose`: `cap` is the caller's copy of the screen, at the screen's
  -- size. The reply waits; `held` tells the door not to answer now.
  --
  function M.start(req, who, cap, held)
    local function refuse(text)
      if cap and cap >= 0 then sys.release(cap) end
      return { ok = false, error = text }
    end

    if S then return refuse("something is being chosen already") end
    if OUT.locked then return refuse("the screen is locked") end
    if not cap or cap < 0 then return refuse("choose needs the copy of the screen") end

    local pages = sys.memory_size(cap)

    if not pages or pages * 4096 < gfx.bytes(W, H) then return refuse("the copy is not the screen's size") end

    local at, why = sys.memory_map(cap)

    if not at then return refuse("could not map the copy: " .. tostring(why)) end

    S = { who = who, cap = cap, frozen = gfx.wrap{ at = at, w = W, h = H },
          pic = gfx.surface{ w = W, h = H, shared = true },
          mode = req.mode == "window" and "window" or "region", px = env.PT.x, py = env.PT.y,
          shift = false }
    S.wins = windows_now()

    if type(req.x) == "number" and type(req.w) == "number" then
      S.r = clamp{ x = req.x, y = req.y or 0, w = req.w, h = req.h or 1 }
    elseif last then
      S.r = clamp(last)
    end

    draw({ 0, 0, W, H })
    if S.mode == "window" then set_mode("window") else point_with(true, S.px, S.py) end
    print(("wm: chooser shown, %s, %d windows"):format(S.mode, #S.wins))

    if S.mode == "region" and S.r then
      local _, lx, ly, _, lh, sw, cw = label_of(S.r)

      print(("wm: chooser offers %d,%d %dx%d, Capture at %d,%d"):format(S.r.x, S.r.y, S.r.w, S.r.h,
            lx + sw + 8 + cw // 2, ly + lh // 2))
    end
    return held
  end

  function M.picture() return S and S.pic or nil end

  -- What the scene draws as the pointer, and where, where this process
  -- draws it: the crosshair round its hot spot, or the arrow.
  function M.pointer_picture(x, y)
    if S and S.mode == "region" then return not OUT.hw_cursor and cross or nil, x - CROSS_HOT, y - CROSS_HOT end
    return OUT.drawn_arrow(), x, y
  end

  -- Where a press lands on the region: a handle, the middle, or outside.
  local function part_at(x, y)
    local r = S.r

    if not r then return nil end

    for _, h in ipairs(handles(r)) do
      if math.abs(x - (h.x + HANDLE // 2)) <= GRAB and math.abs(y - (h.y + HANDLE // 2)) <= GRAB then
        return { i = h.i, j = h.j }
      end
    end

    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then return { i = 2, j = 2 } end
  end

  -- A rectangle between two corners in any order, the far one not in it.
  local function spanned(x0, y0, x1, y1)
    return clamp{ x = math.min(x0, x1), y = math.min(y0, y1),
                  w = math.max(1, math.abs(x1 - x0)), h = math.max(1, math.abs(y1 - y0)) }
  end

  local function dragged(d, x, y)
    local r0, dx, dy = d.r0, x - d.x, y - d.y

    if d.new then return spanned(d.x, d.y, x, y) end

    if d.i == 2 and d.j == 2 then
      return { x = math.max(0, math.min(r0.x + dx, W - r0.w)), y = math.max(0, math.min(r0.y + dy, H - r0.h)),
               w = r0.w, h = r0.h }
    end

    local x0, y0, x1, y1 = r0.x, r0.y, r0.x + r0.w, r0.y + r0.h

    if d.i == 1 then x0 = x0 + dx elseif d.i == 3 then x1 = x1 + dx end
    if d.j == 1 then y0 = y0 + dy elseif d.j == 3 then y1 = y1 + dy end
    return spanned(x0, y0, x1, y1)
  end

  -- The pointer, every pass it moves or a button changes.
  function M.pointer(x, y, down, was_down)
    if not S then return false end

    -- The crosshair is wider than the arrow the window manager repaints for.
    if not OUT.hw_cursor and (x ~= S.px or y ~= S.py) then
      add_damage(S.px - CROSS_HOT, S.py - CROSS_HOT, 24, 24)
      add_damage(x - CROSS_HOT, y - CROSS_HOT, 24, 24)
    end

    local moved = x ~= S.px or y ~= S.py
    local pressed = down and not was_down

    S.px, S.py = x, y

    if S.mode == "window" then
      -- A pointer at rest leaves the window Tab chose.
      local lit = (moved or pressed) and window_at(x, y) or S.lit

      if lit ~= S.lit then
        local before = bounds()

        S.lit = lit
        changed(before)
      end

      if pressed and S.lit then take() end
      return true
    end

    if down and not was_down then
      local now = sys.ticks()
      local part = part_at(x, y)

      if S.r and not part then
        local _, lx, ly, _, lh, sw, cw = label_of(S.r)
        local cx = lx + sw + 8

        if cw > 0 and x >= cx and x < cx + cw and y >= ly and y < ly + lh then
          take()
          return true
        end
      end

      if part and part.i == 2 and part.j == 2 and S.last_press and (now - S.last_press) < DOUBLE_S * hz then
        take()
        return true
      end

      S.last_press = now
      S.drag = part and { i = part.i, j = part.j, x = x, y = y, r0 = S.r }
               or { new = true, x = x, y = y }
      S.drag_new = S.drag.new
    elseif down and S.drag then
      local before = bounds()

      S.r = dragged(S.drag, x, y)
      changed(before)
    elseif not down and was_down and S.drag then
      local before = bounds()

      S.drag, S.drag_new = nil, nil
      changed(before)
      if S.r then print(("wm: chooser region %d,%d %dx%d"):format(S.r.x, S.r.y, S.r.w, S.r.h)) end
    end

    return true
  end

  -- Every key while it shows. True when the key was the chooser's.
  function M.key_event(code, down)
    if not S then return false end

    if code == KEY.lshift or code == KEY.rshift then
      S.shift = down
      return true
    end

    if not down then return true end

    if code == KEY.esc then
      finish({ ok = false, error = "put away" })
    elseif code == KEY.ret or code == KEY.kpret then
      take()
    elseif code == KEY.space then
      set_mode(S.mode == "window" and "region" or "window")
    elseif code == KEY.tab and S.mode == "window" and #S.wins > 0 then
      local before = bounds()

      S.lit = (S.lit or 0) % #S.wins + 1
      changed(before)
      said_lit()
    elseif S.mode == "region" and S.r then
      local dx = (code == KEY.right and 1) or (code == KEY.left and -1) or 0
      local dy = (code == KEY.down and 1) or (code == KEY.up and -1) or 0

      if dx ~= 0 or dy ~= 0 then
        local before, r = bounds(), S.r

        if S.shift then
          S.r = clamp{ x = r.x, y = r.y, w = math.max(1, r.w + dx), h = math.max(1, r.h + dy) }
        else
          S.r = { x = math.max(0, math.min(r.x + dx, W - r.w)), y = math.max(0, math.min(r.y + dy, H - r.h)),
                  w = r.w, h = r.h }
        end

        changed(before)
        print(("wm: chooser region %d,%d %dx%d"):format(S.r.x, S.r.y, S.r.w, S.r.h))
      end
    end

    return true
  end

  return M
end
