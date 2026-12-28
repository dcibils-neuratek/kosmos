-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's Settings, one of its files (`jetski.lua`, *JetSki's files*):
-- a function of `J`, giving back Settings' view and `fill`, which lays
-- its cards out again from what is set.
--
-- **Settings** (`docs/webkit.html`, *Settings*; `roadmap.md`, S1 to S4): a
-- tab of JetSki's own at `about:settings` - a view of the kit's that loads
-- nothing, which this page is drawn over - in the kit's cards, two columns
-- when there is room. Every change is kept the moment it is made, and
-- reaches every tab at once.
--
-- **S2, History**: how long a day of it is kept, and Clear, which asks
-- which days first - today, the last seven, or every one. `history.lua` is
-- the one door to the files.
--
-- **S3, Cookies and site data**, and **S4, Privacy and Ad Blocking**
-- (`docs/adblock.html`, *Settings*): what the shield keeps - the lists in
-- use, the month's and every month's totals, the sites blocking is off on
-- and the sites allowed cross-site cookies, each taken off its list here
-- (`J.privacy`, the shield's own door).
--
-- **Lists** (B5, B6): blocking off everywhere, each list on or off, one
-- added by its address, all fetched again, and a person's own filters
-- (`filterlists.lua`).
--

return function(J)
  local ui, prefs, theme = J.ui, J.prefs, J.theme
  local clock = use("/Kosmos/Libraries/clock.lua")

  local view = ui.view{ x = 0, y = J.view.y, w = J.width(), h = J.view.h, hidden = true }
  view.scroll, view.tall = 0, 0

  function view:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)
  end

  function view:wheel(n)
    local most = math.max(0, self.tall - self.h)
    self.scroll = math.max(0, math.min(most, self.scroll - n * 48))
    for _, c in ipairs(self.children) do c.y = c.top - self.scroll end
    print(("jetski: settings scrolled to %d"):format(self.scroll))
    return true
  end

  -- Whether third parties' cookies are taken, handed to the kit.
  local function apply_third_party()
    J.webkit.third_parties(J.setting.third_party == "allowed")
  end
  if J.webkit then apply_third_party() end

  J.win:add(view)

  local fill                         -- below: the cards laid out again

  -- What Settings says of pages, handed to the kit: every view's.
  local function apply_pages()
    J.webkit.settings{ scripts = J.setting.javascript, images = J.setting.images }
  end

  local function thousands(n)
    local s = tostring(math.floor(n or 0))
    while true do
      local done
      s, done = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
      if done == 0 then return s end
    end
  end

  --
  -- **History cleared from a day on**: `from` a day's name, every day from
  -- it to today let go; nil, every day. The suggestions' copy is read again
  -- at the next typing, and the page shown may be written again.
  --
  local function clear_history(from)
    local gone = J.FAV.history.forget_from(from or "0000-00-00")
    J.S.pages, J.FAV.last = nil, nil
    print(("jetski: history cleared from %s, %d days"):format(from or "the first day", gone))
    J.tidy_icons()
    return gone
  end

  -- The day `back` days before today, by its name; nil without a clock.
  local function day_before(back)
    local now = clock.now()
    if not (now and now.epoch) then return nil end
    return J.FAV.history.day_of(clock.at(now.epoch - back * 86400))
  end

  -- **Clear history...** asks which days first, as a menu under the
  -- button: choosing one is the answer, and Escape or a press elsewhere is
  -- none. Its rows said by where they are, for a suite to press one.
  local function ask_clear(button)
    local items = {
      { text = "Today", on_choose = function() clear_history(day_before(0)) fill() J.frame() end },
      { text = "The last seven days", on_choose = function() clear_history(day_before(6)) fill() J.frame() end },
      { text = "Every day", on_choose = function() clear_history(nil) fill() J.frame() end },
    }
    local x, y = button:in_window()
    local m = J.win:open_menu((J.win.origin_x or 0) + x, (J.win.origin_y or 0) + y + button.h, items)
    if m and m.row then
      local names = {}
      for i, it in ipairs(items) do
        names[i] = ("%s at %d"):format(it.text, 2 + (i - 1) * m.row + m.row // 2)
      end
      print(("jetski: clear history asks, at %d,%d: %s"):format(m.x or -1, m.y or -1,
                                                                table.concat(names, "; ")))
    end
  end

  -- How many days and pages History holds now, for its row's note.
  local function history_words()
    local H = J.FAV.history
    local days = H.days()
    if #days == 0 then return "Empty" end
    return ("%d %s kept, the first %s"):format(#days, #days == 1 and "day" or "days", days[#days])
  end

  function fill()
    local page = view
    page.children = {}

    local function save(key, value, after)
      J.keep(key, value)
      print(("jetski: set %s %s"):format(key, tostring(value)))
      if after then after(value) end
    end

    local function switch(key, after)
      return ui.switch{ on = J.setting[key], on_change = function(_, on) save(key, on, after) end }
    end

    local function choice(key, after)
      return ui.dropdown{ choices = prefs.CHOICES[key], value = J.setting[key],
                          on_change = function(_, v) save(key, v, after) end }
    end

    local home = ui.field{ text = J.setting.home, w = 260 }
    home.on_change = function(_, text)
      if text ~= "" and not text:find("%c") and text ~= J.setting.home then save("home", text) end
    end

    local zoom = choice("zoom", function(v) J.webkit.zoom(v) end)
    local images = switch("images", apply_pages)
    local javascript = switch("javascript", apply_pages)
    local search = choice("search")

    -- S2: kept for its days, let go at once when made shorter.
    local keep_for = choice("history_days", function()
      J.FAV.prune()
      J.S.pages = nil
      fill()
      J.frame()
    end)
    local clear = ui.button{ text = "Clear\u{2026}" }
    clear.on_click = function() ask_clear(clear) end

    -- S3 and S4: the shield's lists, a row a site, each taken off here.
    local P = J.privacy
    local function sites(list, words_none, take_off)
      local rows = {}
      for _, site in ipairs(list) do
        local b = ui.button{ text = "Remove", disabled = J.PRIVATE.on }
        b.on_click = function()
          take_off(site)
          fill()
          J.frame()
        end
        rows[#rows + 1] = { label = site, control = b }
      end
      if #rows == 0 then rows[1] = { label = "None", note = words_none } end
      return rows
    end

    local month = P.month()
    local all_requests, all_cookies, months = 0, 0, 0
    for _, m in pairs(P.kept.months or {}) do
      if type(m) == "table" then
        all_requests = all_requests + (tonumber(m.requests) or 0)
        all_cookies = all_cookies + (tonumber(m.cookies) or 0)
        months = months + 1
      end
    end

    local FL = P.lists
    local private = J.PRIVATE.on
    local clock_now = clock.now()

    local blocking = ui.switch{ on = private or FL.blocking(), disabled = private }
    blocking.on_change = function(_, on)
      FL.set_blocking(on)
      P.hand_lists()
      print("jetski: blocking everywhere " .. (on and "on" or "off"))
      fill()
      J.frame()
    end

    local lists, list_controls, listed = {}, {}, 0
    for _, l in ipairs(FL.all()) do
      if l.on and l.here then listed = listed + 1 end
      local note = l.what
      if l.fetched and clock_now then
        local when = clock.relative(l.fetched, clock_now.epoch)
        note = ("%s, fetched %s"):format(note, when:gsub("^[TY]", string.lower))
      elseif l.on and not l.here then
        note = note .. ", not fetched yet"
      end

      local c = ui.switch{ on = private or l.on, disabled = private or not FL.blocking() }
      c.on_change = function(_, on)
        FL.set(l.id, on)
        print(("jetski: list %s %s"):format(l.id, on and "on" or "off"))
        if on and not l.here then P.fetch(l.id) end
        P.hand_lists()
        fill()
        J.frame()
      end
      list_controls[#list_controls + 1] = { l.id, c }
      lists[#lists + 1] = { label = l.title, note = note, control = c,
                              value = l.rules and thousands(l.rules) .. (l.rules == 1 and " rule" or " rules") or nil }
      if l.added then
        local b = ui.button{ text = "Remove", disabled = private }
        b.on_click = function()
          FL.remove(l.id)
          P.hand_lists()
          fill()
          J.frame()
        end
        lists[#lists + 1] = { label = "", value = l.address, control = b }
      end
    end

    local function add_list(where)
      local id, why = FL.add(where)
      view.trouble = why
      if id then
        view.adding = nil
        print("jetski: list added " .. id)
        P.fetch(id)
      end
      fill()
      J.frame()
    end

    -- By language, or by its address, which a row under it asks for.
    local choices = { { "", "Choose\u{2026}" }, { "address", "By its address" } }
    for _, l in ipairs(FL.LANGUAGES) do choices[#choices + 1] = { l[1], l[2] } end
    local more = ui.dropdown{ choices = choices, value = view.adding and "address" or "",
                              disabled = private }
    more.on_change = function(_, code)
      view.adding, view.trouble = code == "address" and "" or nil, nil
      for _, l in ipairs(FL.LANGUAGES) do
        if l[1] == code then return add_list(l[3]) end
      end
      fill()
      J.frame()
    end
    lists[#lists + 1] = { label = "Add a list", note = "By language, or by its address", control = more }

    local address, add
    if view.adding then
      address = ui.field{ text = view.adding, hint = "https://", w = 260 }
      address.on_change = function(_, text) view.adding = text end
      add = ui.button{ text = "Add", go = true }
      add.on_click = function() add_list(address.text) end
      lists[#lists + 1] = { label = "Address", control = address }
    end

    local update = ui.button{ text = P.fetching() and "Updating\u{2026}" or "Update Now",
                              disabled = private or P.fetching() }
    update.on_click = function()
      P.fetch()
      fill()
      J.frame()
    end

    lists[#lists + 1] = { label = "Fetched again", note = "When each list says", control = update }

    -- Kept a moment after the typing stops (`view.follow`).
    local own = view.own
                or ui.editor{ h = 112, gutter = false, text = FL.own(), fill = true, read_only = private }
    view.own, view.own_kept = own, view.own_kept or own:content()

    local jar_words, from_trackers = J.CK.words()
    view.jar_words = jar_words
    local third, closes, clear_trackers
    if private then
      third = ui.dropdown{ choices = { { "refused", "Refused" } }, value = "refused", disabled = true }
      closes = ui.dropdown{ choices = { { "clear", "Remove them" } }, value = "clear", disabled = true }
    else
      third, closes = choice("third_party", apply_third_party), choice("closes")
    end
    clear_trackers = ui.button{ text = "Remove", disabled = from_trackers == 0 }
    clear_trackers.on_click = function() J.CK.forget_trackers() end
    local manage = ui.button{ text = "Manage\u{2026}" }
    manage.on_click = function() J.open_cookies() end

    local groups = {
      { name = "Starting", rows = {
          { label = "Home page", control = home },
          { label = "When JetSki opens", control = choice("opens") } } },
      { name = "Pages", rows = {
          { label = "Zoom", control = zoom },
          { label = "Load images", control = images },
          { label = "JavaScript",
            note = "Most sites need it",
            control = javascript } } },
      { name = "Searching", rows = {
          { label = "Search with", control = search } } },
      { name = "History", rows = {
          { label = "Keep history for", note = history_words(), control = keep_for },
          { label = "Clear history", control = clear } } },
      { name = "Cookies and site data", rows = {
          { label = "Third-party cookies",
            note = "Set by a site other than the one you are on", control = third },
          { label = "Cookies trackers left",
            note = from_trackers == 0 and "None" or ("%d of them"):format(from_trackers),
            control = clear_trackers },
          { label = "Cookies", note = jar_words, control = manage },
          { label = "When JetSki closes", note = "Cookies of the sites you did not star",
            control = closes } } },
      { name = "Privacy and Ad Blocking", rows = {
          { label = "Block adverts and trackers",
            note = private and "Always on in a private window" or "In every tab", control = blocking },
          { label = "Blocked this month",
            note = ("%s cookies refused"):format(thousands(month.cookies)),
            value = thousands(month.requests) .. " requests" },
          { label = "Blocked in all",
            note = ("%s cookies refused, over %d %s"):format(thousands(all_cookies), months,
                                                              months == 1 and "month" or "months"),
            value = thousands(all_requests) .. " requests" } } },
      { name = "Lists", rows = lists, actions = add and { add }, note = view.trouble or P.failed },
      { name = "Your own filters", rows = { { control = own } }, note = view.own_wrong },
      { name = "Allowed sites",
        rows = sites(P.allowed(), nil,
                     function(site) P.block(site, true) end) },
      { name = "Cookies allowed",
        rows = sites(P.cookie_sites(), nil,
                     function(site) P.cookies(site, false) end) },
    }

    -- S1's three on the left, where they were; History and the shield's
    -- lists on the right, the rows a site is taken off by above the fold
    -- of a window of the size JetSki opens at.
    local named = {}
    for _, gr in ipairs(groups) do named[gr.name] = gr end
    local two = page.w >= 860
    local columns = two and { { named["Starting"], named["Pages"], named["Searching"],
                                named["Lists"], named["Your own filters"] },
                              { named["History"], named["Privacy and Ad Blocking"],
                                named["Allowed sites"], named["Cookies allowed"],
                                named["Cookies and site data"] } }
                        or { groups }
    local each = page.w // #columns

    page.tall = 0
    for i, list in ipairs(columns) do
      local c = ui.cards{ x = (i - 1) * each, y = 0, w = each, h = 4000, groups = list, width = 440 }
      c.h = c.content_h + 16
      c.top = 0
      page:add(c)
      page.tall = math.max(page.tall, c.h)
    end
    page.scroll = math.max(0, math.min(page.scroll, page.tall - page.h))
    for _, c in ipairs(page.children) do c.y = c.top - page.scroll end

    -- Where its controls are in the window, for whoever drives it from
    -- outside (`x86-jetski`, `x86-jetski-settings`). A control scrolled out
    -- of the page is said where it would be.
    local function at(v)
      local x, y = v:in_window()
      return ("%d,%d"):format(x + v.w // 2, y + v.h // 2)
    end
    local where = { "blocking " .. at(blocking), "update " .. at(update), "more " .. at(more),
                    "own " .. at(own) }
    for _, c in ipairs(list_controls) do where[#where + 1] = c[1] .. " " .. at(c[2]) end
    print(("jetski: settings' lists, scrolled %d,0; %s"):format(page.scroll, table.concat(where, "; ")))
    print(("jetski: settings, %d columns, javascript %s, images %s, zoom %s, search %s")
          :format(#columns, at(javascript), at(images), at(zoom), at(search)))
    print(("jetski: settings' history, keep for %s at %s, clear at %s; %d days kept")
          :format(tostring(J.setting.history_days), at(keep_for), at(clear), #J.FAV.history.days()))
    print(("jetski: settings' cookies, %s, %d trackers'; third %s, trackers %s, manage %s, closes %s")
          :format(jar_words, from_trackers, at(third), at(clear_trackers), at(manage), at(closes)))
    local said = {}
    for _, r in ipairs(named["Allowed sites"].rows) do
      if r.control then said[#said + 1] = ("%s at %s"):format(r.label, at(r.control)) end
    end
    for _, r in ipairs(named["Cookies allowed"].rows) do
      if r.control then said[#said + 1] = ("cookies %s at %s"):format(r.label, at(r.control)) end
    end
    print(("jetski: settings' privacy, this month %d requests %d cookies, %d lists; %s")
          :format(month.requests or 0, month.cookies or 0, listed,
                  #said > 0 and table.concat(said, "; ") or "no sites"))
  end

  -- A person's filters kept once the typing has stopped for a second: the
  -- lines that do nothing underlined, and the first of them explained.
  local function keep_own()
    local own = view.own
    if not own then return end
    if own.version ~= view.own_seen then
      view.own_seen, view.own_since = own.version, sys.ticks()
      return
    end
    if not view.own_since or sys.ticks() - view.own_since < J.COUNTER_HZ then return end
    view.own_since = nil

    local text = own:content()
    if text == view.own_kept then return end
    view.own_kept = text

    local wrong = J.privacy.lists.set_own(text)
    J.privacy.hand_lists()
    own:clear_marks()
    for _, w in ipairs(wrong) do own:mark(w.line, "error", 1, w.length) end

    local why = wrong[1] and ("Line %d does nothing: %s"):format(wrong[1].line, wrong[1].why) or nil
    if why ~= view.own_wrong then
      view.own_wrong = why
      if not view.hidden then fill() end
    end
    if not view.hidden then J.frame() end
    print(("jetski: own filters kept, %d lines do nothing"):format(#wrong))
  end

  -- Called each pass: filters typed, and lists fetched in the background.
  local function follow()
    keep_own()
    if J.privacy.follow() and not view.hidden then fill() J.frame() end
  end

  -- The cookies were counted again: laid out again only if the words differ.
  local function cookies_changed()
    if not view.hidden and J.CK.words() ~= view.jar_words then fill() end
  end

  return { view = view, fill = function() fill() end, follow = follow, cookies_changed = cookies_changed }
end
