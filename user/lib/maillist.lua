-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Mail's list (`docs/mailrework.md` R1): a mailbox's rows, newest first,
-- read from the mailbox's index when `maild` has written one and from its
-- folder otherwise; the search; conversations (R4); what a press on a row
-- does - chosen, read, flagged, archived, deleted - and the column drawn.
--
-- One of the files `mail.lua` is made of, each a pane: `mailside.lua`,
-- `maillist.lua`, `mailpane.lua` and `mailsheet.lua`. Each is a function
-- run once with Mail's environment, the table every name of the window
-- lives in (`mail.lua`, *One environment*), so what one pane sets the
-- others read, as when this was one file.

return function(_ENV)

  --------------------------------------------------------------------------
  -- The list: a mailbox's messages, newest first.
  --------------------------------------------------------------------------

  rows = {}                 -- { uid, path }, newest first
  shown = {}                -- `rows` as the search leaves them
  facts = {}                -- path -> attributes, read once
  top = 1                   -- the first row drawn
  chosen = nil              -- the path of the one on the right: a uid
                                  -- is a mailbox's, and a list may hold several
  query = ""
  listing = ""              -- the folder's names, to know it changed
  seeded = {}               -- folder -> true once its index was read

  function facts_of(row)
    local f = facts[row.path]

    if f == nil then
      f = fs.getattr(row.path) or {}
      facts[row.path] = f
    end

    return f
  end

  --
  -- **A mailbox's facts from its index** (`docs/mailrework.md` R4, decision
  -- 4): `maild` keeps a line for each message in the folder's `index`, so a
  -- mailbox of 10,000 opens with one read rather than 10,000 `getattr`s. A
  -- row the index has no line for - a message kept since it was last
  -- written - is asked of its file as before, and a folder with no index,
  -- or one of another version, is read the old way: the files are always
  -- right, and the index is only quicker.
  --
  -- A fact from the index is marked `indexed`: it lacks the start of the
  -- message's text (`words`), which a search asks the file for once.
  --
  mailindex = use("/Kosmos/Libraries/mailindex.lua")
  mailthreads = use("/Kosmos/Libraries/mailthreads.lua")

  function seed_facts(folder)
    local entries = mailindex.read(folder)

    if not entries then return 0 end

    local n = 0

    for _, e in ipairs(entries) do
      local path = ("%s/%d.eml"):format(folder, e.uid)

      if facts[path] == nil then
        e.indexed = true
        facts[path] = e
        n = n + 1
      end
    end

    return n
  end

  function words_of(row)
    local f = facts_of(row)

    if f.indexed and f.words == nil then
      local more = fs.getattr(row.path) or {}

      f.words = more.words or false
    end

    return f.words or nil
  end

  -- **A search looks in what a message says too** (M8): its sender, its
  -- subject, and the start of its text, which `maild` keeps on the file as
  -- `words` - so nothing is read to search, and a mailbox of thousands is
  -- searched as its facts are.
  function matches(row)
    if query == "" then return true end

    local f = facts_of(row)
    local q = query:lower()

    for _, v in ipairs({ f.from, f.from_address, f.subject, f.preview, words_of(row) }) do
      if tostring(v or ""):lower():find(q, 1, true) then return true end
    end

    return false
  end

  -- Searching every mailbox of every account, rather than the one shown:
  -- the All at the end of the field. The Trash and Junk are left out.
  search_all = false
  every_box = nil           -- set below, once the rows can be made

  --
  -- **Conversations** (`docs/mailrework.md` R4): the rows of a mailbox
  -- gathered by the `thread` `maild` keeps on each message. Every row of a
  -- conversation of several carries its count; with `conversations` on, the
  -- list shows each conversation once, at its newest row, and the pane
  -- lists the rest. Grouped only when every row's facts are already known -
  -- from the index - so gathering never costs a `getattr` a message.
  --
  conversations = false
  conversation_of = {}      -- path -> { key, newest, rows, count, unseen }

  function thread_of(row)
    local f = facts[row.path]

    return f and f.thread or row.path
  end

  function gather(list)
    conversation_of = {}

    for _, r in ipairs(list) do
      if facts[r.path] == nil then return false end
    end

    for _, c in ipairs(mailthreads.group(list, thread_of,
                                         function(r) return not facts[r.path].seen end)) do
      for _, r in ipairs(c.rows) do conversation_of[r.path] = c end
    end

    return true
  end

  -- The other messages of the chosen one's conversation, newest first, from
  -- every mailbox of its account - so a reply kept in Sent is in it too. A
  -- mailbox's facts come from its index, read once.
  function conversation_rows(row)
    local f = row and facts[row.path]

    if not (f and f.thread) then return {} end

    local out = {}

    for _, b in ipairs(row.account and row.account.boxes or {}) do
      if b.folder and b.use ~= "trash" and b.use ~= "junk" then
        if not seeded[b.folder] then
          seeded[b.folder] = true
          seed_facts(b.folder)
        end

        local prefix = b.folder .. "/"

        for path, g in pairs(facts) do
          if g.thread == f.thread and path ~= row.path and path:sub(1, #prefix) == prefix
             and not path:find("/", #prefix + 1, true) then
            out[#out + 1] = { path = path, box = b, account = row.account, facts = g,
                              uid = tonumber(path:match("(%d+)%.eml$")) }
          end
        end
      end
    end

    table.sort(out, function(x, y) return (x.facts.date or 0) > (y.facts.date or 0) end)

    return out
  end

  function filter()
    shown = {}

    local from = (search_all and query ~= "" and every_box) and every_box() or rows
    local grouped = gather(from)

    for _, r in ipairs(from) do
      local c = grouped and conversations and conversation_of[r.path]

      if (not c or c.newest == r or query ~= "") and matches(r) then shown[#shown + 1] = r end
    end

    if search_all and query ~= "" then
      table.sort(shown, function(x, y) return (facts_of(x).date or 0) > (facts_of(y).date or 0) end)
    end

    top = math.max(1, math.min(top, #shown))
  end

  --
  -- **Newest first by UID**, which IMAP gives in the order messages arrived:
  -- so a mailbox opens without reading any message's attributes but the
  -- ones on the screen (`docs/mail.md`, "the list file measured at M4").
  --
  -- A mailbox's messages as rows, each knowing its account and its mailbox.
  function box_rows(a, b, out, names_seen)
    local names = fs.list(b.folder) or {}

    if not seeded[b.folder] then
      seeded[b.folder] = true
      seed_facts(b.folder)
    end

    names_seen[#names_seen + 1] = table.concat(names, "\0")

    for _, name in ipairs(names) do
      local uid = tonumber(name:match("^(%d+)%.eml$"))

      if uid then
        out[#out + 1] = { uid = uid, path = b.folder .. "/" .. name, account = a, box = b }
      end
    end
  end

  --
  -- **The mailboxes over every account** (M8, as `docs/mail.html` draws them):
  -- All Inboxes, and Flagged - what is flagged in any mailbox, the Trash and
  -- Junk left out. Neither is a mailbox on a server: each is the list made
  -- again from the folders it gathers.
  --
  VIRTUAL = {
    inboxes = { title = "All Inboxes", label = "All Inboxes", use = "inboxes", virtual = true },
    flagged = { title = "Flagged", label = "Flagged", use = "flagged", virtual = true },
  }

  every_box = function()
    local out, seen = {}, {}

    for _, a in ipairs(accounts) do
      for _, b in ipairs(a.boxes or {}) do
        if b.selectable ~= false and b.use ~= "trash" and b.use ~= "junk" and b.folder then
          box_rows(a, b, out, seen)
        end
      end
    end

    return out
  end

  -- R2: run on the window's worker (`win:ask`), the frame drawing what it
  -- had until the rows come back.
  function read_rows(keep_facts)
    rows = {}

    if not current then
      filter()
      return
    end

    if not keep_facts then facts, seeded = {}, {} end

    local names_seen = {}
    local v = current.box.virtual and current.box.use

    if v == "inboxes" then
      for _, a in ipairs(accounts) do
        local inbox = box_for(a, "inbox")

        if inbox then box_rows(a, inbox, rows, names_seen) end
      end
    elseif v == "flagged" then
      local all = {}

      for _, a in ipairs(accounts) do
        for _, b in ipairs(a.boxes or {}) do
          if b.selectable ~= false and b.use ~= "trash" and b.use ~= "junk" and b.folder then
            box_rows(a, b, all, names_seen)
          end
        end
      end

      for _, r in ipairs(all) do
        if facts_of(r).flagged then rows[#rows + 1] = r end
      end
    else
      box_rows(current.account, current.box, rows, names_seen)
    end

    listing = table.concat(names_seen, "\1")

    -- **Newest first**: by the UID in one mailbox, the order IMAP gives as
    -- messages arrive, which needs no message read; over several mailboxes
    -- by the date each was sent, from its facts.
    if v then
      table.sort(rows, function(x, y)
        local dx, dy = facts_of(x).date or 0, facts_of(y).date or 0

        if dx ~= dy then return dx > dy end
        return x.path > y.path
      end)
    else
      table.sort(rows, function(x, y) return x.uid > y.uid end)
    end

    filter()
  end

  --------------------------------------------------------------------------
  -- What a press does: shown at once, and asked of `maild` after.
  --------------------------------------------------------------------------

  function chosen_row()
    for i, r in ipairs(shown) do
      if r.path == chosen then return r, i end
    end

    return nil
  end

  -- A message read or unread: its own mailbox's count, and the one shown
  -- when that is All Inboxes.
  function counts_change(by, row)
    for _, b in ipairs({ row and row.box, current and current.box }) do
      if b and b.unseen then b.unseen = math.max(0, b.unseen + by) end
    end
  end

  function set_flag(row, flag, on)
    local f = facts_of(row)

    if (f[flag] == true) == on then return end

    f[flag] = on
    fs.setattr(row.path, { [flag] = on })

    if flag == "seen" then counts_change(on and -1 or 1, row) end

    ask{ type = "flag", account = row.account.address, mailbox = row.box.name,
         uids = { row.uid }, flag = flag, on = on }
    print(("mail: %s %d %s"):format(flag, row.uid, on and "on" or "off"))
  end

  function forget_message()
    if message and message.page then message.page:close() end
    if message and message.wide_band then message.wide_band:free() end

    message = nil
    band_for = nil
  end

  function choose(path)
    chosen = path
    scroll = 0
    forget_message()

    local row = chosen_row()

    if not row then return end

    message = read_message(row)
    set_message()

    if message then
      print(("mail: showing %d, %s, from %s"):format(row.uid, message.subject, message.from))

      -- **Only its head is kept** - it came with Load Older - so its body
      -- is asked for now, and the message read again when `maild` says the
      -- file is whole (`look`, mail.lua). R2: onto `win:ask`.
      if facts_of(row).partial and row.box and not row.box.virtual then
        message.partial = true
        ask{ type = "body", account = row.account.address, mailbox = row.box.name, uid = row.uid }
        print(("mail: asked for the body of %d"):format(row.uid))
      end
    end

    -- Read is read the moment it is shown.
    set_flag(row, "seen", true)
  end

  -- Archive or Delete: gone from the list now, the next one shown, and the
  -- server told.
  function take_away(kind)
    local row, i = chosen_row()

    if not row then return end

    if kind == "archive" and not (box_for(row.account, "archive")
                                  or box_for(row.account, "all")) then
      said = "This account has no Archive mailbox"
      return
    end

    if not facts_of(row).seen then counts_change(-1, row) end

    for k, r in ipairs(rows) do
      if r.path == row.path then table.remove(rows, k) break end
    end

    ask{ type = kind, account = row.account.address, mailbox = row.box.name,
         uids = { row.uid } }
    print(("mail: %s %d"):format(kind, row.uid))

    filter()

    local next_row = shown[i] or shown[i - 1]

    if next_row then choose(next_row.path) else chosen, message = nil, nil end
  end

  function open_box(a, b)
    current = { account = a, box = b }
    chosen, message, query, top = nil, nil, "", 1
    read_rows()

    if b.virtual then
      print(("mail: opened %s, %d messages"):format(b.title, #rows))
    else
      ask{ type = "open", account = a.address, mailbox = b.name }
      print(("mail: opened %s of %s, %d messages"):format(b.title, a.address, #rows))
    end

    if shown[1] then choose(shown[1].path) end
  end

  search = { text = "" }
  search_focused = false
  search_scope = {}         -- the All at the field's end
  said_search = nil
  list_rows = {}

  function when_of(epoch)
    if not epoch then return "" end

    local now = (clock.now() or {}).epoch or epoch
    local word = clock.day_word(epoch, now)

    if word == "today" then
      local t = clock.at(epoch)

      return ("%02d:%02d"):format(t.hour, t.min)
    end

    return word == "yesterday" and "Yesterday" or word
  end

  function draw_list(s)
    list_rows = {}

    local x0 = sidebar and SIDE_W or 0
    local y0 = L.head

    s:fill(x0, y0, LIST_W, H - STAT - y0, theme.sunken)
    s:fill(x0 + LIST_W - 1, y0, 1, H - STAT - y0, theme.line_soft)

    -- The mailbox's name, its counts, and the search.
    s:fill(x0, y0, LIST_W - 1, 86, theme.window)
    s:fill(x0, y0 + 85, LIST_W - 1, 1, theme.line_soft)

    local title = current and (current.box.label or current.box.title) or "Mail"
    local line = said ~= "" and said
                 or current and ("%d messages \u{00b7} %d unread"):format(#rows, current.box.unseen or 0)
                 or ""

    s:text(x0 + 12, y0 + 8, ui.fitted(title, LIST_W - 24, "title"), theme.text, nil, "title")
    s:text(x0 + 12, y0 + 8 + gfx.height("title"), ui.fitted(line, LIST_W - 24, "ui"),
           theme.text_dim, nil, "ui")

    search.x, search.y, search.w, search.h = x0 + 12, y0 + 46, LIST_W - 24, 30
    pk.field(s, search, search_focused)

    -- All: the search over every mailbox, lit when it is.
    search_scope.x, search_scope.y = search.x + search.w - 44, search.y + 4
    search_scope.w, search_scope.h = 40, search.h - 8

    if search_all then
      s:fill_round(search_scope.x, search_scope.y, search_scope.w, search_scope.h, theme.accent, 6)
    elseif search_scope.pressed then
      s:fill_round(search_scope.x, search_scope.y, search_scope.w, search_scope.h, theme.line_soft, 6)
    end

    s:text(search_scope.x + (search_scope.w - gfx.measure("All")) // 2,
           search_scope.y + (search_scope.h - gfx.height()) // 2, "All",
           search_all and theme.text_on or theme.text_dim, nil, "ui")

    local where = ("%d,%d all %d,%d"):format(search.x + 60, search.y + search.h // 2,
                                             search_scope.x + 20, search_scope.y + search_scope.h // 2)

    if where ~= said_search then
      said_search = where
      print("mail: search at " .. where)
    end
    pk.icon(s, "search", search.x + 10, search.y + (search.h - 15) // 2, theme.text_dim)

    local tx, ty = search.x + 32, search.y + (search.h - gfx.height()) // 2

    s:text(tx, ty, search.text == "" and "Search" or search.text,
           search.text == "" and theme.text_dim or theme.text, nil, "ui")

    if search_focused then
      s:fill(tx + (search.text == "" and 0 or gfx.measure(search.text)), search.y + 7, 2,
             search.h - 14, theme.accent)
    end

    local y = y0 + 86
    local fits = (H - STAT - y) // ROW_H

    for i = top, math.min(#shown, top + fits) do
      local row = shown[i]
      local f = facts_of(row)
      local on = row.path == chosen
      local unread = not f.seen

      if on then s:fill(x0, y, LIST_W - 1, ROW_H, theme.line_soft) end
      s:fill(x0, y + ROW_H - 1, LIST_W - 1, 1, theme.line_soft)

      if unread then s:disc(x0 + 12, y + 17, 4, theme.accent) end

      local when = when_of(f.date)
      local ww = gfx.measure(when)
      local marks = (f.flagged and 18 or 0) + ((f.attachments or 0) > 0 and 18 or 0)

      s:text(x0 + 24, y + 9, ui.fitted(tostring(f.from or "?"), LIST_W - 50 - ww - marks, "ui"),
             theme.text, nil, unread and "title" or "ui")
      s:text(x0 + LIST_W - 12 - ww, y + 10, when, theme.text_dim, nil, "ui")

      -- A conversation of several says how many, beside the subject.
      local c = conversation_of[row.path]
      local count = c and c.count > 1 and tostring(c.count) or nil
      local cw = count and gfx.measure(count) + 12 or 0

      if count then
        local by = y + 9 + gfx.height("title")

        s:fill_round(x0 + LIST_W - 12 - cw, by, cw, gfx.height("ui"), theme.line_soft, 6)
        s:text(x0 + LIST_W - 6 - cw, by, count, theme.text_dim, nil, "ui")
      end

      local mx = x0 + LIST_W - 16 - ww - marks

      if f.flagged then pk.icon(s, "flagged", mx, y + 10, 0xe5a50a) mx = mx + 18 end
      if (f.attachments or 0) > 0 then pk.icon(s, "attachment", mx, y + 10, theme.text_dim) end

      s:text(x0 + 24, y + 9 + gfx.height("title"), ui.fitted(tostring(f.subject or ""),
             LIST_W - 36 - cw, "ui"), theme.text, nil, "ui")
      s:text(x0 + 24, y + 9 + gfx.height("title") + gfx.height("ui"),
             ui.fitted(tostring(f.preview or ""), LIST_W - 36, "ui"), theme.text_dim, nil, "ui")

      list_rows[#list_rows + 1] = { x = x0, y = y, w = LIST_W - 1, h = ROW_H, path = row.path }
      y = y + ROW_H
    end

    -- **Load Older** (`docs/mailrework.md` R4): a mailbox keeps its newest
    -- messages, and the server says how many it holds. When it holds more,
    -- the list ends in a row that asks `maild` for the next 500 - their
    -- heads, the bodies coming as each is opened.
    load_older = nil

    local more = older_count()

    if more > 0 and query == "" and top + fits > #shown and y + ROW_H <= H - STAT then
      local text = ("Load Older Messages \u{00b7} %d more on the server"):format(more)

      load_older = { x = x0, y = y, w = LIST_W - 1, h = ROW_H }
      s:text(x0 + 24, y + (ROW_H - gfx.height()) // 2, ui.fitted(text, LIST_W - 36, "ui"),
             theme.accent, nil, "ui")

      local at = ("%d,%d %d"):format(x0 + LIST_W // 2, y + ROW_H // 2, more)

      if at ~= said_older then
        said_older = at
        print("mail: load older at " .. at)
      end
    end

    if current and #shown == 0 then
      s:text(x0 + 16, y + 16, query ~= "" and "Nothing matches." or "No messages.",
             theme.text_dim, nil, "ui")
    end
  end

  load_older = nil
  said_older = nil

  -- How many of the shown mailbox's messages the server holds that are not
  -- kept: 0 for a mailbox over several, a POP account's, or one whose
  -- server count `maild` has not published yet.
  function older_count()
    if not current or current.box.virtual then return 0 end

    local on = tonumber(current.box.on_server)

    if not on or (current.account and current.account.kind == "pop3") then return 0 end

    -- Both numbers from the same status, so a message taken away a moment
    -- ago does not show as one more on the server.
    return math.max(0, on - (tonumber(current.box.messages) or #rows))
  end

  -- R2: this request moves onto `win:ask` with the others (`ask`, mail.lua).
  function ask_older()
    if older_count() == 0 then return end

    ask{ type = "older", account = current.account.address, mailbox = current.box.name }
    said = "Loading older messages\u{2026}"
    print("mail: asked for older messages")
  end

  function move_choice(by)
    local _, i = chosen_row()

    i = (i or 0) + by

    if shown[i] then
      choose(shown[i].path)

      local fits = (H - STAT - L.head - 86) // ROW_H

      if i < top then top = i end
      if i >= top + fits then top = i - fits + 1 end
    end
  end
end
