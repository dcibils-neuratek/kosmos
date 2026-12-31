-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki's Print sheet, one of its files (`jetski.lua`, *JetSki's files*):
-- the page laid out for paper, its first sheet shown, and Save, which
-- writes it as a PDF (`docs/webkit.html`, *Print, as a PDF*).
--
-- WebKit draws the PDF (`v:print`). The preview is that file, drawn by the
-- PDF Kit from /Temporary, where it stays only while the sheet is open.

return function(J)
  local ui, theme, keys, files = J.ui, J.theme, J.keys, J.files
  local clock = use("/Kosmos/Libraries/clock.lua")
  local pdf = use("/Kosmos/Libraries/pdf.lua")

  local PRINT = { sheet = nil }

  -- Sizes in points.
  local PAPERS = { { "A4", 595, 842 }, { "A3", 842, 1191 }, { "A5", 420, 595 },
                   { "US Letter", 612, 792 }, { "US Legal", 612, 1008 } }
  local INK, PAPER = 0xff000000, 0xffffffff
  local W, SIDE, PV_W, PV_H = 640, 18, 236, 306
  local LENT = "jetski print"

  -- Kept while JetSki runs, so the next page is printed the same way.
  local how = { paper = "A4", backgrounds = false, words = true }

  local open = nil       -- what is being printed, while the sheet is open
  local saving = nil     -- where a PDF is being saved, until WebKit says

  local function paper()
    for _, p in ipairs(PAPERS) do
      if p[1] == how.paper then return p end
    end
    return PAPERS[1]
  end

  local function asked(first, count)
    local p = paper()

    return { width = p[2], height = p[3], backgrounds = how.backgrounds, words = how.words,
             date = open.date, first = first, count = count }
  end

  -- The page asked for again as the sheet says now. One at a time: a change
  -- while WebKit draws is asked for when it has finished.
  local function draw_again()
    if open.busy then
      open.again = true
      return
    end
    open.busy, open.again = true, false
    J.web.print(open.file, asked(0, 0))
    J.frame()
  end

  local function picture_off()
    if open.surface then
      ui.lend_picture(LENT, nil)
      open.surface = nil
    end
  end

  -- Sheet `n` drawn for the preview, as large as fits.
  local function show(n)
    picture_off()
    if not open.doc then return end

    open.at = math.max(1, math.min(open.pages, n))

    local p = paper()
    local scale = math.min(PV_W / p[2], PV_H / p[3])
    local w, h = math.floor(p[2] * scale), math.floor(p[3] * scale)
    local ok, surface = pcall(gfx.surface, { w = w, h = h })

    if not ok or not surface then return end
    surface:fill(0, 0, w, h, PAPER)

    local drawn, glyphs, _, missing = pcall(pdf.render, open.doc, open.doc:page(open.at), surface, scale, INK)

    open.surface, open.w, open.h = surface, w, h
    ui.lend_picture(LENT, surface)
    print(("jetski: print preview, sheet %d of %d, %s, %s"):format(open.at, open.pages, how.paper,
          drawn and ("%d glyphs, %d faces missing"):format(glyphs or 0, missing or 0)
                or "not drawn: " .. tostring(glyphs)))
  end

  local function close()
    if not open then return end

    local file = open.file

    picture_off()
    if PRINT.sheet then PRINT.sheet:close() end
    PRINT.sheet, open = nil, nil
    if fs.getattr(file) then files.remove(file) end
    print("jetski: print sheet closed, its file " .. (fs.getattr(file) and "still there" or "gone"))
    J.win:focus_on(J.view)
    J.web.focus(true)
    J.frame()
  end

  -- Which sheets are saved: the first counted from 0, and how many, 0 for
  -- all; or nil and what is wrong.
  local function chosen()
    if open.range == "All" then return 0, 0 end
    if open.range == "The page shown" then return open.at - 1, 1 end

    local from, to = math.tointeger(tonumber(open.from.text)), math.tointeger(tonumber(open.to.text))

    if not from or not to or from < 1 or to < from or to > open.pages then
      return nil, ("Pages are 1 to %d"):format(open.pages)
    end
    return from - 1, to - from + 1
  end

  local function save()
    if not open.doc or open.busy then return end

    local first, count = chosen()

    if not first then
      open.says.text = count
      J.frame()
      return
    end

    local folder = files.make_folder("/Home/Downloads") and "/Home/Downloads" or "/Home"
    local stem = open.title:gsub("[/%c]", " "):gsub("%s+", " "):match("^%s*(.-)%s*$"):sub(1, 80)
    local chooser = use("/Kosmos/Libraries/panel.lua").save{
      start = folder, title = "Save as PDF",
      name = files.free_name(folder, (stem ~= "" and stem or "page") .. ".pdf"),
      endings = { "pdf" },
      on_choose = function(path)
        if not open then return end
        saving = path
        J.web.print(path, asked(first, count))
        close()
      end,
    }

    if chooser then chooser:run() end
  end

  -- The preview: the sheet of paper, which one it is, and an arrow each way.
  local function preview()
    local v = ui.view{ x = SIDE, y = SIDE, w = PV_W + 24, h = PV_H + 60, name = "Preview" }

    function v:draw(g)
      g:fill_round(0, 0, self.w, self.h, theme.window, theme.radius.control)

      local p = paper()
      local scale = math.min(PV_W / p[2], PV_H / p[3])
      local w, h = math.floor(p[2] * scale), math.floor(p[3] * scale)
      local x, y = (self.w - w) // 2, 12 + (PV_H - h) // 2

      g:fill(x - 1, y - 1, w + 2, h + 2, theme.line)
      g:fill(x, y, w, h, PAPER)
      if open and open.surface then g:lent(x, y, open.w, open.h, LENT, open.w, open.h) end

      local words = not open and "" or open.failed
                    or open.pages and ("Page %d of %d"):format(open.at, open.pages) or "Preparing\u{2026}"
      local font = ui.type("ui")

      g:text((self.w - gfx.measure(words, font)) // 2, self.h - 36 + (24 - gfx.height(font)) // 2,
             words, theme.text_dim, font)
    end
    return v
  end

  local function turn(by)
    if open and open.doc and open.at + by >= 1 and open.at + by <= open.pages then
      show(open.at + by)
      J.frame()
    end
  end

  function PRINT.open()
    local address = J.page.address or ""

    if PRINT.sheet then return end
    if address == "" or address:match("^about:") or (J.PRIVATE.start and J.PRIVATE.start.is(address))
       or J.web.sources[J.web.shown_id()] then
      J.say("there is no page here to print", "No page to print")
      return
    end

    local now = clock.now()

    open = { id = J.web.shown_id(), title = J.page.title or "", address = address, at = 1, range = "All",
             date = now and clock.date_string(now) .. " " .. now.year or "",
             file = ("/Temporary/jetski-print-%d.pdf"):format(sys.ticks()) }

    local s = ui.sheet{ title = "", w = W, h = PV_H + 60 + 2 * SIDE }
    local x, right = SIDE + PV_W + 24 + 22, W - SIDE
    local y = SIDE
    local label_h = gfx.height("label")

    s:put(ui.label{ x = x, y = y, w = right - x, h = label_h, text = "Print", role = "label" })
    y = y + label_h + 14

    -- The rows under Pages, which make room for From and To.
    local under = {}

    local function row(words, control, moves)
      local lines = ui.wrapped(words, right - x - control.w - 12, "ui")
      local lh = gfx.height("ui") + 2
      local h = math.max(control.h, #lines * lh)

      for i, line in ipairs(lines) do
        local label = ui.label{ x = x, y = y + (h - #lines * lh) // 2 + (i - 1) * lh,
                                w = right - x - control.w - 12, h = lh, text = line, role = "ui" }

        if moves then under[#under + 1] = label end
        s:put(label)
      end
      if moves then under[#under + 1] = control end
      control.x, control.y = right - control.w, y + (h - control.h) // 2
      s:put(control)
      y = y + h + 11
    end

    row("To", ui.dropdown{ w = 156, name = "To", choices = { { "pdf", "Save as PDF" } }, value = "pdf" })

    local papers = {}
    for _, p in ipairs(PAPERS) do papers[#papers + 1] = { p[1], p[1] } end
    row("Paper", ui.dropdown{ w = 156, name = "Paper", choices = papers, value = how.paper,
                              on_change = function(_, value) how.paper = value draw_again() end })

    local which = { "All", "The page shown", "From a page to another" }
    local choices = {}
    for _, w in ipairs(which) do choices[#choices + 1] = { w, w } end
    row("Pages", ui.dropdown{ w = 156, name = "Pages", choices = choices, value = open.range,
                              on_change = function(_, value)
                                open.range, open.says.text = value, ""
                                local ranged = value == which[3]
                                if ranged == open.range_views[1].hidden then
                                  local by = (open.to.h + 11) * (ranged and 1 or -1)
                                  for _, v in ipairs(under) do v.y = v.y + by end
                                end
                                for _, f in ipairs(open.range_views) do f.hidden = not ranged end
                                J.frame()
                              end })

    open.from = ui.field{ x = right - 156, y = y, w = 62, name = "From", text = "1" }
    open.to = ui.field{ x = right - 62, y = y, w = 62, name = "To page", text = "1" }

    local dash = ui.label{ x = right - 94, y = y, w = 32, h = open.to.h, text = "to", role = "ui",
                           align = "center" }

    open.range_views = { open.from, open.to, dash }
    for _, f in ipairs(open.range_views) do
      f.hidden = true
      s:put(f)
    end

    row("Backgrounds", ui.switch{ name = "Backgrounds", on = how.backgrounds,
                                  on_change = function(_, on) how.backgrounds = on draw_again() end }, true)
    row("The title, address, date and page number",
        ui.switch{ name = "Title and page number", on = how.words,
                   on_change = function(_, on) how.words = on draw_again() end }, true)

    y = y + open.to.h + 11
    open.says = ui.label{ x = x, y = y, w = right - x, h = gfx.height("ui"), text = "", role = "ui", color = "bad" }
    s:put(open.says)

    local at = s.panel.h - SIDE
    local go = ui.button{ text = "Save\u{2026}", go = true, on_click = save }
    local cancel = ui.button{ text = "Cancel", on_click = close }

    go:fit()
    cancel:fit()
    go.x, go.y = right - go.w, at - go.h
    cancel.x, cancel.y = go.x - 8 - cancel.w, at - cancel.h
    s:put(go)
    s:put(cancel)

    local pv = preview()

    s:put(pv)
    for _, a in ipairs{ { "back", -1, 8, "Previous page" }, { "forward", 1, pv.w - 36, "Next page" } } do
      local b = ui.iconbutton{ x = pv.x + a[3], y = pv.y + pv.h - 40, icon = a[1], name = a[4],
                                on_click = function() turn(a[2]) end }
      s:put(b)
    end

    PRINT.sheet = s
    J.win:add(s)
    J.web.focus(false)
    J.win:focus_on(go)
    draw_again()

    local places = {}
    for _, v in ipairs(s.panel.children) do
      local name = v.name or (v.on_click and v.text)
      if name then
        local vx, vy = v:in_window()
        places[#places + 1] = ("%s at %d,%d"):format((name:gsub("\u{2026}", "")), vx + v.w // 2, vy + v.h // 2)
      end
    end
    print("jetski: print sheet asks: " .. table.concat(places, "; "))
  end

  -- What a print came to. True when the window has something new to show.
  function PRINT.frame()
    if J.st.print_asked and J.st.tab == J.web.shown_id() then PRINT.open() end

    if open and (J.web.shown_id() ~= open.id or (J.page.address or "") ~= open.address) then
      close()
      return true
    end
    if not J.st.printed then return false end

    local pages, why = J.web.printed()

    if saving then
      local path = saving

      saving = nil
      if pages then
        J.say("printed to " .. path)
        use("/Kosmos/Libraries/notify.lua").post{ title = "Saved", body = path:match("[^/]+$") or path, open = path }
      else
        J.say(("could not print to %s: %s"):format(path, tostring(why)), "Couldn't save the PDF")
      end
      return true
    end
    if not open then return false end

    open.busy, open.doc, open.failed = false, nil, nil
    if open.again then
      draw_again()
      return true
    end
    if pages then
      local ok, doc = pcall(pdf.open, open.file)

      if ok then
        open.doc, open.pages = doc, pages
        if open.to.text == "1" then open.to:set_text(tostring(pages)) end
        show(open.at)
      else
        open.failed = "No preview"
        print("jetski: print preview not read: " .. tostring(doc))
      end
    else
      open.failed = "Nothing to print"
      print("jetski: nothing printed: " .. tostring(why))
    end
    return true
  end

  -- True when the key was the sheet's: Escape, and the page keys.
  function PRINT.key(c)
    if not PRINT.sheet then return false end

    local key = keys.parts(c)

    if c == 27 then close()
    elseif key == keys.PAGEDOWN then turn(1)
    elseif key == keys.PAGEUP then turn(-1) end
    return true
  end

  return PRINT
end
