-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The kit's header and controls, drawn into a surface.
--
--   local ui = use("/Kosmos/Libraries/ui.lua")
--   local pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
--   pk.header(s, 0, 0, W, "PDF", "page 3 of 120")
--   pk.iconbutton(s, { x = 10, y = 10, icon = "back" })
--   pk.button(s, { x = W - 90, y = 7, text = "Open", go = true })
--
-- **For a window that draws its own pixels** (`gfx.md` 19.4) - Camera,
-- Cafesa3D and Kosmos Write. Such a window owns every pixel it shows, so it
-- cannot be handed `ui.header` or a `ui.button`: a widget is a list of
-- commands the window manager draws, and a direct window sends none. Each
-- drew its own chrome its own way, and on 24 September that was four
-- windows - the browser, the PDF viewer, Paint and System Benchmark - with
-- bars of word buttons and bevels beside a desktop whose every other window
-- had the drawings' header (`roadmap.md` 5zs). This was written for those
-- four; none of them draws with it today.
--
-- So this is the same header and the same controls, at the same numbers
-- (`ui.layout`, `docs/apps.html`), drawn with a surface's own primitives.
-- It keeps no state but the one control held between a press and its
-- release (`pk.hold`, `pk.release`), and routes no events: where a control
-- is is the application's, because an application that draws its own
-- pixels already routes its own events.
--
-- The line icons are the kit's drawings (`tools/lineicons.py`), drawn once
-- a size and painted through their coverage in a look's colour - the same
-- `tint` the window manager uses for a widget's icon.

local pixelkit = {}

function pixelkit.new(ui)
  local theme = ui.theme
  local L = ui.layout
  local pk = { L = L }

  local ICON, BOX, BUTTON_H, R = 15, 26, 31, 7
  local pictures = {}

  -- A line icon's coverage at a size, drawn the first time it is asked for.
  local function picture(name, size)
    local key = name .. "-" .. size
    local p = pictures[key]

    if p == nil then
      local lib = use("/Kosmos/Libraries/pictures.lua")

      p = lib.from(lib.line(name, size)) or false
      pictures[key] = p
    end

    return p or nil
  end

  -- A line icon at `x, y`, `size` across - 15 when not given - in `colour`.
  function pk.icon(s, name, x, y, colour, size)
    size = size or ICON

    -- A window's canvas draws its own (`window:canvas`).
    if type(s) == "table" then return s:line_icon(x, y, name, colour or theme.text_dim, size) end

    local p = picture(name, size)

    if ui.hear then ui.hear(s, "icon", name, x, y, size, size) end
    if p then s:tint(p, 0, 0, size, size, x, y, colour or theme.text_dim) end
  end

  --
  -- **The header**: 46 with its rule the last pixel, on the header's
  -- colour, the subject in the title face 18 in and what the window is
  -- looking at beside it in the dim `ui` face. Returns where the words
  -- ended, for a caller that puts something after them.
  --
  -- `room` is where the controls on the right begin, so the words are cut
  -- with an ellipsis before them rather than run under them.
  --
  function pk.header(s, x, y, w, title, sub, room, title_x)
    s:fill(x, y, w, L.head - 1, theme.sunken)
    s:fill(x, y + L.head - 1, w, 1, theme.line_soft)

    local tx = x + (title_x or L.head_in)
    title = tostring(title or "")

    if title ~= "" then
      s:text(tx, y + (L.head - 1 - gfx.height("title")) // 2, title,
             theme.text, nil, "title")
      tx = tx + gfx.measure(title, "title") + 8
    end

    sub = tostring(sub or "")

    if sub ~= "" then
      sub = ui.fitted(sub, (room or (x + w)) - L.head_edge - tx, "ui")

      s:text(tx, y + (L.head - 1 - gfx.height()) // 2, sub, theme.text_dim,
             nil, "ui")
      tx = tx + gfx.measure(sub)
    end

    return tx
  end

  -- Where a control sits in a header's band: centred in the 45 above the
  -- rule.
  function pk.centre(h) return (L.head - 1 - h) // 2 end

  --
  -- **An icon button**: 26 square, no border, the icon in the dim colour; a
  -- quiet rounded fill while it is held, and nothing at all while it cannot
  -- be used but the icon at a third of its strength.
  --
  -- `b` is `{ x, y, icon, pressed, disabled }`, and gets its `w` and `h`.
  --
  function pk.iconbutton(s, b)
    b.w, b.h = BOX, BOX

    if b.pressed and not b.disabled then
      s:fill_round(b.x, b.y, BOX, BOX, theme.line_soft, 6)
    end

    local colour = b.disabled and theme.mix(theme.sunken, theme.text_dim, 350)
                   or (b.pressed and theme.text or theme.text_dim)

    pk.icon(s, b.icon, b.x + (BOX - ICON) // 2, b.y + (BOX - ICON) // 2,
            colour)
  end

  -- How wide a button with these words is: the words and 13 either side.
  function pk.button_width(text)
    return gfx.measure(tostring(text or "")) + 26
  end

  --
  -- **A button**: 31 tall, a radius of 7, the words centred, drawn as
  -- `ui.button` draws it: raised with a one-pixel rule, or filled with the
  -- accent when it is the verb that starts something (`go`). Held, it is the
  -- accent.
  --
  -- `b` is `{ x, y, text, go, pressed, disabled }`, and gets its `w` and
  -- `h` unless it has them.
  --
  -- `quiet` is the drawings' quiet button - Remote Screen's Disconnect
  -- (`docs/screens.html`): no well and no rule, the words dim, a quiet fill
  -- while held. `chevron` puts the arrow that says a list opens under it
  -- after the words, for a button that opens a picker (`hig.md` 5).
  --
  function pk.button(s, b)
    b.h = b.h or BUTTON_H
    b.w = b.w or (pk.button_width(b.text) + (b.chevron and ICON + 4 or 0))

    local label = tostring(b.text or "")
    local ty = b.y + (b.h - gfx.height()) // 2
    local tx = b.x + (b.w - gfx.measure(label) - (b.chevron and ICON + 4 or 0)) // 2

    local function chevron(colour)
      if b.chevron then
        pk.icon(s, "descending", tx + gfx.measure(label) + 4, b.y + (b.h - ICON) // 2, colour)
      end
    end

    if b.quiet then
      if b.pressed and not b.disabled then s:fill_round(b.x, b.y, b.w, b.h, theme.line_soft, R) end

      s:text(tx, ty, label, theme.text_dim, nil, "ui")
      chevron(theme.text_dim)
      return
    end

    if b.go and not b.disabled then
      local fill = b.pressed and theme.lift(theme.accent, -24) or theme.accent

      s:fill_round(b.x, b.y, b.w, b.h, fill, R)
      s:text(tx, ty, label, theme.text_on, nil, "ui")
      chevron(theme.text_on)
      return
    end

    s:fill_round(b.x, b.y, b.w, b.h,
                 b.pressed and theme.accent or theme.raised, R)
    s:frame_round(b.x, b.y, b.w, b.h, theme.line_soft, R)

    local ink = b.disabled and theme.text_dim or b.pressed and theme.text_on or theme.text

    s:text(tx, ty, label, ink, nil, "ui")
    chevron(ink)
  end

  --
  -- **A sheet** over a window that draws its own pixels: the window dimmed
  -- below `top`, a panel with a title, a picture with a name and a dim line
  -- beside it, lines under them (dim, or `bad` in the theme's colour), and
  -- buttons at the foot, laid right to left so the last is rightmost. Each
  -- button gets its place, for `pk.inside`.
  --
  --   pk.sheet(s, W, H, L.head, { title = "Run This Program?", picture = p,
  --            name = "Notepad", facts = "1.0 · 120 KB",
  --            lines = { { text = "From ..." }, { text = "...", bad = true } },
  --            buttons = { { text = "Cancel" }, { text = "Run", go = true } } })
  --
  -- The window dimmed below `top` and a panel `cw` by `ch` on it with its
  -- title. Returns the panel's left and top.
  local function panel(s, w, h, top, cw, ch, title)
    local cx, cy = (w - cw) // 2, top + 20

    s:fill_round(0, top, w, h - top, (0x48 << 24) | (theme.text & 0xffffff), 1)
    s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
    s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
    s:text(cx + 22, cy + 16, title, theme.text, nil, "title")
    return cx, cy
  end

  -- Done at the foot of a panel, under a rule. Returns the button.
  local function done_button(s, cx, cy, cw, ch)
    local done = { text = "Done", go = true, y = cy + ch - 46 }

    done.w = pk.button_width(done.text)
    done.x = cx + cw - 22 - done.w
    s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)
    pk.button(s, done)
    return done
  end

  function pk.sheet(s, w, h, top, sh)
    local cw = math.min(500, w - 40)
    local lines = sh.lines or {}
    local ch = 54 + (sh.name and 66 or 0) + #lines * 22 + 8 + 62
    local cx, cy = panel(s, w, h, top, cw, ch, sh.title)
    local y = cy + 54

    if sh.name then
      local tx = cx + 22

      if sh.picture then
        local pw, ph = sh.picture:size()

        s:stretch(sh.picture, 0, 0, pw, ph, tx, y, 48, 48, 255, true)
        tx = tx + 62
      end

      s:text(tx, y + 4, ui.fitted(sh.name, cx + cw - 22 - tx, "label"), theme.text, nil, "label")
      if sh.facts then
        s:text(tx, y + 26, ui.fitted(sh.facts, cx + cw - 22 - tx, "ui"), theme.text_dim, nil, "ui")
      end
      y = y + 66
    end

    for _, line in ipairs(lines) do
      s:text(cx + 22, y, ui.fitted(line.text, cw - 44, "ui"), line.bad and theme.bad or theme.text_dim,
             nil, "ui")
      y = y + 22
    end

    s:fill(cx, cy + ch - 62, cw, 1, theme.line_soft)

    local x = cx + cw - 22

    for i = #sh.buttons, 1, -1 do
      local b = sh.buttons[i]

      b.w, b.h, b.y = pk.button_width(b.text), 30, cy + ch - 46
      x = x - b.w
      b.x = x
      x = x - 10
      pk.button(s, b)
    end
  end

  --
  -- **A list on a sheet**: a title and a dim line, a row each with a picture
  -- at 32, a name, a dim line under it, a version, a size and a button, and
  -- Done at the foot. `sh.top` is the first row shown; as many rows as fit
  -- under `h` are drawn. A row may have a `second` button left of its
  -- button. Each button and Done get their places, and `sh.shown` says how
  -- many rows fit, for the wheel.
  --
  --   pk.list(s, W, H, L.head, { title = "Programs", sub = "2 installed",
  --           top = 0, rows = { { picture = p, name = "7-Zip", sub = "C:\\...",
  --           version = "24.09", size = "5.6 MB", button = { text = "Open" } } } })
  --
  local LIST_ROW, LIST_ICON = 52, 32

  function pk.list(s, w, h, top, sh)
    local rows = sh.rows
    local shown = math.max(1, math.min(#rows, (h - top - 200) // LIST_ROW))
    local cw = math.min(620, w - 40)
    local ch = 72 + shown * LIST_ROW + 64
    local cx, cy = panel(s, w, h, top, cw, ch, sh.title)

    sh.shown = shown
    s:text(cx + 22, cy + 42, ui.fitted(sh.sub or "", cw - 44, "ui"), theme.text_dim, nil, "ui")

    for i = sh.top + 1, math.min(#rows, sh.top + shown) do
      local row = rows[i]
      local y = cy + 72 + (i - sh.top - 1) * LIST_ROW
      local b = row.button

      s:fill(cx + 22, y, cw - 44, 1, theme.line_soft)

      if row.picture then
        local pw, ph = row.picture:size()

        s:stretch(row.picture, 0, 0, pw, ph, cx + 22, y + (LIST_ROW - LIST_ICON) // 2, LIST_ICON, LIST_ICON, 255, true)
      end

      s:text(cx + 66, y + 8, ui.fitted(row.name, cw - 360, "label"), theme.text, nil, "label")
      s:text(cx + 66, y + 28, ui.fitted(row.sub or "", cw - 360, "ui"), theme.text_dim, nil, "ui")

      b.w, b.h, b.y = pk.button_width(b.text), 28, y + (LIST_ROW - 28) // 2
      b.x = cx + cw - 22 - b.w

      local left = b.x
      local second = row.second

      if second then
        second.w, second.h, second.y = pk.button_width(second.text), 28, b.y
        second.x = b.x - 8 - second.w
        left = second.x
        pk.button(s, second)
      end

      local version, size = row.version or "", row.size or ""

      s:text(left - 16 - 76 - gfx.measure(version), y + 18, version, theme.text_dim, nil, "ui")
      s:text(left - 16 - gfx.measure(size), y + 18, size, theme.text_dim, nil, "ui")
      pk.button(s, b)
    end

    sh.done = done_button(s, cx, cy, cw, ch)
  end

  --
  -- **A form on a sheet**, as an application's Settings: a title, a row
  -- each of a label and the caller's controls beside it, and Done at the
  -- foot. A row is `{ label, h, draw }`, and `draw(s, x, y, w)` draws its
  -- controls from `x`, `w` wide, its label's line at `y`. Done gets its
  -- place, for `pk.inside`.
  --
  --   pk.form(s, W, H, L.head, { title = "Android Settings", w = 460, rows = {
  --           { label = "Memory", h = 54, draw = function(s, x, y, w) ... end } } })
  --
  function pk.form(s, w, h, top, sh)
    local cw = math.min(sh.w or 460, w - 40)
    local ch = 54 + 8 + 62

    for _, row in ipairs(sh.rows) do ch = ch + row.h end

    local cx, cy = panel(s, w, h, top, cw, ch, sh.title)
    local vx, y = cx + 170, cy + 54

    for _, row in ipairs(sh.rows) do
      s:text(cx + 22, y + 6, row.label, theme.text, nil, "ui")
      row.draw(s, vx, y, cx + cw - 22 - vx)
      y = y + row.h
    end

    sh.done = done_button(s, cx, cy, cw, ch)
  end

  --
  -- **A field's box**: the button's well and rule, the ring when it has the
  -- keyboard. The words are the caller's, because what of them shows - a
  -- URL scrolled to its caret - is the caller's to decide.
  --
  function pk.field(s, b, focused)
    b.h = b.h or BUTTON_H

    s:fill_round(b.x, b.y, b.w, b.h, theme.sunken, R)
    s:frame_round(b.x, b.y, b.w, b.h,
                  focused and theme.ring or theme.line_soft, R)
  end

  --
  -- **A field to type in**: `pk.field`'s box with words in it that can be
  -- edited as every field in the system is - the caret placed by a click,
  -- a drag, a double click for a word and a third for the line, Shift with
  -- the arrows, Home and End, and copy, cut and paste. The editing is
  -- `fieldedit`'s, which `ui.field` is edited by too, so a window that
  -- draws its own pixels does not type a second, poorer copy of it: Mail's
  -- Add Account sheet did, and nothing in it could be chosen or copied
  -- (Diego, 6 December 2026).
  --
  --   local f = pk.textfield{ text = "", hint = "Search", icon = "search",
  --                           secret = false, right = 44 }
  --   f.x, f.y, f.w, f.h = ...          -- where it is, the window's to say
  --   f:draw(s, focused)
  --   f:press(x, y, mods)  f:drag(x, y)  -- true when it was the field's
  --   f:key(c)  f:edit(kind)  f.text  f:set_text(text, all)
  --
  -- `secret` draws a bullet a character and refuses copy and cut; `right`
  -- is room kept at the right end for a control of the window's - Mail's
  -- All - and `inset` where the words begin, after the icon when there is
  -- one. What it holds is `f.text`; a window that keeps the words
  -- elsewhere hands them in with `set_text` when it changed them itself.
  --
  local fieldedit = use("/Kosmos/Libraries/fieldedit.lua")

  -- The words shown, cut at the right edge of the room: a field's line
  -- runs past it when the caret is not at its end.
  local function fit_end(text, room)
    if gfx.measure(text) <= room then return text end

    local n = utf8.len(text) or #text

    while n > 0 do
      local cut = text:sub(1, (utf8.offset(text, n + 1) or (#text + 1)) - 1)

      if gfx.measure(cut) <= room then return cut end
      n = n - 1
    end

    return ""
  end

  function pk.textfield(o)
    local f = fieldedit.attach(o or {})

    f.inset = f.inset or (f.icon and (10 + ICON + 7) or 10)
    f.right = f.right or 10
    f.again = f.again or ui.double_click_ticks
    f.h = f.h or BUTTON_H

    function f:room() return self.w - self.inset - self.right end

    function f:draw(s, focused)
      self.focused = focused and true or false
      pk.field(s, self, focused)

      if self.icon then
        pk.icon(s, self.icon, self.x + 10, self.y + (self.h - ICON) // 2, theme.text_dim)
      end

      local tx, ty = self.x + self.inset, self.y + (self.h - gfx.height()) // 2
      local room = self:room()

      if self.text == "" and self.hint and self.hint ~= "" then
        s:text(tx, ty, fit_end(tostring(self.hint), room), theme.text_dim, nil, "ui")
      end

      local at = self:geometry(room)

      self.drawn = at.shown
      s:text(tx, ty, fit_end(at.shown, room), theme.text, nil, "ui")

      -- The selection in the accent with its words over it in the accent's
      -- own ink, as the kit's field draws it in the ring's colours.
      if at.sel_x0 then
        s:fill(tx + at.sel_x0, self.y + 6, at.sel_x1 - at.sel_x0, self.h - 12, theme.accent)
        s:text(tx + at.sel_x0, ty, fit_end(at.sel_text, at.sel_x1 - at.sel_x0 + 1),
               theme.text_on, nil, "ui")
      end

      if focused then
        s:fill(tx + math.min(at.caret_x, room), self.y + 7, 2, self.h - 14, theme.accent)
      end
    end

    -- What it last drew - bullets, for a secret field - for a harness.
    function f:shown() return self.drawn or self:masked(self.text) end

    -- A press on it: the caret there, a word on the second, the line on
    -- the third; Shift held stretches the selection. False when the press
    -- was elsewhere.
    function f:press(x, y, mods)
      if not pk.inside(self, x, y) then return false end

      self:press_at(self:place_at(x - self.x - self.inset),
                    mods and (mods & ui.SHIFT) ~= 0 or false)
      self.dragging = true
      return true
    end

    -- The pointer moved with the button held since a press on it.
    function f:drag(x, y)
      if not self.dragging then return false end
      return self:drag_to(self:place_at(x - self.x - self.inset))
    end

    function f:release()
      local was = self.dragging
      self.dragging = false
      return was
    end

    return f
  end

  --
  -- **A click is a press and a release** (Diego, 9 October 2026: "mouse
  -- click is working in mouse down not in a real click which is mouse
  -- down+mouse up", "that is in all kosmos"). A window that draws its own
  -- pixels routes its own presses, so this is the one way they all hold a
  -- control: on the press, `pk.hold(b, act)` draws it pressed and keeps
  -- `act`; on the release, `pk.release(x, y)` runs it if the pointer is
  -- still over the control, and otherwise lets it go - the click taken
  -- back, as on every desktop. True from either when it did something the
  -- window should draw again.
  --
  -- What stays on the press is what does everywhere: choosing a row,
  -- opening a menu, starting a drag, placing a caret.
  --
  local held = nil

  function pk.hold(b, act)
    if held then held.b.pressed = held.was end

    held = { b = b, act = act, was = b.pressed }
    b.pressed = true
    return true
  end

  function pk.release(x, y)
    if not held then return false end

    local h = held

    held = nil
    h.b.pressed = h.was

    if pk.inside(h.b, x, y) then h.act() end

    return true
  end

  -- Whether a control is held, for a window deciding what a move means.
  function pk.holding() return held ~= nil end

  -- Whether a point is on a control that has been drawn.
  function pk.inside(b, x, y)
    return b.x and b.w and x >= b.x and x < b.x + b.w
           and y >= b.y and y < b.y + b.h
  end

  --
  -- **The empty state**: a line in the label face and the rest dim under
  -- it, centred in `x, y, w, h` - Video's and Mixer's, for a window with
  -- nothing in it yet.
  --
  function pk.empty(s, x, y, w, h, lines)
    local step = gfx.height("text") + 6
    local ty = y + (h - #lines * step) // 2

    for i, line in ipairs(lines) do
      local face = (i == 1) and "label" or "text"
      local tw = gfx.measure(line, face)

      s:text(x + (w - tw) // 2, ty, line,
             (i == 1) and theme.text or theme.text_dim, nil, face)
      ty = ty + step
    end
  end

  --------------------------------------------------------------------------
  -- **An inspector's controls** (`docs/write.html`): what Kosmos Write's
  -- toolbar and its Format and Document panels are made of, and Present's
  -- and Sheets' after it - so here, for every window that draws its own
  -- pixels, rather than in the first application to want them. Each draws
  -- itself from a table and gives it its size; where a press lands in one
  -- is `pk.inside`, or `pk.part` for one with parts.
  --------------------------------------------------------------------------

  local SMALL                   -- the tools' words, a size under the ui's

  local function small()
    SMALL = SMALL or ui.sized("ui", math.max(9, (theme.fonts.ui and theme.fonts.ui.px or 13) - 2))
    return SMALL
  end

  local function centred(s, text, x, w, y, colour, face)
    s:text(x + (w - gfx.measure(text, face)) // 2, y, text, colour, nil, face)
  end

  --
  -- **A tool**: an icon over its word, as a document window's toolbar has
  -- them - the raised fill and the accent's icon when it is the one open.
  -- `b` is `{ x, y, icon, text, on, disabled }`, and gets `w` and `h`.
  --
  -- How wide a tool with these words is.
  function pk.tool_width(text)
    return math.max(52, gfx.measure(tostring(text or ""), small()) + 16)
  end

  function pk.tool(s, b)
    local face = small()

    b.h = b.h or 48
    b.w = b.w or pk.tool_width(b.text)

    if b.on then s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.control) end

    local ink = b.disabled and theme.mix(theme.window, theme.text_dim, 400)
                or (b.on and theme.accent or theme.text)

    pk.icon(s, b.icon, b.x + (b.w - ICON) // 2, b.y + 8, ink)
    centred(s, b.text, b.x, b.w, b.y + 8 + ICON + 6,
            b.disabled and ink or (b.on and theme.text or theme.text_dim), face)
  end

  --
  -- **Segments**: two or more choices in one rounded bar, the chosen one
  -- raised - a panel's tabs, Bold Italic Underline Strike, the four
  -- alignments. `b` is `{ x, y, w, items, chosen, h, accent }`: each item
  -- `{ text }` or `{ icon }`, `chosen` an index, or a set of them
  -- (`chosen[i]` true) where more than one can be on; `accent` fills the
  -- chosen one with the accent, as a panel's tabs are.
  --
  function pk.segments(s, b)
    b.h = b.h or 28

    local n = #b.items
    local cell = (b.w - 6) / n

    s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.control)

    for i, item in ipairs(b.items) do
      local cx = math.floor(b.x + 3 + (i - 1) * cell)
      local cw = math.floor(b.x + 3 + i * cell) - cx
      local on = type(b.chosen) == "table" and b.chosen[i] or b.chosen == i

      if on then
        s:fill_round(cx, b.y + 3, cw, b.h - 6,
                     b.accent and theme.accent or theme.line, 7)
      end

      local ink = on and (b.accent and theme.text_on or theme.text) or theme.text_dim

      if item.icon then
        pk.icon(s, item.icon, cx + (cw - ICON) // 2, b.y + (b.h - ICON) // 2, ink)
      else
        centred(s, item.text, cx, cw, b.y + (b.h - gfx.height()) // 2, ink, "ui")
      end
    end
  end

  -- Which segment a point is on, or nil.
  function pk.segment_at(b, x, y)
    if not pk.inside(b, x, y) then return nil end
    return math.min(#b.items, 1 + math.floor((x - b.x - 3) / ((b.w - 6) / #b.items)))
  end

  --
  -- **A chooser**: a value in a well with the arrow that says a list opens
  -- under it (`pk.menu`). `b` is `{ x, y, w, text, h, face }`.
  --
  function pk.chooser(s, b)
    b.h = b.h or 30

    s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.control)

    local text = ui.fitted(b.text, b.w - 34, b.face)

    s:text(b.x + 10, b.y + (b.h - gfx.height(b.face)) // 2, text, theme.text, nil,
           b.face or "ui")
    pk.icon(s, "descending", b.x + b.w - ICON - 8, b.y + (b.h - ICON) // 2,
            theme.text_dim)
  end

  --
  -- **A stepper**: a number with its unit in a well, and minus and plus at
  -- its right end. `b` is `{ x, y, w, text, h }`; `pk.step_at` says which
  -- end a press took: -1, 1, or 0 for the number itself.
  --
  function pk.stepper(s, b)
    b.h = b.h or 30

    s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.control)
    s:text(b.x + 10, b.y + (b.h - gfx.height()) // 2, tostring(b.text or ""),
           theme.text, nil, "ui")

    local bx = b.x + b.w - 2 * (ICON + 10)

    s:fill(bx, b.y + 6, 1, b.h - 12, theme.line_soft)
    pk.icon(s, "minus", bx + 5, b.y + (b.h - ICON) // 2, theme.text_dim)
    pk.icon(s, "plus", bx + ICON + 15, b.y + (b.h - ICON) // 2, theme.text_dim)
  end

  function pk.step_at(b, x, y)
    if not pk.inside(b, x, y) then return nil end

    local bx = b.x + b.w - 2 * (ICON + 10)

    if x < bx then return 0 end
    if x < bx + ICON + 10 then return -1 end
    return 1
  end

  --
  -- **A box to tick**, and its words. `b` is `{ x, y, text, on }`, and gets
  -- `w` and `h`.
  --
  function pk.check(s, b)
    b.h = b.h or 22
    b.w = b.w or (16 + 8 + gfx.measure(b.text or ""))

    local by = b.y + (b.h - 16) // 2

    s:fill_round(b.x, by, 16, 16, b.on and theme.accent or theme.line, 4)

    if b.on then pk.icon(s, "check", b.x + 1, by + 1, theme.text_on) end

    s:text(b.x + 24, b.y + (b.h - gfx.height()) // 2, tostring(b.text or ""),
           theme.text, nil, "ui")
  end

  --
  -- **A switch, and its word** (`hig.md` 8): 40 by 23, the knob 18 - on, the
  -- accent with the knob at the right; off, the track with it at the left.
  -- `b` is `{ x, y, on, text, disabled }`, and gets `w` and `h`; a press
  -- anywhere on it, the word too, is the window's to flip.
  --
  local SW, SH, KNOB = 40, 23, 18

  function pk.switch(s, b)
    local word = tostring(b.text or "")

    b.h = b.h or BUTTON_H
    b.w = SW + (word ~= "" and 8 + gfx.measure(word) or 0)

    local ty = b.y + (b.h - SH) // 2
    local track = b.on and theme.accent or (theme.track or theme.line)

    if b.disabled then track = theme.mix(theme.sunken, track, 450) end

    s:fill_round(b.x, ty, SW, SH, track, SH // 2)
    s:disc(b.x + (b.on and SW - 2 - KNOB // 2 or 2 + KNOB // 2), ty + SH // 2, KNOB // 2,
           0xffffffff, true)

    if word ~= "" then
      s:text(b.x + SW + 8, b.y + (b.h - gfx.height()) // 2, word,
             b.disabled and theme.text_dim or theme.text, nil, "ui")
    end
  end

  --
  -- **A colour's swatch**, ringed so a white one shows on a light panel.
  -- `b` is `{ x, y, colour, w, h }`, `colour` 0xAARRGGBB.
  --
  function pk.swatch(s, b)
    b.w, b.h = b.w or 40, b.h or 20

    s:fill_round(b.x - 1, b.y - 1, b.w + 2, b.h + 2, theme.line, 6)
    s:fill_round(b.x, b.y, b.w, b.h, b.colour, 5)
  end

  -- A panel's small heading, in the dim colour.
  function pk.label(s, x, y, text)
    s:text(x, y, tostring(text), theme.text_dim, nil, small())
  end

  --
  -- **A list that opens over the window** - a chooser's, a toolbar menu's:
  -- each item a line, the chosen one ticked, the one under the pointer
  -- lifted. `b` is `{ x, y, w, items, chosen, hover }`, each item a string
  -- or `{ text, face }` - a face being a paragraph style's look - and gets
  -- its `h`; `pk.menu_at` is the item under a point.
  --
  local ROW = 30

  function pk.menu(s, b)
    b.h = #b.items * ROW + 8

    s:fill_round(b.x + 3, b.y + 4, b.w, b.h, theme.edge_dark or 0xff000000, theme.radius.window)
    s:fill_round(b.x, b.y, b.w, b.h, theme.raised, theme.radius.window)
    s:frame_round(b.x, b.y, b.w, b.h, theme.line, theme.radius.window)

    for i, item in ipairs(b.items) do
      local text = type(item) == "table" and item.text or tostring(item)
      local face = type(item) == "table" and item.face or "ui"
      local ry = b.y + 4 + (i - 1) * ROW

      if b.hover == i then
        s:fill_round(b.x + 4, ry, b.w - 8, ROW, theme.line, 7)
      end

      if b.chosen == i then
        pk.icon(s, "check", b.x + 10, ry + (ROW - ICON) // 2, theme.accent)
      end

      s:text(b.x + 32, ry + (ROW - gfx.height(face)) // 2, text, theme.text, nil,
             face)
    end
  end

  function pk.menu_at(b, x, y)
    if not pk.inside(b, x, y) then return nil end
    local i = 1 + (y - b.y - 4) // ROW
    if i >= 1 and i <= #b.items then return i end
  end

  return pk
end

return pixelkit
