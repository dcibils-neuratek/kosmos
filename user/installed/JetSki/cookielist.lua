-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's Manage cookies, `about:settings#cookies` (`docs/adblock.html`):
-- every site with cookies kept here, opened to its cookies, removed, or
-- starred to be kept when JetSki closes. A function of `J`, giving back
-- `CK`. A cookie's value is never shown and never reaches this file.

return function(J)
  local ui, theme, keys, webkit = J.ui, J.theme, J.keys, J.webkit
  local clock = use("/Kosmos/Libraries/clock.lua")
  local files = use("/Kosmos/Libraries/files.lua")
  local H = use("/Kosmos/Libraries/history.lua")

  local KEPT = "/Home/Settings/Filters/cookies-kept"
  local CK = { PAGE = "about:settings#cookies", open = false, sites = nil, items = {}, sheet = nil }

  local SIDE, TOP, HEAD, ROW, LINE, FOOT = 26, 18, 32, 40, 26, 58
  local N_W, SIZE_W, WHEN_W, X_W = 70, 76, 104, 62
  local STAR = 0xfff0a500
  local SORTS = { { "count", "Most cookies" }, { "size", "Largest" },
                  { "used", "Last used" }, { "site", "Name" } }

  local kept = {}                      -- the starred sites, as a set
  local tracker = {}                   -- site -> whether a list names it, once looked for
  local visited = nil                  -- the hosts in History, as a set
  local reading = nil                  -- the lists still to be looked through
  local opened, chosen, hot = nil, nil, nil
  local shown = 0                      -- how many sites the search leaves
  local tall, scroll = 0, 0

  for _, site in ipairs(fs.read(KEPT) or {}) do kept[site] = true end

  local view = ui.view{ x = 0, y = J.view.y, w = J.width(), h = J.view.h, hidden = true }
  local list = ui.view{ x = SIDE + 1, y = 0, w = 100, h = 100 }
  local field = ui.field{ w = 240, icon = "search", hint = "Search sites" }
  local sort = ui.dropdown{ choices = SORTS, value = "count", name = "Order" }
  local back = ui.button{ text = "Settings", icon = "back" }
  local trackers_go = ui.button{ text = "Remove Trackers' Cookies" }
  local unkept_go = ui.button{ text = "Remove All but Starred" }
  local all_go = ui.button{ text = "Remove All\u{2026}", stop = true }

  view.focusable = true
  CK.view = view
  for _, v in ipairs{ list, field, sort, back, trackers_go, unkept_go, all_go } do view:add(v) end

  local function counted(n, one) return ("%d %s%s"):format(n, one, n == 1 and "" or "s") end

  local function size_words(bytes)
    if bytes < 1024 then return ("%d bytes"):format(bytes) end
    return ("%d KB"):format((bytes + 512) // 1024)
  end

  local function epoch()
    local now = clock.now()
    return now and now.epoch
  end

  -- "today", "yesterday" or a date; a dash when it was never seen.
  local function used_words(used)
    local now = epoch()
    if not now or used == 0 then return "\u{2013}" end
    return clock.day_word(used, now)
  end

  local function left_words(expires)
    local now = epoch()
    if expires == 0 then return "when JetSki closes" end
    if not now then return "\u{2013}" end
    local days = (expires - now + 43200) // 86400
    if days < 1 then return "today" end
    if days < 60 then return "in " .. counted(days, "day") end
    if days < 700 then return "in " .. counted((days + 15) // 30, "month") end
    return "in " .. counted((days + 182) // 365, "year")
  end

  local function sent_words(c)
    return (c.secure and "secure only" or "any connection") .. (c.http_only and " \u{00b7} not to scripts" or "")
  end

  -- Whether History has a page of the site: its own host, or one under it.
  local function is_visited(site)
    if not visited then
      visited = {}
      for _, day in ipairs(H.days()) do
        for _, page in ipairs(H.day(day)) do
          local host = (H.host(page.address) or ""):gsub(":%d+$", "")
          while host ~= "" do
            visited[host] = true
            host = host:match("^[^.]+%.(.+)$") or ""
          end
        end
      end
    end
    return visited[site] == true
  end

  local function is_tracker(s) return tracker[s.site] and not is_visited(s.site) end

  local function totals()
    local n, size, from, sites = 0, 0, 0, 0
    for _, s in ipairs(CK.sites or {}) do
      n, size, sites = n + s.count, size + s.size, sites + 1
      if is_tracker(s) then from = from + s.count end
    end
    return n, sites, size, from
  end

  -- What Settings' rows say: the cookies kept, and how many are trackers'.
  function CK.words()
    if not CK.sites then return "Reading\u{2026}", 0 end
    local n, sites, size, from = totals()
    if n == 0 then return "None", 0 end
    return ("%s from %s, %s"):format(counted(n, "cookie"), counted(sites, "site"), size_words(size)), from
  end

  --------------------------------------------------------------------------
  -- The rows, from the cookies, what is typed and the order chosen.
  --
  local function lay()
    local want, by = field.text:lower(), sort.value
    local rows, items, y = {}, {}, 0

    for _, s in ipairs(CK.sites or {}) do
      if want == "" or s.site:find(want, 1, true) then rows[#rows + 1] = s end
    end
    table.sort(rows, function(a, b)
      if by ~= "site" and a[by] ~= b[by] then return a[by] > b[by] end
      return a.site < b.site
    end)

    for _, s in ipairs(rows) do
      items[#items + 1] = { y = y, h = ROW, site = s }
      y = y + ROW
      if s.site == opened then
        local h = LINE * (#s.cookies + 1) + gfx.height("small") + 24
        items[#items + 1] = { y = y, h = h, of = s }
        y = y + h
      end
    end

    CK.items, shown, tall, hot = items, #rows, y, nil
    scroll = math.max(0, math.min(scroll, tall - list.h))
  end

  function CK.place()
    view.y, view.w, view.h = J.view.y, J.width(), J.view.h
    back.x, back.y = SIDE, TOP
    sort.x, sort.y = view.w - SIDE - sort.w, TOP
    field.x, field.y = sort.x - 10 - field.w, TOP
    list.y = TOP + field.h + 12 + HEAD
    list.w, list.h = view.w - 2 * SIDE - 2, view.h - list.y - FOOT
    trackers_go.x = SIDE
    unkept_go.x = SIDE + trackers_go.w + 8
    all_go.x = view.w - SIDE - all_go.w
    for _, b in ipairs{ trackers_go, unkept_go, all_go } do b.y = view.h - FOOT + 14 end

    local n, _, _, from = totals()
    local spare = false
    for _, s in ipairs(CK.sites or {}) do spare = spare or not kept[s.site] end
    trackers_go.disabled, unkept_go.disabled, all_go.disabled = from == 0, not spare, n == 0
    lay()
  end

  local function said()
    local x, y = list:in_window()
    local rows = {}
    for _, it in ipairs(CK.items) do
      local at = y + it.y - scroll
      if it.site and it.y - scroll < list.h then
        local s = it.site
        rows[#rows + 1] = ("%s %d %s%s at %d,%d"):format(s.site, s.count,
          is_visited(s.site) and "visited" or is_tracker(s) and "tracker" or "other",
          kept[s.site] and " kept" or "", x + 200, at + ROW // 2)
      elseif it.of then
        for i, c in ipairs(it.of.cookies) do
          rows[#rows + 1] = ("%s of %s, %s, %s at %d,%d"):format(c.name, c.domain, left_words(c.expires),
            sent_words(c), x + list.w - 22, at + 6 + LINE * i + LINE // 2)
        end
      end
    end
    local function at(v)
      local vx, vy = v:in_window()
      return ("%d,%d"):format(vx + v.w // 2, vy + v.h // 2)
    end
    print(("jetski: cookies of %d of %d sites, star %d, close %d, field %s, trackers %s, unkept %s, all %s, back %s; %s")
          :format(shown, #(CK.sites or {}), x + list.w - 44, x + list.w - 22, at(field), at(trackers_go),
                  at(unkept_go), at(all_go), at(back), table.concat(rows, "; ")))
  end

  local function changed()
    CK.place()
    J.frame()
    CK.told = false
  end

  --------------------------------------------------------------------------
  -- What is done: every removal asks for the cookies again after it.
  --
  function CK.ask() webkit.ask_jar() end

  local function forget(sites)
    local domains, seen = {}, {}
    for _, s in ipairs(sites) do
      for _, c in ipairs(s.cookies) do
        if not seen[c.domain] then
          seen[c.domain], domains[#domains + 1] = true, c.domain
        end
      end
    end
    print(("jetski: removing the cookies of %s"):format(counted(#sites, "site")))
    if #domains > 0 then webkit.forget_cookies(table.concat(domains, "\n")) end
    CK.ask()
  end

  local function those(pick)
    local out = {}
    for _, s in ipairs(CK.sites or {}) do
      if pick(s) then out[#out + 1] = s end
    end
    return out
  end

  function CK.forget_trackers() forget(those(is_tracker)) end

  local function kept_list()
    local out = {}
    for site in pairs(kept) do out[#out + 1] = site end
    table.sort(out)
    return out
  end

  local function star(site)
    kept[site] = not kept[site] or nil
    files.make_folder("/Home/Settings/Filters")
    fs.write(KEPT, kept_list())
    print(("jetski: %s is %s when JetSki closes"):format(site, kept[site] and "kept" or "not kept"))
    changed()
  end

  -- When JetSki closes: every cookie but the starred sites' let go. An
  -- ordinary JetSki still open keeps them until it closes.
  local function alone()
    local n = 0
    for _, name in ipairs(fs.list("/Running") or {}) do
      if type(name) == "string" and name:match("^JetSki") and not name:find("Private", 1, true) then n = n + 1 end
    end
    return n <= 1
  end

  function CK.let_go()
    if J.PRIVATE.on or J.setting.closes ~= "clear" or not alone() then return end
    webkit.forget_cookies_but(table.concat(kept_list(), "\n"))
  end

  -- After the window has closed: the removals waited for, three seconds at
  -- the most.
  function CK.closing()
    CK.let_go()
    local till = sys.ticks() + 3 * J.COUNTER_HZ
    while webkit.forgetting() > 0 and sys.ticks() < till do webkit.pump(20, {}) end
    if webkit.forgetting() > 0 then print("jetski: closed before the cookies were gone") end
  end

  local function close_sheet()
    CK.drop_sheet()
    J.win:focus_on(view)
    J.frame()
  end

  all_go.on_click = function()
    local n, sites = totals()
    local s = ui.sheet{ title = "Remove All Cookies", w = 420 }
    s:text(("%s from %s, the starred ones too. You will be signed out wherever you are signed in.")
           :format(counted(n, "cookie"), counted(sites, "site")))
    s:foot{ { "Remove All", function() close_sheet() forget(CK.sites) end, stop = true },
            { "Cancel", close_sheet } }
    CK.sheet = s
    J.win:add(s)
    J.win:focus_on(view)
    J.frame()
    for _, v in ipairs(s.panel.children) do
      if v.text == "Remove All" then
        local x, y = v:in_window()
        print(("jetski: remove all asks, at %d,%d"):format(x + v.w // 2, y + v.h // 2))
      end
    end
  end
  trackers_go.on_click = function() CK.forget_trackers() end
  unkept_go.on_click = function() forget(those(function(s) return not kept[s.site] end)) end
  back.on_click = function() CK.leave() J.settings_again() end
  field.on_change = function() scroll, chosen = 0, nil changed() end
  sort.on_change = function() scroll = 0 changed() end

  --------------------------------------------------------------------------
  -- The answer, and the filter lists looked through, one list a pass.
  --
  local function take(jar)
    local by = {}
    CK.sites = {}
    for _, c in ipairs(jar) do
      local s = by[c.site]
      if not s then
        s = { site = c.site, count = 0, size = 0, used = 0, cookies = {} }
        by[c.site], CK.sites[#CK.sites + 1] = s, s
      end
      s.count, s.size, s.used = s.count + 1, s.size + c.size, math.max(s.used, c.used)
      s.cookies[#s.cookies + 1] = c
    end
    for _, s in ipairs(CK.sites) do
      table.sort(s.cookies, function(a, b)
        if a.name ~= b.name then return a.name < b.name end
        return a.domain .. a.path < b.domain .. b.path
      end)
      if tracker[s.site] == nil then reading = reading or J.privacy.lists.ids_here() end
    end
    visited = nil
  end

  -- True when Settings or this page has something new to show.
  function CK.frame()
    local jar = webkit.jar()
    if jar then
      take(jar)
      CK.place()
      CK.told = false
      return true
    end
    if reading then
      local id = table.remove(reading)
      local named = id and J.privacy.lists.whole_hosts(id) or {}
      for _, s in ipairs(CK.sites) do tracker[s.site] = tracker[s.site] or named[s.site] or false end
      if #reading == 0 then reading = nil end
      if not reading then
        CK.place()
        CK.told = false
        return true
      end
    elseif CK.sites and not view.hidden and not CK.told then
      CK.told = true
      said()
    end
    return false
  end

  function CK.show()
    CK.open, scroll, opened, chosen = true, 0, nil, nil
    field:set_text("")
    CK.told = false
    CK.ask()
  end

  function CK.leave()
    CK.open = false
    CK.drop_sheet()
  end

  -- The question let go, answered by nothing.
  function CK.drop_sheet()
    if CK.sheet then CK.sheet:close() end
    CK.sheet = nil
  end

  --------------------------------------------------------------------------
  -- The pointer and the keys.
  --
  local function hit(y)
    for i, it in ipairs(CK.items) do
      if y + scroll >= it.y and y + scroll < it.y + it.h then return i, it end
    end
  end

  local function most() return math.max(0, tall - list.h) end

  local function toggle(site)
    opened = opened ~= site and site or nil
    print(("jetski: cookies of %s %s"):format(site, opened and "opened" or "folded"))
    changed()
  end

  local function press(x, y)
    local i, it = hit(y)
    if not it then return end
    if it.site then
      chosen = it.site.site
      if x >= list.w - 33 and x < list.w - 8 then
        forget{ it.site }
      elseif x >= list.w - 56 and x < list.w - 33 and not J.PRIVATE.on then
        star(it.site.site)
      else
        toggle(it.site.site)
      end
    elseif x >= list.w - 33 and x < list.w - 8 then
      local c = it.of.cookies[(y + scroll - it.y - 6) // LINE]
      if c then
        print(("jetski: removing the cookie %s of %s"):format(c.name, c.domain))
        webkit.forget_cookie(c.name, c.domain, c.path)
        CK.ask()
      end
    end
    return i
  end

  function list:mouse(action, x, y)
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, self.h + most(), self.h, scroll)
    if to then
      scroll = to
    elseif action == "press" then
      J.win:focus_on(view)
      press(x, y)
    end
    J.frame()
    return true
  end

  function list:wheel(n)
    scroll, CK.told = math.max(0, math.min(most(), scroll - n * 48)), false
    return true
  end

  function CK.hover(x, y)
    if CK.sheet then return false end
    local over = x >= list.x and x < list.x + list.w and y >= list.y and y < list.y + list.h
    local i = over and hit(y - list.y) or nil
    if i == hot then return false end
    hot = i
    return true
  end

  local function move(by)
    local rows, at = {}, 0
    for _, it in ipairs(CK.items) do
      if it.site then
        rows[#rows + 1] = it
        if it.site.site == chosen then at = #rows end
      end
    end
    local it = rows[math.max(1, math.min(#rows, at + by))]
    if not it then return end
    chosen = it.site.site
    if it.y < scroll then scroll = it.y end
    if it.y + it.h > scroll + list.h then scroll = it.y + it.h - list.h end
    J.frame()
  end

  -- True when the key was this page's.
  function CK.key(c)
    if view.hidden or J.field.focused then return false end
    local key, mods = keys.parts(c)
    if CK.sheet then
      if c == 27 then close_sheet() end
      return true
    end
    if mods ~= 0 then return false end
    local site = nil
    for _, s in ipairs(CK.sites or {}) do
      if s.site == chosen then site = s end
    end
    if key == keys.DOWN then move(1)
    elseif key == keys.UP then move(-1)
    elseif field.focused then
      if c ~= 27 or field.text == "" then return false end
      field:set_text("")
      field.on_change()
    elseif site and (c == 10 or c == 13 or key == keys.ENTER) then toggle(site.site)
    elseif site and (key == keys.DELETE or c == 127 or c == 8) then forget{ site }
    elseif c == 27 then back.on_click()
    else return false end
    return true
  end

  function view:key(c) return CK.key(c) end

  --------------------------------------------------------------------------
  -- Drawing.
  --
  -- Where each column ends, from the list's right edge.
  local function columns(w)
    local when = w - 14 - X_W
    return when - WHEN_W - SIZE_W, when - WHEN_W, when - WHEN_W + 18
  end

  local function pill(g, x, y, words, ink)
    local w, h = gfx.measure(words, "small") + 14, gfx.height("small") + 3
    g:fill_round(x, y, w, h, theme.mix(theme.raised, ink, 48), h // 2)
    g:text(x + 7, y + 1, words, ink, nil, "small")
    return x + w + 6
  end

  local function draw_site(g, it, y, i)
    local s = it.site
    local ty = y + (ROW - gfx.height()) // 2
    local n_end, size_end, when_x = columns(list.w)

    if s.site == chosen and view.focused then
      g:fill_round(4, y + 3, list.w - 8, ROW - 5, theme.mix(theme.raised, theme.accent, 60), theme.radius.control)
    elseif i == hot or s.site == opened then
      g:fill_round(4, y + 3, list.w - 8, ROW - 5, theme.mix(theme.raised, theme.accent, 22), theme.radius.control)
    end
    g:text(14, ty, ui.fitted(s.site, n_end - N_W - 160), theme.text, nil, "label")

    local x, py = 14 + gfx.measure(s.site, "label") + 10, y + (ROW - gfx.height("small") - 3) // 2
    if is_visited(s.site) then
      x = pill(g, x, py, "a site you visit", theme.text_dim)
    elseif is_tracker(s) then
      x = pill(g, x, py, "tracker", theme.bad)
    end
    for _, site in ipairs(J.privacy.cookie_sites()) do
      if site == s.site then pill(g, x, py, "cross-site allowed", theme.good) end
    end

    local n, size = tostring(s.count), size_words(s.size)
    g:text(n_end - gfx.measure(n), ty, n, theme.text)
    g:text(size_end - gfx.measure(size), ty, size, theme.text)
    g:text(when_x, ty, used_words(s.used), theme.text_dim)
    if not J.PRIVATE.on then
      g:line_icon(list.w - 52, y + (ROW - 15) // 2, kept[s.site] and "starred" or "star",
                  kept[s.site] and STAR or theme.text_dim, 15)
    end
    g:line_icon(list.w - 29, y + (ROW - 15) // 2, "close", theme.text_dim, 15)
  end

  local function draw_cookies(g, it, y)
    local w = list.w - 28 - 40
    local at = { 28, 28 + w * 30 // 100, 28 + w * 56 // 100, 28 + w * 74 // 100 }
    local function line(ly, words, ink, face)
      for k, x in ipairs(at) do
        g:text(x, ly, ui.fitted(words[k], (at[k + 1] or list.w - 36) - x - 10, face), ink, nil, face)
      end
    end

    g:fill_round(4, y + 2, list.w - 8, it.h - 5, theme.mix(theme.raised, theme.accent, 14), theme.radius.control)
    line(y + 6 + (LINE - gfx.height("small")) // 2, { "Name", "For", "Expires", "Sent to" }, theme.text_dim, "small")
    for i, c in ipairs(it.of.cookies) do
      local ly = y + 6 + LINE * i
      g:fill(28, ly, list.w - 28 - 14, 1, theme.line_soft)
      line(ly + (LINE - gfx.height()) // 2, { c.name, c.domain, left_words(c.expires), sent_words(c) }, theme.text)
      g:line_icon(list.w - 29, ly + (LINE - 15) // 2, "close", theme.text_dim, 15)
    end
    g:text(28, y + it.h - gfx.height("small") - 10,
           "A cookie's value is not shown: it is the site's, and often works as a password.",
           theme.text_dim, nil, "small")
  end

  function list:draw(g)
    for i, it in ipairs(CK.items) do
      local y = it.y - scroll
      if y + it.h > 0 and y < self.h then
        if it.site then draw_site(g, it, y, i) else draw_cookies(g, it, y) end
        if it.y > 0 then g:fill(0, y, self.w, 1, theme.line_soft) end
      end
    end
    if #CK.items == 0 then
      local words = not CK.sites and "Reading\u{2026}" or field.text ~= "" and "No site found"
                    or "No cookies kept"
      g:text((self.w - gfx.measure(words)) // 2, 24, words, theme.text_dim)
    end
    if most() > 0 then ui.scrollbar(g, self.w, self.h, self.h + most(), self.h, scroll) end
  end

  function view:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)
    local x, y, w = SIDE, list.y - HEAD, self.w - 2 * SIDE
    local h = HEAD + (#CK.items == 0 and 64 or math.min(tall, list.h)) + 2
    g:fill_round(x, y, w, h, theme.line_soft, theme.radius.card or 10)
    g:fill_round(x + 1, y + 1, w - 2, h - 2, theme.raised, (theme.radius.card or 10) - 1)

    local n_end, size_end, when_x = columns(list.w)
    local ty = y + (HEAD - gfx.height("small")) // 2
    g:text(x + 15, ty, "Site", theme.text_dim, nil, "small")
    g:text(x + 1 + n_end - gfx.measure("Cookies", "small"), ty, "Cookies", theme.text_dim, nil, "small")
    g:text(x + 1 + size_end - gfx.measure("Size", "small"), ty, "Size", theme.text_dim, nil, "small")
    g:text(x + 1 + when_x, ty, "Last used", theme.text_dim, nil, "small")
    g:fill(x + 1, y + HEAD - 1, w - 2, 1, theme.line_soft)
  end

  J.win:add(view)
  return CK
end
