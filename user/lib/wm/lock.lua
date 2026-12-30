-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The lock screen (`docs/login.md`, step L3): a mode of the window manager,
-- in a file of its own as `osd.lua` and `switcher.lua` are.
--
-- **It cannot be an application.** An application gets keys only when the
-- window manager hands them over, and a lock that is an application is one
-- a second application could cover or a key could get past. The window
-- manager reads every key before any window does, and decides what the
-- screen shows, so it is the one process that can promise nothing else
-- hears the password and nothing else is seen.
--
-- **While it shows**, `OUT.locked` is true and:
--   - the scene is this one picture, the blurred wallpaper with the lock
--     drawn on it, and the pointer over it (`OUT.describe`): no window, no
--     menu, no Deskbar - and so nothing for a VNC viewer either, which is
--     shown the same scene;
--   - every character goes here, before Super, the prefix, the shortcuts and
--     the window in front (`wm/keys.lua`), and every raw key event but the
--     volume's and the brightness's is dropped (`capture_key`), from the
--     keyboard and from `/Running/wm/remote` alike;
--   - a press reaches Restart and Shut Down and nothing else (`wm/pointer.lua`).
--
-- **The password is never a Lua string.** Each character goes into a
-- `crypto.secret()`, 256 bytes in C that `send` writes into the request and
-- zeroes; the field draws `length()` dots and nothing more.
--
-- **Nothing waits for the hash.** Return asks the keyring's `lock` door to
-- UNLOCK, which it answers "taken" at once (`lockproto.h`); the keyring
-- never calls this process, so the call closes no cycle. Argon2id runs on
-- the keyring's worker thread, about a quarter of a second, and the keyring
-- pulses `L.ep` when it is done; each pass looks there while a check is out,
-- and then asks STATE for the verdict, which is answered at once.
--
-- What it does not do yet, and says so rather than pretending: the quarter
-- second's fade (it opens at once), and the corner's battery, network and
-- notifications' count.

return function(ctx)
  local OUT, W, H, px = ctx.OUT, ctx.W, ctx.H, ctx.px
  local crypto = use("/Kosmos/Kits/crypto")
  local clock = use("/Kosmos/Libraries/clock.lua")
  local prefs = use("/Kosmos/Libraries/prefs.lua")
  local notify = use("/Kosmos/Libraries/notify.lua")

  local OP_STATE, OP_UNLOCK, OP_SET, OP_CHANGE, OP_REMOVE = 1, 2, 3, 4, 5
  local OP_MEASURE, OP_AT_BOOT = 7, 9
  local NONE, SEALED, OPEN = 0, 1, 2
  local RIGHT, WRONG, FAILED = 2, 3, 4
  local ERR_WAIT, ERR_NO_DISK, ERR_BAD_NAME = 5, 9, 12
  local PULSE_DONE = 0x4c4f434b
  local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  local L = {
    door = ctx.door,                -- the keyring's `lock` door, or nil
    ep = nil,                       -- where the keyring pulses
    active = false,
    state = NONE,
    surface = nil,                  -- what the scene shows: back, then the lock
    back = nil,                     -- the blurred wallpaper alone
    field = nil,                    -- the password, as a secret
    named = false,                  -- the machine has a person: a name is asked too (D16)
    picture = "",                   -- their picture's name, shown above the fields (D17)
    name = "",                      -- the name typed, in the clear: it is not a secret
    person = "",                    -- the one person's user name, filled in for them
    focus = 2,                      -- 1 the name, 2 the password
    checking = false,
    said = "",                      -- under the field
    hint = "",
    wait_until = 0,                 -- the counter when the next try may go
    shake_until = 0,
    minute = -1,
    arrived = 0,                    -- notifications since it locked
    newest = nil,                   -- the last one counted; nil: not counting
    count_at = 0,                   -- the counter when to look again
    after = nil,                    -- what runs at the first unlock: the desktop
    buttons = {},                   -- Restart and Shut Down, where drawn
    hover = nil,
    idle_minutes = 0,               -- Never unless chosen (D19)
    last_touch = sys.ticks(),
    holds = {},                     -- windows holding the idle lock off
    mode = "lock",                  -- or "set": the first-password sheet
    sheet = nil,                    -- the sheet's fields, while it shows
  }

  local INK, SOFT = 0xffe6eaf2, 0xb3e6eaf2
  local STEM, ARMS = 0xff7fb0ff, 0xffff8a73

  -- The time as large as an outline face goes: 64 pixels, the kit's limit
  -- (`gfx.c`, `outline_load`), where the drawing has it nearer twice that.
  local face_time = gfx.face("ibmplexsans-semibold", math.min(64, px(112)))
                    or gfx.face("ibmplexsans", math.min(64, px(112))) or "title"
  local face_date = gfx.face("ibmplexsans", px(26)) or "ui"
  local face_name = gfx.face("ibmplexsanscondensed-semibold", px(46)) or face_date
  local face_ui = gfx.face("ibmplexsans", px(17)) or "ui"

  -- **The keyring asked how the machine stands**: a call it answers at once.
  local function ask_state()
    if not L.door then return nil end

    local ok, r = pcall(function() return crypto.secret():send(L.door, OP_STATE) end)

    if not ok or type(r) ~= "table" then return nil end

    L.state = r.state
    L.named = r.named and true or false
    L.picture = r.picture or ""
    L.person = r.name or ""
    return r
  end

  --
  -- **The K of the cover** (`assets/brand/kosmos-lockup-night.svg`): a stem
  -- and two arms in a box of a hundred, leaning as `skewX(-10)
  -- translate(9 0)` leans them, `size` pixels tall at `x`, `y`.
  --
  local function logo(s, x, y, size)
    local k = size / 100
    local lean = math.tan(math.rad(10))

    local function at(px_, py_)
      return x + (px_ + 9 - lean * py_) * k, y + py_ * k
    end

    local function shape(points, colour)
      local xy = {}

      for i = 1, #points, 2 do
        local a, b = at(points[i], points[i + 1])
        xy[#xy + 1] = math.floor(a + 0.5)
        xy[#xy + 1] = math.floor(b + 0.5)
      end

      s:polygon(xy, colour)
    end

    shape({ 14, 12, 34, 12, 34, 88, 14, 88 }, STEM)
    shape({ 86, 12, 62, 12, 36, 50, 60, 50 }, ARMS)
    shape({ 36, 50, 60, 50, 88, 88, 64, 88 }, ARMS)

    local name_x = math.floor(x + size * 1.05)
    local name_y = math.floor(y + (size - gfx.height(face_name)) / 2)

    s:text(name_x, name_y, "KOSMOS", INK, nil, face_name)
  end

  -- The wallpaper, blurred and darkened: what is behind the lock, and
  -- nothing else, since a window drawn blurred would still show its shape.
  local function make_back()
    local back = gfx.surface{ w = W, h = H }

    if not back then return nil end

    back:fill(0, 0, W, H, ctx.desktop_colour())

    local src, x, y, blurred = ctx.wallpaper()

    if src then
      local sw, sh = src:size()

      if blurred then
        back:blit(src, 0, 0, sw, sh, x, y)
      else
        local tmp = gfx.surface{ w = sw, h = sh }

        if tmp and tmp:blur(src, px(18), 3) then back:blit(tmp, 0, 0, sw, sh, x, y) end
        if tmp then tmp:free() end
      end
    end

    back:wash(0, 0, W, H, 0x66000000)
    return back
  end

  --
  -- **The pictures a person chooses from** (`tools/avatars.py`, D17): ten,
  -- in the image at 64 and 160 pixels, each decoded once and drawn smoothed
  -- to the size wanted, blended by its own alpha so the corners stay clear.
  --
  local PICTURES = { "planet", "moon", "rocket", "comet", "galaxy",
                     "sun", "earth", "astronaut", "mountains", "cat" }
  local decoded = {}

  local function avatar(s, name, x, y, size)
    local from = size > 64 and 160 or 64
    local key = name .. "-" .. from

    if decoded[key] == nil then
      decoded[key] = ctx.picture_from and ctx.picture_from("avatars/" .. key .. ".png") or false
    end

    local pic = decoded[key]

    if pic then s:stretch(pic, 0, 0, from, from, x, y, size, size, 255, true) end
    return pic and true or false
  end

  local function centred(s, text, y, colour, face)
    local w = gfx.measure(text, face)

    s:text((W - w) // 2, y, text, colour, nil, face)
  end

  -- Where the field is, shaken or not.
  local FIELD_W, FIELD_H = px(320), px(44)

  -- With a person on the machine the name's field is where the password's
  -- was, and the password's goes under it (D16).
  local function name_box()
    return (W - FIELD_W) // 2, H // 2 + px(40)
  end

  local function field_box()
    local x = (W - FIELD_W) // 2
    local y = H // 2 + px(40) + (L.named and (FIELD_H + px(12)) or 0)
    local now = sys.ticks()

    if now < L.shake_until then
      local left = (L.shake_until - now) * 1000 // HZ
      x = x + math.floor(math.sin(left / 18) * px(10) * left / 300)
    end

    return x, y
  end

  local function seconds_left()
    local left = L.wait_until - sys.ticks()

    if left <= 0 then return 0 end

    return (left + HZ - 1) // HZ
  end

  --
  -- **The first-password sheet** (`docs/login.md`, *Setting the password*,
  -- D1): *Choose a password for this machine* - the password twice, a hint
  -- if wanted, and *Cancel*. Opened from Preferences' Lock page, never at
  -- boot, since no password is the default. Drawn here, by the window
  -- manager, so the only processes that see a password typed at this
  -- keyboard are this one and the keyring. The hint is kept in the clear,
  -- so it is a Lua string; the two passwords are secrets, compared in C.
  --
  local SHEET_W = px(460)

  -- What each of the sheet's six places holds: the picture, a name in the
  -- clear, or a password, which is a secret (D16 put the two names first,
  -- D17 the picture before them). The passwords are `fields[focus - 3]`.
  -- After the fields, the tick box, which Tab reaches too and Space ticks
  -- (D18).
  local SHEET_KEYS = { "picture", "full", "user", "secret", "secret", "hint", "at_boot" }
  local SHEET_LABELS = { "Picture", "Full name", "User name", "Password", "Confirm password", "Hint (optional)" }
  local FIELDS_N = #SHEET_LABELS
  local SHEET_N = #SHEET_KEYS
  local PIC = px(40)

  -- The picture's row first, as wide as the fields, and the fields under it.
  local function sheet_rows()
    local x = (W - SHEET_W) // 2
    local y = H // 2 - px(300)
    local rows = { { label = SHEET_LABELS[1], x = x, y = y + px(92), w = SHEET_W, h = PIC } }

    for i = 2, FIELDS_N do
      rows[i] = { label = SHEET_LABELS[i], x = x, y = y + px(176) + (i - 2) * px(74),
                  w = SHEET_W, h = FIELD_H }
    end

    return rows, x, y
  end

  -- The user name a full name suggests, until the user name is typed
  -- itself: lower-case letters and digits, words joined by nothing, as a
  -- Mac makes an account name - "Ana María Pérez" is "anamariaperez".
  local function user_from(full)
    local plain = full:gsub("\xc3[\xa0-\xa5]", "a"):gsub("\xc3[\xa8-\xab]", "e")
                      :gsub("\xc3[\xac-\xaf]", "i"):gsub("\xc3[\xb2-\xb6]", "o")
                      :gsub("\xc3[\xb9-\xbc]", "u"):gsub("\xc3\xb1", "n")
                      :gsub("\xc3[\x80-\x85]", "a"):gsub("\xc3[\x88-\x8b]", "e")
                      :gsub("\xc3[\x8c-\x8f]", "i"):gsub("\xc3[\x92-\x96]", "o")
                      :gsub("\xc3[\x99-\x9c]", "u"):gsub("\xc3\x91", "n")

    return (plain:lower():gsub("[^a-z0-9]", "")):sub(1, 31)
  end

  local function draw_set(s)
    local sh = L.sheet
    local rows, x, y = sheet_rows()

    centred(s, "Who uses this machine?", y - px(20), INK, face_date)
    centred(s, "Your name and password are asked when Kosmos starts and when the screen",
            y + px(16), SOFT, face_ui)
    centred(s, "is locked. Your user name is also the name of your folder.",
            y + px(16) + gfx.height(face_ui) + px(2), SOFT, face_ui)

    L.targets = {}

    -- The pictures, the chosen one ringed, and the row lit while it has the
    -- keys - Left and Right choose then.
    local pr = rows[1]
    local gap = (pr.w - #PICTURES * PIC) // (#PICTURES - 1)

    if sh.focus == 1 then
      s:fill_round(pr.x - px(8), pr.y - px(8), pr.w + px(16), pr.h + px(16), 0x26ffffff, px(14))
    end

    for i, name in ipairs(PICTURES) do
      local ax = pr.x + (i - 1) * (PIC + gap)

      if i == sh.picture then
        s:fill_round(ax - px(4), pr.y - px(4), PIC + px(8), PIC + px(8), INK, (PIC + px(8)) // 2)
      end
      if not avatar(s, name, ax, pr.y, PIC) then
        s:fill_round(ax, pr.y, PIC, PIC, 0x40ffffff, PIC // 2)
      end
      L.targets[#L.targets + 1] = { what = "picture", n = i, x = ax, y = pr.y, w = PIC, h = PIC }
    end

    for i = 2, FIELDS_N do
      local r = rows[i]
      local lit = sh.focus == i

      s:text(r.x + px(4), r.y - gfx.height(face_ui) - px(4), r.label, SOFT, nil, face_ui)
      s:fill_round(r.x, r.y, r.w, r.h, lit and 0x40ffffff or 0x26ffffff, r.h // 2)
      s:frame_round(r.x, r.y, r.w, r.h, lit and 0xccffffff or 0x59ffffff, r.h // 2)

      local cy = r.y + r.h // 2

      if SHEET_KEYS[i] == "secret" then
        local n = sh.fields[i - 3]:length()
        local step = px(16)
        local shown = math.min(n, (r.w - px(40)) // step)

        for k = 0, shown - 1 do s:disc(r.x + px(22) + k * step, cy, px(5), INK) end
      else
        s:text(r.x + px(18), cy - gfx.height(face_ui) // 2, sh[SHEET_KEYS[i]], INK, nil, face_ui)
      end

      L.targets[#L.targets + 1] = { what = "field", n = i, x = r.x, y = r.y, w = r.w, h = r.h }
    end

    -- The tick box: *Sign in automatically* - the password not asked at
    -- boot (D18).
    local last = rows[FIELDS_N]
    local by = last.y + last.h + px(22)
    local box = px(18)
    local ticks = { { "at_boot", 7, "Sign in automatically", last.x } }

    for _, t in ipairs(ticks) do
      local tx = t[4]

      if sh.focus == t[2] then
        s:fill_round(tx - px(4), by - px(6), px(190), box + px(12), 0x26ffffff, px(8))
      end
      s:frame_round(tx + px(4), by, box, box, 0xccffffff, px(4))
      if sh[t[1]] then s:fill_round(tx + px(8), by + px(4), box - px(8), box - px(8), INK, px(2)) end
      s:text(tx + px(4) + box + px(10), by + (box - gfx.height(face_ui)) // 2, t[3], INK, nil, face_ui)
      L.targets[#L.targets + 1] = { what = t[1], x = tx, y = by - px(4), w = px(190), h = box + px(8) }
    end

    -- What signing in at boot costs, said where it is chosen (D18); or
    -- what went wrong, or what is happening, which says more just now.
    if sh.said ~= "" then
      centred(s, sh.said, by + box + px(20), INK, face_ui)
    elseif sh.at_boot then
      centred(s, "Anyone with the disk can read your saved passwords.",
              by + box + px(20), SOFT, face_ui)
    end

    -- Cancel, and Continue.
    local bw, bh = px(150), px(40)
    local bx = last.x + last.w - 2 * bw - px(16)
    local byb = by + box + px(56)

    for _, b in ipairs({ { "cancel", "Cancel" }, { "set", "Continue" } }) do
      local lit = L.hover == b[1]
      local fill = b[1] == "set" and (lit and 0xff5b8de8 or 0xff4a7bd6) or (lit and 0x40ffffff or 0x26ffffff)
      local tw = gfx.measure(b[2], face_ui)

      s:fill_round(bx, byb, bw, bh, fill, bh // 2)
      s:text(bx + (bw - tw) // 2, byb + (bh - gfx.height(face_ui)) // 2, b[2], INK, nil, face_ui)
      L.targets[#L.targets + 1] = { what = b[1], x = bx, y = byb, w = bw, h = bh }
      bx = bx + bw + px(16)
    end
  end

  --
  -- **The Lock page's sheets** (`docs/login.md` L4, drawn in `login.html`,
  -- *Changing it, in the window manager's sheet*): Change, Remove, and
  -- *Sign in automatically* on and off (D18) - each asks the password here,
  -- over everything and holding every key as the lock does, so a password
  -- typed at this keyboard never passes through Preferences, which only
  -- asks for the sheet (`lock_sheet`). One shape for the four: a title, a
  -- sentence, one to three passwords, the hint for Change, Cancel and the
  -- button that does it.
  --
  local ASKS = {
    change = { title = "Change Password",
               says = { "Your saved passwords are kept." },
               fields = { "Current password", "New password", "Confirm password" }, hint = true,
               button = "Change", op = OP_CHANGE },
    remove = { title = "Remove the password?",
               says = { "Anyone at this computer can use it, and anyone with",
                        "the disk can read your saved passwords." },
               fields = { "Password" }, button = "Remove", op = OP_REMOVE },
    at_boot_on = { title = "Sign in automatically?",
                   says = { "Kosmos will start without asking for a password.",
                            "Anyone with the disk can read your saved passwords.",
                            "Super+L still locks the screen." },
                   fields = { "Password" }, button = "Turn On", op = OP_AT_BOOT,
                   at_boot = true },
    at_boot_off = { title = "Ask for Password at Startup?",
                    says = { "Kosmos will ask for your password every time it starts." },
                    fields = { "Password" }, button = "Turn Off", op = OP_AT_BOOT,
                    at_boot = false },
  }

  local function ask_rows()
    local a = L.ask
    local n = #a.spec.fields + (a.spec.hint and 1 or 0)
    local x = (W - SHEET_W) // 2
    local y = H // 2 - px(60) - n * px(37)
    local rows = {}

    for i = 1, n do
      rows[i] = { x = x, y = y + px(100) + (i - 1) * px(74), w = SHEET_W, h = FIELD_H,
                  label = a.spec.fields[i] or "Hint (optional)" }
    end

    return rows, x, y
  end

  local function draw_ask(s)
    local a = L.ask
    local rows, x, y = ask_rows()

    centred(s, a.spec.title, y - px(20), INK, face_date)
    for i, line in ipairs(a.spec.says) do
      centred(s, line, y + px(16) + (i - 1) * (gfx.height(face_ui) + px(2)), SOFT, face_ui)
    end

    L.targets = {}

    for i, r in ipairs(rows) do
      local lit = a.focus == i

      s:text(r.x + px(4), r.y - gfx.height(face_ui) - px(4), r.label, SOFT, nil, face_ui)
      s:fill_round(r.x, r.y, r.w, r.h, lit and 0x40ffffff or 0x26ffffff, r.h // 2)
      s:frame_round(r.x, r.y, r.w, r.h, lit and 0xccffffff or 0x59ffffff, r.h // 2)

      local cy = r.y + r.h // 2

      if a.fields[i] then
        local n = a.fields[i]:length()
        local step = px(16)

        for k = 0, math.min(n, (r.w - px(40)) // step) - 1 do
          s:disc(r.x + px(22) + k * step, cy, px(5), INK)
        end
      else
        s:text(r.x + px(18), cy - gfx.height(face_ui) // 2, a.hint, INK, nil, face_ui)
      end

      L.targets[#L.targets + 1] = { what = "field", n = i, x = r.x, y = r.y, w = r.w, h = r.h }
    end

    local last = rows[#rows]
    local by = last.y + last.h + px(20)

    if a.said ~= "" then centred(s, a.said, by, INK, face_ui) end

    local bw, bh = px(150), px(40)
    local bx = last.x + last.w - 2 * bw - px(16)
    local byb = by + px(40)

    for _, b in ipairs({ { "cancel", "Cancel" }, { "do", a.spec.button } }) do
      local lit = L.hover == b[1]
      local fill = b[1] == "do" and (lit and 0xff5b8de8 or 0xff4a7bd6) or (lit and 0x40ffffff or 0x26ffffff)
      local tw = gfx.measure(b[2], face_ui)

      s:fill_round(bx, byb, bw, bh, fill, bh // 2)
      s:text(bx + (bw - tw) // 2, byb + (bh - gfx.height(face_ui)) // 2, b[2], INK, nil, face_ui)
      L.targets[#L.targets + 1] = { what = b[1], x = bx, y = byb, w = bw, h = bh }
      bx = bx + bw + px(16)
    end
  end

  -- How many notifications arrived since it locked, under the date. Only
  -- the number: what they say stays behind the lock.
  local function draw_arrived(s, y)
    if L.arrived == 0 then return end

    local said = L.arrived == 1 and "1 notification" or L.arrived .. " notifications"
    local w, h = gfx.measure(said, face_ui) + px(28), gfx.height(face_ui) + px(8)

    s:fill_round((W - w) // 2, y, w, h, 0x2effffff, h // 2)
    centred(s, said, y + px(4), INK, face_ui)
  end

  -- Counts those posted since the last look. Something under way, such as
  -- an update's progress, is not counted. True when the number changed.
  local function count_arrived()
    local before = L.arrived

    for _, entry in ipairs(notify.all(L.newest)) do
      L.newest = entry.id
      if not entry.progress then L.arrived = L.arrived + 1 end
    end

    if L.arrived ~= before then
      print(("wm: the lock: %d arrived"):format(L.arrived))
    end
    return L.arrived ~= before
  end

  --
  -- **The whole lock, drawn**: the logo top left, the time and the date,
  -- the field and what is said under it, and Restart and Shut Down. Drawn
  -- whole each time it changes - a key, a second of a wait, a minute - over
  -- the kept background, which is one blit; the blur is made once a lock.
  --
  local function draw()
    local s = L.surface

    if not s then return end

    s:blit(L.back, 0, 0, W, H, 0, 0)

    logo(s, px(48), px(40), px(64))

    if L.mode == "set" or L.mode == "ask" then
      if L.mode == "set" then draw_set(s) else draw_ask(s) end
      ctx.add_damage(0, 0, W, H)
      return
    end

    local now = clock.now()
    local th = gfx.height(face_time)
    local ty = H // 2 - px(40) - th - gfx.height(face_date) - px(8)

    -- The person's picture over the name, as a Mac's login has it (D17),
    -- and the time and date moved up by its height.
    if L.named and L.picture ~= "" then
      local size = px(96)
      local ay = H // 2 + px(40) - px(24) - size

      s:fill_round((W - size) // 2 - px(3), ay - px(3), size + px(6), size + px(6), 0x99ffffff,
                   (size + px(6)) // 2)
      avatar(s, L.picture, (W - size) // 2, ay, size)
      ty = ty - size - px(28)
    end

    centred(s, clock.time_string(now), ty, INK, face_time)
    centred(s, clock.date_string(now), ty + th + px(4), SOFT, face_date)
    draw_arrived(s, ty + th + px(4) + gfx.height(face_date) + px(16))

    L.buttons = {}

    -- The name, when the machine has a person: typed, and shown as typed.
    if L.named then
      local nx, ny = name_box()
      local lit = L.focus == 1
      local ncy = ny + FIELD_H // 2

      s:fill_round(nx, ny, FIELD_W, FIELD_H, lit and 0x40ffffff or 0x33ffffff, FIELD_H // 2)
      s:frame_round(nx, ny, FIELD_W, FIELD_H, lit and 0xccffffff or 0x66ffffff, FIELD_H // 2)
      if L.name == "" then
        centred(s, "Name", ncy - gfx.height(face_ui) // 2, 0x99e6eaf2, face_ui)
      else
        centred(s, L.name, ncy - gfx.height(face_ui) // 2, INK, face_ui)
      end
      L.buttons[#L.buttons + 1] = { what = "field", n = 1, x = nx, y = ny, w = FIELD_W, h = FIELD_H }
    end

    -- The field: a pane of frosted white, the dots, and a caret.
    local fx, fy = field_box()
    local lit = L.named and L.focus == 2

    s:fill_round(fx, fy, FIELD_W, FIELD_H, lit and 0x40ffffff or 0x33ffffff, FIELD_H // 2)
    s:frame_round(fx, fy, FIELD_W, FIELD_H, lit and 0xccffffff or 0x66ffffff, FIELD_H // 2)
    if L.named then
      L.buttons[#L.buttons + 1] = { what = "field", n = 2, x = fx, y = fy, w = FIELD_W, h = FIELD_H }
    end

    local n = L.field and L.field:length() or 0
    local cy = fy + FIELD_H // 2

    if L.checking then
      centred(s, "Checking…", cy - gfx.height(face_ui) // 2, INK, face_ui)
    elseif n == 0 then
      local prompt = (L.state == NONE) and "Press Return to unlock" or "Password"

      centred(s, prompt, cy - gfx.height(face_ui) // 2, 0x99e6eaf2, face_ui)
    else
      local step = px(16)
      local shown = math.min(n, (FIELD_W - px(40)) // step)
      local x0 = fx + (FIELD_W - shown * step) // 2 + step // 2

      for i = 0, shown - 1 do s:disc(x0 + i * step, cy, px(5), INK) end
    end

    -- What is said under it: a wrong password, a wait, the hint.
    local line = L.said
    local wait = seconds_left()

    if wait > 0 then
      line = ("Try again in %d s"):format(wait)
    end

    local below = fy + FIELD_H + px(14)

    if line ~= "" then centred(s, line, below, INK, face_ui) end
    if L.hint ~= "" then
      centred(s, "Hint: " .. L.hint, below + gfx.height(face_ui) + px(6), SOFT, face_ui)
    end

    -- Restart and Shut Down, as a Mac's lock has them.
    local labels = { { "restart", "Restart" }, { "off", "Shut Down" } }
    local gap, bw, bh = px(40), px(120), px(36)
    local x = (W - (#labels * bw + (#labels - 1) * gap)) // 2
    local y = H - px(110)

    for _, b in ipairs(labels) do
      local lit = L.hover == b[1]

      s:fill_round(x, y, bw, bh, lit and 0x40ffffff or 0x1fffffff, bh // 2)
      local tw = gfx.measure(b[2], face_ui)
      s:text(x + (bw - tw) // 2, y + (bh - gfx.height(face_ui)) // 2, b[2], INK, nil, face_ui)
      L.buttons[#L.buttons + 1] = { what = b[1], x = x, y = y, w = bw, h = bh }
      x = x + bw + gap
    end

    ctx.add_damage(0, 0, W, H)
  end

  --
  -- **Shown**: `why` is "boot", "key", "menu" or "idle", for the log.
  -- With no door - a window manager started without the keyring's - there
  -- is nothing to check a password against, and it does not show.
  --
  function L.show(why, mode, what)
    if L.active then return true end
    if not L.door then
      print("wm: no lock: this window manager was not handed the keyring's lock door")
      return false
    end

    ask_state()

    -- The Lock page's sheets ask only what the machine can answer: Set on
    -- one with no password, the others on one with a password, and the
    -- automatic sign-in on one with a person (D18).
    if mode == "set" and L.state ~= NONE then return false end
    if mode == "ask" and (not ASKS[what] or L.state == NONE
                          or (ASKS[what].op == OP_AT_BOOT and not L.named)) then
      return false
    end

    L.surface = gfx.surface{ w = W, h = H, shared = true }
    L.back = L.surface and make_back()

    if not (L.surface and L.back) then
      if L.surface then L.surface:free() end
      L.surface = nil
      print("wm: no lock: no memory for its picture")
      return false
    end

    L.ep = L.ep or sys.endpoint()
    L.field = crypto.secret()
    L.mode = mode or "lock"
    L.sheet = (L.mode == "set")
              and { fields = { crypto.secret(), crypto.secret() }, hint = "", focus = 2,
                    full = "", user = "", user_typed = false,
                    picture = sys.ticks() % #PICTURES + 1,
                    -- Ticked unless untouched (D19): one person at home signs in
                    -- at boot, and asking every time is what they opt into.
                    at_boot = true, said = "" } or nil
    L.ask = nil
    if L.mode == "ask" then
      local spec = ASKS[what]
      local fields = {}

      for i = 1, #spec.fields do fields[i] = crypto.secret() end
      L.ask = { what = what, spec = spec, fields = fields, hint = "", focus = 1, said = "" }
    end
    -- There is one person, so their name is filled in and the password is
    -- what is asked (Diego, 1 December 2026); the name stays editable.
    L.name = L.named and L.person or ""
    L.focus = (L.named and L.name == "") and 1 or 2
    L.active, OUT.locked = true, true
    L.checking, L.said, L.hint, L.hover = false, "", "", nil
    L.minute = -1
    L.arrived = 0
    L.newest = L.mode == "lock" and prefs.read("lock").notifications ~= "none"
               and notify.newest() or nil
    if OUT.release_capture then OUT.release_capture("locked") end
    draw()
    if L.mode == "set" then
      print("wm: the first-password sheet (" .. why .. ")")
    elseif L.mode == "ask" then
      print(("wm: the %s sheet (%s)"):format(what, why))
    else
      print(("wm: locked (%s), %s"):format(why, L.state == NONE and "no password" or "a password"))
    end
    return true
  end

  -- **Open**: everything as it was, and the desktop started if the boot's
  -- lock held it back.
  local function open()
    L.active, OUT.locked = false, false
    L.checking = false
    if L.field then L.field:clear() end
    L.field = nil
    if L.sheet then
      L.sheet.fields[1]:clear()
      L.sheet.fields[2]:clear()
      L.sheet = nil
    end
    if L.ask then
      for _, f in ipairs(L.ask.fields) do f:clear() end
      L.ask = nil
      print("wm: the sheet closed")
    else
      print("wm: unlocked")
    end
    L.mode = "lock"
    L.name = ""
    if L.surface then L.surface:free() end
    if L.back then L.back:free() end
    L.surface, L.back = nil, nil
    L.last_touch = sys.ticks()
    ctx.add_damage(0, 0, W, H)

    local after = L.after

    L.after = nil
    if after then after() end
  end

  -- Pulses left from a check nobody waited for - a MEASURE the Lock page
  -- asked for - are taken before a new one goes, so a verdict is never
  -- read from another check's pulse.
  local function drain()
    if not L.ep then return end
    for _ = 1, 64 do
      if sys.receive(L.ep, true) == nil then return end
    end
  end

  local function submit()
    if L.checking or seconds_left() > 0 then return end

    if L.state == NONE then
      open()
      return
    end

    if L.named and L.focus == 1 then
      if L.name ~= "" then L.focus = 2 draw() end
      return
    end

    if L.field:length() == 0 then return end
    if L.named and L.name == "" then L.focus = 1 draw() return end

    local field = L.field

    L.field = crypto.secret()
    drain()

    local ok, r = pcall(function()
      return field:send(L.door, OP_UNLOCK, { notify = L.ep, name = L.named and L.name or nil })
    end)

    field:clear()

    if not ok or type(r) ~= "table" then
      L.said = "The keyring did not answer"
      print("wm: the lock's UNLOCK went nowhere: " .. tostring(r))
    elseif r.error == 0 then
      L.checking, L.said = true, ""
    elseif r.error == ERR_WAIT then
      L.wait_until = sys.ticks() + r.wait * HZ
      L.said = ""
    else
      L.said = ("The keyring refused it (%d)"):format(r.error)
    end

    draw()
  end

  -- **Set Password**: four characters at least, typed the same twice, then
  -- SET - taken at once, hashed on the keyring's thread, and pulsed.
  local function submit_set()
    local sh = L.sheet

    if L.checking then return end

    local first, again = sh.fields[1], sh.fields[2]

    if sh.full:match("^%s*$") then
      sh.said, sh.focus = "Type your name", 2
    elseif not sh.user:match("^[a-z0-9][a-z0-9%-]*$") then
      sh.said, sh.focus = "A user name is lower-case letters, digits and -", 3
    elseif first:length() < 4 then
      sh.said = "At least four characters"
    elseif not first:same(again) then
      sh.said = "The two passwords are not the same"
      again:clear()
      sh.focus = 5
    else
      drain()
      local ok, r = pcall(function()
        return crypto.secret():send(L.door, OP_SET, { fresh = first, hint = sh.hint, notify = L.ep,
                                                      name = sh.user, full = sh.full,
                                                      picture = PICTURES[sh.picture],
                                                      at_boot = sh.at_boot })
      end)

      first:clear()
      again:clear()
      sh.focus = 4

      if not ok or type(r) ~= "table" then
        sh.said = "The keyring did not answer"
      elseif r.error == 0 then
        L.checking, sh.said = true, "Setting password…"
      elseif r.error == ERR_NO_DISK then
        sh.said = "This machine has no disk to keep a password on"
      elseif r.error == ERR_BAD_NAME then
        sh.said, sh.focus = "That name cannot be kept; try another", 2
      else
        sh.said = ("The keyring refused it (%d)"):format(r.error)
      end
    end

    draw()
  end

  -- **A Lock page sheet's button**: the passwords checked here where they
  -- can be - four characters, the same twice - and the rest the keyring's.
  local function submit_ask()
    local a = L.ask

    if L.checking then return end

    local f = a.fields
    local spec = a.spec

    if f[1]:length() == 0 then
      a.said, a.focus = "Type the password", 1
    elseif spec.op == OP_CHANGE and f[2]:length() < 4 then
      a.said, a.focus = "At least four characters", 2
    elseif spec.op == OP_CHANGE and not f[2]:same(f[3]) then
      a.said, a.focus = "The two new passwords are not the same", 3
      f[3]:clear()
    else
      drain()
      local ok, r = pcall(function()
        return f[1]:send(L.door, spec.op, { fresh = f[2], hint = spec.hint and a.hint or nil,
                                            notify = L.ep, at_boot = spec.at_boot })
      end)

      for _, x in ipairs(f) do x:clear() end
      a.focus = 1

      if not ok or type(r) ~= "table" then
        a.said = "The keyring did not answer"
      elseif r.error == 0 then
        L.checking, a.said = true, "Checking…"
      elseif r.error == ERR_WAIT then
        a.said = ("Too many wrong tries; try again in %d s"):format(r.wait)
      else
        a.said = ("The keyring refused it (%d)"):format(r.error)
      end
    end

    draw()
  end

  -- **Cancel**: no password, as before the sheet was opened.
  local function cancel_set()
    if L.checking then return end

    print("wm: no password set")
    open()
  end

  -- The verdict, once the keyring has pulsed.
  local function verdict()
    local r = ask_state()

    L.checking = false

    if L.mode == "set" then
      if r and r.verdict == RIGHT then
        print(("wm: a password set for this machine, for %s, with the picture %s%s"):format(
              L.sheet.user, r.picture ~= "" and r.picture or "none",
              r.at_boot and ", signed in at boot" or ""))
        open()
        return
      end

      L.sheet.said = "It could not be set; try again"
      draw()
      return
    end

    if L.mode == "ask" then
      local a = L.ask

      if r and r.verdict == RIGHT then
        print(("wm: the %s sheet done%s"):format(a.what,
              a.spec.op == OP_AT_BOOT and (r.at_boot and ", signed in at boot" or ", asked at boot")
              or ""))
        open()
        return
      elseif r and r.verdict == WRONG then
        a.said = "Wrong password"
        L.shake_until = sys.ticks() + HZ * 3 // 10
        print(("wm: the %s sheet: a wrong password, %d in a row"):format(a.what, r.tries))
      else
        a.said = "It could not be done; nothing changed"
      end
      draw()
      return
    end

    if not r then
      L.said = "The keyring did not answer"
    elseif r.verdict == RIGHT then
      open()
      return
    elseif r.verdict == WRONG then
      L.said = L.named and "Wrong name or password" or "Wrong password"
      L.shake_until = sys.ticks() + HZ * 3 // 10
      L.hint = r.hint or ""
      if (r.wait or 0) > 0 then L.wait_until = sys.ticks() + r.wait * HZ end
      print(("wm: the lock: a wrong password, %d in a row, %d s to wait"):format(r.tries, r.wait))
    elseif r.verdict == FAILED then
      L.said = "It could not be checked; try again"
    end

    draw()
  end

  --
  -- **A key, while it shows** - every byte the window manager read, and nil
  -- at the end of a read (`wm/keys.lua`). An escape sequence - an arrow, a
  -- Super chord - is read whole and dropped; Escape alone empties the field.
  --
  local esc = 0

  function L.key(c)
    L.last_touch = sys.ticks()

    if c == nil then
      if esc == 1 and L.mode == "ask" then
        esc = 0
        if not L.checking then open() end              -- Escape: Cancel
      elseif esc == 1 and L.mode == "set" then
        esc = 0
      elseif esc == 1 then
        esc = 0
        L.field:clear()
        L.said = ""
        draw()
      end
      return
    end

    if esc == 1 then
      if c == 91 or c == 79 then esc = 2 return end    -- [ or O
      esc = 0
    elseif esc == 2 then
      if c >= 0x20 and c <= 0x3f then return end         -- a parameter
      esc = 0
      if c == 90 and L.ask then
        local n = #L.ask.spec.fields + (L.ask.spec.hint and 1 or 0)
        L.ask.focus = (L.ask.focus + n - 2) % n + 1
        draw()
      elseif c == 90 and L.sheet then                    -- Shift-Tab: back a field
        L.sheet.focus = (L.sheet.focus + SHEET_N - 2) % SHEET_N + 1
        draw()
      elseif (c == 67 or c == 68) and L.sheet and L.sheet.focus == 1 then
        -- Right and Left, on the pictures: the next or the last, and no
        -- further than the ends.
        local sh = L.sheet
        sh.picture = math.max(1, math.min(#PICTURES, sh.picture + (c == 67 and 1 or -1)))
        draw()
      elseif c == 90 and L.named then
        L.focus = 3 - L.focus
        draw()
      end
      return                                             -- the sequence's end
    end

    if c == 27 then esc = 1 return end

    if L.checking then return end

    if L.mode == "ask" then
      local a = L.ask
      local n = #a.spec.fields + (a.spec.hint and 1 or 0)
      local f = a.fields[a.focus]

      -- Return answers the sheet from any field, as a sheet's default
      -- button does; Tab is what moves between them.
      if c == 13 or c == 10 then
        submit_ask()
      elseif c == 9 then
        a.focus = a.focus % n + 1
        draw()
      elseif c == 127 or c == 8 then
        if f then f:back() else a.hint = a.hint:gsub("[\x80-\xbf]*[^\x80-\xbf]$", "") end
        draw()
      elseif c >= 0x20 then
        if f then
          f:add(string.char(c))
        elseif #a.hint < 120 then
          a.hint = a.hint .. string.char(c)
        end
        a.said = ""
        draw()
      end
      return
    end

    if L.mode == "set" then
      local sh = L.sheet

      local key = SHEET_KEYS[sh.focus]
      local trim = "[\x80-\xbf]*[^\x80-\xbf]$"

      if c == 13 or c == 10 then
        submit_set()
      elseif c == 9 then
        sh.focus = sh.focus % SHEET_N + 1
        draw()
      elseif key == "picture" then
        return                                           -- the pictures take arrows alone
      elseif key == "at_boot" then
        if c == 32 then
          sh[key] = not sh[key]
          draw()
        end
      elseif c == 127 or c == 8 then
        if key == "secret" then
          sh.fields[sh.focus - 3]:back()
        else
          sh[key] = sh[key]:gsub(trim, "")
          if key == "user" then sh.user_typed = true end
          if key == "full" and not sh.user_typed then sh.user = user_from(sh.full) end
        end
        draw()
      elseif c >= 0x20 then
        local ch = string.char(c)

        if key == "secret" then
          sh.fields[sh.focus - 3]:add(ch)
        elseif key == "user" then
          ch = ch:lower()
          if ch:match("[a-z0-9%-]") and #sh.user < 31 then
            sh.user, sh.user_typed = sh.user .. ch, true
          end
        elseif #sh[key] < (key == "hint" and 120 or 63) then
          sh[key] = sh[key] .. ch
          if key == "full" and not sh.user_typed then sh.user = user_from(sh.full) end
        end
        sh.said = ""
        draw()
      end
      return
    end

    if c == 13 or c == 10 then
      submit()
    elseif c == 9 and L.named then
      L.focus = 3 - L.focus
      draw()
    elseif L.named and L.focus == 1 then
      if c == 127 or c == 8 then
        L.name = L.name:gsub("[\x80-\xbf]*[^\x80-\xbf]$", "")
        draw()
      elseif c >= 0x20 and #L.name < 63 then
        L.name = L.name .. string.char(c)
        if L.said ~= "" then L.said = "" end
        draw()
      end
    elseif c == 127 or c == 8 then
      L.field:back()
      draw()
    elseif c >= 0x20 then
      if seconds_left() == 0 and L.field:add(string.char(c)) then
        if L.said ~= "" then L.said = "" end
        draw()
      end
    end
  end

  -- **The pointer**: Restart and Shut Down lit and pressed, nothing else.
  local function button_at(x, y)
    for _, b in ipairs(L.mode ~= "lock" and (L.targets or {}) or L.buttons) do
      if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then return b end
    end
  end

  function L.pointer(x, y, pressed, moved)
    if moved then
      L.last_touch = sys.ticks()

      local b = button_at(x, y)
      local over = b and b.what or nil

      if over ~= L.hover then
        L.hover = over
        draw()
      end
    end

    if pressed then
      local b = button_at(x, y)

      if b and L.mode == "ask" then
        if b.what == "field" then
          L.ask.focus = b.n
          draw()
        elseif b.what == "do" then
          submit_ask()
        elseif b.what == "cancel" and not L.checking then
          open()
        end
      elseif b and L.mode == "set" then
        if b.what == "field" then
          L.sheet.focus = b.n
          draw()
        elseif b.what == "picture" then
          L.sheet.picture, L.sheet.focus = b.n, 1
          draw()
        elseif b.what == "at_boot" then
          L.sheet[b.what] = not L.sheet[b.what]
          draw()
        elseif b.what == "set" then
          submit_set()
        elseif b.what == "cancel" then
          cancel_set()
        end
      elseif b and b.what == "field" then
        L.focus = b.n
        draw()
      elseif b then
        print("wm: the lock's " .. b.what)
        ctx.power(b.what)
      end
    end
  end

  -- **Each pass**: the pulse looked for while a check is out, the shake
  -- and a wait drawn as they run, the time each minute, and - unlocked -
  -- the idle lock.
  local said_wait = 0

  function L.tick()
    if not L.active then
      L.idle()
      return
    end

    if L.checking then
      local news = sys.receive(L.ep, true)

      if type(news) == "table" and news.pulse and news.code == PULSE_DONE then
        verdict()
      end
    end

    local now = sys.ticks()
    local wait = seconds_left()
    local t = clock.now()
    local minute = t and (t.hour * 60 + t.min) or 0
    local more = false

    if L.newest and now >= L.count_at then
      L.count_at = now + HZ
      more = count_arrived()
    end

    if more or now < L.shake_until + HZ // 20 or wait ~= said_wait or minute ~= L.minute then
      said_wait, L.minute = wait, minute
      draw()
    end
  end

  -- Whether a pass should wake soon: a check out, or something moving.
  function L.busy()
    return L.active and (L.checking or sys.ticks() < L.shake_until or seconds_left() > 0)
  end

  --
  -- **Idle**: after `idle_minutes` without a key or the pointer moving, on a
  -- machine with a password, unless a window holds it off (`hold_idle` - a
  -- film being watched with no hands on the keyboard). Never, when the Lock
  -- page says so (0).
  --
  function L.touch()
    L.last_touch = sys.ticks()
  end

  function L.hold(handle, on)
    L.holds[handle] = on and true or nil
  end

  function L.idle()
    if L.state == NONE or L.idle_minutes <= 0 or not L.door then return end

    for handle in pairs(L.holds) do
      if ctx.alive(handle) then return end
      L.holds[handle] = nil
    end

    if (sys.ticks() - L.last_touch) >= L.idle_minutes * 60 * HZ then
      L.show("idle")
    end
  end

  --
  -- **At boot**: with a password, the lock first, and the desktop - the
  -- Deskbar, the dock, the Startup items - after it (D7). `start` is what
  -- starts them. `opt/kosmos/lock=none` is the harness's word: it changes
  -- nothing on a machine with a password, which the log says.
  --
  function L.boot(start)
    local kept = prefs.read("lock")

    if type(kept) == "table" and tonumber(kept.idle_minutes) then
      L.idle_minutes = math.floor(tonumber(kept.idle_minutes))
    end

    local r = ask_state()

    if sys.boot("opt/kosmos/lock") == "none" and r and r.state ~= NONE then
      print("wm: lock=none is ignored on a machine with a password")
    end

    -- **Signed in at boot** (D18): the keyring opened with the key its
    -- person asked to keep, so nothing is asked; Super+L still asks.
    if r and r.state == OPEN and r.at_boot then
      print("wm: signed in at boot, without the password, as asked")
    end

    if r and r.state == SEALED then
      L.after = start

      if L.show("boot") then return end

      L.after = nil
    end

    -- **No password is the default** (Diego, 4 December 2026: "By default
    -- there is no user pass", "Unless the user opts in for a user and
    -- password, login screen security"). A machine with none starts its
    -- desktop and asks nothing; the first-password sheet opens only from
    -- Preferences' Lock page, Set Password... (`lock_sheet`). It used to
    -- come at every boot until a password was set or *Don't ask again* was
    -- ticked (D1).
    start()
  end

  --
  -- **What the Lock page reads** (`lock_state`): how the machine stands, as
  -- the keyring says it, and the idle minutes - no password, no hint, no
  -- name typed. And **what it sets**: the idle minutes (`lock_idle`), kept
  -- by the page in `/Home/Preferences/lock` and told here so they take now;
  -- and a MEASURE (`lock_measure`), whose cost the page reads back once
  -- the keyring has it.
  --
  function L.page_state()
    local r = ask_state()

    if not r then return { ok = false, error = "no keyring" } end

    return { ok = true, state = ({ [NONE] = "none", [SEALED] = "sealed", [OPEN] = "open" })[r.state],
             named = r.named, at_boot = r.at_boot, picture = r.picture,
             passes = r.passes, memory_kib = r.memory_kib, check_ms = r.check_ms,
             idle_minutes = L.idle_minutes }
  end

  function L.set_idle(minutes)
    L.idle_minutes = math.max(0, math.floor(tonumber(minutes) or 10))
    L.last_touch = sys.ticks()
    print(("wm: the lock after %d minutes idle"):format(L.idle_minutes))
  end

  -- The person has left, by shutting the lid: the idle time is over at once.
  function L.away()
    L.last_touch = sys.ticks() - L.idle_minutes * 60 * HZ
  end

  function L.measure()
    if not L.door or L.checking then return false end

    L.ep = L.ep or sys.endpoint()

    local ok, r = pcall(function()
      return crypto.secret():send(L.door, OP_MEASURE, { notify = L.ep })
    end)

    return ok and type(r) == "table" and r.error == 0
  end

  return L
end
