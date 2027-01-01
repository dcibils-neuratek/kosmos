-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon launcher
-- kosmos: name Launcher
-- kosmos: section none
-- kosmos: needs screen
-- kosmos: folders all
--
-- launchpad: start something by typing part of its name.
--
--   Super + space, from anywhere
--
-- A field and a list under it, the way every launcher since Spotlight has
-- worked: type, see what matches, press Return.
--
--------------------------------------------------------------------------
-- Where the names come from, and why it is not `/bin`.
--
-- `/bin` is every program in the image - a hundred and six of them, most
-- test harnesses and benchmarks that nobody starts by name. A launcher
-- offering all of them is a list you have to read rather than glance at.
--
-- **`/Home/Deskbar` is the menu, and the menu is the answer to "what can I
-- start".** A thing is in it because somebody made a launcher for it, which
-- is exactly the judgement this needs and one already being made. So this
-- reads the same tree the Deskbar does, through the same library, and a
-- launcher added there appears here without anybody being told.
--
-- That is also what lets it grow. `deskbarmenu` hands back launchers with
-- their programs, arguments and icons, so a later version that searches
-- files as well has somewhere to put them: the rows are already "a name, a
-- picture, and something to do with it" rather than a list of program
-- names.
--------------------------------------------------------------------------

local ui   = use("/Kosmos/Libraries/ui.lua")
local menu = use("/Kosmos/Libraries/deskbarmenu.lua")

-- `fs` is a global this process is handed, not a library to `use` - there is
-- no `/Kosmos/Libraries/fs.lua` and asking for one is how this failed to start at all.

local W, H = 460, 300

--
-- Everything that can be started, flattened once at open.
--
-- Flattened because a launcher pad has no sections: typing `term` should
-- find the terminal wherever somebody filed it, and a person who wanted to
-- browse by section would have opened the menu instead.
--
local function everything()
  local out, order = {}, {}

  -- Each kept with the folder at the top of the menu it was found under,
  -- which the grid's categories are (`launchgrid.categories`).
  local function walk(items, where)
    for _, item in ipairs(items or {}) do
      if item.items then
        walk(item.items, where)
      elseif item.program then
        item.section = where
        out[#out + 1] = item
      end
    end
  end

  --
  -- **The menu as the Deskbar shows it** (`deskbarmenu.layers`): what ships
  -- in `/Kosmos/Deskbar`, the applications installed in `/Home/Apps`, and
  -- the person's own in `/Home/Deskbar` over both - and only the launchers
  -- whose programs are still there, as the Deskbar shows them. This read
  -- the last alone, which held nothing on a machine whose person had not
  -- added to the menu - so the grid, the first thing to show the count, said
  -- "Every application, 0" - and then all three without that check.
  --
  -- With what the package server offers beneath, marked, and a stale copy
  -- marked too - the Kosmos menu's own (`docs/packages.md` P6).
  local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
  local sections = menu.layers(fs, kosmosmenu.installed(),
                               menu.present(menu.programs(fs), fs.program),
                               kosmosmenu.offered())

  for _, section in ipairs(sections or {}) do
    order[#order + 1] = section.name
    walk(section.items, section.name)
  end

  return out, order
end

local all, section_order = everything()
local shown = {}

--
-- **How each stands in the update at login** (`docs/updating.md`), asked
-- of the window manager when the pad opens and again at most once a
-- second while it is open and the update runs: a tile coming in wears its
-- ring and "9 of 15 MB", one waiting its turn the dashed ring and
-- "Waiting", over what the menu's own marks said.
--
local update_running, update_asked = false, 0

local function follow_update()
  local got = use("/Kosmos/Libraries/wmproto.lua").updating()
  local marks = {}

  update_asked = sys.ticks()
  update_running = type(got) == "table" and got.running or false

  for _, r in ipairs(type(got) == "table" and got.updating or {}) do marks[r.program] = r end

  local changed, marked = false, 0

  for _, item in ipairs(all) do
    local r = marks[item.program]

    if r then marked = marked + 1 end

    item.own_install = item.own_install == nil and (item.install or false) or item.own_install
    item.own_hint = item.own_hint == nil and (item.hint or false) or item.own_hint

    local install = r and r.mark or (item.own_install or nil)
    local hint = r and r.words or (item.own_hint or nil)

    if install ~= item.install or hint ~= item.hint then
      item.install, item.hint, changed = install, hint, true
    end
  end

  if changed and marked > 0 then
    print(("launchpad: %d marked by the update at login"):format(marked))
  end

  return changed
end

follow_update()

--------------------------------------------------------------------------
-- **The grid, when the bar is a dock** (`roadmap.md`, a dock at the
-- bottom, step 4; `docs/dock.html`, agreed by Diego on 3 October - "like
-- the googlebook has"). The window manager says where the dock is
-- (`dock`), the middle of its top edge; with it,
-- this is a panel above the dock - the search first, then every
-- application A to Z in round tiles - and without it, the list below.
--
-- A popup (`ui.window{ popup = true }`): no title bar, rounded and shadowed
-- as the look has windows, and closed by the window manager when a press
-- lands anywhere outside it - which is also how a second press on the
-- Kosmos button closes it. Escape closes it, Return opens the tile chosen,
-- the arrows choose, typing searches, the wheel scrolls.
--
-- What is where is `launchgrid.lua`'s arithmetic, held on the Mac by
-- `tools/test_launchgrid.lua`; this draws it.
--------------------------------------------------------------------------
local function grid_mode(ax, ay, edge)
  local grid = use("/Kosmos/Libraries/launchgrid.lua")
  local dock = use("/Kosmos/Libraries/dock.lua")
  local theme = ui.theme
  local sw, sh = ui.screen()
  local apps = grid.everything(all)
  local typed, list, sel, top = "", apps, (#apps > 0) and 1 or nil, 0

  --
  -- **Recently used** (`docs/launcher.html`, agreed 8 October): what the
  -- window manager wrote as it started each application (`recent.lua`),
  -- newest first, a row under All while it holds anything.
  --
  local recent = use("/Kosmos/Libraries/recent.lua")
  local prefs = use("/Kosmos/Libraries/prefs.lua")
  local recently = grid.recent_items(apps, recent.parse(prefs.read(recent.NAME)))
  local cats = grid.categories(apps, section_order, recently)
  local category = grid.ALL
  -- As tall as its sections need, so the last of them is never under the
  -- power row.
  -- Above the dock, or beside it when it stands on a side (`edge`).
  local px, py, pw, ph = grid.panel(ax, ay, sw, dock.STRIP_H, #cats, edge, sh)
  local rows = grid.rows_shown(ph)

  local win, err = ui.window{ title = "Open", w = pw, h = ph, x = px, y = py,
                              popup = true }

  if not win then
    print("launchpad: " .. tostring(err))
    return
  end

  print(("launchpad: the grid at %d,%d %dx%d, %d applications")
        :format(px, py, pw, ph, #apps))

  -- A picture for each: the launcher's own, else the one its program
  -- declares (`-- kosmos: icon`), as the Deskbar finds them.
  local icon_of = {}

  local function picture(item)
    if item.icon and item.icon ~= "" then return item.icon end

    local program = tostring(item.program)

    if icon_of[program] == nil then
      local attrs = fs.getattr(program)

      icon_of[program] = (attrs and attrs.icon) or "app"
    end

    return icon_of[program]
  end

  -- `b` over `a` by `t` thousandths, opaque (`theme.mix`): the tiles and
  -- the chosen cell are the drawing's whites at a tenth and a twelfth over
  -- the panel.
  local mix = theme.mix

  --
  -- **What a search finds** (`docs/search.html`): the applications, and the
  -- places inside them (`launchplaces.lua`), read once, at the first letter.
  -- `found` is laid out by `launchgrid`, and nil while nothing is typed.
  --
  local found, heads, found_h, scroll = nil, {}, 0, 0
  local all_places

  local function read_places()
    local launchplaces = use("/Kosmos/Libraries/launchplaces.lua")
    local words, began = {}, sys.ticks()

    all_places = launchplaces.of_settings(use("/Kosmos/Libraries/settings.lua"), true)

    for _, file in ipairs(fs.list("/Kosmos/Apps") or {}) do
      local program = "/Kosmos/Apps/" .. file
      local attrs = fs.getattr(program)

      if attrs and attrs.places then
        local own, found_by = launchplaces.declared(attrs.places,
          { title = attrs.title or file, icon = attrs.icon or "app", program = program })

        words[program] = found_by
        for _, p in ipairs(own) do all_places[#all_places + 1] = p end
      end
    end

    for _, p in ipairs(launchplaces.of_system()) do all_places[#all_places + 1] = p end
    for _, item in ipairs(apps) do item.words = words[item.program] end

    print(("launchpad: %d places read in %d ms"):format(#all_places,
          (sys.ticks() - began) * 1000 // ((fs.read("/Devices/cpu") or {}).counter_hz or 62500000)))
  end

  -- How much of the found shows, between the search and the power row.
  local function found_room() return ph - grid.FOUND_TOP - grid.FOOT_H end

  local function show_chosen()
    local f = found and sel and found[sel]

    if not f then return end

    -- The first of a group brings its heading with it.
    local first = not found[sel - 1] or found[sel - 1].kind ~= f.kind
    local from = f.y - (first and grid.FOUND_HEAD or 0)

    if from < scroll then scroll = from end
    if f.y + f.h > scroll + found_room() then scroll = f.y + f.h - found_room() end
  end

  local function search(text)
    typed, top, scroll = text, 0, 0
    win.dirty = true

    if typed == "" then
      found = nil
      list = (category == grid.RECENT) and recently or grid.filter(apps, category)
      sel = (#list > 0) and 1 or nil
      return
    end

    if not all_places then read_places() end

    found, sel = grid.search(apps, all_places, typed)
    heads, found_h = grid.lay_found(found, pw)
    show_chosen()

    local f = found[sel]

    print(("launchpad: %q finds %d, the best %s"):format(typed, #found,
          f and (f.kind .. " " .. (f.kind == "app" and grid.title(f.item) or f.item.name)) or "nothing"))
  end

  -- A section chosen, by resting on it, a press or the arrows: the grid that folder's alone,
  -- what was typed still searching inside it.
  local function choose(cat)
    category = cat
    search(typed)
    print(("launchpad: %s, %d"):format(category, #list))
  end

  local function open(item)
    if not item then return end

    fs.send("/Running/wm", { type = "launch", program = item.program,
                             args = item.args })
    print("launchpad: opened " .. tostring(item.name))
    win:close()
  end

  -- Opens what was found: an application, a place inside one, or a command.
  local function open_found(f)
    if not f then return end
    if f.kind == "app" then return open(f.item) end

    local p = f.item

    print(("launchpad: %s %s, %s"):format(f.kind, p.name, p.args or ""))

    if p.message then
      win:close()
      fs.send("/Running/wm", p.message)
    elseif p.press then
      -- Its window, opened when it has none, and that row of its menu
      -- pressed by name, as an automation presses it.
      local auto = use("/Kosmos/Libraries/automate.lua")

      win:close()
      fs.send("/Running/wm", { type = "launch", program = p.program, front = true })

      local pressed, why = auto.press_in(p.where, "menu/" .. p.press, 20)

      print(("launchpad: pressed %s: %s"):format(p.press, pressed and "yes" or tostring(why)))
    else
      fs.send("/Running/wm", { type = "launch", program = p.program, args = p.args,
                               show = true, wait = false })
      win:close()
    end
  end

  -- Two points larger than they were drawn first (Diego, 3 October: "the
  -- fonts for the app new drawer is too small, lets increase the size by
  -- 2pts"): the names and the heading, the pills, and the search, which is
  -- the look's own size and two more.
  local SMALL = 16                -- 14 until 7 October: Diego, "increase the font size by 2pts"
  local small = ui.sized("ui", SMALL)
  local bold = ui.sized("ui", SMALL, "bold")
  local FOUND_MARK = 0xfff2c94c     -- behind the letters typed, in a name found
  local ROW = 17
  local row_face = ui.sized("ui", ROW)
  local SEARCH = (theme.fonts and theme.fonts.ui and tonumber(theme.fonts.ui.px or theme.fonts.ui.size) or 18) + 4
  local search_face = ui.sized("ui", SEARCH)
  --
  -- **The sections as a sidebar** (`docs/launcher.html`, agreed 7 October):
  -- a row each down the left, a menu's row tall, its picture, its name and
  -- how many it holds - browsed by moving the pointer over them, with no
  -- click (`on_hover` below), as the right-click Kosmos menu is.
  --
  local side = grid.side_rows(cats)
  local SECTION_ICON = { All = "launcher", ["Media & Graphics"] = "music",
                         Work = "writer", Internet = "jetski", Games = "snes",
                         Demos = "solar", Development = "ide", System = "sysmon",
                         [grid.RECENT] = "clock" }
  local held = { [grid.ALL] = #apps, [grid.RECENT] = #recently }

  for _, item in ipairs(apps) do
    if item.section then held[item.section] = (held[item.section] or 0) + 1 end
  end

  -- Where the keys are: the sections ("side") or the grid.
  local where = "side"

  do
    local said = {}

    for _, r in ipairs(side) do said[#said + 1] = ("%s 0,%d %dx%d"):format(r.name, r.y, grid.SIDE_W, r.h) end

    print("launchpad: rows " .. table.concat(said, "; "))
  end

  local view = ui.view{ x = 0, y = 0, w = pw, h = ph }

  --
  -- **The power row** (`docs/launcher.html`, agreed 8 October): Restart and
  -- Shut Down at the foot. A press closes the launcher and opens `power`,
  -- the window that asks before it does either.
  --
  local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
  local about_machine
  local foot = grid.foot(pw, ph)
  local POWER_ICON = { restart = "reload", shutdown = "power" }
  local lit_power = nil

  do
    local said = {}

    for _, b in ipairs(foot) do said[#said + 1] = ("%s %d,%d"):format(b.name, b.x, b.y) end

    print("launchpad: power " .. table.concat(said, "; "))
  end

  -- "Kosmos 0.11.56", from the build.
  local build = sys.build() or {}

  about_machine = function()
    return "Kosmos " .. tostring(build.version or "")
  end

  -- A name broken at its last space that leaves the first line fitting.
  local function two_lines(text, room)
    local best = nil

    for at in text:gmatch("() ") do
      if gfx.measure(text:sub(1, at - 1), small) <= room then best = at end
    end

    if not best then return { text } end
    return { text:sub(1, best - 1), text:sub(best + 1) }
  end

  local function power(name)
    print("launchpad: " .. name)
    fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/power.lua",
                             args = name, wait = false })
    win:close()
  end

  -- What is behind the chosen one: a lighter panel, or on a light panel the
  -- accent's tint, since white over near-white is no change.
  local function chosen_colour(face)
    local r, g, b = (face >> 16) & 0xff, (face >> 8) & 0xff, face & 0xff

    if 0.2126 * r + 0.7152 * g + 0.0722 * b > 150 then return mix(face, theme.accent, 230) end

    return mix(face, 0xffffffff, 78)
  end

  -- A name with the letters typed marked behind it.
  local function draw_name(g, x, y, name, font, size, behind)
    local at = typed ~= "" and name:lower():find(typed:lower(), 1, true)

    if at then
      local before = gfx.measure(name:sub(1, at - 1), font)
      local wide = gfx.measure(name:sub(at, at + #typed - 1), font)

      g:fill_round(x + before - 1, y - 1, wide + 2, gfx.height(font) + 2, mix(behind, FOUND_MARK, 550), 3)
    end

    g:text(x, y, name, theme.text, not at and behind or nil, "ui", size)
  end

  -- An application's tile in the cell `cx, cy, cw, ch`: its picture on a
  -- round ground and its name under it. `chosen` is the colour behind it
  -- when it is the chosen one.
  local function draw_tile(g, item, cx, cy, cw, ch, chosen, face)
    local behind = chosen or face
    local tile = mix(face, 0xffd6e4ff, 102)

    if chosen then g:fill_round(cx + 2, cy, cw - 4, ch - 4, chosen, theme.radius.card) end

    local x0 = cx + (cw - grid.TILE) // 2

    g:fill_round(x0, cy + 6, grid.TILE, grid.TILE, tile, grid.TILE // 2)
    local ix, iy = x0 + (grid.TILE - grid.ICON) // 2, cy + 6 + (grid.TILE - grid.ICON) // 2

    g:icon(ix, iy, picture(item) .. ".png", grid.ICON,
           (item.install == "offered" or item.install == "waiting") and ui.OFFERED_FADE or nil)

    -- Offered by the package server, or made for another Kosmos: its
    -- mark, and what a click brings under the name (`docs/onrequest.html`).
    if item.install then g:install_mark(ix, iy, grid.ICON, item.install) end

    local under = item.install == "offered" and item.hint
                  or (item.install == "waiting" or type(item.install) == "number") and item.hint
                  or item.install == "stale" and "Update" or nil

    -- A name as wide as its cell allows: on two lines, centred, when it
    -- does not fit on one and nothing else wants the second, and only
    -- then cut.
    local ny = cy + 6 + grid.TILE + 6
    local lines = { grid.title(item) }

    if gfx.measure(lines[1], small) > cw - 8 and not under then
      lines = two_lines(lines[1], cw - 8)
    end

    for k, line in ipairs(lines) do
      local name = ui.fitted(line, cw - 8, small)

      draw_name(g, cx + (cw - gfx.measure(name, small)) // 2, ny + (k - 1) * (SMALL + 1),
                name, small, SMALL, behind)
    end

    if under then
      g:text(cx + (cw - gfx.measure(under, small)) // 2,
             ny + SMALL + 1, under,
             (item.install == "offered" or type(item.install) == "number") and (ui.MARK_OFFERED)
             or theme.text_dim,
             behind, "ui", SMALL)
    end
  end

  function view:draw(g)
    local P = grid.PAD
    local face = theme.window

    -- The ground by name, so the kit answers it with the glass where the
    -- pad is glass (A4b); the colours mixed from `face` below stay solid.
    g:fill(0, 0, self.w, self.h, "window")
    if found then self:draw_found(g, face) end

    -- The search: a pill, the glass, what was typed or what to type, and
    -- the caret where the next letter goes.
    local sx, sy, sw_, sh_ = P, P, self.w - 2 * P, grid.SEARCH_H
    local tx = sx + 18 + 19 + 12
    local ty = sy + (sh_ - gfx.height(search_face)) // 2

    g:fill_round(sx, sy, sw_, sh_, theme.raised, sh_ // 2)
    g:line_icon(sx + 18, sy + (sh_ - 19) // 2, "search", theme.text_dim, 19)

    if typed == "" then
      g:text(tx, ty, "Search applications and settings", theme.text_dim, theme.raised, "ui", SEARCH)
      g:fill(tx - 2, sy + 14, 2, sh_ - 28, theme.accent)
    else
      g:text(tx, ty, typed, theme.text, theme.raised, "ui", SEARCH)
      g:fill(tx + gfx.measure(typed, search_face) + 1, sy + 14, 2, sh_ - 28, theme.accent)
    end

    if found then return self:draw_foot(g, face, chosen_colour(face)) end

    -- The sections: a column of their own, the chosen one lit with the
    -- accent's bar at its edge, and a rule under All. While something is
    -- typed the search is every application, and no section is lit.
    -- On glass, the kit's panel - the look's tint, as a glass sidebar is.
    local column = theme.glass_for(true) and "panel" or mix(face, 0xff000000, 55)
    local lit = mix(face, 0xffffffff, 86)
    local RI = grid.ROW_IN

    g:fill(0, sy + sh_ + 10, grid.SIDE_W, self.h - (sy + sh_ + 10), column)

    for i, r in ipairs(side) do
      local on = (r.name == category) and typed == ""
      local back = on and lit or column

      if on then
        g:fill_round(RI, r.y, grid.SIDE_W - 2 * RI, r.h, lit, theme.radius.control)
        g:fill_round(RI - 6, r.y + 12, 3, r.h - 24, theme.accent, 1)
      end

      g:icon(RI + 12, r.y + (r.h - 26) // 2, (SECTION_ICON[r.name] or "folder") .. ".png", 26)
      g:text(RI + 12 + 26 + 12, r.y + (r.h - gfx.height(row_face)) // 2, r.name,
             theme.text, back, "ui", ROW)

      local n = tostring(held[r.name] or 0)

      g:text(grid.SIDE_W - RI - 12 - gfx.measure(n, small), r.y + (r.h - gfx.height(small)) // 2,
             n, on and theme.accent or theme.text_dim, back, "ui", SMALL)

      if i == ((cats[2] == grid.RECENT) and 2 or 1) then
        g:fill(RI + 6, r.y + r.h + 2 + grid.SEP_H // 2, grid.SIDE_W - 2 * RI - 12, 1, theme.line_soft)
      end
    end

    -- The tiles that show: a round tile, its picture, its name under it -
    -- and the row after the last whole one, cut by the panel's edge, which
    -- says there is more below without anything to say it.
    local chosen = chosen_colour(face)

    for i = top * grid.COLS + 1, math.min(#list, (top + rows + 1) * grid.COLS) do
      local cx, cy, cw, ch = grid.place(i, top, self.w)

      draw_tile(g, list[i], cx, cy, cw, ch, i == sel and chosen, face)
    end

    if #list == 0 then
      g:text(grid.GX + 8, grid.TOP + 8, "No matches", theme.text_dim, face)
    end

    -- The scrollbar, when there is more than shows: a thumb along the
    -- grid's right edge, in the margin beside the last column.
    local thumb_y, thumb_len = grid.thumb(#list, top, rows)

    if thumb_y then
      local tx_ = self.w - P // 2 - 3

      g:fill_round(tx_, grid.TOP, 4, rows * grid.CELL_H, mix(face, 0xffffffff, 39), 2)
      g:fill_round(tx_, grid.TOP + thumb_y, 4, thumb_len, theme.text_dim, 2)
    end

    self:draw_foot(g, column, lit)
  end

  function view:draw_foot(g, column, lit)
    -- The power row, over everything above it: its own ground, a rule,
    -- the system and how long it has been up at the left, and Restart and
    -- Shut Down at the right, lit under the pointer.
    local fy = self.h - grid.FOOT_H

    g:fill(0, fy, self.w, grid.FOOT_H, column)
    g:fill(0, fy, self.w, 1, theme.line_soft)
    g:text(grid.PAD, fy + (grid.FOOT_H - gfx.height(small)) // 2, about_machine(),
           theme.text_dim, column, "ui", SMALL)

    for _, b in ipairs(foot) do
      local back = column

      if b.name == lit_power then
        back = lit
        g:fill_round(b.x, b.y, b.w, b.h, lit, theme.radius.control)
      end

      local tw = 19 + 8 + gfx.measure(b.text, row_face)
      local bx = b.x + (b.w - tw) // 2

      g:line_icon(bx, b.y + (b.h - 19) // 2, POWER_ICON[b.name], theme.text, 19)
      g:text(bx + 19 + 8, b.y + (b.h - gfx.height(row_face)) // 2, b.text,
             theme.text, back, "ui", ROW)
    end
  end

  -- What was found, across the panel: a heading over each group, tiles and
  -- then rows, scrolled by `scroll` between the search and the power row.
  function view:draw_found(g, face)
    local room = found_room()
    local chosen = chosen_colour(face)

    for _, h in ipairs(heads) do
      g:text(grid.PAD + 6, grid.FOUND_TOP + h.y - scroll + 9, h.text, theme.text_dim, face, bold)
    end

    for i, f in ipairs(found) do
      local y = grid.FOUND_TOP + f.y - scroll

      if y + f.h > grid.FOUND_TOP and y < grid.FOUND_TOP + room then
        if f.kind == "app" then
          draw_tile(g, f.item, f.x, y, f.w, f.h, i == sel and chosen, face)
        else
          local behind = (i == sel) and chosen or face
          local p, tx = f.item, f.x + 10 + 34 + 12
          local line = gfx.height(row_face) + gfx.height(small)

          if i == sel then g:fill_round(f.x, y, f.w, f.h - 2, chosen, theme.radius.card) end

          g:icon(f.x + 10, y + (f.h - 2 - 34) // 2, p.icon .. ".png", 34)
          draw_name(g, tx, y + (f.h - 2 - line) // 2, p.name, row_face, ROW, behind)
          g:text(tx, y + (f.h - 2 - line) // 2 + gfx.height(row_face), p.where, theme.text_dim, behind, "ui", SMALL)

          -- The word that found it, when it is not in the name; or its key.
          local right = f.word or p.hint

          if right then
            g:text(f.x + f.w - 14 - gfx.measure(right, small), y + (f.h - 2 - gfx.height(small)) // 2,
                   right, theme.text_dim, behind, "ui", SMALL)
          end
        end
      end
    end

    if #found == 0 then
      g:text(grid.PAD + 6, grid.FOUND_TOP + 9, "Nothing found for \u{201c}" .. typed .. "\u{201d}", theme.text_dim, face)
    end

    if found_h > room then
      local len = math.max(24, room * room // found_h)

      g:fill_round(self.w - 9, grid.FOUND_TOP + (room - len) * scroll // (found_h - room), 4, len,
                   theme.text_dim, 2)
    end

    -- The ground again over a row cut at the top, which the search is on.
    g:fill(0, 0, self.w, grid.FOUND_TOP, "window")
  end

  -- What a click at `x, y` does: a power button or an application, `key,
  -- act` - acted on the release over the same one (`ui.click`; Diego, 9
  -- October: a click is a press and a release, "in all kosmos").
  local function target_at(x, y)
    local p = grid.foot_hit(foot, x, y)

    if p then return "power:" .. tostring(p.name or p), function() power(p) end end

    if found then
      local i = y >= grid.FOUND_TOP and y < view.h - grid.FOOT_H
                and grid.found_at(found, x, y - grid.FOUND_TOP + scroll)
      local f = i and found[i]

      if f then return "found:" .. i .. typed, function() open_found(f) end end

      return nil
    end

    local i = grid.hit(#list, top, view.w, view.h, x, y)

    if i then
      local item = list[i]

      return "app:" .. tostring(item.program or item.name or i), function() open(item) end
    end

    return nil
  end

  function view:mouse(action, x, y)
    -- A press on a section does what resting on it does, so a click is
    -- never wrong either - a section is browsed, not acted on.
    if action == "press" and not found then
      local cat = grid.side_hit(side, x, y)

      if cat then
        where = "side"
        choose(cat)
        return true
      end
    end

    return ui.click(self, action, x, y, target_at) or action == "press"
  end

  --
  -- **Browsed without a click** (Diego: "its crucial that i can navigate all
  -- the menus without clicking down as we do now with the old menu"): the
  -- pointer resting on a section's row shows it. Taken at once going up or
  -- down the column, and after `grid.PAUSE_MS` when heading right, for the
  -- grid - so the rows passed over on the way are not taken, as a menu
  -- keeps the submenu you are going for (`grid.aim`).
  --
  local wmproto = use("/Kosmos/Libraries/wmproto.lua")
  local last_x, last_y, pending = nil, nil, nil

  wmproto.track(win.handle, true)

  win.on_hover = function(_, x, y)
    -- Restart and Shut Down lit under the pointer, as a tile is.
    local p = grid.foot_hit(foot, x, y)

    if p ~= lit_power then
      lit_power = p
      win.dirty = true
    end

    if found then
      local over = y >= grid.FOUND_TOP and y < view.h - grid.FOOT_H
                   and grid.found_at(found, x, y - grid.FOUND_TOP + scroll)

      if over and over ~= sel then
        sel = over
        return true
      end

      return false
    end

    local name = grid.side_hit(side, x, y)
    local how = grid.aim(last_x, last_y, x, y)

    last_x, last_y = x, y

    -- **A tile under the pointer is the chosen one** (Diego, 7 October:
    -- "hovering over apps should mark them as active with the background
    -- color change"): lit as the arrows light it, so Return starts what is
    -- pointed at.
    local over = grid.hit(#list, top, view.w, view.h, x, y)

    if over then
      pending = nil
      win.poll_wait_ticks = nil

      if over ~= sel then
        sel, where = over, "grid"
        return true
      end

      return false
    end

    if not name or name == category or typed ~= "" then
      pending = nil
      win.poll_wait_ticks = nil
      return false
    end

    if how == "now" then
      pending = nil
      win.poll_wait_ticks = nil
      where = "side"
      choose(name)
      return true
    end

    if not pending or pending.name ~= name then
      pending = { name = name, since = sys.ticks() }
    end

    win.poll_wait_ticks = 2          -- asked again soon, to end the pause
    return false
  end

  -- The pause ended with the pointer still on the row: it is taken.
  win.on_frame = function()
    -- The update's marks, once a second while it runs.
    if update_running and (sys.ticks() - update_asked) >= counter_hz and follow_update() then
      return true
    end

    if not pending then return false end

    if (sys.ticks() - pending.since) * 1000 < grid.PAUSE_MS * counter_hz then return false end

    local still = last_x and grid.side_hit(side, last_x, last_y)
    local name = pending.name

    pending = nil
    win.poll_wait_ticks = nil

    if still ~= name then return false end

    where = "side"
    choose(name)
    return true
  end

  --
  -- **A tile's right press**: Open, and Add to Dock - the Deskbar's `pin`,
  -- by the application's name (Diego, 3 October: "how do i add or remove
  -- apps from the dock?"). Not for a page, which is the browser at an
  -- address rather than an application of its own.
  --
  function view:on_context(x, y)
    if found then return true end

    --
    -- **Recent's right press**: Clear Recent (agreed 8
    -- October), the one thing a person would want to do to it. The list
    -- emptied, the row gone, and All shown if it was what was showing.
    --
    if grid.side_hit(side, x, y) == grid.RECENT then
      win:open_menu(win.origin_x + x, win.origin_y + (win.head_h or 0) + y, {
        { text = "Clear Recent", on_choose = function()
          prefs.write(recent.NAME, {})
          recently = {}
          held[grid.RECENT] = 0
          cats = grid.categories(apps, section_order, recently)
          side = grid.side_rows(cats)
          print("launchpad: recently used cleared")

          if category == grid.RECENT then choose(grid.ALL) end

          win.dirty = true
        end },
      })
      return true
    end

    local i = grid.hit(#list, top, self.w, self.h, x, y)
    local item = i and list[i]

    if not item then return false end

    local rows = { { text = "Open", on_choose = function() open(item) end } }
    local name = tostring(item.program or ""):match("([^/]+)%.lua$")

    if name and (item.args or "") == "" then
      rows[#rows + 1] = { text = "Add to Dock", on_choose = function()
        local ok, why = fs.write("/Running/Deskbar/pin", name)

        print("launchpad: added to the dock " .. name .. (ok and "" or (": " .. tostring(why))))
      end }
    end

    if name then
      rows[#rows + 1] = { text = "App Access…", on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "appaccess",
                                 args = use("/Kosmos/Libraries/files.lua").quote(item.program) })
      end }
    end

    -- `y` is in the window's content, under the kit's header.
    win:open_menu(win.origin_x + x, win.origin_y + (win.head_h or 0) + y, rows)
    return true
  end

  function view:wheel(n, _, _)
    if found then
      scroll = math.max(0, math.min(found_h - found_room(), scroll - n * grid.FOUND_ROW))
      return true
    end

    top = grid.scroll(top, #list, rows, -n)
    return true
  end

  local ARROW = { [-1] = "up", [-2] = "down", [-3] = "right", [-4] = "left" }

  --
  -- The keys are the grid's: it is the one thing in the window, focused,
  -- and it takes Tab - which a window keeps for moving the focus unless
  -- what has it says `takes_tab` - to go between the sections and the grid.
  --
  view.focusable = true
  view.takes_tab = true

  function view:key(c)
    if c == 27 then
      win:close()
    elseif c == 9 then
      -- Tab goes between the sections and the grid.
      where = (where == "side") and "grid" or "side"
    elseif c == 10 or c == 13 then
      if found then open_found(found[sel]) else open(sel and list[sel]) end
    elseif c == 8 or c == 127 then
      search(typed:sub(1, (utf8.offset(typed, -1) or 1) - 1))
    elseif ARROW[c] and found then
      sel = grid.found_move(found, sel, ARROW[c])
      show_chosen()
    elseif ARROW[c] and where == "side" then
      -- Up and Down through the sections, each shown as it is reached;
      -- Right into the grid.
      if ARROW[c] == "right" then
        where = "grid"
      elseif ARROW[c] == "up" or ARROW[c] == "down" then
        local at = 1

        for i, name in ipairs(cats) do if name == category then at = i end end

        at = (ARROW[c] == "down") and math.min(#cats, at + 1) or math.max(1, at - 1)
        choose(cats[at])
      end
    elseif ARROW[c] then
      -- Left from the grid's first column goes back to the sections.
      if ARROW[c] == "left" and sel and (sel - 1) % grid.COLS == 0 then
        where = "side"
      else
        sel = grid.move(sel, #list, ARROW[c])

        if sel then top = grid.keep_visible(sel, top, rows) end
      end
    elseif c >= 32 then
      search(typed .. utf8.char(c))
    else
      return false
    end

    win.dirty = true
    return true
  end

  win:add(view)
  win:run()
end

do
  --
  -- Where the dock is, from the window manager, which answers at once -
  -- not from the Deskbar's `anchor`, which a Deskbar between its waits for
  -- events answered most of a second later, on every press of the Kosmos
  -- button (`wm.lua`, `handlers.dock`).
  --
  local asked = sys.ticks()
  local dock = fs.send("/Running/wm", { type = "dock" })
  local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  print(("launchpad: the dock's place in %d ms"):format((sys.ticks() - asked) * 1000 // hz))

  if dock and math.type(dock.x) == "integer" and math.type(dock.y) == "integer" then
    grid_mode(dock.x, dock.y, dock.edge)
    return
  end
end

--
-- In the middle of the screen, every time.
--
-- It opened wherever the cascade put it, which for a window summoned by a
-- key from anywhere is exactly wrong: a launcher pad has no place of its
-- own to be remembered, so "where it was last time" is noise, and the middle
-- is the one position that is the same whatever else is open. Spotlight has
-- always done this and so does every launcher since.
--
local win, err = ui.window{ title = "Open", w = W, h = H, centre = true }

if not win then
  print("launchpad: " .. tostring(err))
  return
end

local list = ui.list{ x = 12, y = 58, w = W - 24, h = H - 70, items = {} }

--
-- **What matches, and in what order.**
--
-- A name that *begins* with what was typed comes before one that merely
-- contains it, because typing `te` and being offered `Notes` above
-- `Terminal` is what makes a launcher feel stupid. Within each group the
-- menu's own order is kept, which is alphabetical.
--
-- Case-insensitive, and deliberately not fuzzy: `tmnl` finding Terminal is
-- a party trick that also finds four things you did not mean, and this is a
-- list meant to stop being read as soon as the first row is right.
--
local function refilter(typed)
  local want = tostring(typed or ""):lower()
  local starts, contains, names = {}, {}, {}

  for _, item in ipairs(all) do
    local name = menu.shown(item)

    if want == "" then
      starts[#starts + 1] = item
    else
      local at = name:lower():find(want, 1, true)

      if at == 1 then
        starts[#starts + 1] = item
      elseif at then
        contains[#contains + 1] = item
      end
    end
  end

  shown = starts

  for _, item in ipairs(contains) do
    shown[#shown + 1] = item
  end

  for i, item in ipairs(shown) do
    names[i] = menu.shown(item)
  end

  list.items = names
  list.selected = 1
  list.top = 1
  win.dirty = true
end

local function launch()
  local item = shown[list.selected or 1]

  if not item then
    return
  end

  --
  -- Asked of the window manager rather than started here, for the reason
  -- `launcher.lua` gives: this process holds a screen and nothing else, and
  -- what may be started is the window manager's judgement to make.
  --
  fs.send("/Running/wm", { type = "launch",
                       program = item.program,
                       args = item.args })
  win:close()
end

local field = ui.field{
  x = 12, y = 14, w = W - 24,
  on_change = function(_, text) refilter(text) end,
  on_enter  = launch,
}

--------------------------------------------------------------------------
-- The arrows belong to the list, even though the field has the focus.
--
-- A launcher pad is one control with two halves - you type in the top and
-- you choose in the bottom - and having to press Tab between them would be
-- the widget kit's structure showing through to a person. `ui.field`
-- returns false for a key it has no use for, and an unclaimed key falls back
-- to the window, so this is where an arrow lands while the field is focused.
--
-- Clamped rather than wrapped. A list of results is short and ordered by how
-- well it matched, so running off the bottom and reappearing at the top
-- moves you further from what you wanted, not nearer.
--------------------------------------------------------------------------
function win:on_key(c)
  if c == -1 or c == -2 then
    local to = (list.selected or 1) + (c == -1 and -1 or 1)

    if #list.items > 0 then
      list.selected = math.max(1, math.min(#list.items, to))
    end

    return true
  end

  return false
end

--------------------------------------------------------------------------
-- A click looks, two clicks choose.
--
-- `ui.list` calls `on_select` when a click is released on the row it was
-- pressed on, which is a *single* click - and a single click in a list of
-- results is how you look at one. Two in quick succession is how you mean
-- it, which is what every file list since the Macintosh has said and what a
-- person expects here.
--
-- The span is read from `/Devices/cpu` rather than assumed, because `sys.ticks`
-- is the counter and the two clocks differ by a quarter of a million on one
-- board and four million on another. Half a second is slow enough for a
-- hand that is not in a hurry and far short of two deliberate clicks.
--------------------------------------------------------------------------
local CLICK_SPAN = ((fs.read("/Devices/cpu") or {}).counter_hz or 62500000) // 2

local clicked_row, clicked_at = nil, 0

list.on_select = function(_, _, n)
  local now = sys.ticks()

  if n == clicked_row and (now - clicked_at) < CLICK_SPAN then
    launch()
    return
  end

  clicked_row, clicked_at = n, now
end

--
-- Return, for somebody who arrowed into the list itself with Tab. It starts
-- the selection outright rather than going through `on_select`, which above
-- means "one click" and would need two.
--
local list_key = list.key

list.key = function(self, c)
  if c == 10 or c == 13 then
    launch()
    return true
  end

  return list_key(self, c)
end

win:add(ui.label{ x = 12, y = 44, w = W - 24, text = "" })
win:add(field)
win:add(list)

refilter("")
win:run()
