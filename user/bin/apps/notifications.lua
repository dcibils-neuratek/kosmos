-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon notifications
-- kosmos: name Notifications
-- kosmos: section none
-- kosmos: needs screen
-- kosmos: folders all
--
-- notifications: what applications have said, shown (`roadmap.md`,
-- *Notifications*, step 2; the drawing is `docs/notifications.html`).
--
--   notifications          the banners: started with the desktop
--   notifications panel    the history, from the clock in the strip
--
-- **Banners.** A process of its own rather than more of the Deskbar: it
-- asks the notification server four times a second what came after the
-- last number it saw, and shows each at the top right under the strip - a
-- card with who said it, when, the title and a line - for as long as the
-- person asked (five seconds unless they said otherwise), or until closed
-- when it is an alert. Several stack, newest on top, three at most; a
-- press on one opens what it names, the cross closes it. While nothing is
-- shown there is no window at all, and the asking is one call a quarter
-- of a second.
--
-- **The person's rules are applied here**, not by the server, which keeps
-- everything (`notifyproto.h`): Do Not Disturb holds every banner, and an
-- application turned off in Preferences shows none; both are still in the
-- history. They are `/Home/Preferences/notifications`, read when something
-- arrives - which is rarely - rather than on a clock.
--
-- **Something under way** (`docs/updating.md`, drawn in
-- `docs/updating.html`): a notification with a progress stays, and is
-- asked again by its number at the same four times a second - its words,
-- its bar and the words under the bar redrawn as its poster changes them,
-- and the banner gone when its poster removes it. Its buttons (`actions`)
-- start what they name through the window manager. Under Do Not Disturb it
-- is held like any other; one marked urgent - an update that failed, so an
-- application will not open - is shown anyway. The property `progress`
-- says whether a banner showing something under way is up, which the
-- Deskbar reads to put its ring in the strip when none is.
--
-- **The window is a banner** (`ui.window{ banner = true }`): it takes a
-- press and never the keys, so a banner arriving while somebody types
-- takes nothing from them, and it is drawn in front of every window.
--
-- **The history** is a popup under the strip at the right, as a press on
-- the clock opens it: Do Not Disturb, Clear all, and everything kept,
-- grouped by who said it, newest first. A press outside closes it, which
-- is also how a second press on the clock does. **While it is open there
-- are no banners**, as the drawing has it: it tells the banners showing to
-- go (`/Running/Notifications/hide`), and the banners hold what comes while
-- it is there (`/Running/Notification history`) - it is in the history.

local ui     = use("/Kosmos/Libraries/ui.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local clock  = use("/Kosmos/Libraries/clock.lua")
local types  = use("/Kosmos/Libraries/filetypes.lua")
local files  = use("/Kosmos/Libraries/files.lua")
local theme  = ui.theme

local prefs  = use("/Kosmos/Libraries/prefs.lua")
local HISTORY = "Notification history"      -- its window's title, and /Running name

local mode = tostring(args or ""):match("^%s*(%S*)")

--------------------------------------------------------------------------
-- What both halves need.
--------------------------------------------------------------------------

-- The person's rules, with the drawing's defaults: banners for five
-- seconds, two hundred kept, nothing silenced.
local function rules()
  local r = prefs.read("notifications")

  return {
    dnd = r.dnd == true,
    seconds = tonumber(r.seconds) or 5,
    keep = tonumber(r.keep) or 200,
    off = type(r.off) == "table" and r.off or {},
  }
end

local function save_rule(key, value)
  return prefs.open("notifications"):set(key, value)
end

-- An application's name and picture, by the file it runs: what its header
-- declares (`kosmos: name`, `kosmos: icon`), asked once a file.
local known = {}

local function sender(e)
  local key = notify.key(e)
  local got = known[key]

  if got then return got end

  local attrs = (e.from ~= "") and fs.getattr(e.from) or nil
  local names = {}

  if attrs and attrs.title and attrs.title ~= "" then names[e.from] = attrs.title end

  local name = notify.who(e, names)

  got = { name = name,
          icon = (name == "System" or e.from == "") and "about"
                 or (attrs and attrs.icon) or "app" }
  known[key] = got
  return got
end

-- "now", "3 min ago", or the time of day it came, as the drawing has them.
local function when(e)
  local age = notify.age(e)

  if age < 60 then return "now" end
  if age < 3600 then return ("%d min ago"):format(age // 60) end

  local t = clock.now()

  if not t then return ("%d h ago"):format(age // 3600) end

  local m = ((t.hour * 60 + t.min - age // 60) % 1440 + 1440) % 1440

  return ("%02d:%02d"):format(m // 60, m % 60)
end

-- What a press on one does: opens what it names as Tracker would - a
-- folder in a Tracker window, a file with what opens its type (`filetypes`)
-- - or nothing, when it names nothing. (It went through `open`, which starts
-- an application and refused a folder; the first notification it caused was
-- its own, "Open stopped".)
local function act(e)
  local path = e.open

  if not path or path == "" then return end

  local attrs = fs.getattr(path)
  local program = (attrs and attrs.kind == "directory") and "tracker"
                  or types.opener(path, attrs)

  if not program then
    print("notifications: nothing opens " .. path)
    return
  end

  fs.send("/Running/wm", { type = "launch", program = program,
                           args = files.quote(path), poster = e.from })
  print(("notifications: opened %s with %s"):format(path, program))
end

-- A button's press: the program it names started, with its words, as at
-- the prompt - `systemapps`, `packages`.
local function start(action, poster)
  local program, words = tostring(action[2] or ""):match("^%s*(%S+)%s*(.-)%s*$")

  if not program then return end

  fs.send("/Running/wm", { type = "launch", program = program, args = words, wait = false,
                           poster = poster })
  print(("notifications: %s started %s"):format(tostring(action[1]), tostring(action[2])))
end

-- The kit's sizes (the Astra review, `hig.md` 16): a title in the title
-- face, its words in the row's, and who said it and when in the type
-- scale's small (`theme.scale`). They were 15, 14 and 13, a size of this
-- window's own smaller than every window beside it.
local SMALL = ui.type("small")
local BODY  = "ui"
local TITLE = "title"

-- The drawing's surfaces for Night, and the look's own otherwise: a card a
-- shade lighter than a window, its hairline, the muted ink.
--
-- **Under a glass look** (Liquid Glass LG4) a card is the look's tint, with
-- its own alpha, and the window manager frosts what is behind it with the
-- wallpaper's glass, as it does the dock. It has no shadow then - glass is
-- laid wherever the banner draws, so a shadow would be a smudge of frosted
-- wallpaper rather than a shade - and its words are drawn without a ground
-- of their own, which over a see-through card would be a box. Only the
-- banners: the history is a window, and its cards stay solid on its ground.
--
local function palette(banner)
  local glass = banner and theme.glassy()

  return {
    card  = glass and theme.glass_tint or theme.raised or 0xff2a3344,
    back  = not glass and (theme.raised or 0xff2a3344) or nil,
    glass = glass,
    line  = glass and 0x60ffffff or 0x30ffffff,
    ink   = theme.text,
    muted = theme.text_dim,
    alert = 0x8cff8c78,
    x     = theme.sunken or 0xff3a4558,
    track = theme.sunken or 0xff343f53,
  }
end

--------------------------------------------------------------------------
-- The banners.
--------------------------------------------------------------------------

local CARD_W  = 400
local PAD_X, PAD_Y = 14, 12
local ICON    = 40
local GAP     = 10
local EDGE    = 8          -- room round the cards for the cross and the shadow
local SHOWN   = 3
local R       = 20
local BAR_H   = 6          -- `docs/updating.html`'s bar: 6 tall, 9 under the words
local BTN_H   = 24         -- and its buttons: a pill, 9 under what is above

-- The body's lines as drawn: each of its own lines wrapped, two at most
-- for a plain banner and three for one with a bar or buttons, which say
-- more ("JetSki opens when WebKit is in" under the bytes).
local function body_lines(e, text_w)
  if e.body == "" then return {} end

  local most = (e.progress or #(e.actions or {}) > 0) and 3 or 2
  local out = {}

  for para in (e.body .. "\n"):gmatch("(.-)\n") do
    for _, l in ipairs(ui.wrapped(para, text_w, BODY, most - #out)) do
      if #out < most then out[#out + 1] = l end
    end
  end

  return out
end

local function card_h(e)
  local text_w = CARD_W - 2 * PAD_X - ICON - 12
  local h = PAD_Y + gfx.height(SMALL) + 2 + gfx.height(TITLE)
            + #body_lines(e, text_w) * (gfx.height(BODY) + 2)

  if e.progress then h = h + 9 + BAR_H + 4 + gfx.height(SMALL) end
  if #(e.actions or {}) > 0 then h = h + 9 + BTN_H end

  return h + PAD_Y
end

-- Where a card's buttons are, from its top left: `{ x, y, w, h, action }`.
local function buttons_of(e, x, y)
  local out = {}

  if #(e.actions or {}) == 0 then return out end

  local text_x = x + PAD_X + ICON + 12
  local by = y + card_h(e) - PAD_Y - BTN_H
  local bx = text_x

  for _, a in ipairs(e.actions) do
    local w = gfx.measure(a[1], SMALL) + 24

    out[#out + 1] = { x = bx, y = by, w = w, h = BTN_H, action = a }
    bx = bx + w + 8
  end

  return out
end

local function draw_card(g, x, y, e, p, back)
  local who = sender(e)
  local h = card_h(e)
  local text_x = x + PAD_X + ICON + 12
  local text_w = CARD_W - (text_x - x) - PAD_X

  -- A soft shadow under it, the hairline round it, the card.
  if not p.glass then g:fill_round(x, y + 6, CARD_W, h, 0x22000000, R) end
  g:fill_round(x - 1, y - 1, CARD_W + 2, h + 2, e.alert and p.alert or p.line, R + 1)
  g:fill_round(x, y, CARD_W, h, p.card, R)

  g:icon(x + PAD_X, y + PAD_Y, who.icon .. ".png", ICON)

  local ty = y + PAD_Y
  local age = when(e)

  g:text(text_x, ty, who.name, p.ink, p.back, SMALL)
  g:text(x + CARD_W - PAD_X - gfx.measure(age, SMALL), ty, age, p.muted, p.back, SMALL)
  ty = ty + gfx.height(SMALL) + 2

  g:text(text_x, ty, ui.fitted(e.title, text_w, TITLE), p.ink, p.back, TITLE)
  ty = ty + gfx.height(TITLE)

  -- The first line muted, as every banner's; the lines after it, on one
  -- under way, are news about it - "JetSki opens when WebKit is in" - and
  -- in the ink.
  for i, line in ipairs(body_lines(e, text_w)) do
    g:text(text_x, ty, line, (e.progress and i > 1) and p.ink or p.muted, p.back, BODY)
    ty = ty + gfx.height(BODY) + 2
  end

  -- The bar, filled by how far, and what it counts under it.
  if e.progress then
    ty = ty + 9 - 2
    g:fill_round(text_x, ty, text_w, BAR_H, p.track, BAR_H // 2)

    local fw = math.floor(text_w * math.max(0, math.min(1, e.progress)) + 0.5)

    if fw > 0 then g:fill_round(text_x, ty, math.max(BAR_H, fw), BAR_H, theme.accent, BAR_H // 2) end

    ty = ty + BAR_H + 4

    local left, right = e.under and e.under[1] or "", e.under and e.under[2] or ""

    g:text(text_x, ty, left, p.muted, p.back, SMALL)
    g:text(text_x + text_w - gfx.measure(right, SMALL), ty, right, p.muted, p.back, SMALL)
  end

  -- Its buttons: the first the one to press when there are two.
  local bs = buttons_of(e, x, y)

  for i, b in ipairs(bs) do
    local go = (i == 1 and #bs > 1)

    g:fill_round(b.x, b.y, b.w, b.h, go and theme.accent or p.track, b.h // 2)
    g:text(b.x + 12, b.y + (b.h - gfx.height(SMALL)) // 2, b.action[1],
           go and (theme.text_on or 0xff0a1b38) or p.ink, nil, SMALL)
  end

  -- The cross at its top left corner, half over the edge, as the drawing.
  g:fill_round(x - 7, y - 7, 22, 22, p.line, 22 // 2)
  g:fill_round(x - 6, y - 6, 20, 20, p.x, 20 // 2)
  g:line_icon(x - 6 + 2, y - 6 + 2, "close", p.ink, 15)

  return h
end

local function banners()
  local seen = notify.newest()

  -- An alert from while the desktop was starting has not been shown yet.
  for _, e in ipairs(notify.all(0)) do
    if e.alert and notify.age(e) < 60 then
      seen = e.id - 1
      break
    end
  end
  local stack = {}             -- { e = entry, ends = counter or nil }, newest first
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local tick_hz = (sys.info() or {}).tick_hz or 100
  local kept = nil
  local win = nil

  print(("notifications: banners from %d on"):format(seen))

  -- Where the stack goes: the top right of what windows may cover, under
  -- the strip or the bar.
  local function corner(w)
    local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
    local sw = ui.screen()
    local top = tonumber(wa.y) or 32

    -- Beside a dock on the right edge, not under it (`wa.right`).
    return sw - (tonumber(wa.right) or 0) - 16 + EDGE - w, top + 10 - EDGE
  end

  local function stack_h()
    local h = 2 * EDGE

    for i, s in ipairs(stack) do
      h = h + card_h(s.e) + ((i > 1) and GAP or 0)
    end

    return h
  end

  -- Asked of the server: what came after the last seen, each through the
  -- person's rules. True when the stack changed.
  local function arrived()
    local changed = false
    local r = nil

    while true do
      local e = notify.next(seen)

      if not e then break end

      seen = e.id
      r = r or rules()

      if kept ~= r.keep then
        kept = r.keep
        notify.keep(kept)
      end

      if r.dnd and not e.urgent then
        print(("notifications: %d held, Do Not Disturb"):format(e.id))
      elseif fs.read("/Running/" .. HISTORY .. "/title") then
        print(("notifications: %d held, the history is open"):format(e.id))
      elseif r.off[notify.key(e)] then
        print(("notifications: %d held, %s is off"):format(e.id, notify.key(e)))
      else
        -- Under way, it stays until its poster says it is over.
        table.insert(stack, 1, { e = e, seconds = (not e.alert and not e.progress) and r.seconds or nil })
        print(("notifications: banner %d, %s"):format(e.id, e.title))
        changed = true
      end
    end

    while #stack > SHOWN do
      table.remove(stack)
      changed = true
    end

    -- **What is under way, asked again** by its number: its new words,
    -- or gone when its poster removed it.
    for i = #stack, 1, -1 do
      local s = stack[i]

      if s.e.progress then
        local now = notify.get(s.e.id)

        if not now then
          table.remove(stack, i)
          print(("notifications: banner %d over"):format(s.e.id))
          changed = true
        elseif now.title ~= s.e.title or now.body ~= s.e.body or now.progress ~= s.e.progress
               or now.under[1] ~= s.e.under[1] or now.under[2] ~= s.e.under[2] then
          s.e = now
          s.seconds = (not now.alert and not now.progress) and (r or rules()).seconds or nil
          print(("notifications: banner %d now %s, %d/1000"):format(now.id, now.title,
                math.floor((now.progress or 1) * 1000 + 0.5)))
          changed = true
        end
      end
    end

    return changed
  end

  -- Counted from when it is on the screen, not from when it came: a
  -- window takes a moment to open, and five seconds is how long it is seen.
  local function expired()
    local now, changed = sys.ticks(), false

    for i = #stack, 1, -1 do
      if stack[i].seconds and not stack[i].ends then
        stack[i].ends = now + stack[i].seconds * hz
      end

      if stack[i].ends and now >= stack[i].ends then
        table.remove(stack, i)
        changed = true
      end
    end

    return changed
  end

  local view
  local say_buttons          -- below, beside `hit`
  local at_x, at_y           -- where the stack is

  -- The bar came, went or moved, so the stack belongs somewhere else.
  local function misplaced()
    local x, y = corner(CARD_W + 2 * EDGE)

    return x ~= at_x or y ~= at_y
  end

  local function fit()
    local h = stack_h()
    local x, y = corner(CARD_W + 2 * EDGE)

    if win then
      win:resize(CARD_W + 2 * EDGE, h)
      win:move(x, y)
      at_x, at_y = x, y
      view:resize(CARD_W + 2 * EDGE, h)
      win.dirty = true
      say_buttons(x, y)
    end
  end

  -- The card a press at `y` landed on, whether it was on its cross, and
  -- the button it was on.
  local function hit(x, y)
    local cy = EDGE

    for i, s in ipairs(stack) do
      local h = card_h(s.e)

      if y >= cy - 7 and y < cy + h then
        local on_x = (x >= EDGE - 7 and x < EDGE + 15 and y < cy + 15)

        for _, b in ipairs(buttons_of(s.e, EDGE, cy)) do
          if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h then
            return i, false, b.action
          end
        end

        return i, on_x
      end

      cy = cy + h + GAP
    end

    return nil
  end

  -- Where each button is on the screen, said when the stack is placed, so
  -- a test presses the one it means.
  local buttons_said = nil

  function say_buttons(wx, wy)
    local cy = EDGE
    local lines = {}

    for _, s in ipairs(stack) do
      for _, b in ipairs(buttons_of(s.e, EDGE, cy)) do
        lines[#lines + 1] = ("notifications: banner %d button %s at %d,%d %dx%d"):format(s.e.id,
                              b.action[1], wx + b.x, wy + b.y, b.w, b.h)
      end

      cy = cy + card_h(s.e) + GAP
    end

    -- Said when they move, not on every change of the words.
    local text = table.concat(lines, "\n")

    if text ~= buttons_said then
      buttons_said = text
      if text ~= "" then print(text) end
    end
  end

  local function has_progress()
    for _, s in ipairs(stack) do
      if s.e.progress then return true end
    end

    return false
  end

  local function open_window()
    local w, h = CARD_W + 2 * EDGE, stack_h()
    local x, y = corner(w)

    -- `hide`, for the history to say it is opening: every banner goes.
    win = ui.window{ title = "Notifications", w = w, h = h, x = x, y = y, banner = true,
                     properties = { progress = {
                       get = function() return has_progress() and "1" or "0" end },
                       hide = {
                       get = function() return tostring(#stack) end,
                       set = function()
                         for i = #stack, 1, -1 do table.remove(stack, i) end
                         print("notifications: banners hidden for the history")
                       end } } }

    if not win then
      print("notifications: no banner window")
      stack = {}
      return
    end

    at_x, at_y = x, y
    print(("notifications: banners at %d,%d %dx%d"):format(x, y, w, h))
    say_buttons(x, y)

    view = ui.view{ x = 0, y = 0, w = w, h = h }

    function view:draw(g)
      local p = palette(true)

      g:fill(0, 0, self.w, self.h, 0x00000000)

      local cy = EDGE

      for _, s in ipairs(stack) do
        cy = cy + draw_card(g, EDGE, cy, s.e, p) + GAP
      end

      -- One banner's glass shape (LG4), so its rim is bent and lit as a
      -- glass window's; a stack of several is one picture with one shape,
      -- so it stays flat glass. Said only when it changed.
      if p.glass and #stack == 1 then
        win:rim(EDGE, EDGE, CARD_W, card_h(stack[1].e), R)
      else
        win:rim()
      end
    end

    -- A banner, or its x: done on the release over the same one - a click
    -- is a press and a release (Diego, 9 October, "in all kosmos").
    local function target_at(x, y)
      local i, on_x, button = hit(x, y)

      if not i then return nil end

      local s = stack[i]

      -- A button: what it names started; one under way stays, since it
      -- is still under way.
      if button then
        return "button:" .. tostring(s.e.id) .. ":" .. button[1], function()
          start(button, s.e.from)

          if not s.e.progress then
            for k, each in ipairs(stack) do
              if each == s then table.remove(stack, k) break end
            end
          end

          if #stack == 0 then win:close() else fit() end
        end
      end

      return (on_x and "x:" or "act:") .. tostring(s.e.id), function()
        for k, each in ipairs(stack) do
          if each == s then table.remove(stack, k) break end
        end

        if on_x then
          print(("notifications: closed %d"):format(s.e.id))
        else
          act(s.e)
        end

        if #stack == 0 then win:close() else fit() end
      end
    end

    function view:mouse(action, x, y)
      return ui.click(self, action, x, y, target_at)
    end

    win:add(view)

    -- Four times a second: what came, and what has had its time.
    win.tick_every = hz // 4
    win.on_frame = function()
      local changed = arrived()

      if expired() then changed = true end

      if #stack == 0 then
        win:close()
        return false
      end

      if changed or misplaced() then fit() end

      -- Its age moves once a minute; repainting each second keeps "now"
      -- honest without a clock of its own.
      return changed
    end

    win:run()
    win = nil
  end

  while true do
    arrived()

    if #stack > 0 then open_window() end

    sys.sleep(math.max(1, tick_hz // 4))
  end
end

--------------------------------------------------------------------------
-- The history.
--------------------------------------------------------------------------

local function history()
  local PW = 420
  local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
  local sw, sh = ui.screen()

  local top = (tonumber(wa.y) or 32) + 8
  local ph = math.max(240, (tonumber(wa.h) or (sh - 40)) - 16)
  local px = sw - (tonumber(wa.right) or 0) - 12 - PW

  --
  -- **From the one bar's tray** (`docs/dockposition.html`, *What a click
  -- does*): where the clock or the bell is says where it opens - its foot
  -- on the anchor, beside a bar on a side and above one along the foot -
  -- given on the command line by the Deskbar that opened it, or asked of
  -- the Deskbar once when something else did. Nothing when there is no
  -- one bar, and it opens under the strip as it always has.
  --
  local dock = use("/Kosmos/Libraries/dock.lua")
  local edge, ax, ay = dock.read_from(args)

  if not edge then edge, ax, ay = dock.read_from(fs.read("/Running/Deskbar/tray")) end

  if edge then
    ph = math.max(240, math.min(ph, ay - top))
    px, top = dock.popup_at(edge, ax, ay, PW, ph, sw, sh)
  end

  local win = ui.window{ title = HISTORY, w = PW, h = ph, x = px, y = top,
                         popup = true }

  -- No banners while it is open: those showing go.
  fs.write("/Running/Notifications/hide", "1")

  if not win then
    print("notifications: no history window")
    return
  end

  local r = rules()
  local all = notify.all(0)
  local groups, scroll, spans = {}, 0, {}

  local function group()
    local by = {}

    groups = {}

    for i = #all, 1, -1 do
      local e = all[i]
      local key = notify.key(e)

      if not r.off[key] then
        local g_ = by[key]

        if not g_ then
          g_ = { key = key, items = {}, who = sender(e) }
          by[key] = g_
          groups[#groups + 1] = g_
        end

        g_.items[#g_.items + 1] = e
      end
    end
  end

  group()

  print(("notifications: the history at %d,%d %dx%d, %d kept in %d groups"):format(
        px, top, PW, ph, #all, #groups))

  local HEAD = "title"
  local P = 14
  local ITEM_W = PW - 2 * P - 24

  local view = ui.view{ x = 0, y = 0, w = PW, h = ph }

  --
  -- **What was said selects by a drag** and copies (`docs/clipboard.md`
  -- C3): who said it, the title and the words, drawn through the kit's
  -- selection. A click still opens a notification; a press that became a
  -- selection opens nothing.
  --
  local sel = ui.selection()

  function view:draw(g)
    local p = palette()
    local face = theme.window

    spans = {}
    g:fill(0, 0, self.w, self.h, face)
    sel:begin()

    -- The heading, and Clear All.
    g:text(P + 6, P, "Notifications", p.ink, face, HEAD)

    local clear = "Clear All"
    local cx = self.w - P - 6 - gfx.measure(clear, SMALL)

    g:text(cx, P + 4, clear, theme.accent, face, SMALL)
    spans[#spans + 1] = { x = cx - 6, y = P, w = gfx.measure(clear, SMALL) + 12, h = 26,
                          what = "clear" }

    -- Do Not Disturb: a row of its own, the switch at its end.
    local dy = P + 36
    local dh = 8 + gfx.height(TITLE) + gfx.height(SMALL) + 8

    g:fill_round(P, dy, self.w - 2 * P, dh, p.card, theme.radius.float)
    g:fill_round(P + 12, dy + (dh - 30) // 2, 30, 30, r.dnd and theme.accent or theme.text_dim, 30 // 2)
    g:line_icon(P + 12 + 6, dy + (dh - 30) // 2 + 6, "moon", 0xffffffff, 19)
    g:text(P + 54, dy + 8, "Do Not Disturb", p.ink, p.card, TITLE)
    g:text(P + 54, dy + 8 + gfx.height(TITLE),
           r.dnd and "Banners hidden" or "Banners shown",
           p.muted, p.card, SMALL)

    -- The kit's switch, as Preferences' Do Not Disturb draws it.
    ui.paint_switch(g, self.w - P - 12 - 40, dy + (dh - 23) // 2, r.dnd)
    spans[#spans + 1] = { x = P, y = dy, w = self.w - 2 * P, h = dh, what = "dnd" }

    -- Everything kept, by who said it.
    local y = dy + dh + 12 - scroll
    local bottom = self.h - P

    if #groups == 0 then
      ui.empty(g, P, y, self.w - 2 * P, bottom - y, "No notifications")
    end

    for _, gr in ipairs(groups) do
      local h = 10 + gfx.height(SMALL) + 6
      local rows = {}

      for _, e in ipairs(gr.items) do
        local lines = (e.body ~= "") and ui.wrapped(e.body, ITEM_W, BODY, 2) or {}
        local rh = 6 + gfx.height(TITLE) + #lines * (gfx.height(BODY) + 1) + 6

        rows[#rows + 1] = { e = e, lines = lines, h = rh }
        h = h + rh
      end

      h = h + 6

      if y + h > 0 and y < bottom then
        g:fill_round(P, y, self.w - 2 * P, h, p.card, theme.radius.float)
        g:icon(P + 12, y + 10, gr.who.icon .. ".png", 20)
        sel:put(g, P + 40, y + 12, gr.who.name, p.muted, p.card, SMALL)

        local n = tostring(#gr.items)

        g:text(self.w - P - 12 - gfx.measure(n, SMALL), y + 12, n, p.muted, p.card, SMALL)

        local ry = y + 10 + gfx.height(SMALL) + 6

        for i, row in ipairs(rows) do
          if i > 1 then g:fill(P + 12, ry, self.w - 2 * P - 24, 1, p.line) end

          local age = when(row.e)

          sel:put(g, P + 12, ry + 6,
                  ui.fitted(row.e.title, ITEM_W - gfx.measure(age, SMALL) - 8, TITLE),
                  p.ink, p.card, TITLE, nil, { whole = row.e.title })
          g:text(self.w - P - 12 - gfx.measure(age, SMALL), ry + 8, age, p.muted, p.card, SMALL)

          local ly = ry + 6 + gfx.height(TITLE)

          for k, l in ipairs(row.lines) do
            sel:put(g, P + 12, ly, l, p.muted, p.card, BODY, nil,
                    { goes_on = k < #row.lines })
            ly = ly + gfx.height(BODY) + 1
          end

          spans[#spans + 1] = { x = P, y = ry, w = self.w - 2 * P, h = row.h, what = "item", e = row.e }
          ry = ry + row.h
        end
      end

      y = y + h + 10
    end

    self.content_h = y + scroll
  end

  function view:wheel(n)
    local most = math.max(0, (self.content_h or 0) - self.h + P)

    scroll = math.max(0, math.min(most, scroll + (n or 0) * 40))
    win.dirty = true
    return true
  end

  -- Clear, Do Not Disturb, or one of what was said: done on the release
  -- over the same one.
  local function target_at(x, y)
    for i, s in ipairs(spans) do
      if x >= s.x and x < s.x + s.w and y >= s.y and y < s.y + s.h then
        return s.what .. ":" .. tostring(s.e and s.e.id or i), function()
          if s.what == "clear" then
            notify.clear()
            all = {}
            group()
            print("notifications: the history cleared")
            win.dirty = true
          elseif s.what == "dnd" then
            r.dnd = not r.dnd
            save_rule("dnd", r.dnd)
            print("notifications: Do Not Disturb " .. (r.dnd and "on" or "off"))
            win.dirty = true
          elseif s.what == "item" then
            act(s.e)
            win:close()
          end
        end
      end
    end

    return nil
  end

  function view:mouse(action, x, y)
    if action == "press" or action == "move" then sel:pointer(action, x, y) end

    -- A drag that selected: the selection's, and nothing is opened.
    if action == "release" and sel:range() then
      self.click_key, self.click_act = nil, nil
      return true
    end

    return ui.click(self, action, x, y, target_at)
  end

  function view:edit(kind) return sel:edit(kind) end
  function view:can_edit(kind) return sel:can_edit(kind) end

  function view:key(c)
    if c == 27 then win:close() return true end
    return false
  end

  view.focusable = true
  win:add(view)
  win:focus_on(view)
  win:run()
end

if mode == "panel" then
  history()
else
  banners()
end
