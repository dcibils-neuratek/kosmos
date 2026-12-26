-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's History, `about:history`: every page shown, newest first, under
-- a heading for each day. A function of `J`, giving back `HL`.
--
-- Today's file is read when the list is shown and the other days one a
-- pass (`HL.frame`), so the first rows never wait for a year of files.
-- Searching is in memory.

return function(J)
  local ui, theme, keys = J.ui, J.theme, J.keys
  local clock = use("/Kosmos/Libraries/clock.lua")
  local H = use("/Kosmos/Libraries/history.lua")

  local HL = { PAGE = "about:history", tab = nil, days = {}, kept = {}, items = {},
               hot = nil, chosen = nil, sheet = nil }

  local SIDE, TOP, ROW, DAY_H, ICON, WHERE_W = 26, 18, 34, 38, 20, 248
  local WEEKDAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
  local MARK, MARK_INK = 0xffffe58a, 0xff1c1f26

  local view = ui.view{ x = 0, y = J.view.y, w = J.width(), h = J.view.h, hidden = true }
  view.focusable = true
  view.scroll, view.tall = 0, 0
  HL.view = view

  local field = ui.field{ x = SIDE, y = TOP, w = 200, icon = "search", hint = "Search history" }
  local clear = ui.button{ text = "Clear History\u{2026}" }

  function HL.is_tab(id) return id ~= nil and HL.tab == id end

  local function counted(n, one) return ("%d %s%s"):format(n, one, n == 1 and "" or "s") end

  local function page_count()
    local n = 0
    for _, d in ipairs(HL.kept) do n = n + #d.pages end
    return n
  end

  -- An address as a row shows it: a file's path, or a page's without its scheme.
  local function shown_address(address)
    return (address:gsub("^file://", ""):gsub("^%a[%w+.%-]*://", ""):gsub("(.)/$", "%1"))
  end

  -- A day's name in words, and the date beside Today and Yesterday.
  local function day_words(name)
    local y, m, d = name:match("^(%d+)-(%d+)-(%d+)$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    local a = (14 - m) // 12
    local yy = y - a
    local weekday = (d + yy + yy // 4 - yy // 100 + yy // 400 + 31 * (m + 12 * a - 2) // 12) % 7
    local date = ("%s %d %s"):format(WEEKDAYS[weekday + 1], d, clock.FULL_MONTHS[m])
    local now = clock.now()

    if now and now.epoch then
      if name == H.day_of(now) then return "Today", date end
      if name == H.day_of(clock.at(now.epoch - 86400)) then return "Yesterday", date end
      if y ~= now.year then return date .. " " .. y end
    end
    return date
  end

  -- Where the list begins, under the field, the count and a private window's note.
  local function list_top()
    return TOP + field.h + 14 + gfx.height() * (J.PRIVATE.on and 2 or 1) + (J.PRIVATE.on and 6 or 0)
  end

  -- The row under the pointer, whose address the status line shows.
  local function point_at(i)
    HL.hot = i
    J.page.under = { link = i and HL.items[i].entry.address or "", label = "", image = "",
                     selected = "" }
  end

  --------------------------------------------------------------------------
  -- The rows made from the days read and what is typed.
  --
  local function lay()
    local want = field.text:lower()
    local before = HL.chosen and HL.items[HL.chosen]
    local y, items = 0, {}

    HL.found, HL.found_days, HL.chosen = 0, 0, nil
    point_at(nil)
    for _, d in ipairs(HL.kept) do
      local headed = false
      for _, e in ipairs(d.pages) do
        if want == "" or e.title:lower():find(want, 1, true)
           or e.address:lower():find(want, 1, true) then
          if not headed then
            local words, date = day_words(d.day)
            items[#items + 1] = { y = y, h = DAY_H, words = words, date = date }
            y, headed = y + DAY_H, true
            HL.found_days = HL.found_days + 1
          end
          items[#items + 1] = { y = y, h = ROW, entry = e, day = d.day }
          HL.found = HL.found + 1
          y = y + ROW
          if before and before.entry == e then HL.chosen = #items end
        end
      end
    end

    HL.items, view.tall = items, y + 16
    view.scroll = math.max(0, math.min(view.scroll, view.tall - (view.h - list_top())))
  end

  local function read_day()
    local day = HL.days[#HL.kept + 1]
    if not day then return false end
    HL.kept[#HL.kept + 1] = { day = day, pages = H.day(day) }
    return true
  end

  -- The field and the button placed for the window's width.
  function HL.place()
    view.y, view.w, view.h = J.view.y, J.width(), J.view.h
    clear.x, clear.y = view.w - SIDE - clear.w, TOP
    field.w = clear.x - 12 - SIDE
    field.hidden = #HL.days == 0
    clear.hidden = field.hidden
    lay()
  end

  local function said()
    local x, y = view:in_window()
    local rows = {}
    for _, it in ipairs(HL.items) do
      local at = it.y + list_top() - view.scroll
      if #rows < 12 and at + it.h <= view.h then
        rows[#rows + 1] = it.entry and ("%s at %d,%d"):format(it.entry.address, x + SIDE + 160,
                                                              y + at + ROW // 2)
                          or ("[%s]"):format(it.words)
      end
    end
    print(("jetski: history list, %d of %d pages, %d days, field %d,%d clear %d,%d; %s")
          :format(HL.found, page_count(), #HL.kept, x + field.x + 80, y + field.y + field.h // 2,
                  x + clear.x + clear.w // 2, y + clear.y + clear.h // 2, table.concat(rows, "; ")))
  end

  -- The days read again from the disk: today's now and the rest by `frame`.
  function HL.fill()
    HL.days, HL.kept = H.days(), {}
    read_day()
    HL.place()
    HL.told = false
  end

  -- One more day read. True when the window should be drawn.
  function HL.frame()
    if view.hidden then return false end
    if read_day() then
      lay()
      return true
    end
    if not HL.told then
      HL.told = true
      said()
    end
    return false
  end

  function HL.show(id)
    if id == nil then return end
    HL.tab, view.scroll, HL.chosen = id, 0, nil
    field:set_text("")
  end

  function HL.leave(id)
    if id == nil or HL.tab ~= id then return false end
    HL.tab = nil
    return true
  end

  --------------------------------------------------------------------------
  -- What is done with a row.
  --
  local function open(e, in_new)
    print(("jetski: history opens %s%s"):format(e.address, in_new and " in a new tab" or ""))
    if in_new then
      J.tab_behind(e.address)
      J.frame()
    else
      J.visit(e.address)
      J.win:focus_on(J.view)
      J.web.focus(true)
    end
  end

  -- After anything is taken out: the suggestions' copy goes with it, and
  -- the page shown last may be written again.
  local function changed()
    J.S.pages, J.FAV.last = nil, nil
    HL.fill()
    J.frame()
  end

  local function forget(item)
    local ok = H.forget(item.entry.address, item.day)
    print(("jetski: history forgot %s, %s"):format(item.entry.address, ok and "gone" or "not there"))
    if not ok then J.say("history not changed", "Couldn't delete from History") end
    changed()
  end

  local function forget_site(host)
    print(("jetski: history forgot the site %s, %d pages"):format(host, H.forget_site(host)))
    changed()
  end

  local function add_favorite(e)
    local path, why = J.FAV.lib.add(e.address, e.title ~= "" and e.title or e.address)
    if path then
      J.say(("a favorite, %s as %s"):format(e.address, path))
    else
      J.say("not a favorite: " .. tostring(why), "Couldn't add to Favorites")
    end
    J.FAV.read()
  end

  --------------------------------------------------------------------------
  -- Clear History: which days, and how many pages each choice takes.
  --
  local function close_sheet()
    if HL.sheet then HL.sheet:close() end
    HL.sheet = nil
    J.win:focus_on(view)
    J.frame()
  end

  local function ask_clear()
    while read_day() do end
    lay()

    local now = clock.now()
    local function day_back(n)
      return now and now.epoch and H.day_of(clock.at(now.epoch - n * 86400)) or "9999-99-99"
    end
    local choices = { { "Today", day_back(0) }, { "The last seven days", day_back(6) },
                      { "Every day", "0000-00-00" } }
    for _, c in ipairs(choices) do
      c.pages = 0
      for _, d in ipairs(HL.kept) do
        if d.day >= c[2] then c.pages = c.pages + #d.pages end
      end
    end

    local s = ui.sheet{ title = "Clear History", w = 430 }
    local on, rows = 1, {}

    s:text("The pages are taken out of this list and out of the address field's suggestions. "
           .. "Favorites, cookies and downloads stay.")
    for i, c in ipairs(choices) do
      local row = ui.view{ w = 430 - 36, h = 38 }
      function row:draw(g)
        local lit = on == i
        g:fill_round(0, 0, self.w, self.h, lit and theme.accent or theme.line, theme.radius.control)
        g:fill_round(1, 1, self.w - 2, self.h - 2,
                     lit and theme.mix(theme.raised, theme.accent, 120) or theme.raised,
                     theme.radius.control - 1)
        g:fill_round(12, 11, 16, 16, lit and theme.accent or theme.text_dim, 8)
        g:fill_round(14, 13, 12, 12, theme.raised, 6)
        if lit then g:fill_round(17, 16, 6, 6, theme.accent, 3) end
        local ty = (self.h - gfx.height()) // 2
        local n = counted(c.pages, "page")
        g:text(38, ty, c[1], theme.text)
        g:text(self.w - 12 - gfx.measure(n), ty, n, theme.text_dim)
      end
      function row:mouse(action)
        if action == "press" then on = i J.frame() end
        return true
      end
      s:line(row)
      rows[i] = row
    end
    s:foot{ { "Clear", function()
                local gone = H.forget_from(choices[on][2])
                print(("jetski: history cleared from the list, %s, %d days"):format(choices[on][1], gone))
                close_sheet()
                changed()
              end, stop = true },
            { "Cancel", close_sheet } }
    function s.pick(by)
      on = math.max(1, math.min(#choices, on + by))
      J.frame()
    end
    HL.sheet = s
    J.win:add(s)
    J.win:focus_on(view)
    J.frame()

    local words = {}
    local function at(v)
      local x, y = v:in_window()
      return ("%d,%d"):format(x + v.w // 2, y + v.h // 2)
    end
    for i, c in ipairs(choices) do words[i] = ("%s %d at %s"):format(c[1], c.pages, at(rows[i])) end
    for _, v in ipairs(s.panel.children) do
      if v.text == "Clear" then words[#words + 1] = "Clear at " .. at(v) end
    end
    print("jetski: history's clear asks: " .. table.concat(words, "; "))
  end

  clear.on_click = ask_clear
  field.on_change = function()
    view.scroll, HL.chosen, HL.told = 0, nil, false
    lay()
  end
  view:add(field)
  view:add(clear)

  --------------------------------------------------------------------------
  -- The pointer and the keys.
  --
  local function hit(x, y)
    local top = list_top()
    if y < top or x < SIDE or x >= view.w - SIDE then return nil end
    for i, it in ipairs(HL.items) do
      local at = it.y + top - view.scroll
      if it.entry and y >= at and y < at + it.h then return i end
    end
    return nil
  end

  function HL.hover(x, y)
    if HL.sheet then return false end
    local i = hit(x, y)
    if i == HL.hot then return false end
    point_at(i)
    return true
  end

  local function most() return math.max(0, view.tall + list_top() - view.h) end

  function view:mouse(action, x, y)
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, self.h + most(), self.h, self.scroll)
    if to then
      self.scroll = to
      J.frame()
      return true
    end
    if action == "press" then
      HL.pressed = hit(x, y)
      HL.chosen = HL.pressed
      J.frame()
    elseif action == "release" then
      local i = hit(x, y)
      if i and i == HL.pressed then open(HL.items[i].entry) end
      HL.pressed = nil
    end
    return true
  end

  function view:wheel(n)
    self.scroll = math.max(0, math.min(most(), self.scroll - n * 48))
    point_at(nil)
    return true
  end

  function view:on_context(x, y)
    local i = hit(x, y)
    if not i then return true end
    HL.chosen = i
    local item = HL.items[i]
    local e = item.entry
    local host = H.host(e.address)
    local items = {
      { text = "Open", on_choose = function() open(e) end },
      { text = "Open in New Tab", hint = "Ctrl Return", on_choose = function() open(e, true) end },
      { text = "Open in Private Window", on_choose = function() J.PRIVATE.open(e.address) end },
      { text = "Copy Address", on_choose = function()
          use("/Kosmos/Libraries/wmproto.lua").copy(e.address)
          J.say("copied " .. e.address)
        end },
      { separator = true },
      { text = "Add to Favorites", on_choose = function() add_favorite(e) end },
      { separator = true },
      { text = "Delete from History", hint = "Delete", on_choose = function() forget(item) end },
    }
    if host then
      items[#items + 1] = { text = "Delete Every Page of This Site",
                            on_choose = function() forget_site(host) end }
    end
    local wx, wy = self:in_window()
    local m = J.win:open_menu((J.win.origin_x or 0) + wx + x, (J.win.origin_y or 0) + wy + y, items)
    if m and m.row then
      local at, names = 2, {}
      for _, it in ipairs(items) do
        local h = it.separator and m.row // 3 or m.row
        if it.text then names[#names + 1] = ("%s at %d"):format(it.text, at + h // 2) end
        at = at + h
      end
      print(("jetski: history's menu for %s at %d,%d: %s"):format(e.address, m.x or -1, m.y or -1,
                                                                  table.concat(names, "; ")))
    end
    return true
  end

  -- The row `by` rows from the one chosen, brought into view.
  local function move(by)
    local i = HL.chosen or 0
    repeat i = i + by until not HL.items[i] or HL.items[i].entry
    if not HL.items[i] then
      if by < 0 then HL.chosen = nil J.win:focus_on(field) J.frame() end
      return
    end
    HL.chosen = i
    local it, room = HL.items[i], view.h - list_top()
    if it.y < view.scroll then view.scroll = math.max(0, it.y - DAY_H) end
    if it.y + it.h > view.scroll + room then view.scroll = it.y + it.h - room end
    J.win:focus_on(view)
    print(("jetski: history row %s chosen"):format(it.entry.address))
    J.frame()
  end

  -- True when the key was History's. The window hands on what the search
  -- field leaves.
  function HL.key(c)
    if view.hidden or J.field.focused then return false end
    local key, mods = keys.parts(c)
    if HL.sheet then
      if c == 27 then close_sheet()
      elseif key == keys.DOWN then HL.sheet.pick(1)
      elseif key == keys.UP then HL.sheet.pick(-1) end
      return true
    end
    local enter = c == 10 or c == 13 or key == keys.ENTER
    local item = HL.chosen and HL.items[HL.chosen]
    if mods ~= 0 and not enter then return false end
    if key == keys.DOWN then move(1)
    elseif key == keys.UP then move(-1)
    elseif enter and item then open(item.entry, mods & keys.CTRL ~= 0)
    elseif (key == keys.DELETE or c == 127 or c == 8) and item then forget(item)
    elseif c == 27 and field.text ~= "" then field:set_text("") field.on_change()
    else return false end
    return true
  end

  function view:key(c) return HL.key(c) end

  field.on_enter = function()
    local item = HL.items[HL.chosen or 2]
    if item then open(item.entry) end
  end

  --------------------------------------------------------------------------
  -- Drawing.
  --
  -- Words with what was searched for marked in them.
  local function marked(g, x, y, words, ink, face)
    local want = field.text:lower()
    g:text(x, y, words, ink, nil, face)
    if want == "" then return end
    local a, b = words:lower():find(want, 1, true)
    if not a then return end
    local mx, part = x + gfx.measure(words:sub(1, a - 1), face), words:sub(a, b)
    g:fill_round(mx - 1, y, gfx.measure(part, face) + 2, gfx.height(face), MARK, 2)
    g:text(mx, y, part, MARK_INK, nil, face)
  end

  local function draw_row(g, i, it, y)
    local e, chosen = it.entry, i == HL.chosen
    local ink, dim = theme.text, theme.text_dim
    if chosen then
      g:fill_round(SIDE, y, view.w - 2 * SIDE, ROW, theme.accent, theme.radius.control)
      ink, dim = theme.text_on, theme.mix(theme.text_on, theme.accent, 220)
    elseif i == HL.hot then
      g:fill_round(SIDE, y, view.w - 2 * SIDE, ROW, theme.mix(theme.window, theme.accent, 120),
                   theme.radius.control)
    end
    local ty = y + (ROW - gfx.height()) // 2
    local shown = shown_address(e.address)
    local wide = math.min(WHERE_W, view.w // 3)
    local where_x = view.w - SIDE - 8 - wide
    local ch, colour = J.HP.letter(e.address:match("^file:") and shown:gsub("^/+", "") or e.address)
    local small = ui.type("small")
    local ix, iy = SIDE + 70, y + (ROW - ICON) // 2

    g:text(SIDE + 8, ty, e.time, dim)
    g:fill_round(ix, iy, ICON, ICON, colour, 5)
    g:text(ix + (ICON - gfx.measure(ch, small)) // 2, iy + (ICON - gfx.height(small)) // 2, ch,
           0xffffffff, nil, small)
    marked(g, SIDE + 100, ty, ui.fitted(e.title ~= "" and e.title or shown, where_x - SIDE - 116), ink)
    marked(g, where_x, ty, ui.fitted(shown, wide), dim)
  end

  function view:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)

    if #HL.days == 0 then
      local words = "Nothing kept yet"
      local note = ("The pages you open are kept here for %d days."):format(J.setting.history_days)
      g:text((self.w - gfx.measure(words, "title")) // 2, self.h // 3, words, theme.text, nil, "title")
      g:text((self.w - gfx.measure(note)) // 2, self.h // 3 + gfx.height("title") + 8, note,
             theme.text_dim)
      return
    end

    local top = list_top()
    for i, it in ipairs(HL.items) do
      local y = it.y + top - self.scroll
      if y + it.h > top and y < self.h then
        if it.entry then
          draw_row(g, i, it, y)
        else
          local ty = y + DAY_H - gfx.height("label") - 6
          g:text(SIDE, ty, it.words, theme.text_dim, nil, "label")
          if it.date then
            g:text(SIDE + gfx.measure(it.words, "label") + 10,
                   ty + (gfx.height("label") - gfx.height()) // 2, it.date, theme.text_dim)
          end
        end
      end
    end

    -- The head over what is scrolled under it.
    g:fill(0, 0, self.w, top, theme.window)
    local all = counted(page_count(), "page")
    local words
    if #HL.kept < #HL.days then
      words = "Reading\u{2026}"
    elseif field.text == "" then
      words = ("%s over %s, kept for %d days"):format(all, counted(#HL.days, "day"), J.setting.history_days)
    elseif HL.found == 0 then
      words = ("No pages found, of %d"):format(page_count())
    else
      words = ("%s on %s, of %d"):format(counted(HL.found, "page"), counted(HL.found_days, "day"),
                                         page_count())
    end
    local y = TOP + field.h + 8
    g:text(SIDE + 2, y, words, theme.text_dim)
    if J.PRIVATE.on then
      g:text(SIDE + 2, y + gfx.height() + 6,
             "Pages opened in this private window are not added.", theme.text_dim)
    end

    if most() > 0 then ui.scrollbar(g, self.w, self.h, self.h + most(), self.h, self.scroll) end
  end

  J.win:add(view)
  return HL
end
