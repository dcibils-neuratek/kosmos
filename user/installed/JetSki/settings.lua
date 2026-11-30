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
-- (`J.privacy`, the shield's own door). What needs a call the WebKit Kit
-- has not got yet - every site's cookies listed and removed, blocking off
-- everywhere, a list switched off, cookies cleared when JetSki closes, your
-- own filters - is drawn greyed, saying so; `docs/webkit.md`, *For the
-- main session*, says what each needs.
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
    return true
  end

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

  local function size_words(bytes)
    if not bytes then return "none yet" end
    if bytes < 1024 then return ("%d bytes"):format(bytes) end
    if bytes < 1024 * 1024 then return ("%d KB"):format((bytes + 512) // 1024) end
    return ("%.1f MB"):format(bytes / (1024 * 1024))
  end

  --
  -- **History cleared from a day on**: `from` a day's name, every day from
  -- it to today let go; nil, every day. The suggestions' copy is read again
  -- at the next typing, and the page shown may be written again.
  --
  -- `history.lua` lets days go *before* a day (`prune`) and every day
  -- (`clear`); the days *from* one are walked here by its own `days` and
  -- `DIR`. A `history.forget(from)` there is the one door it belongs in
  -- (`webkit.md`, *For the main session*).
  --
  local function clear_history(from)
    local H = J.FAV.history
    local gone = 0
    if not from then
      gone = H.clear()
    else
      for _, day in ipairs(H.days()) do
        if day >= from then
          fs.send(H.DIR .. "/" .. day, { type = "delete" })
          gone = gone + 1
        end
      end
    end
    J.S.pages, J.FAV.last = nil, nil
    print(("jetski: history cleared from %s, %d days"):format(from or "the first day", gone))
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
    if #days == 0 then return "Nothing kept yet" end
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

    -- Not built yet: drawn where it will be, faded, answering nothing.
    local function later(text)
      return ui.button{ text = text, disabled = true }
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
    local clear = ui.button{ text = "Clear..." }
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

    local lists = {}
    for _, name in ipairs(P.lists()) do
      lists[#lists + 1] = { label = name, value = "in use" }
    end
    if #lists == 0 then
      lists[1] = { label = "No lists", note = "This image carries none; blocking keeps nothing out" }
    end

    local jar = fs.getattr("/Home/Settings/JetSki/cookies.db")
    local manage = later("Manage...")

    local groups = {
      { name = "Starting", rows = {
          { label = "Home page", note = "about:start is the start page, your favorites", control = home },
          { label = "When JetSki opens", control = choice("opens") } } },
      { name = "Pages", rows = {
          { label = "Zoom", note = "All of the page: its words, pictures and boxes", control = zoom },
          { label = "Load images", control = images },
          { label = "JavaScript",
            note = "Off makes most sites plain or blank; for reading, or a page that misbehaves",
            control = javascript } } },
      { name = "Searching", rows = {
          { label = "Search with", note = "Words in the address field that are not an address",
            control = search } } },
      { name = "History", rows = {
          { label = "Keep history for", note = history_words(), control = keep_for },
          { label = "Clear history", note = "Every page visited, from every tab", control = clear } } },
      { name = "Cookies and site data", rows = {
          { label = "Third-party cookies",
            note = "Set by a site other than the one you are on - mostly advertising. "
                   .. "Allowed only on the sites under Cookies allowed",
            value = "Refused" },
          { label = "Stored by sites",
            note = ("Cookies, kept in cookies.db: %s. Each site's, cleared one at a time, comes next")
                   :format(size_words(jar and jar.size)),
            control = manage } } },
      { name = "Privacy and Ad Blocking", rows = {
          { label = "Block adverts and trackers",
            note = "In every tab; off for one site from the shield", value = "On" },
          { label = "Kept out this month",
            note = ("%s cookies refused"):format(thousands(month.cookies)),
            value = thousands(month.requests) .. " requests" },
          { label = "Since JetSki was first used",
            note = ("%s cookies refused, over %d %s"):format(thousands(all_cookies), months,
                                                              months == 1 and "month" or "months"),
            value = thousands(all_requests) .. " requests" } } },
      { name = "Lists", rows = lists },
      { name = "Allowed sites",
        rows = sites(P.allowed(), "Blocking is on everywhere. Turned off for a site from the shield",
                     function(site) P.block(site, true) end) },
      { name = "Cookies allowed",
        rows = sites(P.cookie_sites(), "No site has third parties' cookies kept. Added from the shield",
                     function(site) P.cookies(site, false) end) },
    }

    -- S1's three on the left, where they were; History and the shield's
    -- lists on the right, the rows a site is taken off by above the fold
    -- of a window of the size JetSki opens at.
    local named = {}
    for _, gr in ipairs(groups) do named[gr.name] = gr end
    local two = page.w >= 860
    local columns = two and { { named["Starting"], named["Pages"], named["Searching"] },
                              { named["History"], named["Privacy and Ad Blocking"],
                                named["Allowed sites"], named["Cookies allowed"],
                                named["Cookies and site data"], named["Lists"] } }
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
    print(("jetski: settings, %d columns, javascript %s, images %s, zoom %s, search %s")
          :format(#columns, at(javascript), at(images), at(zoom), at(search)))
    print(("jetski: settings' history, keep for %s at %s, clear at %s; %d days kept")
          :format(tostring(J.setting.history_days), at(keep_for), at(clear), #J.FAV.history.days()))
    local said = {}
    for _, r in ipairs(named["Allowed sites"].rows) do
      if r.control then said[#said + 1] = ("%s at %s"):format(r.label, at(r.control)) end
    end
    for _, r in ipairs(named["Cookies allowed"].rows) do
      if r.control then said[#said + 1] = ("cookies %s at %s"):format(r.label, at(r.control)) end
    end
    print(("jetski: settings' privacy, this month %d requests %d cookies, %d lists; %s")
          :format(month.requests or 0, month.cookies or 0, #P.lists(),
                  #said > 0 and table.concat(said, "; ") or "no sites"))
  end

  return { view = view, fill = function() fill() end }
end
