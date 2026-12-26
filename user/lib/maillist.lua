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

    if not entries then return nil end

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

    for _, v in ipairs({ f.from, who_is("", f.from_address), f.from_address, f.subject, f.preview, words_of(row) }) do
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
  -- from the index - so gathering never costs a `getattr` a message. On
  -- unless By Message is ticked, as `mailrework.html` draws the list.
  --
  conversations = (prefs.read("mail") or {}).conversations ~= false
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
        if not seeded[b.folder] and seed_facts(b.folder) then seeded[b.folder] = true end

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
  -- A mailbox's messages as rows, each knowing its account and its mailbox:
  -- from its folder's names as the worker last read them (`listings`), and
  -- read here only for a folder it has not read yet - a search over all
  -- mail typed before the worker came back.
  listings = {}             -- folder -> its names, as the worker read them

  function box_rows(a, b, out, names_seen)
    local names = listings[b.folder]

    if not names then
      names = fs.list(b.folder) or {}
      listings[b.folder] = names

      -- Listed here, the worker not asked yet: its index read here too.
      -- A folder the worker listed is the worker's to seed - marking it
      -- here, as the rows were made after every read, kept the index
      -- `maild` writes with the first messages from ever being asked for,
      -- and a hundred messages came in one by one (x86-mail-10, when the
      -- window's first read beat `maild`'s first index).
      if not seeded[b.folder] and seed_facts(b.folder) then seeded[b.folder] = true end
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

  -- The folders the mailbox shown gathers: one, or every Inbox for All
  -- Inboxes, or every mailbox but the Trash and Junk for Flagged.
  function folders_shown()
    local out = {}
    local v = current and current.box.virtual and current.box.use

    if not current then return out end

    if v == "inboxes" then
      for _, a in ipairs(accounts) do
        local inbox = box_for(a, "inbox")

        if inbox and inbox.folder then out[#out + 1] = { a, inbox } end
      end
    elseif v == "flagged" then
      for _, a in ipairs(accounts) do
        for _, b in ipairs(a.boxes or {}) do
          if b.selectable ~= false and b.use ~= "trash" and b.use ~= "junk" and b.folder then
            out[#out + 1] = { a, b }
          end
        end
      end
    elseif current.box.folder then
      out[1] = { current.account, current.box }
    end

    return out
  end

  -- The rows of the mailbox shown, made from `listings` and the facts the
  -- index seeded: nothing here asks a server.
  function make_rows()
    rows = {}

    if not current then
      filter()
      return
    end

    local names_seen = {}
    local v = current.box.virtual and current.box.use

    if v == "flagged" then
      local all = {}

      for _, ab in ipairs(folders_shown()) do box_rows(ab[1], ab[2], all, names_seen) end

      for _, r in ipairs(all) do
        if facts_of(r).flagged then rows[#rows + 1] = r end
      end
    else
      for _, ab in ipairs(folders_shown()) do box_rows(ab[1], ab[2], rows, names_seen) end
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

  --
  -- **A mailbox opened on the window's worker** (`docs/mailrework.md` R2,
  -- `win:ask`): its folders listed, and the index of each not read before,
  -- in one job off this thread; the rows are made when the answer comes, and
  -- until then the list shows what it had. `done` is called with the rows
  -- made. An answer to an older ask - a mailbox left before its rows came -
  -- is dropped.
  --
  READ_FOLDERS = [[
local a = ...
local mailindex = use("/Kosmos/Libraries/mailindex.lua")
local out = {}

for _, f in ipairs(a.folders) do
  local index = false

  if a.seed[f] then index = mailindex.read(f) or false end

  out[#out + 1] = { folder = f, names = fs.list(f) or {}, index = index }
end

return out
]]

  rows_asked = 0
  rows_waiting = {}         -- what to do when the rows come, oldest first
  newest_wanted = false     -- a mailbox just opened, its newest to be chosen

  -- Which mailbox is shown, as a word: `current` is a new table each time
  -- `maild`'s status is read, and the mailbox is the same one.
  function shown_key()
    if not current then return "" end

    return ("%s\0%s"):format(current.account and current.account.address or "",
                              tostring(current.box.virtual and current.box.use or current.box.name))
  end

  --
  -- **One read of the mailbox in flight at a time.** A look at `maild`'s
  -- status every half second asked again, and only the newest ask's answer
  -- was taken - so with a worker slower than half a second, under a gate's
  -- load, every answer was overtaken before it came and the list was never
  -- shown (x86-mail-10: a window opened before `maild` kept the Inbox, and
  -- its hundred messages never appeared). Now a read asked for while one is
  -- out is remembered, and asked once the answer is in - which is taken
  -- first, when it is the shown mailbox's; an answer for a mailbox no
  -- longer shown is put aside for a read of the one that is.
  --
  local reading, again = false, false

  local function ask_rows()
    local folders, seed = {}, {}

    for _, ab in ipairs(folders_shown()) do
      local f = ab[2].folder

      folders[#folders + 1] = f
      if not seeded[f] then seed[f] = true end
    end

    reading, again = true, false
    rows_asked = rows_asked + 1

    local key = shown_key()

    win:ask(READ_FOLDERS, { folders = folders, seed = seed }, function(answer, why)
      reading = false

      if key ~= shown_key() then
        ask_rows()
        return
      end

      if not answer then
        print("mail: the mailbox was not read: " .. tostring(why))
        answer = {}
      end

      for _, got in ipairs(answer) do
        listings[got.folder] = got.names

        if got.index and not seeded[got.folder] then
          seeded[got.folder] = true

          for _, e in ipairs(got.index) do
            local path = ("%s/%d.eml"):format(got.folder, e.uid)

            if facts[path] == nil then
              e.indexed = true
              facts[path] = e
            end
          end
        end

        -- No index yet: not seeded, so the next read asks for it again, and
        -- the messages are read one by one until it comes. A folder marked
        -- seeded without one - empty, or caught while `maild` was keeping
        -- its first hundred - never took the index written after
        -- (x86-mail-10).
      end

      make_rows()

      if newest_wanted and shown[1] and not chosen then choose(shown[1].path) end

      local waiting = rows_waiting

      rows_waiting = {}

      for _, fn in ipairs(waiting) do fn() end

      -- Taken, since it is this mailbox's; and read once more when
      -- something asked while it was out, which the next answer will show.
      if again and not reading then ask_rows() end
    end, "mailbox")
  end

  function read_rows(keep_facts, done)
    if not keep_facts then facts, seeded, listings, rows_waiting = {}, {}, {}, {} end

    if not current then
      rows = {}
      filter()
      if done then done() end
      return
    end

    if done then rows_waiting[#rows_waiting + 1] = done end

    if reading then
      again = true
      return
    end

    ask_rows()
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
    message = nil
    band_for = nil
    -- Where a message's buttons are is said again for the next one, even
    -- at the same place: a suite clicking the second message waits for
    -- its Load Pictures, which the newest chosen first may have put there
    -- already (x86-mail-3, 3 December 2026).
    said_at = {}
  end

  function choose(path)
    chosen = path
    newest_wanted = false
    scroll = 0
    forget_message()

    local row, i = chosen_row()

    if not row then return end

    -- The one shown is the one chosen, alone.
    if picked:count() ~= 1 or not picked:has(row) then
      picked:only(shown, i)
      said_picked = nil
    end

    message = read_message(row)
    set_message()

    if message then
      print(("mail: showing %d, %s, from %s"):format(row.uid, message.subject, message.from))

      -- **Only its head is kept** - it came with Load Older - so its body
      -- is asked for now - on the worker, as every request to `maild` is
      -- (`send_asked`, mail.lua) - and the message read again when `maild`
      -- says the file is whole (`look`, mail.lua).
      if facts_of(row).partial and row.box and not row.box.virtual then
        message.partial = true
        ask{ type = "body", account = row.account.address, mailbox = row.box.name, uid = row.uid }
        print(("mail: asked for the body of %d"):format(row.uid))
      end
    end

    -- Read when it is shown, a while after, or only when the person says
    -- (Mail Settings, Reading).
    local after = tonumber((prefs.read("mail") or {}).read_after) or 0

    read_due = nil

    if after == 0 then
      set_flag(row, "seen", true)
    elseif after > 0 and not facts_of(row).seen then
      read_due = { path = path, at = sys.ticks() + after * counter_hz }
    end
  end

  -- The message on show marked read once it has been there long enough.
  function read_when_due()
    if not read_due or sys.ticks() < read_due.at then return end

    local row = chosen_row()

    if row and row.path == read_due.path then
      set_flag(row, "seen", true)
      win.dirty = true
    end
    read_due = nil
  end

  --------------------------------------------------------------------------
  -- **Several chosen** (`docs/mailrework.md` R3): Shift and Control with a
  -- press, Shift with the arrows, Control-A - the rules `ui.list` has,
  -- from the one copy of them (`ui.list_choice`), until this list is a
  -- `ui.list` itself (R1). `chosen` stays the row the keyboard is on and
  -- the one the reading pane shows; `picked` is every row chosen, and with
  -- more than one the pane says how many and every tool acts on all of
  -- them.
  --------------------------------------------------------------------------

  picked = ui.list_choice(function(r) return r.path end)
  said_picked = nil

  -- What a tool acts on: every chosen message when several are, and the one
  -- shown otherwise.
  function targets()
    if picked:count() > 1 then return picked:list(shown) end

    local row = chosen_row()

    return row and { row } or {}
  end

  function several() return picked:count() > 1 end

  -- The set changed by a press or a key: the pane shows the one when there
  -- is one, and how many when there are several.
  function picked_changed()
    local n = picked:count()

    if n == 1 then
      local row = picked:list(shown)[1]

      if row and row.path ~= chosen then choose(row.path) end
    elseif n > 1 then
      local at = shown[picked.cursor or 0]

      chosen = at and at.path or chosen
      forget_message()
    end

    if n ~= said_picked then
      said_picked = n
      if n > 1 then print(("mail: chosen %d"):format(n)) end
    end
  end

  -- **One request a mailbox**: the chosen rows by the mailbox each is in,
  -- so 200 moved from the Inbox are one request with 200 UIDs, and one
  -- `UID MOVE` at the server. A mailbox over several (All Inboxes) is not
  -- one on a server; each row knows its own.
  function by_box(list)
    local groups, order = {}, {}

    for _, r in ipairs(list) do
      if r.account and r.box and not r.box.virtual then
        local key = r.account.address .. "\0" .. r.box.name
        local g = groups[key]

        if not g then
          g = { account = r.account, box = r.box, rows = {}, uids = {} }
          groups[key] = g
          order[#order + 1] = g
        end

        g.rows[#g.rows + 1] = r
        g.uids[#g.uids + 1] = r.uid
      end
    end

    return order
  end

  -- A flag on every chosen message: on unless every one has it already, as
  -- Mail on the Mac does it.
  function flag_chosen(flag)
    local list = targets()

    if #list == 1 then return set_flag(list[1], flag, not facts_of(list[1])[flag]) end

    local on = false

    for _, r in ipairs(list) do
      if not facts_of(r)[flag] then on = true break end
    end

    for _, g in ipairs(by_box(list)) do
      local uids = {}

      for _, r in ipairs(g.rows) do
        local f = facts_of(r)

        if (f[flag] == true) ~= on then
          f[flag] = on
          fs.setattr(r.path, { [flag] = on })
          if flag == "seen" then counts_change(on and -1 or 1, r) end
          uids[#uids + 1] = r.uid
        end
      end

      if #uids > 0 then
        ask{ type = "flag", account = g.account.address, mailbox = g.box.name,
             uids = uids, flag = flag, on = on }
      end
    end

    print(("mail: %s %d messages %s"):format(flag, #list, on and "on" or "off"))
  end

  --
  -- Where each kind sends a message, in its account: nil when it stays in
  -- its mailbox (a message marked junk in an account with no Junk mailbox
  -- keeps its place and gains the keyword), false when it cannot be done.
  --
  function destination(kind, a, b, to)
    if kind == "archive" then
      local d = box_for(a, "archive") or box_for(a, "all")

      return d or false
    elseif kind == "delete" then
      return box_for(a, "trash") or b
    elseif kind == "junk" then
      return box_for(a, "junk")
    elseif kind == "notjunk" then
      return b.use == "junk" and box_for(a, "inbox") or nil
    elseif kind == "move" then
      return box_of(a, to) or false
    end

    return false
  end

  --
  -- **Archive, Delete, Junk, Not Junk and Move To**, on every message the
  -- tool acts on: gone from the list now when it leaves the mailbox, the
  -- next one shown, and `maild` asked once a mailbox. `to` is Move To's
  -- mailbox, by its name on the server; messages move only within their
  -- own account.
  --
  function take_away(kind, to)
    local list = targets()

    if #list == 0 then return end

    local _, first = chosen_row()
    local gone, asked = {}, 0

    for _, g in ipairs(by_box(list)) do
      local d = destination(kind, g.account, g.box, to)

      if d == false then
        said = kind == "archive" and "This account has no Archive mailbox"
               or ("%s has no mailbox called %s"):format(g.account.address, tostring(to))
      elseif not (kind == "move" and d == g.box) then
        local leaves = d ~= nil and d ~= g.box or kind == "delete"

        for _, r in ipairs(g.rows) do
          if leaves then
            if not facts_of(r).seen then counts_change(-1, r) end
            gone[r.path] = true
          end

          if kind == "junk" or kind == "notjunk" then
            local f = facts_of(r)

            f.junk = kind == "junk"
          end
        end

        ask{ type = kind, account = g.account.address, mailbox = g.box.name, uids = g.uids,
             to = kind == "move" and d.name or nil }
        asked = asked + 1
      end
    end

    if asked == 0 then return end

    if #list == 1 then
      print(("mail: %s %d"):format(kind, list[1].uid))
    else
      print(("mail: %s %d messages%s"):format(kind, #list, to and (" to " .. to) or ""))
    end

    if not next(gone) then return end

    local kept = {}

    for _, r in ipairs(rows) do
      if not gone[r.path] then kept[#kept + 1] = r end
    end

    rows = kept

    -- The first of them by the list's order, for where the next one is.
    for i, r in ipairs(shown) do
      if gone[r.path] then first = math.min(first or i, i) end
    end

    filter()
    picked:clear()

    local next_row = shown[first or 1] or shown[(first or 1) - 1]

    if next_row then choose(next_row.path) else chosen, message = nil, nil end
  end

  -- Move To: the mailboxes of the account the chosen messages are in, but
  -- the one they are in - as a menu's items, for the right button, the
  -- key and the published `menu/Move To/...`.
  -- The mailboxes the chosen messages can go to: their account's, but the
  -- one they are in.
  function move_targets()
    local first = targets()[1]
    local out = {}

    if not (first and first.account) then return out, nil end

    for _, b in ipairs(first.account.boxes or {}) do
      if b.name ~= (first.box and first.box.name) and b.selectable ~= false then out[#out + 1] = b end
    end

    return out, first.account
  end

  -- Move To's menu as the drawing has it: the account as a heading, its
  -- mailboxes indented as in the column, and Choose by Name... at the foot.
  function move_items()
    local boxes, a = move_targets()
    local items = {}

    if not a then return items end

    items[#items + 1] = { text = tostring(a.name or a.address), heading = true }

    for _, b in ipairs(boxes) do
      items[#items + 1] = { text = ("  "):rep(math.min(3, b.depth or 0)) .. tostring(b.label),
                            on_choose = function() take_away("move", b.name) end }
    end

    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Choose by Name\u{2026}", hint = "Ctrl Shift M",
                          on_choose = function() open_chooser() end }
    return items
  end

  --
  -- **Choose by Name** (Control-Shift-M): a small sheet whose field narrows
  -- the mailboxes as it is typed, as the drawing's Move To ends in. The
  -- arrows go through what is left, Return moves the chosen messages to
  -- the one lit, Escape closes it.
  --
  chooser = nil

  function open_chooser()
    if #targets() == 0 then return end

    -- Its field is the kit's (`pk.textfield`): the words can be chosen,
    -- copied and pasted as in any other.
    chooser = { edit = pk.textfield{ hint = "Mailbox", icon = "search" }, lit = 1 }
    print("mail: choose a mailbox by name")
  end

  function chooser_boxes()
    local out = {}
    local want = chooser.edit.text:lower()

    for _, b in ipairs((move_targets())) do
      if want == "" or tostring(b.label):lower():find(want, 1, true) then out[#out + 1] = b end
    end

    return out
  end

  function chooser_move(b)
    chooser = nil

    if b then
      print("mail: chosen by name, " .. tostring(b.label))
      take_away("move", b.name)
    end
  end

  function chooser_key(k, mods, c)
    local found = chooser_boxes()

    if k == keys.ESCAPE then
      chooser = nil
    elseif k == keys.ENTER or k == 10 then
      chooser_move(found[chooser.lit])
    elseif k == keys.DOWN then
      chooser.lit = math.min(#found, chooser.lit + 1)
    elseif k == keys.UP then
      chooser.lit = math.max(1, chooser.lit - 1)
    else
      local was = chooser.edit.text

      if not chooser.edit:key(c) then return false end
      if chooser.edit.text ~= was then chooser.lit = 1 end
    end

    return true
  end

  chooser_rows = {}

  function draw_chooser(s)
    chooser_rows = {}

    if not chooser then return end

    s:fill(0, L.head, W, H - L.head, theme.mix(theme.window, theme.text, 120))

    local found = chooser_boxes()
    local shown_n = math.min(8, #found)
    local cw = 360
    local ch = 16 + gfx.height("title") + 12 + 30 + 10 + math.max(1, shown_n) * 30 + 14
    local cx, cy = (W - cw) // 2, L.head + 60

    s:fill_round(cx, cy, cw, ch, theme.window, theme.radius.window)
    s:frame_round(cx, cy, cw, ch, theme.line_soft, theme.radius.window)
    s:text(cx + 18, cy + 16, ("Move %s To"):format(several() and picked:count() .. " Messages" or "Message"),
           theme.text, nil, "title")

    local box = { x = cx + 18, y = cy + 16 + gfx.height("title") + 12, w = cw - 36, h = 30 }

    local e = chooser.edit

    e.x, e.y, e.w, e.h = box.x, box.y, box.w, box.h
    e:draw(s, true)

    local y = box.y + 30 + 10

    if #found == 0 then
      s:text(cx + 18, y + (30 - gfx.height()) // 2, "No mailbox by that name.", theme.text_dim, nil, "ui")
    end

    for i = 1, shown_n do
      local b = found[i]
      local on = i == chooser.lit

      if on then s:fill_round(cx + 10, y, cw - 20, 30, theme.accent, 7) end

      pk.icon(s, USE_ICON[b.use] or "folder", cx + 20, y + (30 - 15) // 2,
              on and theme.text_on or theme.text_dim)
      s:text(cx + 20 + 15 + 10, y + (30 - gfx.height()) // 2, ui.fitted(tostring(b.label), cw - 80, "ui"),
             on and theme.text_on or theme.text, nil, "ui")
      chooser_rows[#chooser_rows + 1] = { x = cx + 10, y = y, w = cw - 20, h = 30, box = b }
      y = y + 30
    end
  end

  function press_chooser(x, y, mods)
    if chooser.edit:press(x, y, mods) then
      field_held = chooser.edit
      return
    end

    for _, r in ipairs(chooser_rows) do
      if pk.inside(r, x, y) then
        chooser_move(r.box)
        return
      end
    end

    chooser = nil               -- a press beside it closes it
  end

  -- What the right button offers on a message, and the keys beside each
  -- (`uireview.md` rule 7).
  function message_items()
    local list = targets()
    local row = list[1]

    if not row then return {} end

    local f = facts_of(row)
    local junk_box = row.box and row.box.use == "junk"
    local one = #list == 1

    local items = {
      { text = "Reply", hint = "Ctrl R", disabled = not one, on_choose = function() write_answer("reply") end },
      { text = "Reply All", hint = "Ctrl Shift R", disabled = not one,
        on_choose = function() write_answer("replyall") end },
      { text = "Forward", hint = "Ctrl Shift F", disabled = not one,
        on_choose = function() write_answer("forward") end },
      { separator = true },
      { text = f.seen and "Mark as Unread" or "Mark as Read", hint = "Ctrl Shift U",
        on_choose = function() flag_chosen("seen") end },
      { text = f.flagged and "Unflag" or "Flag", hint = "Ctrl Shift L",
        on_choose = function() flag_chosen("flagged") end },
      { text = "Move To", submenu = move_items() },
      { text = "Archive", hint = "Ctrl Shift A", on_choose = function() take_away("archive") end },
      { text = junk_box and "Not Junk" or "Junk", hint = "Ctrl Shift J",
        on_choose = function() take_away(junk_box and "notjunk" or "junk") end },
      { text = "Move to Trash", hint = "Delete", on_choose = function() take_away("delete") end },
    }

    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Save as PDF\u{2026}", disabled = not one,
                          on_choose = function() save_as_pdf() end }

    if one and f.from_address then
      items[#items + 1] = { text = contact_of(f.from_address) and "Show Contact" or "Add to Contacts\u{2026}",
                            on_choose = function()
                              open_card({ name = tostring(f.from or ""), address = f.from_address })
                            end }
      items[#items + 1] = { text = "Copy Address", on_choose = function()
                              local ok = pcall(wmproto.copy, tostring(f.from_address))

                              print("mail: copied the address" .. (ok and "" or ", not"))
                            end }
    end

    return items
  end

  -- The menu at a point of the window.
  function menu_at(x, y, items, what)
    if #items == 0 then return end

    local m = win:open_menu(win.origin_x + x, win.origin_y + y, items)

    if m then print(("mail: %s menu at %d,%d, %d wide, rows of %d"):format(what, m.x, m.y, m.w, m.row)) end
  end

  -- The right button on the list: the row under it chosen first when it
  -- was not among those chosen, then the message's menu.
  function context_on_list(x, y)
    for _, r in ipairs(list_rows) do
      if pk.inside(r, x, y) then
        local n

        for i, s_ in ipairs(shown) do
          if s_.path == r.path then n = i break end
        end

        if n and not picked:has(shown[n]) then
          choose(shown[n].path)
        end

        menu_at(x, y, message_items(), "message")
        return true
      end
    end

    return false
  end

  -- A press on a row, with the modifiers held: alone, Control to add or
  -- take away, Shift to reach. A plain press on one of several chosen
  -- waits for the release, as it may be a drag of all of them.
  list_held = nil

  function press_row(r, x, y, mods)
    local n

    for i, s_ in ipairs(shown) do
      if s_.path == r.path then n = i break end
    end

    if not n then return end

    mods = mods or 0
    list_held = { x = x, y = y, n = n, path = r.path }

    if mods ~= 0 then
      picked:press(shown, n, mods)
      picked_changed()
      return
    end

    if several() and picked:has(shown[n]) then
      list_held.alone = true
      return
    end

    choose(r.path)

    -- A draft is written on, not read.
    local row = chosen_row()

    if row and row.box.use == "drafts" then write_draft(row) end
  end

  -- The pointer moving with the button down: a drag of the chosen messages,
  -- once it has gone four pixels.
  function drag_rows(x, y)
    local h = list_held

    if not h or h.dragging then return false end
    if math.abs(x - h.x) < 4 and math.abs(y - h.y) < 4 then return false end

    h.dragging = true

    local list = targets()
    local paths = {}

    for i, r in ipairs(list) do paths[i] = r.path end

    local label = #list == 1 and tostring(facts_of(list[1]).subject or "1 message")
                  or ("%d messages"):format(#list)

    if #label > 24 then label = label:sub(1, 23) .. "~" end

    ui.drag(win, "mail", table.concat(paths, "\n"), label)
    print(("mail: dragging %d"):format(#list))
    return true
  end

  function release_rows()
    local h = list_held

    list_held = nil

    if h and h.alone and not h.dragging then
      picked:only(shown, h.n)
      picked_changed()
      return true
    end

    return h ~= nil
  end

  -- Messages dropped on a mailbox in the column: moved there, those of its
  -- account. True when any were.
  function dropped_on_box(payload, a, b)
    if not (a and b) or b.virtual then return false end

    local want = {}

    for path in tostring(payload or ""):gmatch("[^\n]+") do want[path] = true end

    local list = {}

    for _, r in ipairs(shown) do
      if want[r.path] and r.account and r.account.address == a.address then list[#list + 1] = r end
    end

    if #list == 0 then return false end

    picked:clear()

    for i, r in ipairs(shown) do
      if want[r.path] then picked:toggle(shown, i) end
    end

    take_away("move", b.name)
    return true
  end

  function open_box(a, b)
    current = { account = a, box = b }
    chosen, message, query, top = nil, nil, "", 1
    picked:clear()
    rows, shown = {}, {}

    if not b.virtual then ask{ type = "open", account = a.address, mailbox = b.name } end

    -- Said once the rows have come from the worker; and the newest chosen
    -- when the first of them come, by this read or a later one - a mailbox
    -- opened before `maild` had kept it chose nothing when its messages
    -- arrived, and the message menu had nothing to act on (x86-mail-10).
    newest_wanted = true

    read_rows(false, function()
      if b.virtual then
        print(("mail: opened %s, %d messages"):format(b.title, #rows))
      else
        print(("mail: opened %s of %s, %d messages"):format(b.title, a.address, #rows))
      end
    end)
  end

  -- The search's field: the kit's (`pk.textfield`), All kept at its end.
  search = pk.textfield{ hint = "Search", icon = "search", right = 48 }
  field_held = nil          -- the field a press began in, while it is held
  search_focused = false
  search_scope = {}         -- the All at the field's end
  LIST_HEAD = 46            -- the list's own head: the mailbox and its counts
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

  --
  -- **Who a row is from**: a message's sender, and a conversation's people
  -- as the drawing names them - the newest one's sender in full, the others
  -- by their first names, and "you" for a message of this account's own,
  -- "Tomás Ferreira, Ana, you".
  --
  function people_of(row, c)
    local f = facts_of(row)

    if not (c and c.count > 1) then return who_is(tostring(f.from or "?"), f.from_address) end

    local mine = {}

    for _, a in ipairs(own_addresses()) do mine[tostring(a):lower()] = true end

    local names, seen, you = {}, {}, false
    local list = {}

    for _, r in ipairs(c.rows) do list[#list + 1] = r end
    table.sort(list, function(x, y) return (facts_of(x).date or 0) > (facts_of(y).date or 0) end)

    for _, r in ipairs(list) do
      local g = facts_of(r)
      local addr = tostring(g.from_address or ""):lower()

      if mine[addr] then
        you = true
      elseif not seen[addr ~= "" and addr or tostring(g.from)] then
        seen[addr ~= "" and addr or tostring(g.from)] = true

        local name = who_is(tostring(g.from or "?"), g.from_address)

        names[#names + 1] = #names == 0 and name or (name:match("^(%S+)") or name)
      end
    end

    if you then names[#names + 1] = "you" end

    return #names > 0 and table.concat(names, ", ") or tostring(f.from or "?")
  end

  --
  -- **The search, in the header** (`hig.md` 3.5): at the left of the tools,
  -- where `place_controls` put it, with All at its end searching every
  -- mailbox. It was at the top of the list until 0.12.234.
  --
  function draw_search(s)
    search:draw(s, search_focused)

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
  end

  function draw_list(s)
    list_rows = {}

    local x0 = sidebar and SIDE_W or 0
    local y0 = L.head

    s:fill(x0, y0, LIST_W, H - STAT - y0, theme.sunken)
    s:fill(x0 + LIST_W - 1, y0, 1, H - STAT - y0, theme.line_soft)

    -- The mailbox's name and its counts. The search is the header's
    -- (`hig.md` 3.5, `mailrework.html`), drawn by `draw_search`.
    s:fill(x0, y0, LIST_W - 1, LIST_HEAD, theme.window)
    s:fill(x0, y0 + LIST_HEAD - 1, LIST_W - 1, 1, theme.line_soft)

    local title = current and (current.box.label or current.box.title) or "Mail"
    -- How many rows the list holds, by what a row is: the unread are the
    -- status bar's to say, as the drawing has it.
    local line = said ~= "" and said
                 or current and ("%d %s"):format(#shown, conversations and query == ""
                                                 and (#shown == 1 and "conversation" or "conversations")
                                                 or (#shown == 1 and "message" or "messages"))
                 or ""

    s:text(x0 + 12, y0 + 8, ui.fitted(title, LIST_W - 24, "title"), theme.text, nil, "title")
    s:text(x0 + 12, y0 + 8 + gfx.height("title"), ui.fitted(line, LIST_W - 24, "ui"),
           theme.text_dim, nil, "ui")

    local y = y0 + LIST_HEAD
    local fits = (H - STAT - y) // ROW_H

    for i = top, math.min(#shown, top + fits) do
      local row = shown[i]
      local f = facts_of(row)
      local on = row.path == chosen or picked:has(row)
      local unread = not f.seen

      -- A chosen row on the accent, its words in the colour that reads on
      -- it, as the drawing chooses one and several alike.
      local ink = on and theme.text_on or theme.text
      local dim = on and theme.mix(theme.text_on, theme.accent, 250) or theme.text_dim

      if on then s:fill(x0, y, LIST_W - 1, ROW_H, theme.accent) end
      s:fill(x0, y + ROW_H - 1, LIST_W - 1, 1, theme.line_soft)

      if unread then s:disc(x0 + 12, y + 17, 4, on and theme.text_on or theme.accent) end

      local when = when_of(f.date)
      local ww = gfx.measure(when)
      local marks = (f.flagged and 18 or 0) + ((f.attachments or 0) > 0 and 18 or 0)

      local c = conversation_of[row.path]

      s:text(x0 + 24, y + 9, ui.fitted(people_of(row, c), LIST_W - 50 - ww - marks, "ui"),
             ink, nil, unread and "title" or "ui")
      s:text(x0 + LIST_W - 12 - ww, y + 10, when, dim, nil, "ui")

      local mx = x0 + LIST_W - 16 - ww - marks

      if f.flagged then pk.icon(s, "flagged", mx, y + 10, on and theme.text_on or 0xe5a50a) mx = mx + 18 end
      if (f.attachments or 0) > 0 then pk.icon(s, "attachment", mx, y + 10, dim) end

      -- A conversation of several says how many, in a pill just after its
      -- subject.
      local count = c and c.count > 1 and tostring(c.count) or nil
      local cw = count and gfx.measure(count) + 12 or 0
      local sy = y + 9 + gfx.height("title")
      local subject = ui.fitted(tostring(f.subject or ""), LIST_W - 36 - (count and cw + 6 or 0), "ui")

      s:text(x0 + 24, sy, subject, ink, nil, "ui")

      if count then
        local px = x0 + 24 + gfx.measure(subject) + 6

        s:fill_round(px, sy, cw, gfx.height("ui"), on and theme.mix(theme.text_on, theme.accent, 700)
                     or theme.line_soft, 6)
        s:text(px + 6, sy, count, dim, nil, "ui")
      end

      s:text(x0 + 24, sy + gfx.height("ui"),
             ui.fitted(tostring(f.preview or ""), LIST_W - 36, "ui"), dim, nil, "ui")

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

  -- Asked on the worker with every other request (`send_asked`, mail.lua).
  function ask_older()
    if older_count() == 0 then return end

    ask{ type = "older", account = current.account.address, mailbox = current.box.name }
    said = "Loading older messages\u{2026}"
    print("mail: asked for older messages")
  end

  -- The arrows: the next row alone, or with Shift the set stretched to it.
  function move_choice(by, mods)
    local _, i = chosen_row()

    if (mods or 0) & keys.SHIFT ~= 0 and shown[1] then
      if not picked.cursor then picked.cursor = i end

      picked:move(shown, by, keys.SHIFT)
      picked_changed()
      i = picked.cursor
    else
      i = (i or 0) + by

      if not shown[i] then return end

      choose(shown[i].path)
    end

    local fits = (H - STAT - L.head - LIST_HEAD) // ROW_H

    if i < top then top = i end
    if i >= top + fits then top = i - fits + 1 end
  end

  function choose_every()
    if #shown == 0 then return end

    picked:all(shown)
    picked_changed()
  end
end
