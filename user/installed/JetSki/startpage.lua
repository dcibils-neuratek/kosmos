-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's start page, `about:start`, one of its files (`jetski.lua`,
-- *JetSki's files*): a function of `J`, giving back `HP` - its view, the
-- tabs it is shown in, `show`, `fill`, `hover` and the seed.
--
-- **As drawn and agreed** (`docs/webkit.html`, *The start page*; Diego, 17
-- November 2026: "yes to the start page, all 23, go ahead"; `webkit.md`,
-- *The start page*, its first step): a new tab, a new window and the home
-- page show the favorites - the files in `/Home/Favorites`, through
-- `favorites.lua`, which Tracker shows too - as tiles, each the site's
-- first letter on a colour chosen by its host. A click opens one in the
-- tab; the right button opens it in a new tab, copies its address,
-- renames it, changes its address, shows its file in Tracker or puts it
-- in the Trash. **Edit** gives every tile its cross, *Add a favorite* and
-- dragging to change the order; out of Edit a tile is dragged by holding
-- it. A folder is a tile of its first four, opened on the page with a
-- trail back. From the keyboard: the arrows, Return, Control-Return for a
-- new tab, Delete.
--
-- **Drawn by JetSki in Lua over the page's place, as Settings is**
-- (decision 1): no web process, no page, the look's colours. A tab shown
-- here has a WebKit view under it that has loaded nothing.
--
-- **The top sites, once** (decision 2): on a `/Home` with no `Favorites`
-- folder, the folder is made with the 23 sites `tools/top20.py` measures,
-- each a favorite file like any other. A folder that is there and empty is
-- a person's choice: the page offers *Add the top sites* and puts nothing
-- back on its own.
--
-- **Not yet** (`webkit.md`, *For the main session*): the sites' own icons
-- (S2 of the start page, a WebKit handler); Control-click and the middle
-- button for a new tab, which need the window manager to say what was held
-- with a press; Back to the start page from the first page opened from it.
--

return function(J)
  local ui, theme, files, keys = J.ui, J.theme, J.files, J.keys
  local lib = J.FAV.lib

  local HP = { PAGE = "about:start", tabs = {}, folder = nil, edit = false,
               rects = {}, hot = nil, chosen = nil, drag = nil, ask = nil }

  --
  -- **The 23**, in Diego's order, as `tools/top20.py`'s `SITES` has them.
  -- Typed twice until the list has one door, `user/lib/topsites.lua`, that
  -- both read (`webkit.md`, *What it is made of*; *For the main session*).
  --
  HP.SITES = {
    { "Google", "google.com" }, { "YouTube", "youtube.com" },
    { "Google News", "news.google.com" }, { "Amazon", "amazon.com" },
    { "Reddit", "reddit.com" }, { "Yahoo!", "yahoo.com" },
    { "Microsoft Bing", "bing.com" }, { "IMDb", "imdb.com" },
    { "CNN", "cnn.com" }, { "Apple", "apple.com" },
    { "The Guardian", "theguardian.com" }, { "Wikipedia", "wikipedia.org" },
    { "BBC", "bbc.com" }, { "ESPN", "espn.com" },
    { "Walmart", "walmart.com" }, { "TikTok", "tiktok.com" },
    { "eBay", "ebay.com" }, { "The Weather Channel", "weather.com" },
    { "The New York Times", "nytimes.com" }, { "Temu", "temu.com" },
    { "Infobae", "infobae.com" }, { "El Observador", "elobservador.com.uy" },
    { "El País (Uruguay)", "elpais.com.uy" },
  }

  local TILE_W, SQ, GAP_X, GAP_Y, NAME_H = 96, 64, 16, 14, 20
  local TILE_H = SQ + 8 + NAME_H
  local SIDE, MOST_COLUMNS = 28, 8
  -- Where the first row of tiles is: under the heading, and under the
  -- strip being asked in while there is one.
  local function top() return HP.ask and 132 or 76 end
  local HEAD_Y = 30
  -- The eight colours a letter tile is on, light and dark alike: the
  -- mockup's `c1` to `c8`.
  local COLOURS = { 0xff3a7be0, 0xff2b9a66, 0xffe0623a, 0xff8a5cd6,
                    0xffd08a1e, 0xff1f8fa6, 0xffc2416b, 0xff5a6b7d }
  local BIG = ui.sized("title", 26)
  local COUNTER_HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

  local view = ui.view{ x = 0, y = J.view.y, w = J.width(), h = J.view.h, hidden = true }
  view.focusable = true
  view.scroll, view.tall = 0, 0
  HP.view = view

  function HP.is(address) return address == HP.PAGE end
  function HP.is_tab(id) return id ~= nil and HP.tabs[id] == true end

  -- A host's own part of an address: without its scheme, port or `www.`.
  local function host(address)
    local h = tostring(address or ""):match("^%a[%w+.%-]*://([^/?#]+)") or tostring(address or "")
    return (h:gsub(":%d+$", ""):lower():gsub("^www%.", ""))
  end

  -- **A letter tile**: the host's first character, made a capital, on one
  -- of the eight colours - the same host always the same one.
  local function letter(address)
    local h = host(address)
    local first = h:match("^[%z\1-\127\194-\244][\128-\191]*") or "?"
    local sum = 0
    for i = 1, #h do sum = sum + h:byte(i) end
    return first:upper(), COLOURS[sum % #COLOURS + 1]
  end
  HP.letter = letter

  --------------------------------------------------------------------------
  -- **The top sites made favorites**, through `favorites.lua`'s one door,
  -- in their order. Once, on a `/Home` with no folder; and from *Add the
  -- top sites* on an empty one.
  function HP.add_top()
    local made = 0
    for _, s in ipairs(HP.SITES) do
      if lib.add("https://" .. s[2] .. "/", s[1]) then made = made + 1 end
    end
    print(("jetski: the top sites made favorites, %d"):format(made))
    J.FAV.read()
    return made
  end

  function HP.seed()
    if J.PRIVATE.on or fs.getattr(lib.DIR) then return false end
    HP.add_top()
    return true
  end

  --------------------------------------------------------------------------
  -- **What the page is laid from**: the folder shown, read when the page is
  -- shown and after anything here changes it - not on a clock. Tracker
  -- changing the folder meanwhile is seen the next time it is shown.
  --
  local function dir() return HP.folder or lib.DIR end

  local function folder_name()
    return HP.folder and (HP.folder:match("([^/]+)$") or HP.folder) or "Favorites"
  end

  -- Where tile `i` is, in the view: the grid's column count from the width.
  local function grid()
    local room = view.w - 2 * SIDE
    local cols = math.max(1, math.min(MOST_COLUMNS, (room + GAP_X) // (TILE_W + GAP_X)))
    local left = (view.w - (cols * (TILE_W + GAP_X) - GAP_X)) // 2
    return cols, left
  end

  local function tile_at(i)
    local cols, left = grid()
    local col, row = (i - 1) % cols, (i - 1) // cols
    return left + col * (TILE_W + GAP_X), top() + row * (TILE_H + GAP_Y) - view.scroll
  end

  -- Which tile a point is over, and whether on its cross in Edit.
  local function hit(x, y)
    for i, r in ipairs(HP.rects) do
      local tx, ty = tile_at(i)
      if x >= tx and x < tx + TILE_W and y >= ty and y < ty + TILE_H then
        local cross = HP.edit and r.entry and x >= tx + TILE_W - 26 and y < ty + 22
        return i, cross
      end
    end
    return nil
  end

  -- The tile a drag would land at: the one under the point, or past the end.
  local function landing(x, y)
    local cols, left = grid()
    local col = math.max(0, math.min(cols - 1, (x - left) // (TILE_W + GAP_X)))
    local row = math.max(0, (y + view.scroll - top()) // (TILE_H + GAP_Y))
    local n = 0
    for _, r in ipairs(HP.rects) do if r.entry then n = n + 1 end end
    return math.max(1, math.min(n + 1, row * cols + col + 1))
  end

  --------------------------------------------------------------------------
  -- **Opening one**: a page here, or in a new tab behind this one; a
  -- folder on this page.
  --
  local function open(entry, in_new)
    if not entry then return end
    if entry.folder then
      HP.folder, HP.chosen, view.scroll = entry.path, nil, 0
      print("jetski: start page, the folder " .. entry.path)
      HP.fill()
      J.frame()
      return
    end
    if in_new then
      J.tab_behind(entry.address)
      print("jetski: start page, a new tab for " .. entry.address)
    else
      print("jetski: start page opens " .. entry.address)
      J.visit(entry.address)
      J.web.focus(true)
    end
  end

  -- **To the Trash**, as Tracker's Delete puts a file: a slip undone from
  -- there.
  local function remove(entry)
    local to, why = files.to_trash(entry.path)
    print(("jetski: start page, %s %s"):format(entry.name,
          to and ("to the Trash as " .. to) or ("not removed: " .. tostring(why))))
    J.FAV.read()
    HP.fill()
    J.frame()
  end

  local function copy(text)
    use("/Kosmos/Libraries/wmproto.lua").copy(text)
    J.say("copied " .. text)
  end

  local function show_in_tracker(entry)
    local ok, why = fs.send("/Running/wm", { type = "launch", program = "tracker",
                                             args = files.quote(files.parent(entry.path)) })
    print(("jetski: start page, %s shown in Tracker%s"):format(entry.path,
          ok and "" or (": " .. tostring(why))))
  end

  --------------------------------------------------------------------------
  -- **Asking in place**: a name, or an address, typed in a strip under the
  -- heading - Add a favorite, Rename, Change the address - and Return
  -- keeps it. One strip at a time; Cancel or another one puts it away.
  --
  -- A favorite renamed is its file renamed, under `favorites.name_for`'s
  -- rules; its address changed is its `address` attribute. Both belong in
  -- `favorites.lua` as `rename` and `set_address` (`webkit.md`, *What it
  -- is made of*), where Tracker and the bar would use them too.
  --
  local function as_address(text)
    local t = tostring(text or ""):match("^%s*(.-)%s*$")
    if t == "" or t:find("%s") then return nil end
    if not t:match("^%a[%w+.%-]*:") then t = "https://" .. t end
    return t
  end

  local function done_asking()
    HP.ask = nil
    HP.fill()
    J.win:focus_on(view)             -- the field it had is gone
    J.frame()
  end

  local function answered(kind, entry, first, second)
    if kind == "add" then
      local address = as_address(first)
      if not address then J.say("that is not an address", "Not a web address") return end
      -- No name typed: the site's host, as `favorites.name_for` makes one.
      local path, why = lib.add(address, second ~= "" and second or nil, dir())
      print(("jetski: start page, added %s%s"):format(address,
            path and (" as " .. path) or (": " .. tostring(why))))
    elseif kind == "rename" then
      local name = lib.name_for(first, entry.address)
      local to = files.join(files.parent(entry.path), name)
      local ok, why = files.move(entry.path, to)
      print(("jetski: start page, %s renamed %s%s"):format(entry.path, name,
            ok and "" or (": " .. tostring(why))))
    elseif kind == "address" then
      local address = as_address(first)
      if not address then J.say("that is not an address", "Not a web address") return end
      fs.setattr(entry.path, { address = address })
      print(("jetski: start page, %s now keeps %s"):format(entry.path, address))
    end
    J.FAV.read()
    done_asking()
  end

  local function ask(kind, entry)
    HP.ask = { kind = kind, entry = entry }
    HP.fill()
    J.frame()
  end

  --------------------------------------------------------------------------
  -- **The right button on a tile**, the drawing's menu.
  --
  function view:on_context(x, y)
    local i = hit(x, y)
    local r = i and HP.rects[i]
    local e = r and r.entry
    if not e then return true end
    HP.chosen = i
    local items = {
      { text = "Open", on_choose = function() open(e) end },
    }
    if not e.folder then
      items[#items + 1] = { text = "Open in New Tab", on_choose = function() open(e, true) end }
      items[#items + 1] = { text = "Copy Address", on_choose = function() copy(e.address) end }
    end
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Rename\u{2026}", on_choose = function() ask("rename", e) end }
    if not e.folder then
      items[#items + 1] = { text = "Change Address\u{2026}", on_choose = function() ask("address", e) end }
    end
    items[#items + 1] = { text = "Show in Tracker", on_choose = function() show_in_tracker(e) end }
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = e.folder and "Remove Folder" or "Remove from Favorites",
                          on_choose = function() remove(e) end }
    local wx, wy = self:in_window()
    local m = J.win:open_menu((J.win.origin_x or 0) + wx + x, (J.win.origin_y or 0) + wy + y, items)
    if m and m.row then
      local at, names = 2, {}
      for _, it in ipairs(items) do
        local h = it.separator and m.row // 3 or m.row
        if it.text then names[#names + 1] = ("%s at %d"):format(it.text, at + h // 2) end
        at = at + h
      end
      print(("jetski: start page's menu for %s at %d,%d: %s"):format(e.name, m.x or -1, m.y or -1,
                                                                    table.concat(names, "; ")))
    end
    return true
  end

  --------------------------------------------------------------------------
  -- **The pointer**: a press and a release on one tile opens it, on its
  -- cross in Edit removes it; a press held and moved drags it, in Edit or
  -- out of it, and where it is let go is its place (`favorites.move`).
  --
  function view:mouse(action, x, y)
    if action == "press" then
      local i, cross = hit(x, y)
      HP.drag = nil
      if not i then return true end
      HP.chosen = i
      local e = HP.rects[i].entry
      if cross then remove(e) return true end
      if not e then ask("add") return true end
      HP.drag = { i = i, x0 = x, y0 = y, x = x, y = y, moved = false }
      return true
    end

    local d = HP.drag
    if not d then return true end
    d.x, d.y = x, y
    if not d.moved and (math.abs(x - d.x0) > 6 or math.abs(y - d.y0) > 6) then d.moved = true end

    if action == "release" then
      HP.drag = nil
      local e = HP.rects[d.i] and HP.rects[d.i].entry
      if not d.moved then
        -- In Edit, a click is the name to change (the drawing's "a name,
        -- to rename it"); out of it, the page to go to.
        if HP.edit and e then ask("rename", e) else open(e) end
      elseif e then
        local at = landing(x, y)
        local over = HP.rects[at] and HP.rects[at].entry
        if over and over.folder and over ~= e and not e.folder then
          -- Dropped on a folder: into it, at its end.
          local ok, why = files.move(e.path, files.join(over.path, e.name))
          print(("jetski: start page, %s into %s%s"):format(e.name, over.name,
                ok and "" or (": " .. tostring(why))))
        else
          local now = lib.move(e.path, at, dir())
          print(("jetski: start page, %s moved from %d to %s"):format(e.name, d.i, tostring(now)))
        end
        J.FAV.read()
        HP.fill()
      end
    end
    J.frame()
    return true
  end

  function view:wheel(n)
    local most = math.max(0, view.tall - view.h)
    view.scroll = math.max(0, math.min(most, view.scroll - n * 48))
    HP.fill()
    return true
  end

  -- The pointer passing over: the tile lit, its address in the status line
  -- as a link's is. True when that changed.
  function HP.hover(x, y)
    local i = hit(x, y)
    if i == HP.hot then return false end
    HP.hot = i
    local e = i and HP.rects[i].entry
    J.page.under = { link = (e and e.address) or "", label = "", image = "", selected = "" }
    return true
  end

  -- **The keyboard**, once the page has it (Tab from the address field):
  -- the arrows between tiles, Return to open, Control-Return in a new tab,
  -- Delete to the Trash.
  function view:key(c)
    local key, mods = keys.parts(c)
    local n = #HP.rects
    if n == 0 then return false end
    local cols = grid()
    local i = HP.chosen or 0
    local to
    -- With a modifier, the window's: Alt-Left is Back.
    if mods ~= 0 and key ~= keys.ENTER then return false end
    if key == keys.RIGHT then to = math.min(n, i + 1)
    elseif key == keys.LEFT then to = math.max(1, i - 1)
    elseif key == keys.DOWN then to = math.min(n, i == 0 and 1 or i + cols)
    elseif key == keys.UP then to = math.max(1, i - cols)
    elseif (c == 10 or key == keys.ENTER) and i > 0 then
      local e = HP.rects[i].entry
      if not e then ask("add") else open(e, mods & keys.CTRL ~= 0) end
      return true
    elseif (key == keys.DELETE or c == 127 or c == 8) and i > 0 and HP.rects[i].entry then
      remove(HP.rects[i].entry)
      return true
    else
      return false
    end
    HP.chosen = to
    print(("jetski: start page, tile %d chosen"):format(to))
    J.frame()
    return true
  end

  --------------------------------------------------------------------------
  -- **Drawing**: the heading, the grid, and the strip being asked in.
  --
  function view:draw(g)
    g:fill(0, 0, self.w, self.h, theme.window)
    local cols, left = grid()

    g:text(left, HEAD_Y - view.scroll, folder_name(), theme.text, nil, "title")
    local n = 0
    for _, r in ipairs(HP.rects) do if r.entry then n = n + 1 end end
    local count = HP.edit and "" or tostring(n)
    g:text(left + gfx.measure(folder_name(), "title") + 12,
           HEAD_Y - view.scroll + (gfx.height("title") - gfx.height()) // 2, count, theme.text_dim)

    if n == 0 and not HP.edit then
      g:text(left, top() - view.scroll,
             "No favorites", theme.text_dim)
    end

    local d = HP.drag and HP.drag.moved and HP.drag
    for i, r in ipairs(HP.rects) do
      local tx, ty = tile_at(i)
      if not (d and d.i == i) then
        HP.paint_tile(g, tx, ty, r, i)
      else
        g:frame_round(tx + (TILE_W - SQ) // 2, ty, SQ, SQ, theme.line, theme.radius.card)
      end
    end
    if d then
      HP.paint_tile(g, d.x - TILE_W // 2, d.y - SQ // 2, HP.rects[d.i], d.i)
    end
    view.tall = top() + math.ceil(#HP.rects / cols) * (TILE_H + GAP_Y) + 40
  end

  function HP.paint_tile(g, tx, ty, r, i)
    local e = r.entry
    local sx = tx + (TILE_W - SQ) // 2
    if i == HP.hot or i == HP.chosen then
      g:fill_round(tx - 4, ty - 4, TILE_W + 8, TILE_H + 6, theme.line_soft, theme.radius.card)
    end
    if not e then
      g:frame_round(sx, ty, SQ, SQ, theme.line, theme.radius.card)
      local plus = "+"
      g:text(sx + (SQ - gfx.measure(plus, BIG)) // 2, ty + (SQ - gfx.height(BIG)) // 2, plus,
             theme.text_dim, nil, BIG)
    elseif e.folder then
      g:fill_round(sx, ty, SQ, SQ, theme.sunken, theme.radius.card)
      g:frame_round(sx, ty, SQ, SQ, theme.line_soft, theme.radius.card)
      local inner = r.inner or {}
      for k = 1, 4 do
        local cx, cy = sx + 8 + ((k - 1) % 2) * 26, ty + 8 + ((k - 1) // 2) * 26
        local colour = inner[k] and select(2, letter(inner[k])) or theme.line_soft
        g:fill_round(cx, cy, 22, 22, colour, 5)
      end
    else
      local ch, colour = letter(e.address)
      g:fill_round(sx, ty, SQ, SQ, colour, theme.radius.card)
      g:text(sx + (SQ - gfx.measure(ch, BIG)) // 2, ty + (SQ - gfx.height(BIG)) // 2, ch,
             0xffffffff, nil, BIG)
    end
    local name = e and e.name or "Add a favorite"
    local shown = ui.fitted(name, TILE_W)
    g:text(tx + (TILE_W - gfx.measure(shown)) // 2, ty + SQ + 8, shown,
           e and theme.text or theme.text_dim)
    if HP.edit and e then
      g:fill_round(tx + TILE_W - 22, ty - 4, 20, 20, theme.text_dim, 20 // 2)
      g:text(tx + TILE_W - 22 + (20 - gfx.measure("x")) // 2, ty - 4 + (20 - gfx.height()) // 2,
             "x", theme.window)
    end
  end

  --------------------------------------------------------------------------
  -- **Laid out again**: the folder read, the heading's buttons and any
  -- strip being asked in made, and where each tile is said.
  --
  function HP.fill()
    local t0 = sys.ticks()
    view.y, view.w, view.h = J.view.y, J.width(), J.view.h
    -- What was typed in a strip being asked in, kept across the fields
    -- made again.
    local a = HP.ask
    if a and a.fields then
      a.typed1, a.typed2 = a.fields.first.text, a.fields.second and a.fields.second.text
    end
    view.children = {}

    local list = lib.read(dir()) or {}
    HP.rects = {}
    for _, e in ipairs(list) do
      local r = { entry = e }
      if e.folder then
        r.inner = {}
        for _, inside in ipairs(lib.read(e.path) or {}) do
          if inside.address and #r.inner < 4 then r.inner[#r.inner + 1] = inside.address end
        end
      end
      HP.rects[#HP.rects + 1] = r
    end
    if HP.edit then HP.rects[#HP.rects + 1] = { entry = nil } end
    if HP.chosen and HP.chosen > #HP.rects then HP.chosen = nil end

    local cols, left = grid()
    local right = left + cols * (TILE_W + GAP_X) - GAP_X
    local head_y = HEAD_Y - view.scroll

    local edit = ui.button{ text = HP.edit and "Done" or "Edit" }
    edit.x, edit.y = right - edit.w, head_y
    edit.on_click = function()
      HP.edit, HP.ask, HP.drag = not HP.edit, nil, nil
      print("jetski: start page " .. (HP.edit and "in Edit" or "out of Edit"))
      HP.fill()
      J.frame()
    end
    view:add(edit)

    local back
    if HP.folder then
      back = ui.button{ text = "Favorites", icon = "back" }
      back.x, back.y = edit.x - back.w - 8, head_y
      back.on_click = function()
        HP.folder, HP.chosen, view.scroll = nil, nil, 0
        HP.fill()
        J.frame()
      end
      view:add(back)
    end

    local add_top
    if #list == 0 and not HP.folder then
      add_top = ui.button{ text = "Add Top Sites", go = true }
      add_top.x, add_top.y = left, top() + 30 - view.scroll
      add_top.on_click = function()
        HP.add_top()
        HP.fill()
        J.frame()
      end
      view:add(add_top)
    end

    -- The strip being asked in, over the first row of tiles.
    local asking = {}
    if HP.ask then
      local kind, e = HP.ask.kind, HP.ask.entry
      local strip = ui.view{ x = left, y = 74 - view.scroll, w = right - left, h = 40 }
      function strip:draw(g)
        g:fill_round(0, 0, self.w, self.h, theme.sunken, theme.radius.control)
        g:frame_round(0, 0, self.w, self.h, theme.line_soft, theme.radius.control)
      end
      local words = kind == "add" and "Address" or kind == "rename" and "Name" or "Address"
      local label = ui.label{ x = 12, y = (40 - gfx.height()) // 2, w = 64, text = words }
      strip:add(label)
      local first = ui.field{ x = 80, y = 6, w = kind == "add" and 300 or 420,
                              text = HP.ask.typed1 or (kind == "rename" and e.name)
                                     or (kind == "address" and e.address) or "" }
      strip:add(first)
      local second
      if kind == "add" then
        strip:add(ui.label{ x = 392, y = (40 - gfx.height()) // 2, w = 48, text = "Name" })
        second = ui.field{ x = 444, y = 6, w = 200, text = HP.ask.typed2 or "" }
        strip:add(second)
      end
      local function go() answered(kind, e, first.text, second and second.text or "") end
      first.on_enter = go
      if second then second.on_enter = go end
      local cancel = ui.button{ text = "Cancel" }
      cancel.x, cancel.y = strip.w - cancel.w - 6, (40 - cancel.h) // 2
      cancel.on_click = done_asking
      strip:add(cancel)
      local keep = ui.button{ text = kind == "add" and "Add" or "Keep", go = true }
      keep.x, keep.y = cancel.x - keep.w - 6, (40 - keep.h) // 2
      keep.on_click = go
      strip:add(keep)
      view:add(strip)
      asking = { first = first, second = second, keep = keep }
      HP.ask.fields = asking
      J.win:focus_on(first)
    end

    -- Said, for whoever drives the window from outside
    -- (`x86-jetski-settings`): the page's buttons and its tiles, by where
    -- they are in the window.
    local function at(v)
      local x, y = v:in_window()
      return ("%d,%d"):format(x + v.w // 2, y + v.h // 2)
    end
    local vx, vy = view:in_window()
    local tiles = {}
    for i, r in ipairs(HP.rects) do
      local tx, ty = tile_at(i)
      tiles[#tiles + 1] = ("%s at %d,%d"):format(r.entry and r.entry.name or "Add a favorite",
                                                 vx + tx + TILE_W // 2, vy + ty + SQ // 2)
    end
    local ms = (sys.ticks() - t0) * 1000 // COUNTER_HZ
    print(("jetski: start page, %s, %d tiles, %d columns, edit %s at %s%s%s%s, laid in %d ms; %s")
          :format(folder_name(), #HP.rects, cols, tostring(HP.edit), at(edit),
                  add_top and (", add the top sites at " .. at(add_top)) or "",
                  back and (", back at " .. at(back)) or "",
                  asking.first and (", asks at " .. at(asking.first)
                                    .. (asking.second and (", name at " .. at(asking.second)) or "")
                                    .. ", keep at " .. at(asking.keep)) or "",
                  ms, table.concat(tiles, "; ")))
  end

  --
  -- **Shown in tab `id`**: marked as the start page, read, and laid out.
  -- The address field is left empty, as Safari's is, for the next address.
  --
  function HP.show(id)
    if id == nil then return end
    HP.tabs[id] = true
    HP.folder, HP.edit, HP.ask, HP.drag, HP.hot = nil, false, nil, nil, nil
    view.scroll = 0
  end

  -- A tab that is no longer the start page: a page asked for in it.
  function HP.leave(id)
    if id ~= nil and HP.tabs[id] then
      HP.tabs[id] = nil
      return true
    end
    return false
  end

  J.win:add(view)
  return HP
end
