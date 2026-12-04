-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's reading pane (`docs/mailrework.md` R1): a message read by the
-- Mail Kit, its text set by Write's engine, its HTML laid out by the web
-- kit with pictures on the network held until Load Pictures, its files
-- opened or saved, and the link under a point.
--
-- **Where WebKit goes** (`docs/mailweb.md` W5, joined with R1 by decision
-- 2): `draw_message`'s paper and `link_at` are the two places the page is
-- drawn and pressed. A WebKit view takes their place when the WebKit Kit
-- can be handed a page as a string, with `cid:` answered by the caller and
-- the network held (`mailweb.md` W3 and W4's second half); until then
-- NetSurf draws it, and with no web kit at all the text is shown and says
-- so.
--
-- One of the files `mail.lua` is made of; see `maillist.lua`.

return function(_ENV)

  --------------------------------------------------------------------------
  -- A message: read by the Mail Kit, its text set by Write's engine.
  --------------------------------------------------------------------------

  catalogue = faces.catalogue(gfx.typefaces())
  measure = faces.measure(catalogue, gfx.typeface)
  drawer = pagedraw.new(measure)

  STYLES = {
    { name = "Body", face = "IBM Plex Sans", weight = "Regular", size_pt = 11,
      colour = INK, spacing_lines = 1.25, after_pt = 8, next = "Body" },
    { name = "Quote", face = "IBM Plex Sans", weight = "Regular", size_pt = 11,
      colour = QUOTE_INK, spacing_lines = 1.2, after_pt = 8, indent_left_mm = 4,
      next = "Body" },
  }

  styles, by_name = richtext.styles(STYLES, writedoc.STYLES)

  message = nil             -- the one on the right, read
  scroll = 0                -- how far down its page
  band = nil                -- the page's visible part, drawn
  band_for = nil            -- what `band` was drawn for

  --
  -- Text's lines as paragraphs: a blank line ends one, lines inside one keep
  -- their breaks, and `>` lines are quotes. Addresses on the web are runs in
  -- the link colour, and kept, so a press on one opens it.
  --
  URL = "https?://[%w%-%._~:/%?#%[%]@!%$&'%(%)%*%+,;=%%]+"

  function paragraphs(text)
    local out, links = {}, {}
    local lines, kind = {}, nil

    local function flush()
      if #lines == 0 then return end

      local body = table.concat(lines, "\n")
      local runs, at, found = {}, 1, {}

      while true do
        local s, e = body:find(URL, at)

        if not s then break end

        -- A sentence's full stop or a bracket around an address is not in it.
        while e > s and body:sub(e, e):match("[%.,;:%)%]]") do e = e - 1 end

        if s > at then runs[#runs + 1] = { text = body:sub(at, s - 1) } end

        runs[#runs + 1] = { text = body:sub(s, e), colour = LINK, underline = true }
        found[#found + 1] = { from = s, to = e, url = body:sub(s, e) }
        at = e + 1
      end

      if at <= #body then runs[#runs + 1] = { text = body:sub(at) } end

      out[#out + 1] = richtext.paragraph({ style = kind, runs = runs }, by_name, "Body")
      links[#out] = found
      lines, kind = {}, nil
    end

    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
      local quoted = line:match("^%s*>")
      local this = quoted and "Quote" or "Body"

      if line:match("^%s*$") then
        flush()
      else
        if kind and kind ~= this then flush() end

        kind = this
        lines[#lines + 1] = quoted and line:gsub("^%s*>%s?", "") or line
      end
    end

    flush()

    if #out == 0 then out[1] = richtext.paragraph({ style = "Body", runs = {} }, by_name, "Body") end

    return out, links
  end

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
                                            bytes = p.bytes, id = p.id, type = p.type }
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

    if html_source and web then
      for _, p in ipairs(m:parts()) do
        if not p.multipart and p.cid ~= "" and cid_bytes + p.bytes < 16 * 1024 * 1024 then
          local bytes = part_text(m, p)

          cids[p.cid] = bytes
          cid_bytes = cid_bytes + #bytes
        end
      end
    end

    local out = {
      uid = row.uid, path = row.path,
      from = from.name ~= "" and from.name or from.address, address = from.address,
      to = table.concat(to, ", "), to_list = to_list, unsub = unsub,
      subject = m:header("subject") or "",
      date = m:date(), attachments = attachments,
      -- Drawn as HTML when the engine is here; its text otherwise.
      html = web and html_source or nil, cids = cids, tried = {},
      as_html = as_html and not web,
    }

    out.body, out.links = paragraphs(text)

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

  -- "you and Ana Kowalski", "Field Notes Weekly", from a list of addresses.
  function said_list(list)
    local names, you = {}, false

    for _, who in ipairs(list) do
      if is_mine(who.address) then
        you = true
      else
        names[#names + 1] = (who.name or "") ~= "" and who.name or who.address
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
        local name = is_mine(f.from_address) and "You" or tostring(f.from or "?")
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
      footer = { on = false, from_bottom_mm = 6, page_numbers = false },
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

  function page_px()
    if shows_html() then return math.floor((message.html_h or 0) * (message.fit or 1)) end

    if not (message and message.set) then return 0 end

    return math.floor(message.set.pages[1].height_pt * SCALE + 0.5)
  end

  function clamp_scroll()
    local _, _, _, ph = paper_box()

    scroll = math.max(0, math.min(scroll, page_px() - ph))
  end

  --------------------------------------------------------------------------
  -- An HTML message: laid out by the web kit at the paper's width.
  --------------------------------------------------------------------------

  function unescaped(cid)
    return (cid:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
  end

  -- The pictures on the network it names and has not got.
  function remote_pictures()
    local list = {}

    for k, o in ipairs(message.page:ns_objects()) do
      local url = tostring(o.url or "")

      if not o.arrived and url:match("^https?:") then list[#list + 1] = { k = k, url = url } end
    end

    return list
  end

  -- **Mail's own rule ahead of every message's**: a picture no wider than
  -- what holds it, its height kept in proportion - as Gmail and Apple Mail
  -- have it. Without it, one picture wider than its column, not yet loaded
  -- so the engine knows only its `width`, made the whole page look too wide
  -- to fit, and the newsletter was shrunk to 63% (the M700, 9
  -- October); with it, only a layout that is itself too wide is fitted.
  MAIL_SHEET = "<style>img { max-width: 100% !important; height: auto !important }</style>"

  --
  -- **A width written as an attribute, wider than the pane, made a wish**:
  -- `width="1456"` becomes `width="100%"`. A browser takes a table cell's
  -- width as what it would like and keeps its table to 100%; NetSurf takes
  -- it as a floor, and Substack's cell holding its picture (the
  -- M700, 9 October) made the page 1476 wide. A width in a style - a
  -- newsletter's own 600 table - is the sender's layout and is left alone,
  -- and fitted. Once, when the message is opened.
  --
  function widths_as_wishes(html, most)
    return (html:gsub("(%s[Ww][Ii][Dd][Tt][Hh]%s*=%s*)([\"']?)(%d+)([\"']?)", function(lead, q1, n, q2)
      if tonumber(n) > most then return lead .. '"100%"' end
    end))
  end

  --
  -- **The senders whose pictures always load** (Diego, 10 October 2026:
  -- "mail app needs a way to set 'always show images from this sender'
  -- somehere because i cant click load images for every email"). Their
  -- addresses, as they are written in mail and compared without case, kept
  -- in Mail's settings as `pictures_from`; a message from one of them loads
  -- its pictures as soon as it is laid out, and the bar never asks.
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

  function lay_out_html(pw, ph)
    if not message.page then
      local t0 = sys.ticks()
      local doc, why = web.parse(MAIL_SHEET .. widths_as_wishes(message.html, pw), "utf-8")

      if not doc then
        print("mail: its HTML would not parse: " .. tostring(why))
        message.html, message.as_html = nil, true
        return false
      end

      message.page = doc
      message.pics = webpictures.new(web, pw, ph)
      message.laid_w = nil
      message.parse_ms = (sys.ticks() - t0) * 1000 / counter_hz
    end

    if message.laid_w == pw and not message.relayout then return true end

    local t0 = sys.ticks()

    message.pics.page_w, message.pics.view_h = pw, ph

    local tall, why = message.page:ns_layout(pw, ph, "about:blank")
    local wide = why

    if not tall then
      print("mail: its HTML could not be laid out: " .. tostring(why))
      message.html, message.as_html = nil, true
      return false
    end

    -- Its own pictures, at once: then laid out again, as a picture the page
    -- gave no size to takes its own.
    local handed = 0

    for k, o in ipairs(message.page:ns_objects()) do
      local cid = tostring(o.url or ""):match("^cid:(.+)$")

      if cid and not o.arrived and not message.tried[k] then
        message.tried[k] = true

        local bytes = message.cids[cid] or message.cids[unescaped(cid)]

        if bytes and message.pics:hand(message.page, k, bytes) then handed = handed + 1 end
      end
    end

    if handed > 0 or message.relayout then
      local again, reached = message.page:ns_layout(pw, ph, "about:blank")

      tall, wide = again or tall, again and reached or wide
      message.pics:to_boxes(message.page)
    end

    message.html_h = tall or 0

    -- **A page wider than the pane is fitted to it** (the M700, 9 October:
    -- a newsletter's table of a fixed 600 in a pane of 590 was cut off at
    -- the right): drawn at its own width and shown smaller, as a mail reader
    -- shows one - to half its size at most, past which it is cut rather than
    -- made unreadable.
    message.fit = math.max(0.5, math.min(1, pw / math.max(1, tonumber(wide) or pw)))
    message.laid_w, message.relayout = pw, false
    message.version = (message.version or 0) + 1

    local far = #remote_pictures()

    -- A sender whose pictures always load: fetched now, once a message, and
    -- the bar says it is loading rather than asking.
    if far > 0 and not message.loading and not message.auto_loaded and senders.trusted(message.address) then
      message.auto_loaded = true
      message.wants_pictures = true
    end

    message.bar = (far > 0 and not message.loading and not message.wants_pictures)
                  and "Pictures not loaded" or nil

    print(("mail: html laid out at %d in %.1f ms, %d px tall, %d wide, fitted at %d%%, %d sent inside, %d on the network")
          :format(pw, (sys.ticks() - t0) * 1000 / counter_hz, message.html_h, tonumber(wide) or pw,
                  math.floor(message.fit * 100 + 0.5), handed, far))

    return true
  end

  -- Load Pictures: those on the network fetched beside the window's own
  -- loop, a pass at a time, so nothing here waits on the network.
  fetching = nil


  function load_pictures()
    if not (message and message.page) or fetching then return end

    local list = remote_pictures()

    if #list == 0 then return end

    local urls = {}

    for i, w in ipairs(list) do urls[i] = w.url end

    local m = message

    m.loading, m.bar = true, ("Loading %d pictures\u{2026}"):format(#list)
    fetching = { message = m, list = list,
                 co = coroutine.create(function()
                   return http.get_many(urls, { pause = function() coroutine.yield() end })
                 end) }
    print(("mail: loading %d pictures"):format(#list))
  end

  -- One pass of the fetch; true when it ended and the page changed.
  function step_fetch()
    if not fetching then return false end

    local ok, results = coroutine.resume(fetching.co)

    if ok and coroutine.status(fetching.co) ~= "dead" then return false end

    local f = fetching

    fetching = nil

    local m = f.message
    local came = 0

    if ok and m.page then
      for i, w in ipairs(f.list) do
        local reply = results and results[i] and results[i][1]

        if reply then
          local status, _, body = http.parse(reply)

          if status == 200 and m.pics:hand(m.page, w.k, body) then came = came + 1 end
        end
      end
    end

    m.loading, m.relayout, m.bar = false, true, nil
    print(("mail: %d of %d pictures came"):format(came, #f.list))

    return m == message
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
  load_button = nil
  always_button = nil
  add_button = nil
  said_at = {}                 -- where the bar's buttons and the chips were last said to be

  -- **No account yet** (D3, as the page draws the window behind Add
  -- Account): the whole body, "No mail account" in its middle and Add
  -- Account... under it, with no columns to be empty.
  function draw_no_account(s)
    local top = L.head
    local title = "No mail account"
    local th = gfx.height("title")

    s:fill(0, top, W, H - top, theme.window)
    add_button = { text = "Add Account\u{2026}" }
    add_button.w = pk.button_width(add_button.text)

    local block = th + 12 + 31
    local y = top + (H - top - block) // 2

    s:text((W - gfx.measure(title, "title")) // 2, y, title, theme.text, nil, "title")
    add_button.x, add_button.y = (W - add_button.w) // 2, y + th + 12
    pk.button(s, add_button)
  end

  function draw_message(s)
    local x, y, w, h = pane()

    attachment_chips = {}
    paper_at = nil
    s:fill(x, y, w, h, theme.window)

    add_button = nil
    several_buttons = {}

    if #accounts == 0 then
      s:text(x + 24, y + 24, "No mail account", theme.text, nil, "title")
      add_button = { text = "Add Account\u{2026}", h = 24 }
      add_button.w = pk.button_width(add_button.text)
      add_button.x, add_button.y = x + 24, y + 24 + gfx.height("title") + 12
      pk.button(s, add_button)
      return
    end

    -- Several chosen (R3), as the drawing has it: a stack of pages, how
    -- many, and what can be done to all of them, in the middle of the pane.

    if several() then
      local pw, ph = 120, 92
      local px = x + (w - pw) // 2
      local title = ("%d messages chosen"):format(picked:count())
      local acts = {
        { text = "Archive", run = function() take_away("archive") end },
        { text = "Move To\u{2026}", run = function() open_chooser() end },
        { text = "Mark as Read", run = function() flag_chosen("seen") end },
        { text = "Move to Trash", run = function() take_away("delete") end },
      }
      local bw = 0

      for _, b in ipairs(acts) do
        b.w, b.h = pk.button_width(b.text), 28
        bw = bw + b.w + 8
      end

      bw = bw - 8

      local total = ph + 8 + 16 + gfx.height("title") + 14 + 28
      local py = y + math.max(24, (h - total) // 2)

      for i = 3, 1, -1 do
        local o = (i - 1) * 3

        s:fill_round(px + o, py + o, pw, ph, theme.raised, 6)
        s:frame_round(px + o, py + o, pw, ph, theme.line_soft, 6)
      end

      local ty = py + ph + 8 + 16

      s:text(x + (w - gfx.measure(title, "title")) // 2, ty, title, theme.text, nil, "title")

      local bx, by = x + (w - bw) // 2, ty + gfx.height("title") + 14

      for _, b in ipairs(acts) do
        b.x, b.y = bx, by
        pk.button(s, b)
        several_buttons[#several_buttons + 1] = b
        bx = bx + b.w + 8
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

    unsub_button = nil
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
          named[#named + 1] = (p_.name or "") ~= "" and p_.name or p_.address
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
      local initial = utf8.char(utf8.codepoint(message.from ~= "" and message.from or "?", 1)):upper()
      local cx, cy = x + 20 + 14, y + HEAD_H // 2

      s:disc(cx, cy, 14, disc_of(message.from))
      s:text(cx - gfx.measure(initial, "label") // 2, cy - gfx.height("label") // 2, initial,
             0xffffffff, nil, "label")

      local right = x + w - 20

      if message.unsub then
        unsub_button = { text = message.unsubscribed and "Unsubscribed" or "Unsubscribe", h = 28,
                         disabled = message.unsubscribed or message.unsubscribing }
        unsub_button.w = pk.button_width(unsub_button.text)
        unsub_button.x, unsub_button.y = right - unsub_button.w, cy - 14
        pk.button(s, unsub_button)
        right = unsub_button.x - 12

        local at = ("%d,%d"):format(unsub_button.x + unsub_button.w // 2, cy)

        if at ~= said_at.unsub then
          said_at.unsub = at
          print("mail: unsubscribe at " .. at)
        end
      end

      local to_words = said_list(message.to_list or {})
      local line = table.concat({ message.from, to_words ~= "" and ("to " .. to_words) or nil, when }, " \u{00b7} ")
      local tx = x + 20 + 28 + 12

      s:text(tx, y + 13, ui.fitted(message.subject, right - tx, "title"), theme.text, nil, "title")
      s:text(tx, y + 13 + gfx.height("title") + 2, ui.fitted(line, right - tx, "ui"),
             theme.text_dim, nil, "ui")
    end

    local ay = y + HEAD_H

    load_button, always_button = nil, nil
    ay = draw_conversation(s, x, ay, w)

    -- Laid out first: what it says about its pictures is the bar above it.
    if shows_html() then
      local _, _, lpw, lph = paper_box()

      lay_out_html(lpw, lph)
    end

    -- **The pictures bar**, across the pane on a warm ground as drawn:
    -- what is held, then Load Pictures and Always for This Sender.
    if message.as_html or message.bar then
      local words = message.bar or "Shown as plain text"
      local warm = theme.mix(theme.raised, 0xffe5a50a, 110)

      s:fill(x, ay, w, BAR_H, warm)
      s:fill(x, ay + BAR_H - 1, w, 1, theme.mix(theme.raised, 0xffe5a50a, 260))

      local room = w - 40

      if message.bar and not message.loading then
        local bx = x + w - 20

        if message.address and message.address ~= "" then
          always_button = { text = "Always for This Sender", h = 28 }
          always_button.w = pk.button_width(always_button.text)
          always_button.x, always_button.y = bx - always_button.w, ay + (BAR_H - 28) // 2
          bx = always_button.x - 8
          room = room - always_button.w - 8
        end

        load_button = { text = "Load Pictures", h = 28 }
        load_button.w = pk.button_width(load_button.text)
        load_button.x, load_button.y = bx - load_button.w, ay + (BAR_H - 28) // 2
        room = room - load_button.w - 12
      end

      s:text(x + 20, ay + (BAR_H - gfx.height()) // 2, ui.fitted(words, room, "ui"),
             theme.text, nil, "ui")

      if load_button then
        pk.button(s, load_button)
        if always_button then pk.button(s, always_button) end

        local where = ("%d,%d"):format(load_button.x + load_button.w // 2,
                                       load_button.y + load_button.h // 2)

        if always_button then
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
      local initial = utf8.char(utf8.codepoint(message.from ~= "" and message.from or "?", 1)):upper()
      local cx, cy = kx + 22 + 14, ky + FROM_H // 2 + 4
      local to_words = said_list(message.to_list or {})

      s:disc(cx, cy, 14, disc_of(message.from))
      s:text(cx - gfx.measure(initial, "label") // 2, cy - gfx.height("label") // 2, initial,
             0xffffffff, nil, "label")
      s:text(kx + 22 + 28 + 10, cy - gfx.height("title"), ui.fitted(message.from, kw - 90, "title"),
             0xff22252b, nil, "title")
      s:text(kx + 22 + 28 + 10, cy + 1,
             ui.fitted(table.concat({ to_words ~= "" and ("to " .. to_words) or nil, when }, " \u{00b7} "),
                       kw - 90, "ui"), 0xff6b7280, nil, "ui")
    end

    -- **The files**, as chips under the card: a picture's icon for a
    -- picture, the clip for anything else, the name, and the size dimmed.
    if #message.attachments > 0 then
      local cxp, ay2 = x + 20, ky + kh + 10

      for _, a in ipairs(message.attachments) do
        local size = files.size(a.bytes * 3 // 4)
        local cw = math.min(gfx.measure(a.name) + gfx.measure(size) + 10 + 40, w - 40)

        if cxp + cw > x + w - 20 then break end

        s:fill_round(cxp, ay2, cw, 30, theme.raised, 7)
        s:frame_round(cxp, ay2, cw, 30, theme.line_soft, 7)
        pk.icon(s, tostring(a.type):match("^image/") and "pictures" or "attachment", cxp + 10, ay2 + 7,
                theme.text_dim)

        local name = ui.fitted(a.name, cw - 48 - gfx.measure(size), "ui")

        s:text(cxp + 32, ay2 + (30 - gfx.height()) // 2, name, theme.text, nil, "ui")
        s:text(cxp + 32 + gfx.measure(name) + 8, ay2 + (30 - gfx.height()) // 2, size,
               theme.text_dim, nil, "ui")
        attachment_chips[#attachment_chips + 1] = { x = cxp, y = ay2, w = cw, h = 30, a = a }
        cxp = cxp + cw + 8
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

    -- The paper: the page, drawn into a band the paper's size when it moved.
    local px, py, pw, ph = paper_box()

    if not shows_html() then set_message() end

    clamp_scroll()

    local key = ("%s:%d:%d:%d:%s:%d"):format(message.path, pw, ph, scroll,
                                            tostring(shows_html()), message.version or 0)

    if band_for ~= key then
      if band then
        local bw, bh = band:size()

        if bw ~= pw or bh ~= ph then band:free() band = nil end
      end

      band = band or gfx.surface{ w = pw, h = ph }

      if shows_html() and (message.fit or 1) < 1 then
        -- Fitted: painted at the page's own width into a band of its own,
        -- then drawn smaller into the paper, smoothly.
        local f = message.fit
        local cw, ch = math.ceil(pw / f), math.ceil(ph / f)

        if not (message.wide_band and message.wide_band_w == cw and message.wide_band_h == ch) then
          if message.wide_band then message.wide_band:free() end
          message.wide_band = gfx.surface{ w = cw, h = ch }
          message.wide_band_w, message.wide_band_h = cw, ch
        end

        message.wide_band:fill(0, 0, cw, ch, 0xffffffff)
        message.page:ns_paint(message.wide_band, cw, ch, math.floor(scroll / f))
        band:stretch(message.wide_band, 0, 0, cw, ch, 0, 0, pw, ph, nil, true)
      elseif shows_html() then
        -- A page's own ground is white unless it says otherwise, as in a
        -- browser.
        band:fill(0, 0, pw, ph, 0xffffffff)
        message.page:ns_paint(band, pw, ph, scroll)
      else
        band:fill(0, 0, pw, ph, PAPER)

        if message.set then
          drawer:page(message.set, message.set.pages[1], band, SCALE, 0, -scroll, PAPER)
        end
      end

      band_for = key
    end

    s:blit(band, 0, 0, pw, ph, px, py)
    s:frame_round(kx, ky, kw, kh, theme.line_soft, 6)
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
      richtext.paragraph({ style = "Body", runs = { { text = table.concat({ m.from,
        m.to ~= "" and ("to " .. m.to) or nil,
        m.date and clock.relative(m.date, (clock.now() or {}).epoch or m.date) or nil }, " \u{00b7} ") } } },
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

    local how = filetypes.how_to_open(to)

    if not how then
      said = ("Nothing opens a .%s file - Save it instead"):format(tostring(filetypes.kind_of(to) or "?"))
      print("mail: nothing opens " .. a.name)
      return
    end

    print(("mail: opening %s with %s"):format(a.name, how.program))
    fs.send("/Running/wm", { type = "launch", program = how.program, args = how.args, wait = false })
  end

  function attachment_menu(chip)
    local m = win:open_menu(win.origin_x + chip.x, win.origin_y + chip.y + chip.h, {
      { text = "Open", on_choose = function() open_attachment(chip.a) end },
      { text = "Save\u{2026}", on_choose = function() save_attachment(chip.a) end },
    })

    -- Where it opened, for whoever drives Mail from outside.
    if m then
      print(("mail: attachment menu at %d,%d, %d wide, rows of %d"):format(m.x, m.y, m.w, m.row))
    end
  end

  -- The link under a point of the message, HTML or text: its address, or nil.
  function link_at(x, y)
    if not (message and paper_at and pk.inside(paper_at, x, y)) then return nil end

    if shows_html() and message.page then
      local f = message.fit or 1
      local href = message.page:ns_link_at(math.floor((x - paper_at.x) / f),
                                           math.floor((y - paper_at.y + scroll) / f))

      return href and tostring(href):match("^https?:") and tostring(href) or nil
    end

    if message.set then
      local place = pageset.hit(message.set, measure, 1, (x - paper_at.x) / SCALE,
                                (y - paper_at.y + scroll) / SCALE)

      for _, l in ipairs(place and message.links[place.para] or {}) do
        if place.at >= l.from and place.at <= l.to + 1 then return l.url end
      end
    end

    return nil
  end
end
