-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's reading pane (`docs/mailrework.md` R1): a message read by the
-- Mail Kit, its text set by Write's engine, its HTML drawn by WebKit with
-- pictures on the network held until Load Pictures, its files opened or
-- saved, and the link under a point.
--
-- **The page is WebKit's** (`docs/mailweb.md` W5): a view of the WebKit
-- Kit the paper's size, given the message's HTML as a string with its own
-- pictures (`cid:`) answered from the Mail Kit's parts, scripts off, every
-- link reported and handed to JetSki, and the network held by WebKit's own
-- content rule until Load Pictures. Its picture is painted into the paper;
-- the pointer, the wheel and Copy go to it. Where Mail is not running in
-- the WebKit image - a machine without it - the message is its text, and
-- the bar offers WebKit from the package server. NetSurf, which drew it
-- until 6 December 2026, is gone from the tree (W6).
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  --------------------------------------------------------------------------
  -- A message: read by the Mail Kit, its text set by Write's engine.
  --------------------------------------------------------------------------

  catalogue = faces.catalogue(gfx.typefaces())
  measure = faces.measure(catalogue, gfx.typeface)
  drawer = pagedraw.new(measure)

  styles, by_name = mailtext.styles(INK, QUOTE_INK)

  message = nil             -- the one on the right, read
  scroll = 0                -- how far down its page
  band = nil                -- the page's visible part, drawn
  band_for = nil            -- what `band` was drawn for

  -- HTML as text, until HTML is drawn (M5): `markup.text`.
  html_text = markup.text

  -- A part's content as a string: into a region by the kit, read out once.
  function part_text(m, p)
    local r = regions.make(math.max(p.bound, 1))

    if not r then return "" end

    local n = m:part_into(p.id, r.at, r.size) or 0
    local text = n > 0 and sys.region_read(r.cap, 0, n) or ""

    regions.free(r)

    return text or ""
  end

  function read_message(row)
    local r, size = regions.read_whole(row.path)

    if not r then return nil end

    local m = mailkit.parse(r.at, size)

    if not m then
      regions.free(r)
      return nil
    end

    local from = m:addresses("from")[1] or { name = "", address = "" }
    local to, to_list = {}, {}

    for _, who in ipairs(m:addresses("to")) do
      to[#to + 1] = who.name ~= "" and who.name or who.address
      to_list[#to_list + 1] = { name = who.name, address = who.address }
    end

    -- **Unsubscribe** (N5): what a list's sender offers in
    -- `List-Unsubscribe`, an address on the web and one to write to, and
    -- whether RFC 8058's one press is promised for the first.
    local unsub = nil
    local said_unsub = m:header("list-unsubscribe")

    if said_unsub and said_unsub ~= "" then
      local web_at = said_unsub:match("<(https://[^>]+)>")
      local write_to = said_unsub:match("<mailto:([^>]+)>")
      local post = tostring(m:header("list-unsubscribe-post") or "")

      if web_at or write_to then
        unsub = { web = web_at, mailto = write_to,
                  one_press = web_at ~= nil and post:lower():find("one%-click") ~= nil }
      end
    end

    local plain, html, attachments = nil, nil, {}

    for _, p in ipairs(m:parts()) do
      if not p.multipart then
        local attached = p.disposition == "attachment" or p.name ~= ""

        if attached then
          attachments[#attachments + 1] = { name = p.name ~= "" and p.name or p.type,
                                            bytes = p.bytes, id = p.id, type = p.type,
                                            cid = p.disposition ~= "attachment" and p.cid or nil }
        elseif p.type == "text/plain" and not plain then
          plain = p
        elseif p.type == "text/html" and not html then
          html = p
        end
      end
    end

    local text, as_html = "", false
    local html_source = html and part_text(m, html) or nil

    if plain then
      text = part_text(m, plain)
    elseif html_source then
      text, as_html = html_text(html_source), true
    end

    -- The pictures sent inside it, by their Content-ID, for its HTML to
    -- name - sixteen megabytes of them at most.
    local cids, cid_bytes = {}, 0

    if html_source and webkit then
      for _, p in ipairs(m:parts()) do
        if not p.multipart and p.cid ~= "" and cid_bytes + p.bytes < 16 * 1024 * 1024 then
          local bytes = part_text(m, p)

          cids[p.cid] = { type = p.type, bytes = bytes }
          cid_bytes = cid_bytes + #bytes
        end
      end

      -- One the HTML shows is not a file beside it as well.
      for i = #attachments, 1, -1 do
        local cid = attachments[i].cid

        if cid and cids[cid] and html_source:find("cid:" .. cid, 1, true) then table.remove(attachments, i) end
      end
    end

    local out = {
      uid = row.uid, path = row.path,
      from = from.name ~= "" and from.name or from.address, address = from.address,
      to = table.concat(to, ", "), to_list = to_list, unsub = unsub,
      subject = m:header("subject") or "",
      date = m:date(), attachments = attachments,
      -- Drawn by WebKit when Mail runs in its image; its text otherwise,
      -- and the bar says why.
      html = webkit and html_source or nil, cids = cids,
      as_html = html_source ~= nil and not webkit,
    }

    out.body = mailtext.paragraphs(text, by_name)

    regions.free(r)

    return out
  end

  -- The head over the message, as the drawing has it: a conversation's
  -- subject and who is in it, or one message's sender, subject and when.
  HEAD_H = 64

  function pane()
    local x = (sidebar and SIDE_W or 0) + LIST_W

    return x, L.head, W - x, H - STAT - L.head
  end

  --
  -- **The rest of its conversation** (`docs/mailrework.md` R4): with
  -- conversations on, the pane lists the conversation's other messages
  -- above the text - from every mailbox of the account, Sent among them -
  -- a line each, newest first, and a press opens one. At most `CONV_LINES`
  -- lines, the last saying how many more.
  --
  CONV_LINES = 4
  CONV_ROW = 44
  conv_lines = {}

  function others_of_message()
    if not (conversations and message) then return {} end

    if message.others == nil then
      local row = chosen_row()

      message.others = row and conversation_rows(row) or {}
    end

    return message.others
  end

  function conv_height()
    local n = #others_of_message()

    return n == 0 and 0 or math.min(n, CONV_LINES) * CONV_ROW
  end

  -- The open message's sender inside its card, when it is one of several.
  FROM_H = 52

  -- Whether `address` is one of this window's accounts'.
  function is_mine(address)
    local a = tostring(address or ""):lower()

    for _, own in ipairs(own_addresses()) do
      if tostring(own):lower() == a then return true end
    end

    return false
  end

  -- The words given, with a dot between them. One that is nil, false or empty
  -- is left out: a message to nobody has no "to".
  function dotted(...)
    local out = {}

    for i = 1, select("#", ...) do
      local words = select(i, ...)
      if words and words ~= "" then out[#out + 1] = words end
    end

    return table.concat(out, " \u{00b7} ")
  end

  -- "you and Ana Kowalski", "Field Notes Weekly", from a list of addresses.
  function said_list(list)
    local names, you = {}, false

    for _, who in ipairs(list) do
      if is_mine(who.address) then
        you = true
      else
        names[#names + 1] = who_is((who.name or "") ~= "" and who.name or who.address, who.address)
      end
    end

    if you then table.insert(names, 1, "you") end
    if #names <= 1 then return names[1] or "" end

    return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
  end

  function draw_conversation(s, x, ay, w)
    conv_lines = {}

    local others = others_of_message()

    if #others == 0 then return ay end

    -- Oldest first, as a conversation is read; with more than fit, the
    -- oldest folded into a line saying how many.
    local order = {}

    for i = #others, 1, -1 do order[#order + 1] = others[i] end

    local extra = #order > CONV_LINES and #order - CONV_LINES + 1 or 0

    for i = 1, math.min(#order, CONV_LINES) do
      local ly = ay + (i - 1) * CONV_ROW
      local cy = ly + CONV_ROW // 2

      s:fill(x, ly, w, CONV_ROW, theme.raised)
      s:fill(x, ly + CONV_ROW - 1, w, 1, theme.line_soft)

      if i == 1 and extra > 0 then
        s:text(x + 20, cy - gfx.height() // 2, ("%d earlier messages"):format(extra),
               theme.text_dim, nil, "ui")
      else
        local o = order[extra > 0 and i + extra - 1 or i]
        local f = o.facts
        local name = is_mine(f.from_address) and "You" or who_is(tostring(f.from or "?"), f.from_address)
        local when = when_of(f.date)
        local ww = gfx.measure(when)
        local initial = utf8.char(utf8.codepoint(name ~= "" and name or "?", 1)):upper()

        s:disc(x + 20 + 14, cy, 14, disc_of(name))
        s:text(x + 34 - gfx.measure(initial, "label") // 2, cy - gfx.height("label") // 2, initial,
               0xffffffff, nil, "label")

        local nx = x + 20 + 28 + 10
        local room = w - (nx - x) - ww - 40
        local shown_name = ui.fitted(name, room, "ui")
        local nw = gfx.measure(shown_name, f.seen and "ui" or "title")

        s:text(nx, cy - gfx.height() // 2, shown_name, theme.text, nil, f.seen and "ui" or "title")
        s:text(nx + nw, cy - gfx.height() // 2,
               ui.fitted(" - " .. tostring(f.preview or f.subject or ""), math.max(0, room - nw), "ui"),
               theme.text_dim, nil, "ui")
        s:text(x + w - 20 - ww, cy - gfx.height() // 2, when, theme.text_dim, nil, "ui")

        conv_lines[#conv_lines + 1] = { x = x, y = ly, w = w, h = CONV_ROW, row = o }
      end
    end

    local first = conv_lines[1]
    local where = first and ("%d earlier, the first at %d,%d"):format(#others, first.x + 60,
                                                                      first.y + first.h // 2)

    if where and where ~= said_at.conversation then
      said_at.conversation = where
      print("mail: conversation " .. where)
    end

    return ay + conv_height()
  end

  -- A line of the conversation pressed: that message opened, in its own
  -- mailbox when it is kept in another.
  function press_conversation(x, y)
    for _, l in ipairs(conv_lines) do
      if pk.inside(l, x, y) then
        local o = l.row

        local here = false

        for _, r in ipairs(rows) do
          if r.path == o.path then here = true break end
        end

        if not here then open_box(o.account, o.box) end

        choose(o.path)
        return true
      end
    end

    return false
  end

  --
  -- **Where the message is drawn**: under the head, the folded messages and
  -- the pictures bar, a card 14 below them and 20 in from the sides, with
  -- the sender's line at its top when the message is one of several, and
  -- the files as chips under it. The paper is the card's inside.
  --
  function card_box()
    local x, y, w, h = pane()
    local top = y + HEAD_H + conv_height()
                + (message and (message.as_html or message.bar) and BAR_H or 0) + 14
    local bottom = y + h - 14 - (message and #message.attachments > 0 and 44 or 0)

    return x + 20, top, math.max(80, w - 40), math.max(60, bottom - top)
  end

  BAR_H = 40

  function paper_box()
    local cx, cy, cw, ch = card_box()
    local from = #others_of_message() > 0 and FROM_H or 0

    return cx + 1, cy + 1 + from, cw - 2, math.max(40, ch - 2 - from)
  end

  -- The message's text set on one page as wide as the paper.
  function set_message()
    if not message then return end

    local _, _, pw = paper_box()
    local width_mm = pw / SCALE * 25.4 / 72

    if message.width_mm == width_mm and message.set then return end

    local doc = {
      format = writedoc.FORMAT, version = writedoc.VERSION,
      paper = { name = "Custom", width_mm = width_mm, height_mm = 297, landscape = false },
      margins_mm = { top = 6, bottom = 8, left = 7, right = 7 },
      header = { on = false, from_top_mm = 9, text = "" },
      footer = { on = false, from_bottom_mm = 6, middle = "" },
      facing = false, hyphenation = false, ligatures = true, language = "en-us",
      styles = styles, body = message.body, comments = {},
    }

    local t0 = sys.ticks()

    message.text_doc = doc
    message.set = pageset.set(doc, measure, nil, { endless = true })
    message.width_mm = width_mm
    band_for = nil

    print(("mail: set %d paragraphs in %.1f ms, the page %d px tall"):format(
          #message.body, (sys.ticks() - t0) * 1000 / counter_hz,
          math.floor(message.set.pages[1].height_pt * SCALE)))
  end

  function shows_html()
    return message and message.html and not message.as_text
  end

  -- How tall the text's page is; a page of HTML scrolls inside WebKit.
  function page_px()
    if shows_html() then return 0 end

    if not (message and message.set) then return 0 end

    return math.floor(message.set.pages[1].height_pt * SCALE + 0.5)
  end

  function clamp_scroll()
    local _, _, _, ph = paper_box()

    scroll = math.max(0, math.min(scroll, page_px() - ph))
  end

  --------------------------------------------------------------------------
  -- An HTML message: drawn by WebKit in a view of the paper's size
  -- (`docs/mailweb.md` W5).
  --------------------------------------------------------------------------

  --
  -- **Mail's own rule ahead of every message's**: a picture no wider than
  -- what holds it, its height kept in proportion - as Gmail and Apple Mail
  -- have it, so one picture wider than its column does not make the whole
  -- message too wide and fitted smaller. Put after the message's doctype,
  -- never before it: anything ahead of a doctype puts a page in quirks mode.
  --
  MAIL_SHEET = "<style>img { max-width: 100% !important; height: auto !important }</style>"

  function with_sheet(html)
    local s, e = html:find("^[\239\187\191%s]*<![Dd][Oo][Cc][Tt][Yy][Pp][Ee][^>]*>")

    if e then return html:sub(1, e) .. MAIL_SHEET .. html:sub(e + 1) end

    return MAIL_SHEET .. html
  end

  --
  -- **The senders whose pictures always load** (Diego, 10 October 2026:
  -- "mail app needs a way to set 'always show images from this sender'
  -- somehere because i cant click load images for every email"). Their
  -- addresses, as they are written in mail and compared without case, kept
  -- in Mail's settings as `pictures_from`; a message from one of them is
  -- given to WebKit with the network let through, and the bar never asks.
  --
  senders = {}

  function senders.trusted(address)
    local list = (prefs.read("mail") or {}).pictures_from or {}
    local want = tostring(address or ""):lower()

    for _, a in ipairs(list) do
      if tostring(a):lower() == want and want ~= "" then return true end
    end

    return false
  end

  function senders.trust(address)
    address = tostring(address or "")

    if address == "" or senders.trusted(address) then return end

    local settings = prefs.read("mail") or {}

    settings.pictures_from = settings.pictures_from or {}
    settings.pictures_from[#settings.pictures_from + 1] = address
    prefs.write("mail", settings)
    print("mail: pictures always from " .. address)
  end

  --
  -- **The page, a WebKit view** (`docs/mailweb.md`, *The WebKit Kit*): one
  -- for the pane, made the first time an HTML message is shown - a plain
  -- message never starts a web process - with scripts off, links reported
  -- rather than followed, and the network held. Every message after is
  -- given to the same view.
  --
  page_view = nil
  page_state = {}            -- `v:state` fills it, every pass
  page_events = {}           -- `webkit.pump` fills it
  page_held = false          -- the pointer went down on the page, and is still down
  text_held = false          -- the same, on a message's text
  reading = false            -- the last press was on the message, for Select All
  page_size = nil            -- "w x h" the view was last made or sized to

  -- Made and sized in the window's pixels, and zoomed to them.
  function page_ready(pw, ph)
    pw, ph = win:px(pw), win:px(ph)

    if page_view then
      local size = pw .. "x" .. ph

      if size ~= page_size then
        page_view:resize(pw, ph)
        page_size = size
      end

      return page_view
    end

    local v, why = webkit.view(pw, ph, { scripts = false, follow = false, remote = false })

    if not v then
      print("mail: no WebKit view: " .. tostring(why) .. "; HTML shown as text")
      webkit = false
      return nil
    end

    webkit.zoom(win.pct)
    page_view, page_size = v, pw .. "x" .. ph
    v:show(true)
    print(("mail: a WebKit view for the page, %dx%d"):format(pw, ph))

    return v
  end

  -- The message's own pictures, by Content-ID, that its HTML names.
  function sent_inside(m)
    local n = 0

    for cid in pairs(m.cids or {}) do
      if m.html:find("cid:" .. cid, 1, true) then n = n + 1 end
    end

    return n
  end

  --
  -- **The message given to the view**, once: its HTML as a string, its own
  -- pictures answered from the Mail Kit's parts, and the network held or,
  -- for a sender whose pictures always load and after Load Pictures, let
  -- through. WebKit lays it out in its web process; what it says comes back
  -- through `tend_page`.
  --
  function give_page(m, pw, ph)
    local v = page_ready(pw, ph)

    if not v then
      m.html, m.as_html = nil, true
      return
    end

    if m.given then return end

    if not m.pictures_on and senders.trusted(m.address) then
      m.pictures_on, m.auto_loaded = true, true
    end

    v:remote(m.pictures_on == true)
    v:html(with_sheet(m.html), nil, m.cids)
    m.given, m.finished = true, false
    m.inside = sent_inside(m)
    m.bar = m.pictures_on and "Loading pictures\u{2026}" or nil
    m.loading = m.pictures_on == true
    page_view:show(true)
    print(("mail: html given to WebKit, %d bytes, %d sent inside, the network %s")
          :format(#m.html, m.inside, m.pictures_on and "let through" or "held"))
  end

  -- **Load Pictures**: the network let through for this message, and the
  -- page given again, so WebKit's network process fetches what it names.
  function load_pictures()
    local m = message

    if not (m and m.html and m.given) or m.pictures_on then return end

    m.pictures_on, m.given = true, false
    print("mail: loading pictures")
    page_view:remote(true)
    page_view:html(with_sheet(m.html), nil, m.cids)
    m.given, m.finished = true, false
    m.bar, m.loading = "Loading pictures\u{2026}", true
  end

  --
  -- **What WebKit said since the last pass**: the page finished - and how
  -- much the hold kept back, which is what the bar says - a link pressed,
  -- handed to JetSki; the link under the pointer, for the status line; a
  -- new picture. True when the window should be drawn again; "picture"
  -- when only the page's picture changed, which paints the paper alone.
  --
  function tend_page()
    if not page_view then return false end

    webkit.pump(message and message.html and not message.finished and 8 or 2, page_events)

    local st = page_view:state(page_state)
    local copied = webkit.copied()

    if copied and copied ~= "" and wmproto.copy(copied) then
      print(("mail: copied %d characters from the page"):format(#copied))
    end

    if not st then return false end

    local m, changed = message, false

    -- What the hold kept back is said by the page's own messages, which can
    -- come after the page has finished, so the count is read until then and on.
    local held = m and not m.pictures_on and st.blocked or 0
    local first = st.finished and m and m.html and m.given and not m.finished

    if first or (m and m.finished and held > (m.held or 0)) then
      m.finished, m.held = true, held
      m.bar = held > 0 and "Pictures not loaded" or nil
      m.loading = false
      m.zoom = st.zoom
      changed = true
      print(("mail: html shown at %s in %d,%d, fitted at %d%%, %d sent inside, %d held, %d kept out")
            :format(page_size, paper_at and paper_at.x or 0, paper_at and paper_at.y or 0,
                    st.zoom, m.inside or 0, held, m.pictures_on and st.blocked or 0))
    elseif st.zoom and m and m.finished and st.zoom ~= m.zoom then
      m.zoom = st.zoom
      print(("mail: html fitted at %d%%"):format(st.zoom))
    end

    if st.failed and m and m.html then
      print(("mail: WebKit could not show the message: error %d"):format(st.error or 0))
    end

    if st.crashed and m and m.html then
      print("mail: WebKit's page process stopped; the message given again")
      m.given = false
      changed = true
    end

    if st.asked and st.going ~= "" then
      local ok, why = use("/Kosmos/Libraries/weblink.lua").open(st.going)

      print("mail: link " .. st.going .. " handed to JetSki: " .. tostring(ok or why))
    end

    if st.hover then
      local u = page_view:under()
      local over = u.link ~= "" and u.link or nil

      if over ~= hovered_link then
        hovered_link = over
        if over then print("mail: over the link " .. over) end
        changed = true
      end
    end

    if changed then return true end
    if st.picture or page_view:damage() then return "picture" end

    return false
  end

  -- The page's picture into the paper, and only that put on the screen: `s`
  -- the window's canvas, or its buffer.
  function paint_page(s)
    if not (page_view and paper_at and shows_html()) then return false end

    local x, y = win:px(paper_at.x), win:px(paper_at.y)
    local w, h = win:px(paper_at.x + paper_at.w) - x, win:px(paper_at.y + paper_at.h) - y

    if type(s) == "table" then
      s:own(function(buffer) page_view:paint(buffer, x, y, w, h) end)
    else
      page_view:paint(s, x, y, w, h)
    end

    return true
  end

  -- The pointer on the page: handed to WebKit in the view's own pixels -
  -- a press, a drag that selects, a release that may be a link pressed.
  function page_mouse(action, x, y, mods)
    if not (page_view and paper_at and shows_html()) then return false end

    local inside = pk.inside(paper_at, x, y)

    if action == "press" then
      if not inside then return false end
      page_held = true
      page_view:focus(true)
    elseif action == "release" then
      if not page_held then return false end
      page_held = false
    elseif not inside and not page_held then
      return false
    end

    page_view:mouse(action, (action ~= "move" or page_held) and "left" or nil,
                    win:px(x - paper_at.x), win:px(y - paper_at.y), mods or 0)

    return true
  end

  -- The wheel over the page, and Page Down, Page Up and Space: WebKit
  -- scrolls the message's frame.
  function page_wheel(x, y, n)
    if not (page_view and paper_at and shows_html()) then return false end

    page_view:wheel(win:px(x - paper_at.x), win:px(y - paper_at.y), n)

    return true
  end

  -- The words selected in the message; nil when none are. A page's are only
  -- the first of them: `copy_page` is what copies them all.
  function page_selected()
    if shows_html() then
      local words = page_view and page_view:under().selected or ""

      return words ~= "" and words or nil
    end

    local sel = message and message.sel

    if not sel or not (richtext.before(sel.a, sel.b) or richtext.before(sel.b, sel.a)) then return nil end

    -- A paragraph is what a blank line ended.
    return richtext.text(message.body, sel.a, sel.b, "\n\n")
  end

  -- Copies them; false when none are selected.
  function copy_page()
    local words = page_selected()

    if not words then return false end

    -- WebKit hands the words over in its own time (`tend_page`).
    if shows_html() then
      page_view:edit("copy")
      return true
    end

    if not wmproto.copy(words) then return false end

    print(("mail: copied %d characters of text"):format(#words))
    return true
  end

  function select_page()
    if shows_html() then
      if not page_view then return false end

      page_view:edit("selectall")
      return true
    end

    if not (message and message.set) then return false end

    local last = #message.body
    local p = message.body[last]
    local b = { para = last, at = #richtext.plain(p) + 1 }

    if p.table then
      b.row = #p.table.rows
      b.col = #p.table.rows[b.row]
      b.at = #richtext.plain(p.table.rows[b.row][b.col]) + 1
    end

    message.sel = { a = { para = 1, at = 1 }, b = b }
    return true
  end

  -- The place in the message's text under a point of the window.
  function text_place(x, y)
    if shows_html() or not (message and message.set and paper_at) then return nil end

    return pageset.hit(message.set, measure, 1, (x - paper_at.x) / SCALE,
                       (y - paper_at.y + scroll) / SCALE)
  end

  -- A press starts a selection; a second one soon after takes the word.
  function text_press(x, y)
    if not (paper_at and pk.inside(paper_at, x, y)) then return false end

    local place = text_place(x, y)

    if not place then return false end

    local now, last = sys.ticks(), message.pressed

    message.sel = { a = place, b = place }
    message.pressed = { at = now, para = place.para, byte = place.at }
    text_held = true

    if last and not place.row and now - last.at < ui.double_click_ticks()
       and last.para == place.para and last.byte == place.at then
      local buf = textbuf.new(richtext.plain(message.body[place.para]))

      buf:word_at(1, place.at)

      local _, from, _, to = buf:selection()

      if from then
        message.sel = { a = { para = place.para, at = from }, b = { para = place.para, at = to } }
        text_held = false
      end
    end

    return true
  end

  -- The selection follows the pointer, and the page scrolls past its edges.
  function text_drag(x, y)
    if not (message and message.sel and paper_at) then return false end

    if y < paper_at.y then scroll = scroll - 24
    elseif y > paper_at.y + paper_at.h then scroll = scroll + 24 end

    clamp_scroll()

    local place = text_place(x, math.max(paper_at.y, math.min(y, paper_at.y + paper_at.h - 1)))

    if place then message.sel.b = place end

    return true
  end

  --
  -- **No WebKit here** (`docs/mailweb.md`, *When there is no WebKit*): the
  -- message's text, the bar saying what is missing, and WebKit offered from
  -- the package server, as the dock offers an application not installed.
  --
  NO_WEBKIT = "Pictures and layout need WebKit."

  function install_webkit()
    local ok, why = fs.send("/Running/wm", { type = "launch", program = "pkg",
                                             args = "install webkit", wait = false })

    webkit_asked = ok and true or false
    print("mail: WebKit asked for from the package server: " .. (ok and "true" or tostring(why)))
  end

  -- A sender's initial on a disc of a colour chosen by their name.
  DISCS = { 0x0f5c4d, 0x3a5ba0, 0x8a4f7d, 0x9c6b1e, 0x4f7a28, 0x7a3b3b }

  function disc_of(name)
    local h = 0

    for i = 1, #name do h = (h * 31 + name:byte(i)) % 997 end

    return 0xff000000 | DISCS[h % #DISCS + 1]
  end

  attachment_chips = {}
  paper_at = nil
  sender_spots = {}
  said_at = {}                 -- where the bar's buttons and the chips were last said to be

  -- **The pane's buttons**: the kit's, in Mail's window, so a script presses
  -- them by their words. Each drawing of the pane hides them all and puts
  -- the ones it needs in place.
  pane_buttons = {}

  function pane_button(spec)
    local b = win:add(ui.button(spec))

    b.hidden = true
    pane_buttons[#pane_buttons + 1] = b
    return b
  end

  function hide_pane_buttons()
    for _, b in ipairs(pane_buttons) do b.hidden = true end
  end

  function put_button(s, b, x, y)
    b.x, b.y, b.hidden = x, y, false
    ui.paint_view(b, s, x, y)
  end

  -- The button under a point, or nil.
  function pane_button_at(x, y)
    for _, b in ipairs(pane_buttons) do
      if not b.hidden and pk.inside(b, x, y) then return b end
    end
  end

  add_button = pane_button{ text = "Add Account\u{2026}", on_click = function() open_sheet() end }
  unsub_button = pane_button{ text = "Unsubscribe", on_click = function() unsubscribe() end }
  install_button = pane_button{ text = "Install WebKit", on_click = function() install_webkit() end }
  load_button = pane_button{ text = "Load Pictures", on_click = function() load_pictures() end }
  always_button = pane_button{ text = "Always for This Sender", on_click = function()
    senders.trust(message and message.address)
    load_pictures()
  end }
  several_buttons = {
    pane_button{ text = "Archive", on_click = function() take_away("archive") end },
    pane_button{ text = "Move To\u{2026}", on_click = function() open_chooser() end },
    pane_button{ text = "Mark as Read", on_click = function() flag_chosen("seen") end },
    pane_button{ text = "Move to Trash", on_click = function() take_away("delete") end },
  }

  -- An attachment's chip: its icon, its name, and its size dimmed. A press
  -- opens its menu. Made as messages need them and used again.
  chips = {}

  function chip_for(i, a, most)
    local chip = chips[i]

    if not chip then
      chip = pane_button{ text = "", icon = "attachment",
                          on_click = function(self) attachment_menu(self) end,
                          menu = function() return attachment_items(chips[i].a) end }
      chips[i] = chip
    end

    chip.a, chip.name = a, a.name
    chip.icon = tostring(a.type):match("^image/") and "pictures" or "attachment"
    chip.hint = files.size(a.bytes * 3 // 4)
    chip.text = ui.fitted(a.name, most - 60 - gfx.measure(chip.hint), "ui")
    chip:fit()
    return chip
  end

  -- **No account yet** (D3, as the page draws the window behind Add
  -- Account): the whole body, "No mail account" in its middle and Add
  -- Account... under it, with no columns to be empty.
  function draw_no_account(s)
    local top = L.head
    local title = "No mail account"
    local th = gfx.height("title")

    s:fill(0, top, W, H - top, theme.window)

    local block = th + 12 + add_button.h
    local y = top + (H - top - block) // 2

    s:text((W - gfx.measure(title, "title")) // 2, y, title, theme.text, nil, "title")
    put_button(s, add_button, (W - add_button.w) // 2, y + th + 12)
  end

  function draw_message(s)
    sender_spots = {}
    local x, y, w, h = pane()

    attachment_chips = {}
    paper_at = nil
    s:fill(x, y, w, h, theme.window)

    -- Several chosen (R3), as the drawing has it: a stack of pages, how
    -- many, and what can be done to all of them, in the middle of the pane.

    if several() then
      local pw, ph = 120, 92
      local px = x + (w - pw) // 2
      local title = ("%d messages chosen"):format(picked:count())
      local bw = -8

      for _, b in ipairs(several_buttons) do bw = bw + b.w + 8 end

      -- Two rows of two where one row does not fit.
      local a_row = bw > w - 16 and 2 or 4
      local total = ph + 8 + 16 + gfx.height("title") + 14 + (a_row == 2 and 70 or 31)
      local py = y + math.max(24, (h - total) // 2)

      for i = 3, 1, -1 do
        local o = (i - 1) * 3

        s:fill_round(px + o, py + o, pw, ph, theme.raised, 6)
        s:frame_round(px + o, py + o, pw, ph, theme.line_soft, 6)
      end

      local ty = py + ph + 8 + 16

      s:text(x + (w - gfx.measure(title, "title")) // 2, ty, title, theme.text, nil, "title")

      local by = ty + gfx.height("title") + 14

      for first = 1, 4, a_row do
        local rw = -8

        for i = first, first + a_row - 1 do rw = rw + several_buttons[i].w + 8 end

        local bx = x + (w - rw) // 2

        for i = first, first + a_row - 1 do
          put_button(s, several_buttons[i], bx, by)
          bx = bx + several_buttons[i].w + 8
        end

        by = by + 39
      end

      local where = {}

      for _, b in ipairs(several_buttons) do
        where[#where + 1] = ("%s %d,%d"):format(b.text, b.x + b.w // 2, b.y + b.h // 2)
      end

      where = table.concat(where, "; ")

      if where ~= said_at.several then
        said_at.several = where
        print("mail: several chosen, " .. where)
      end

      return
    end

    if not message then
      local words = current and #shown > 0 and "Choose a message to read it." or ""

      s:text(x + 24, y + 24, words, theme.text_dim, nil, "ui")
      return
    end

    -- **The head**, as the drawing has it. A conversation: its subject,
    -- and how many, who and where. One message: its sender's initial, its
    -- subject, "Field Notes Weekly · to you · Monday, 07:00", and
    -- Unsubscribe when the sender offers it.
    local others = others_of_message()
    local now = (clock.now() or {}).epoch
    local when = message.date and clock.relative(message.date, now or message.date) or ""

    s:fill(x, y, w, HEAD_H, theme.raised)
    s:fill(x, y + HEAD_H - 1, w, 1, theme.line_soft)

    if #others > 0 then
      local people, boxes, seen_box = {}, {}, {}
      local all = { { from = message.from, address = message.address,
                      box = chosen_row() and chosen_row().box } }

      for _, o in ipairs(others) do
        all[#all + 1] = { from = o.facts.from, address = o.facts.from_address, box = o.box }
      end

      local seen_who = {}

      for _, e in ipairs(all) do
        local key = tostring(e.address or e.from):lower()

        if not seen_who[key] then
          seen_who[key] = true
          people[#people + 1] = { name = e.from, address = e.address }
        end

        local label = e.box and (e.box.label or e.box.title)

        if label and not seen_box[label] then
          seen_box[label] = true
          boxes[#boxes + 1] = label
        end
      end

      -- "Tomás Ferreira, Ana Kowalski and you": the others by name, and
      -- "you" last, as the drawing says it.
      local named, you = {}, false

      for _, p_ in ipairs(people) do
        if is_mine(p_.address) then
          you = true
        else
          named[#named + 1] = who_is((p_.name or "") ~= "" and p_.name or p_.address, p_.address)
        end
      end

      if you then named[#named + 1] = "you" end

      local who = #named <= 1 and (named[1] or "")
                  or table.concat(named, ", ", 1, #named - 1) .. " and " .. named[#named]

      local line = ("%d messages \u{00b7} %s \u{00b7} in %s"):format(#others + 1, who,
                   #boxes > 1 and table.concat(boxes, ", ", 1, #boxes - 1) .. " and " .. boxes[#boxes]
                   or boxes[1] or "")

      s:text(x + 20, y + 13, ui.fitted(message.subject, w - 40, "title"), theme.text, nil, "title")
      s:text(x + 20, y + 13 + gfx.height("title") + 2, ui.fitted(line, w - 40, "ui"),
             theme.text_dim, nil, "ui")
    else
      local from = who_is(message.from, message.address)
      local initial = utf8.char(utf8.codepoint(from ~= "" and from or "?", 1)):upper()
      local cx, cy = x + 20 + 14, y + HEAD_H // 2

      s:disc(cx, cy, 14, disc_of(from))
      s:text(cx - gfx.measure(initial, "label") // 2, cy - gfx.height("label") // 2, initial,
             0xffffffff, nil, "label")

      local right = x + w - 20

      if message.unsub then
        unsub_button.text = message.unsubscribed and "Unsubscribed" or "Unsubscribe"
        unsub_button.disabled = message.unsubscribed or message.unsubscribing
        unsub_button:fit()
        put_button(s, unsub_button, right - unsub_button.w, cy - unsub_button.h // 2)
        right = unsub_button.x - 12

        local at = ("%d,%d"):format(unsub_button.x + unsub_button.w // 2, cy)

        if at ~= said_at.unsub then
          said_at.unsub = at
          print("mail: unsubscribe at " .. at)
        end
      end

      local to_words = said_list(message.to_list or {})
      local line = dotted(from, to_words ~= "" and "to " .. to_words, when)
      local tx = x + 20 + 28 + 12

      s:text(tx, y + 13, ui.fitted(message.subject, right - tx, "title"), theme.text, nil, "title")
      s:text(tx, y + 13 + gfx.height("title") + 2, ui.fitted(line, right - tx, "ui"),
             theme.text_dim, nil, "ui")
      sender_spot(x + 20, cy - 14, tx + gfx.measure(from) - x - 20, 28, message.from, message.address)
    end

    local ay = y + HEAD_H

    ay = draw_conversation(s, x, ay, w)

    -- Given to WebKit first: what it says about the pictures it held is
    -- the bar above the page, once it has finished.
    if shows_html() then
      local _, _, lpw, lph = paper_box()

      give_page(message, lpw, lph)
    elseif page_view then
      page_view:show(false)
    end

    -- **The pictures bar**, across the pane on a warm ground as drawn:
    -- what is held, then Load Pictures and Always for This Sender - or,
    -- with no WebKit here, what is missing and WebKit offered.
    if message.as_html or message.bar then
      local words = message.bar or (webkit_asked and "Installing WebKit\u{2026} Open Mail again once it is in."
                                    or NO_WEBKIT)
      local warm = theme.mix(theme.raised, 0xffe5a50a, 110)

      s:fill(x, ay, w, BAR_H, warm)
      s:fill(x, ay + BAR_H - 1, w, 1, theme.mix(theme.raised, 0xffe5a50a, 260))

      local bx = x + w - 20

      local function from_the_right(b)
        bx = bx - b.w
        put_button(s, b, bx, ay + (BAR_H - 1 - b.h) // 2)
        bx = bx - 8
      end

      if message.as_html and not message.bar and not webkit_asked then
        from_the_right(install_button)
      elseif message.bar and not message.loading then
        if message.address and message.address ~= "" then from_the_right(always_button) end
        from_the_right(load_button)
      end

      local room = bx - x - 24

      -- A line in a narrow pane is the buttons alone.
      if room > 60 then
        s:text(x + 20, ay + (BAR_H - gfx.height()) // 2, ui.fitted(words, room, "ui"),
               theme.text, nil, "ui")
      end

      if not install_button.hidden then
        local where = ("%d,%d"):format(install_button.x + install_button.w // 2,
                                       install_button.y + install_button.h // 2)

        if where ~= said_at.install then
          said_at.install = where
          print("mail: " .. NO_WEBKIT .. " Install WebKit at " .. where)
        end
      end

      if not load_button.hidden then
        local where = ("%d,%d"):format(load_button.x + load_button.w // 2,
                                       load_button.y + load_button.h // 2)

        if not always_button.hidden then
          where = where .. ("; always at %d,%d"):format(always_button.x + always_button.w // 2,
                                                         always_button.y + always_button.h // 2)
        end

        if where ~= said_at.load then
          said_at.load = where
          print("mail: load pictures at " .. where)
        end
      end
    end

    -- **The card** the message is set in, its sender's line at the top when
    -- it is one of several: "Tomás Ferreira", "to you and Ana Kowalski ·
    -- Today, 08:12".
    local kx, ky, kw, kh = card_box()

    s:fill_round(kx, ky, kw, kh, PAPER, 6)

    if #others > 0 then
      local from = who_is(message.from, message.address)
      local initial = utf8.char(utf8.codepoint(from ~= "" and from or "?", 1)):upper()
      local cx, cy = kx + 22 + 14, ky + FROM_H // 2 + 4
      local to_words = said_list(message.to_list or {})

      s:disc(cx, cy, 14, disc_of(from))
      s:text(cx - gfx.measure(initial, "label") // 2, cy - gfx.height("label") // 2, initial,
             0xffffffff, nil, "label")
      s:text(kx + 22 + 28 + 10, cy - gfx.height("title"), ui.fitted(from, kw - 90, "title"),
             0xff22252b, nil, "title")
      s:text(kx + 22 + 28 + 10, cy + 1,
             ui.fitted(dotted(to_words ~= "" and "to " .. to_words, when),
                       kw - 90, "ui"), 0xff6b7280, nil, "ui")
      sender_spot(kx + 22, cy - 14, 38 + gfx.measure(from, "title"), 28, message.from, message.address)
    end

    -- **The files**, as chips under the card: a picture's icon for a
    -- picture, the clip for anything else, the name, and the size dimmed.
    if #message.attachments > 0 then
      local cxp, ay2 = x + 20, ky + kh + 10

      for i, a in ipairs(message.attachments) do
        local chip = chip_for(i, a, w - 40)

        if cxp + chip.w > x + w - 20 then break end

        put_button(s, chip, cxp, ay2)
        attachment_chips[i] = chip
        cxp = cxp + chip.w + 8
      end
    end

    if #attachment_chips > 0 then
      local first = attachment_chips[1]
      local where = ("%d of message %d, the first at %d,%d"):format(#attachment_chips, message.uid or 0,
                                                                    first.x + 20, first.y + 15)

      if where ~= said_at.chips then
        said_at.chips = where
        print("mail: attachments " .. where)
      end
    end

    -- The paper: an HTML message is WebKit's picture, painted straight
    -- into it; a text one is drawn into a band the paper's size when it
    -- moved.
    local px, py, pw, ph = paper_box()

    if shows_html() then
      paper_at = { x = px, y = py, w = pw, h = ph }

      -- Where the page is, each time it moves: the bar above it comes and
      -- goes with the pictures, and a suite presses on the page by it.
      local where = ("%d,%d %dx%d"):format(px, py, pw, ph)

      if where ~= said_at.page then
        said_at.page = where
        print("mail: page at " .. where)
      end

      s:fill(px, py, pw, ph, 0xffffffff)
      paint_page(s)
      s:frame_round(kx, ky, kw, kh, theme.line_soft, 6)
      return
    end

    set_message()
    clamp_scroll()

    local sel = page_selected() and message.sel
    local key = ("%s:%d:%d:%d"):format(message.path, pw, ph, scroll)

    if sel then
      key = key .. (":%d.%d.%d.%d-%d.%d.%d.%d"):format(
        sel.a.para, sel.a.row or 0, sel.a.col or 0, sel.a.at,
        sel.b.para, sel.b.row or 0, sel.b.col or 0, sel.b.at)
    end

    if band_for ~= key then
      local tw, th = win:px(pw), win:px(ph)

      if band then
        local bw, bh = band:size()

        if bw ~= tw or bh ~= th then band:free() band = nil end
      end

      band = band or gfx.surface{ w = tw, h = th }
      band:fill(0, 0, tw, th, PAPER)

      if message.set then
        local marks = sel and pageset.selection(message.set, measure, sel.a, sel.b) or nil

        for _, r in ipairs(marks or {}) do r.colour = theme.mix(PAPER, theme.accent, 280) end
        drawer:page(message.set, message.set.pages[1], band, SCALE * win.pct / 100, 0, -win:px(scroll), PAPER, marks)
      end

      band_for = key
    end

    s:blit(band, 0, 0, pw, ph, px, py)
    s:frame_round(kx, ky, kw, kh, theme.line_soft, 6)

    local where = ("%d,%d %dx%d"):format(px, py, pw, ph)

    if where ~= said_at.text then
      said_at.text = where
      print("mail: text at " .. where)
    end

    paper_at = { x = px, y = py, w = pw, h = ph }

    -- How far down, when there is more than shows.
    local total = page_px()

    -- More than a row or two more: the engine lays a page out at least as
    -- tall as its view, and a bar for one row is a bar for nothing.
    if total > ph + 4 then
      local bar = math.max(24, ph * ph // total)
      local by = py + (ph - bar) * scroll // math.max(1, total - ph)

      s:fill_round(px + pw - 6, by, 4, bar, theme.line, 2)
    end
  end

  --
  -- **Unsubscribe pressed** (N5): RFC 8058's one press when the sender
  -- promises it - a POST of `List-Unsubscribe=One-Click` from the window's
  -- worker, so the window never waits on the sender's server; otherwise
  -- the sender's page opened in JetSki, or a message to the list's address
  -- in a composer.
  --
  UNSUBSCRIBE = [[
local a = ...
local http = use("/Kosmos/Libraries/http.lua")
local reply, why = http.post(a.url, "List-Unsubscribe=One-Click",
                             { type = "application/x-www-form-urlencoded" })

if not reply then return { ok = false, why = tostring(why) } end

local code = tonumber(tostring(reply):match("^HTTP/%d[%.%d]* (%d+)")) or 0

return { ok = code >= 200 and code < 300, why = "the server answered " .. code }
]]

  function unsubscribe()
    local m = message

    if not (m and m.unsub) or m.unsubscribed or m.unsubscribing then return end

    local u = m.unsub

    if u.one_press then
      m.unsubscribing = true
      said = "Unsubscribing\u{2026}"
      print("mail: unsubscribing by one press at " .. u.web)

      win:ask(UNSUBSCRIBE, { url = u.web }, function(answer)
        m.unsubscribing = false

        if answer and answer.ok then
          m.unsubscribed = true
          said = "Unsubscribed from " .. tostring(m.from)
        else
          said = "Not unsubscribed: " .. tostring(answer and answer.why or "no answer")
        end

        print("mail: " .. said)
      end, "unsubscribe")
    elseif u.web then
      print("mail: unsubscribe page " .. u.web)
      use("/Kosmos/Libraries/weblink.lua").open(u.web)
    elseif u.mailto then
      local to = u.mailto:match("^[^?]+")
      local query = u.mailto:match("%?(.*)$")
      local subject = (query or ""):match("subject=([^&]*)") or "unsubscribe"
      local a = writing_account()

      if a and to then
        local place = next_place()

        print("mail: unsubscribe by writing to " .. to)
        opened(compose.open{ account = a, to = { to }, subject = subject:gsub("%%20", " "),
                             x = place.x, y = place.y })
      end
    end
  end

  --
  -- **Save as PDF...** (N5): the message's text set on A4 pages by Write's
  -- engine, its subject, sender and date above it, written as a PDF where
  -- the Save window says. An HTML message is saved as its text until
  -- WebKit prints (`mailrework.md` D2).
  --
  function save_as_pdf()
    local m = message

    if not m then return end

    local pdf = use("/Kosmos/Libraries/pdf.lua")
    local head = {
      richtext.paragraph({ style = "Title", runs = { { text = m.subject ~= "" and m.subject or "(no subject)" } } },
                         by_name, "Body"),
      richtext.paragraph({ style = "Body", runs = { { text = dotted(m.from, m.to ~= "" and "to " .. m.to,
        m.date and clock.relative(m.date, (clock.now() or {}).epoch or m.date)) } } },
                         by_name, "Body"),
    }
    local body = {}

    for _, p_ in ipairs(head) do body[#body + 1] = p_ end
    for _, p_ in ipairs(m.body or {}) do body[#body + 1] = p_ end

    local doc = writedoc.new()

    doc.styles, doc.body, doc.header.on = styles, body, false

    local name = file_name((m.subject ~= "" and m.subject or "Message") .. ".pdf")

    files.make_folder("/Home/Documents")

    local chooser_ = panel.save{ title = "Save as PDF", start = "/Home/Documents", name = name,
      on_choose = function(to)
        local set = pageset.set(doc, measure)
        local ok, notes = pdf.write(to, set, measure, { title = m.subject })

        said = ok and ("Saved " .. to:match("[^/]+$")) or ("Not saved: " .. tostring(notes))
        print(("mail: saved as PDF to %s: %s"):format(to, ok and (notes.pages .. " pages, "
              .. notes.bytes .. " bytes") or tostring(notes)))
      end }

    if chooser_ then
      print(("mail: save panel at %d,%d"):format(chooser_.origin_x or 0,
            (chooser_.origin_y or 0) + (chooser_.head_h or 0)))
      chooser_:run()
    end
  end

  --------------------------------------------------------------------------
  -- A message's files (M7): opened in the application for their kind, or
  -- saved where the Save window says. The part is read out of the message's
  -- file again by the Mail Kit, into a region and from there to a file - its
  -- bytes never a Lua string, whatever its size.
  --------------------------------------------------------------------------

  panel = use("/Kosmos/Libraries/panel.lua")
  filetypes = use("/Kosmos/Libraries/filetypes.lua")

  -- Where a message's files are saved: Downloads, one of the places Tracker
  -- keeps (`places.lua`).
  DOWNLOADS = "/Home/Downloads"

  -- Part `id` of the message in `path`, written to `to`; true, or nil and why.
  function part_to_file(path, id, to)
    local r, size = regions.read_whole(path)

    if not r then return nil, "the message could not be read" end

    local m = mailkit.parse(r.at, size)
    local p = m and m:parts()[id]

    if not p then
      regions.free(r)
      return nil, "the message has no such part"
    end

    local out = regions.make(math.max(p.bound, 1))

    if not out then
      regions.free(r)
      return nil, "no memory for it"
    end

    local n = m:part_into(id, out.at, out.size) or 0
    local ok, why = regions.write_file(to, out, n)

    regions.free(out, r)
    return ok, why, n
  end

  -- A name as a file can have it: no folder in it.
  function file_name(name)
    name = tostring(name or ""):gsub("[/\\]", "-"):gsub("^%.+", "")

    return name ~= "" and name or "attachment"
  end

  function save_attachment(a)
    local path = message and message.path

    if not path then return end

    files.make_folder(DOWNLOADS)

    local chooser = panel.save{ title = "Save Attachment", start = DOWNLOADS, name = file_name(a.name),
      on_choose = function(to)
        local ok, why, n = part_to_file(path, a.id, to)

        print(("mail: saved %s to %s: %s"):format(a.name, to, ok and (tostring(n) .. " bytes") or tostring(why)))
        said = ok and ("Saved " .. a.name) or ("Not saved: " .. tostring(why))
      end }

    if chooser then
      print(("mail: save panel at %d,%d"):format(chooser.origin_x or 0, (chooser.origin_y or 0) + (chooser.head_h or 0)))
      chooser:run()
    end
  end

  -- Opened: written to /Temporary, then handed to what opens its kind.
  function open_attachment(a)
    local path = message and message.path

    if not path then return end

    local folder = ("/Temporary/Mail/%d"):format(message.uid or 0)

    files.make_folder(folder)

    local to = folder .. "/" .. file_name(a.name)
    local ok, why = part_to_file(path, a.id, to)

    if not ok then
      said = "Not opened: " .. tostring(why)
      return
    end

    -- A person's card, shown here.
    if to:lower():match("%.vcf$") and open_vcard(to) then return end

    local how = filetypes.how_to_open(to)

    if not how then
      said = ("Nothing opens a .%s file - Save it instead"):format(tostring(filetypes.kind_of(to) or "?"))
      print("mail: nothing opens " .. a.name)
      return
    end

    print(("mail: opening %s with %s"):format(a.name, how.program))
    fs.send("/Running/wm", { type = "launch", program = how.program, args = how.args, wait = false })
  end

  function attachment_items(a)
    return { { text = "Open", on_choose = function() open_attachment(a) end },
             { text = "Save\u{2026}", on_choose = function() save_attachment(a) end } }
  end

  function attachment_menu(chip)
    local m = win:open_menu(win.origin_x + chip.x, win.origin_y + chip.y + chip.h,
                            attachment_items(chip.a))

    -- Where it opened, for whoever drives Mail from outside.
    if m then
      print(("mail: attachment menu at %d,%d, %d wide, rows of %d"):format(m.x, m.y, m.w, m.row))
    end
  end

  -- The link under a point of the message's text: its address, or nil. On
  -- a page of HTML, WebKit says what is under the pointer (`tend_page`).
  function link_at(x, y)
    if not (message and paper_at and pk.inside(paper_at, x, y)) then return nil end

    if shows_html() then return hovered_link end

    if message.set then
      local place = pageset.hit(message.set, measure, 1, (x - paper_at.x) / SCALE,
                                (y - paper_at.y + scroll) / SCALE)

      local link = place and richtext.link_at(message.body, place)

      return link and link.link
    end

    return nil
  end
end
