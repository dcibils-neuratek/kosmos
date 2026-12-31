-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs keyring-mail
-- kosmos: folders Mail, Preferences/mail read, Preferences/mailrules read
-- maild: Mail's half that runs without the window (`docs/mail.md` M3).
--
--   maild                 every account in /Home/Mail, kept, until stopped
--   maild &               the same, in the background - as the desktop runs it
--   maild --once          every account brought up to date once, and ended
--
-- **What it does**, for each account `/Home/Mail/<address>/account` names:
-- signs in to its IMAP server with the password the keyring keeps for it
-- (never written anywhere else, and held only for the sign-in), lists its
-- mailboxes into `mailboxes`, brings the Inbox up to date - each message a
-- file, `INBOX/<uid>.eml`, its facts as attributes the list shows without
-- opening it - and then holds the Inbox open with IDLE, fetching what
-- arrives and saying each message in a notification. When the connection
-- goes, it signs in again and catches up from where it was, by CONDSTORE,
-- rather than fetching everything.
--
-- **Nothing waits on one account**: each is a coroutine stepped when its
-- connection has news, and one loop waits on every connection at once
-- (`fs.poll`), answering `/Running/maild` between - `{ type = "status" }`
-- for what each account is doing, `{ type = "sync" }` to look now. It is
-- Mail's own name, in tables, as an application's is (`docs/mail.md`).
--
-- An account is a table:
--
--   { address = "lena@example.com", name = "Lena Moreau",
--     imap = { host = "imap.example.com", port = 993 },
--     smtp = { host = "smtp.example.com", port = 587 },
--     certificate = "/Home/ca.der",     an authority of its own, a test's
--     tls_name = "imap.example.com" }   the name its certificate is for
--
-- and its password is the keyring's, under `imap://<host>:<port>` and the
-- address: `mailpass keep imap://imap.example.com:993 lena@example.com ...`.
--
-- **A POP3 account** has `pop3 = { host, port = 995 }` where `imap` would
-- be, and its password under `pop3://<host>:<port>`. POP3 has one maildrop
-- and no flags, so such an account is two folders kept here - its Inbox,
-- fetched, and a Sent of what was sent from it - and a look every two
-- minutes, signed out between: a POP3 server locks the maildrop while
-- somebody is in it. Mail stays on the server, as Gmail's POP keeps it,
-- until it is deleted here.
--
-- **A mailbox's index** (`docs/mailrework.md` R4, decision 4): beside each
-- folder's messages, `index`, a line for each one kept - what the list
-- draws and its conversation - kept here as messages come, go and change,
-- and written once a look (`mailindex.lua`). The window opens a mailbox of
-- 10,000 with one read of it rather than a `getattr` for each message.
-- Each message's conversation is worked out once, when it is kept, and
-- kept as its `thread` attribute and in its line (`mailthreads.lua`).
--
-- **Older mail when it is asked for** (Load Older, decision 8): the window
-- asks `{ type = "older", account, mailbox }`, and the next 500 older
-- messages are kept by their heads alone, `partial` on each; a body is
-- fetched when the window opens one (`{ type = "body", ... }`).
--
-- **An account signed in with OAuth 2** (R6) says so in its file -
-- `auth = "oauth", provider = "google"` - and its refresh token is the
-- keyring's, under `oauth://google`; the access token is asked for with it,
-- held here in memory for its hour, and asked for again when a server
-- refuses it (`oauth.lua`).

local imap = use("/Kosmos/Libraries/imap.lua")
local mailnames = use("/Kosmos/Libraries/mailnames.lua")
local pop3 = use("/Kosmos/Libraries/pop3.lua")
local smtp = use("/Kosmos/Libraries/smtp.lua")
local files = use("/Kosmos/Libraries/files.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local notify = use("/Kosmos/Libraries/notify.lua")
local mailindex = use("/Kosmos/Libraries/mailindex.lua")
local threads = use("/Kosmos/Libraries/mailthreads.lua")
local oauth = use("/Kosmos/Libraries/oauth.lua")
local mailrules = use("/Kosmos/Libraries/mailrules.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local mailkit = use("/Kosmos/Kits/mail")

local HOME = "/Home/Mail"

-- **What is written is sent from here** (M6): the window puts a message in
-- the Outbox - `<id>.eml` and `<id>.send`, its envelope - and asks; `maild`
-- sends it, so a message is still sent when the window that wrote it has
-- closed, and one the network refused is still there to try again. A draft
-- is kept in `Drafts here` by the window, and its copy on the server by
-- this. Neither folder is an account: neither has an `account` file.
local OUTBOX = HOME .. "/Outbox"
local DRAFTS = HOME .. "/Drafts here"
local ONCE = tostring(args or ""):match("%-%-once") ~= nil

-- What the window may ask done to a message.
local FLAGGABLE = { seen = true, flagged = true, answered = true }
-- Junk and Not Junk are moves too (`docs/mailrework.md` R3): the
-- keywords `$Junk` and `$NotJunk` set, and the message to the Junk mailbox,
-- or out of it to the Inbox, where the account has one.
local FOLDER_ACTS = { new = true, rename = true, trash = true }
local MOVES = { move = true, archive = true, delete = true, junk = true, notjunk = true }

-- A first look at a mailbox keeps its newest hundred; older mail stays on
-- the server until it is asked for. Ten thousand messages fetched on the
-- first evening is a night's download nobody asked for.
local FIRST_KEEP = 100

-- Load Older's step: the next this many, by their heads.
local OLDER_STEP = 500

-- IDLE is ended and begun again before servers end it (RFC 2177: 29
-- minutes); a server without IDLE is asked every two.
local IDLE_SECONDS = 25 * 60
local POLL_SECONDS = 120

-- After a failure, the next try: a broken network is waited out, not
-- hammered.
local RETRY_SECONDS = 30

-- More new messages than this at once are said in one notification.
local SAY_EACH = 5

local hz = (sys.info() or {}).tick_hz or 250
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

local function seconds_from_now(s) return sys.ticks() + s * counter_hz end

local accounts = {}
local status, outbox_status           -- below, and each needs the other's name
local account_named
local keep_here, run_pop_account      -- POP3's, below the IMAP account's

local function note(a, text)
  print(("maild: %s: %s"):format(a and a.address or "-", text))
end

--------------------------------------------------------------------------
-- What is published: each account's state, for Mail's window and for
-- `/Running/maild`'s status.
--------------------------------------------------------------------------

-- Where a mailbox's messages are kept: its name as a person reads it, so
-- Gmail's `[Gmail]/Sent Mail` is a folder inside a folder.
local function folder_of(a, mailbox)
  return a.dir .. "/" .. (mailbox.title or mailbox.name)
end

--
-- **The window learns what changed from here, not from a message**: Kosmos
-- has no message that does not wait for its answer, and `maild` must never
-- wait on a window. So each change is written whole, with `version` one
-- more, and the window reads it on its own clock - a read of `/Temporary`,
-- which nothing here holds up.
--
local version = 0

-- The messages being sent, by their id: { id, account, subject, state =
-- "held" | "later" | "sending" | "failed", why, job, at }. A message is
-- held for the seconds its envelope's `hold` says - Undo Send's
-- (`docs/mailrework.md` D4) - or until the moment its `send_at` names - Send
-- Later's - and can be taken back while it waits (`unsend`) or sent at once
-- (`send_now`).
local outbox = {}

function outbox_status()
  local out = {}

  for _, o in pairs(outbox) do
    out[#out + 1] = { id = o.id, account = o.account, subject = o.subject, state = o.state, why = o.why,
                      send_at = o.send_at }
  end

  table.sort(out, function(x, y) return x.id < y.id end)
  return out
end

function status()
  local out = {}

  for _, a in ipairs(accounts) do
    local boxes = {}

    for _, b in ipairs(a.list or {}) do
      local c = a.counts[b.name]

      boxes[#boxes + 1] = { name = b.name, title = b.title, use = b.use,
                            selectable = b.selectable, delimiter = b.delimiter,
                            folder = folder_of(a, b), kept = c ~= nil,
                            messages = c and c.messages, unseen = c and c.unseen,
                            on_server = c and c.on_server }
    end

    out[#out + 1] = { address = a.address, name = a.account.name, state = a.state,
                      why = a.why, messages = a.messages, unseen = a.unseen,
                      boxes = boxes, tried = a.tried, gmail = a.gmail, folder = a.folder }
  end

  return { accounts = out, version = version, outbox = outbox_status() }
end

local function publish()
  version = version + 1
  files.make_folder("/Temporary/maild")
  fs.write("/Temporary/maild/status", status())
end

-- The keyring's name for an account's password: its incoming server, IMAP
-- or POP3, which is the one Add Account keeps under.
local function service_of(acc)
  return acc.pop3 and ("pop3://%s:%d"):format(acc.pop3.host, acc.pop3.port or 995)
         or ("imap://%s:%d"):format(acc.imap.host, acc.imap.port or 993)
end

--
-- **A password tried before it is kept** (`docs/mailrework.md` D5b): an
-- account started over with a `candidate` signs in with it, and this is
-- where what the server said decides - signed in, it goes into the keyring
-- in place of the old one; refused, it is forgotten and the old one is
-- where it was. `tried` says which, for whoever asked.
--
local function settle_candidate(a, state, why)
  if not a.candidate then return end

  if state == "syncing" or state == "idle" then
    local ok, kwhy = fs.mail_password_keep(service_of(a.account), a.address, a.candidate,
                                           "Mail: " .. a.address)

    a.tried = ok and "taken" or ("not kept: " .. tostring(kwhy))
    a.candidate = nil

    -- The same account under servers it no longer has (Settings' Servers...
    -- tries the old password at the new ones): that entry is nobody's now.
    if ok then
      for _, e in ipairs(fs.mail_passwords() or {}) do
        if e.account == a.address and e.service ~= service_of(a.account) then
          fs.mail_password_forget(e.id)
        end
      end
    end
    print(("maild: %s: the new password %s"):format(a.address, ok and "taken" or a.tried))
  elseif state == "error" then
    a.tried = "refused: " .. tostring(why)
    a.candidate = nil
    print(("maild: %s: the new password did not work; keeping the old one"):format(a.address))
  end
end

local function set_state(a, state, why)
  if a.state == state and a.why == why then return end

  a.state, a.why = state, why
  settle_candidate(a, state, why)
  publish()
end

--------------------------------------------------------------------------
-- Waiting, inside an account's coroutine: for a request to be answered,
-- for a time, or for news.
--------------------------------------------------------------------------

local function await(r)
  while not r.done do coroutine.yield() end

  if r.ok then return r.result end

  return nil, r.why
end

local function pause(a, seconds)
  local until_ = seconds_from_now(seconds)

  while sys.ticks() < until_ and not a.wake do coroutine.yield() end
end

--------------------------------------------------------------------------
-- A message kept: its file, and its facts as attributes.
--------------------------------------------------------------------------

-- What the list shows of a message, read from its file by the Mail Kit.
--
-- **Which reading worked a message's facts out.** One more each time what
-- the Mail Kit or this file makes of a message changes, so what was kept
-- before is worked out again: on 8 October a newsletter's preview was its
-- style sheet, and the messages kept then kept it until this said 2; 3 is
-- `to`, whom a message went to, for the composer's addresses (M6); 4 is
-- `words`, the start of its text, so a search finds a message by what it
-- says without reading it (M8); 5 is `thread`, its conversation
-- (`docs/mailrework.md` R4).
--
local FACTS = 5

-- What one of the long facts may hold: a request to the disk carries 1024
-- bytes, its key and the serialiser's framing among them.
local WORDS_BYTES = 900

-- `text` cut to at most `bytes`, never inside a character.
local function whole_chars(text, bytes)
  text = text:sub(1, bytes)

  while #text > 0 and not utf8.len(text) do text = text:sub(1, -2) end

  return text
end

--------------------------------------------------------------------------
-- The indexes, one a folder, read once and kept in memory.
--------------------------------------------------------------------------

local indexes = {}

local function index_of(folder)
  local ix = indexes[folder]

  if not ix then
    ix = mailindex.open(folder)
    indexes[folder] = ix
  end

  return ix
end

-- The conversation a kept message is in, by its Message-ID, in any folder
-- of this machine read so far - a reply in the Inbox to something in Sent.
local function known_thread(id)
  for _, ix in pairs(indexes) do
    local k = ix:thread_of_id(id)

    if k then return k end
  end

  return nil
end

-- What a message's line in its index says, from its facts.
local function entry_of(uid, f)
  return { uid = uid, date = f.date, seen = f.seen == true, flagged = f.flagged == true,
           answered = f.answered, partial = f.partial, attachments = f.attachments or 0,
           thread = f.thread, id = f.id, from = f.from, from_address = f.from_address,
           subject = f.subject, preview = f.preview }
end

-- A path's folder and UID: `/Home/Mail/a/INBOX/12.eml`.
local function where_of(path)
  local folder, uid = tostring(path):match("^(.*)/(%d+)%.eml$")

  return folder, math.tointeger(tonumber(uid))
end

-- A kept message's facts, and what the rules look at (`mailrules.lua`); nil
-- when it cannot be read.
local function facts(path, uid, flags, extra)
  local r, size = regions.read_whole(path)

  if not r then return nil end

  local m = mailkit.parse(r.at, size)
  local out = { type = "mail", uid = uid, seen = flags.seen == true,
                flagged = flags.flagged == true, facts = FACTS }
  local about = { to = {}, attachments = {} }

  if m then
    local from = m:addresses("from")[1] or {}

    for _, p in ipairs(m:parts()) do
      if p.disposition == "attachment" or (p.name ~= "" and not p.multipart) then
        about.attachments[#about.attachments + 1] = p.name
      end
    end

    out.from = from.name ~= "" and from.name or from.address
    out.from_address = from.address
    out.subject = m:header("subject") or ""
    out.date = m:date()
    out.preview = m:preview(160)
    out.attachments = #about.attachments
    out.id = m:header("message-id")

    -- Its conversation, once, now (`mailthreads.lua`): Gmail's number when
    -- the server gave one, and otherwise its headers and what is kept.
    out.thread = threads.key({ id = out.id, in_reply_to = m:header("in-reply-to"),
                               references = m:header("references"),
                               gm_thrid = extra and extra.thrid }, known_thread)
    out.partial = extra and extra.partial or nil

    -- Whom it went to, To and Cc, a line each - "name<TAB>address" - so
    -- what was sent completes an address as what arrived does.
    local to = {}

    for _, field in ipairs({ "to", "cc" }) do
      for _, who in ipairs(m:addresses(field)) do
        if #to < 50 then to[#to + 1] = (who.name or "") .. "\t" .. who.address end
        about.to[#about.to + 1] = who.name
        about.to[#about.to + 1] = who.address
      end
    end

    -- Every attribute shares one block of the disk, and a request to it
    -- carries 1024 bytes: whom it went to, and the start of its text, lower
    -- case, for a search to look in, each kept to what one request takes
    -- (`keep_facts`).
    out.to = whole_chars(table.concat(to, "\n"), WORDS_BYTES)
    out.words = whole_chars(m:preview(1000):lower(), WORDS_BYTES)

    about.from, about.from_address, about.subject = from.name, from.address, out.subject
    about.list = m:header("list-id")
  end

  regions.free(r)

  return out, about
end

--
-- **A message's facts, kept in three requests** (`docs/mail.md`): one to the
-- disk carries 1024 bytes (`DISK_DATA_MAX`), and a newsletter's facts with
-- its words are half as many again - so on 9 October every write of them
-- was refused, `maild` worked them out again at every look, and a message
-- whose older facts had gone showed "?" in the list. The list's facts
-- first, then whom it went to, then the words with `facts` - the version -
-- last, so facts that did not all arrive are worked out again next time.
-- True, or nil and why.
--
local function keep_facts(path, f)
  local words, to, version = f.words, f.to, f.facts
  local first = {}

  for k, v in pairs(f) do
    if k ~= "words" and k ~= "to" and k ~= "facts" then first[k] = v end
  end

  -- A message whose head alone is kept says so; one whose body came, no
  -- longer (an attribute set to false is the same as none).
  first.partial = f.partial or false

  local ok, why = fs.setattr(path, first)

  if ok and to then ok, why = fs.setattr(path, { to = to }) end
  if ok then ok, why = fs.setattr(path, { words = words, facts = version }) end

  local folder, uid = where_of(path)

  if folder and uid then index_of(folder):put(entry_of(uid, f)) end

  return ok, why
end

local function keep(a, s, folder, m, fresh, head)
  local path = ("%s/%d.eml"):format(folder, m.uid)
  local got, why = await(s:fetch(m.uid, path, head and "head" or nil))

  if not got then
    note(a, ("message %d not fetched: %s"):format(m.uid, tostring(why)))
    return nil
  end

  local f, about = facts(path, m.uid, got.flags or m.flags or {},
                         { thrid = got.thrid or m.thrid, partial = head or nil })

  if f then
    local ok, why = keep_facts(path, f)

    if not ok then note(a, ("couldn't save the facts of message %d: %s"):format(m.uid, tostring(why))) end
  end

  if fresh then a.arrived[#a.arrived + 1] = { path = path, uid = m.uid, facts = f or {}, about = about } end

  return path
end

--
-- What came, said: a notification for each message, or one for all of
-- them when many came at once. A press opens the message.
--
local function say_arrived(a)
  local list = a.arrived

  a.arrived = {}

  if #list == 0 then return end

  -- And kept for `autod`, whose automations may start on a mail arriving
  -- (`mailarrived.lua`): written, so nobody here waits on it.
  local kept = {}

  for _, m in ipairs(list) do
    kept[#kept + 1] = { account = a.address, from = m.facts.from, subject = m.facts.subject,
                        path = not m.folder and m.path or nil }
  end

  pcall(function() use("/Kosmos/Libraries/mailarrived.lua").add(kept) end)

  -- One a rule keeps quiet is not said.
  for i = #list, 1, -1 do
    if list[i].quiet then table.remove(list, i) end
  end

  if #list > SAY_EACH then
    notify.post{ title = ("%d new messages"):format(#list),
                 body = a.address, open = a.inbox_folder }
    return
  end

  for _, m in ipairs(list) do
    notify.post{ title = m.facts.from or a.address,
                 body = m.facts.subject or "", open = m.folder or m.path }
  end
end

-- Kept by an older reading: its facts worked out again, its flags kept.
local function redo_facts(a, mailbox, folder)
  local redone = 0

  for _, name in ipairs(fs.list(folder) or {}) do
    local uid = tonumber(name:match("^(%d+)%.eml$"))
    local path = folder .. "/" .. name
    local at = uid and fs.getattr(path)

    if at and (tonumber(at.facts) or 0) < FACTS then
      local f = facts(path, uid, { seen = at.seen, flagged = at.flagged },
                      { partial = at.partial or nil })

      if f and keep_facts(path, f) then redone = redone + 1 end
    end
  end

  if redone > 0 then note(a, ("%s: %d worked out again"):format(mailbox.title or mailbox.name, redone)) end
end

-- What the window's row for a mailbox says: its messages, and those unseen
-- - from the folder's index, which is made to agree with the folder here:
-- a line for a file gone is taken out, and a file with no line - kept
-- before there were indexes - is given one from its attributes. After the
-- first time that is one `fs.list` and no `getattr` at all.
local function counted(a, mailbox, folder)
  local ix = index_of(folder)
  local present = {}

  for _, name in ipairs(fs.list(folder) or {}) do
    local uid = math.tointeger(tonumber(name:match("^(%d+)%.eml$")))

    if uid then
      present[uid] = true

      if not ix:get(uid) then
        local at = fs.getattr(folder .. "/" .. name) or {}

        ix:put(entry_of(uid, at))
      end
    end
  end

  for _, e in ipairs(ix:entries()) do
    if not present[e.uid] then ix:remove(e.uid) end
  end

  local ok, why = ix:save()

  if not ok then note(a, ("couldn't write %s's index: %s"):format(mailbox.title or mailbox.name, tostring(why))) end

  local messages, unseen = ix:count()

  a.counts[mailbox.name] = { messages = messages, unseen = unseen,
                             on_server = a.counts[mailbox.name] and a.counts[mailbox.name].on_server }

  if mailbox.use == "inbox" or mailbox.name:upper() == "INBOX" then
    a.messages, a.unseen = messages, unseen
  end
end

--------------------------------------------------------------------------
-- A mailbox brought up to date: what is new fetched, what changed marked,
-- what is gone taken away.
--------------------------------------------------------------------------

local apply_rules

local function sync(a, s, mailbox, quiet)
  local folder = folder_of(a, mailbox)
  local state_path = folder .. "/state"
  local state = fs.read(state_path)

  if type(state) ~= "table" then state = nil end

  files.make_folder(folder)

  local box, why = await(s:select(mailbox.name))

  if not box then return nil, why end

  local since = state and { uidvalidity = state.uidvalidity, uid_high = state.uid_high,
                            modseq = state.modseq }
  -- What is kept here, by UID: the server is asked about these alone.
  local kept = {}

  if state then
    for _, name in ipairs(fs.list(folder) or {}) do
      local uid = tonumber(name:match("^(%d+)%.eml$"))

      if uid then kept[#kept + 1] = uid end
    end
  end

  local ch, cwhy = await(s:changes(since, { newest = FIRST_KEEP, kept = kept }))

  if not ch then return nil, cwhy end

  -- A mailbox whose UIDVALIDITY moved is another mailbox: what was kept
  -- of it names messages that are no longer those.
  if ch.reset and state then
    note(a, mailbox.name .. " is a new mailbox on the server; fetching it from the start")

    for _, name in ipairs(fs.list(folder) or {}) do
      if name:match("%.eml$") then files.remove(folder .. "/" .. name) end
    end
  end

  -- New: on a first look the newest hundred, and said only after it.
  local new = ch.new

  table.sort(new, function(x, y) return x.uid > y.uid end)

  if not state and #new > FIRST_KEEP then
    for i = #new, FIRST_KEEP + 1, -1 do new[i] = nil end
  end

  for i = #new, 1, -1 do
    keep(a, s, folder, new[i], state ~= nil and not quiet)

    -- A long first look is seen arriving, ten at a time.
    if (#new - i + 1) % 10 == 0 then publish() end
  end

  local changed, gone = 0, 0

  if state and not quiet and #new > 0 then
    apply_rules(a, s, mailbox)

    -- Not remembered as seen, so they come again and are said then.
    if s.broken then
      a.arrived = {}
      return nil, s.broken
    end
  end

  redo_facts(a, mailbox, folder)

  -- Changed: the flags the list shows.
  for _, m in ipairs(ch.changed) do
    local path = ("%s/%d.eml"):format(folder, m.uid)

    if fs.getattr(path) then
      fs.setattr(path, { seen = m.flags.seen == true, flagged = m.flags.flagged == true })
      index_of(folder):update(m.uid, { seen = m.flags.seen == true, flagged = m.flags.flagged == true })
      changed = changed + 1
    end
  end

  -- Gone: what the server no longer has, when it was asked.
  if since and not ch.reset then
    local present = {}

    for _, u in ipairs(ch.present) do present[u] = true end

    for _, name in ipairs(fs.list(folder) or {}) do
      local uid = tonumber(name:match("^(%d+)%.eml$"))

      if uid and uid <= (since.uid_high or 0) and not present[uid] then
        files.remove(folder .. "/" .. name)
        gone = gone + 1
      end
    end
  end

  fs.write(state_path, { uidvalidity = ch.uidvalidity, uid_high = ch.uid_high,
                         modseq = ch.modseq })

  counted(a, mailbox, folder)

  -- How many the server holds: more than are kept is what the window's
  -- Load Older offers.
  a.counts[mailbox.name].on_server = box.exists

  -- Said when something moved, so a log reads as what happened.
  if state and #new + changed + gone > 0 then
    note(a, ("%s: %d new, %d changed, %d gone"):format(mailbox.title or mailbox.name,
                                                       #new, changed, gone))
  end

  return true
end

--------------------------------------------------------------------------
-- What the window asked: done on the server between one look and the next.
-- The window has already shown it - a message read, flagged, gone - so
-- this is the server catching up with what a person did.
--------------------------------------------------------------------------

local forget_files
local keep_older, keep_body, index_flag

local function box_named(a, name)
  for _, b in ipairs(a.list or {}) do
    if b.name == name then return b end
  end

  return nil
end

local function box_for(a, use)
  for _, b in ipairs(a.list or {}) do
    if b.use == use then return b end
  end

  return nil
end

function forget_files(a, b, uids)
  local ix = index_of(folder_of(a, b))

  for _, uid in ipairs(uids) do
    files.remove(("%s/%d.eml"):format(folder_of(a, b), uid))
    ix:remove(uid)
  end

  ix:save()
end

-- Messages kept here marked seen or flagged: the file and the index.
local function mark_kept(a, b, uids, flag)
  local folder = folder_of(a, b)

  for _, uid in ipairs(uids) do
    fs.setattr(("%s/%d.eml"):format(folder, uid), { [flag] = true })
    index_of(folder):update(uid, { [flag] = true })
  end
end

--
-- The rules applied to what has just arrived in `b` (`mailrules.lua`),
-- before it is said. With a session `s` each thing is done at the server and
-- then here; a POP3 account has no mailboxes, so there a rule marks and
-- flags the copy here, and one that moves does nothing.
--
function apply_rules(a, s, b)
  local rules = (prefs.read("mailrules") or {}).list
  local flags, moves = { seen = {}, flagged = {} }, {}

  if type(rules) ~= "table" or #rules == 0 then return end

  for _, m in ipairs(a.arrived) do
    local does = m.about and mailrules.apply(rules, m.about, a.address, function(name)
      return s ~= nil and box_named(a, name) ~= nil
    end)

    if does then
      m.quiet = does.quiet
      if does.read then flags.seen[#flags.seen + 1] = m.uid end
      if does.flag then flags.flagged[#flags.flagged + 1] = m.uid end

      if does.move and does.move ~= b.name then
        moves[does.move] = moves[does.move] or {}
        table.insert(moves[does.move], m)
      end

      note(a, ("rules on message %d: %s"):format(m.uid, table.concat(does.names, ", ")))
    end
  end

  for flag, uids in pairs(flags) do
    if #uids > 0 then
      local r = s and s:flag(uids, flag, true)

      if r then await(r) end
      if s and s.broken then return end
      if not r or r.ok then mark_kept(a, b, uids, flag) end
    end
  end

  for name, list in pairs(moves) do
    local to, uids = box_named(a, name), {}

    for i, m in ipairs(list) do uids[i] = m.uid end

    local r = s:move(uids, name)

    await(r)
    note(a, ("rules: %s to %s: %s"):format(imap.set(uids), to.title, r.ok and "done" or tostring(r.why)))

    if r.ok then
      forget_files(a, b, uids)

      -- A press on its notification opens the mailbox it is in now.
      for _, m in ipairs(list) do m.folder = folder_of(a, to) end
    end
  end
end

-- Which server copy each draft has: { [draft id] = uid } in the Drafts
-- mailbox, kept beside the account so a draft's old copy is found after a
-- restart. Not `drafts`: names on the disk are one whatever their case,
-- and that is the Drafts mailbox's folder.
local function drafts_kept(a)
  local t = fs.read(a.dir .. "/drafts.kept")

  return type(t) == "table" and t or {}
end

-- A message in a mailbox, gone for good: marked deleted and expunged.
local function erase(s, b, uids)
  local _, why = await(s:select(b.name))

  if why then return nil, why end

  await(s:flag(uids, "deleted", true))
  return await(s:expunge(uids))
end

--
-- **What the composer leaves for the server** (M6): a copy of what was
-- sent put in Sent, where the server does not keep one itself; a draft's
-- copy put in Drafts in place of the one before it; a draft's copy taken
-- away once it is sent or thrown away.
--
local function do_written(a, s, op)
  local drafts = box_for(a, "drafts")

  if op.type == "append" then
    local b = box_for(a, op.use)

    if b then
      local r = s:append(b.name, op.path, op.flags)

      await(r)
      note(a, ("kept %s in %s: %s"):format(op.id or "a message", b.title, r.ok and "done" or tostring(r.why)))
    else
      note(a, ("no %s mailbox to keep %s in"):format(op.use, op.id or "a message"))
    end

    for _, path in ipairs(op.remove or {}) do files.remove(path) end
  elseif op.type == "draft" and drafts then
    local kept = drafts_kept(a)
    local r = s:append(drafts.name, op.path, { "draft", "seen" })
    local result = await(r)

    note(a, ("draft %s kept in %s: %s"):format(op.id, drafts.title, r.ok and "done" or tostring(r.why)))

    if r.ok then
      local old = kept[op.id]

      kept[op.id] = result and result.uid or nil
      fs.write(a.dir .. "/drafts.kept", kept)
      if old then erase(s, drafts, { old }) end
    end

    files.remove(op.path)
  elseif op.type == "undraft" and drafts then
    local kept = drafts_kept(a)
    local uids = {}

    -- Its copy from this machine, and the one from another it took the
    -- place of: both go.
    if op.id and kept[op.id] then uids[#uids + 1] = kept[op.id] end
    if op.uid and op.mailbox == drafts.name and op.uid ~= uids[1] then uids[#uids + 1] = op.uid end

    if #uids > 0 then
      erase(s, drafts, uids)
      forget_files(a, drafts, uids)
      note(a, ("draft %s taken from %s"):format(op.id or imap.set(uids), drafts.title))
    end

    if op.id then kept[op.id] = nil end
    fs.write(a.dir .. "/drafts.kept", kept)
  end
end

--
-- **Load Older** (`docs/mailrework.md` R4, decision 8): the next 500 older
-- than the oldest kept, by their heads - a list row needs no more - newest
-- first, so the list fills downward from where it ended. Each is `partial`
-- until it is opened.
--
function keep_older(a, s, b)
  local folder = folder_of(a, b)
  local box, why = await(s:select(b.name))

  if not box then return nil, why end

  files.make_folder(folder)
  counted(a, b, folder)

  local oldest = index_of(folder):oldest()

  -- Nothing kept yet: a mailbox's first look is a sync's, the newest
  -- hundred.
  if not oldest then
    a.wanted[b.name] = true
    return true
  end

  local uids, uwhy = await(s:uids_below(oldest))

  if not uids then return nil, uwhy end

  local want = {}

  for i = math.max(1, #uids - OLDER_STEP + 1), #uids do want[#want + 1] = uids[i] end

  local kept = 0

  if #want > 0 then
    local about, awhy = await(s:about(want))

    if not about then return nil, awhy end

    for i = #about, 1, -1 do
      if keep(a, s, folder, about[i], false, true) then kept = kept + 1 end

      -- Seen arriving, fifty at a time.
      if kept % 50 == 0 then
        counted(a, b, folder)
        publish()
      end
    end
  end

  counted(a, b, folder)
  a.counts[b.name].on_server = box.exists
  note(a, ("%s: %d older kept, %d older on the server"):format(b.title or b.name, kept,
                                                               #uids - #want))
  publish()
  return true
end

-- A message kept by its head alone, opened: its whole, and its facts again.
function keep_body(a, s, b, uid)
  local folder = folder_of(a, b)
  local path = ("%s/%d.eml"):format(folder, tonumber(uid) or 0)
  local at = fs.getattr(path)

  if not (at and at.partial) then return true end

  local box, why = await(s:select(b.name))

  if not box then return nil, why end

  local got, fwhy = await(s:fetch(uid, path))

  if not got then
    note(a, ("%s: couldn't fetch the body of %s: %s"):format(b.title or b.name, tostring(uid), tostring(fwhy)))
    return true
  end

  local f = facts(path, uid, { seen = at.seen, flagged = at.flagged }, { thrid = got.thrid })

  if f then keep_facts(path, f) end

  index_of(folder):save()
  note(a, ("%s: the body of %d kept"):format(b.title or b.name, uid))
  publish()
  return true
end

--------------------------------------------------------------------------
-- The account's own folders: a new one, one renamed, one moved to the Trash.
--------------------------------------------------------------------------

-- The account's mailboxes as the server has them now, kept for the window.
local function list_mailboxes(a, s)
  local boxes = await(s:mailboxes())

  if not boxes then
    a.list = a.list or {}
    return
  end

  a.list = {}

  for _, b in ipairs(boxes) do
    a.list[#a.list + 1] = { name = b.name, title = b.title, use = b.use, delimiter = b.delimiter,
                            selectable = b.selectable }
  end

  fs.write(a.dir .. "/mailboxes", a.list)
  publish()
end

local function answered(r)
  await(r)
  return r.ok, r.why
end

-- What is known here of a mailbox let go, its messages' files left alone.
local function forget_box(a, b)
  indexes[folder_of(a, b)] = nil
  a.counts[b.name], a.wanted[b.name] = nil, nil
end

-- A folder's mail kept here goes with its new name. A folder that will not
-- move is taken away, and the server's copy fetched again.
local function rename_folder(a, s, b, title)
  local moved = mailnames.below(a.list, b)

  await(s:select("INBOX"))

  local ok, why = answered(s:rename(b.name, imap.name(title)))

  if not ok then return nil, why end

  for _, m in ipairs(moved) do
    local from = folder_of(a, m)
    local to = a.dir .. "/" .. title .. m.title:sub(#b.title + 1)

    index_of(from):save()
    forget_box(a, m)

    if fs.getattr(from) then
      local at = to:match("^(.*)/")

      if not fs.getattr(at) then files.make_folder(at) end
      if not files.move(from, to) then files.remove(from) end
    end
  end

  return true
end

--
-- **A folder to the Trash**: its messages moved to the server's Trash, those of
-- the folders in it too, and then the empty folders deleted. A folder is
-- deleted only once the server says nothing is left in it. Gmail keeps every
-- message in All Mail, so there a folder is a label and only the label goes.
--
local function trash_folder(a, s, b)
  local trash = box_for(a, "trash")
  local all = mailnames.below(a.list, b)

  if not a.gmail and not trash then return nil, "this account has no Trash" end

  table.sort(all, function(x, y) return #x.title > #y.title end)

  if not a.gmail then
    for _, m in ipairs(all) do
      if m.selectable ~= false then
        local box, why = await(s:select(m.name))

        if box and box.exists > 0 then
          local ok

          ok, why = answered(s:move("1:*", trash.name))
          box = ok and await(s:select(m.name))
        end

        if not box then return nil, why or "couldn't move the messages" end
        if box.exists > 0 then return nil, "some messages are still in " .. m.title end
      end
    end
  end

  await(s:select("INBOX"))

  for _, m in ipairs(all) do
    local ok, why = answered(s:delete(m.name))

    if not ok then return nil, why end

    forget_box(a, m)
    files.remove(folder_of(a, m))
  end

  return true
end

-- One of them done, and said in the account's status under the request's id,
-- which is where the window that asked reads it.
local function change_folder(a, s, op)
  local b = op.mailbox and box_named(a, op.mailbox)
  local title, ok, why

  if op.act == "new" then
    title, why = mailnames.inside(a.list, b, op.name)
    if title then ok, why = answered(s:create(imap.name(title))) end
  elseif not b or b.use then
    why = "that folder no longer exists"
  elseif op.act == "rename" then
    title, why = mailnames.beside(a.list, b, op.name)
    if title then ok, why = rename_folder(a, s, b, title) end
  else
    ok, why = trash_folder(a, s, b)
  end

  if not s.broken then list_mailboxes(a, s) end

  a.folder = { id = op.id, ok = ok == true, why = why and tostring(why),
               was = op.act ~= "new" and op.mailbox or nil,
               name = ok and title and imap.name(title) or nil }
  note(a, ("folder %s %s: %s"):format(op.act, title or op.name or b and b.title or "?", ok and "done" or tostring(why)))
  publish()
end

local function do_ops(a, s)
  while #a.ops > 0 do
    local op = table.remove(a.ops, 1)
    local b = op.mailbox and box_named(a, op.mailbox)

    if op.type == "folder" then
      change_folder(a, s, op)

      if s.broken then return nil, s.broken end
    elseif op.type == "append" or op.type == "draft" or op.type == "undraft" then
      do_written(a, s, op)
    elseif op.type == "older" and b then
      local done, why = keep_older(a, s, b)

      if not done then return nil, why end
    elseif op.type == "body" and b then
      local done, why = keep_body(a, s, b, op.uid)

      if not done then return nil, why end
    elseif b then
      local _, why = await(s:select(b.name))

      if why then return nil, why end

      local r, done

      if op.type == "flag" then
        r = s:flag(op.uids, op.flag, op.on)
      else
        -- The keywords first, while the messages are still here: a server
        -- that keeps no keywords refuses them, and the move goes on.
        local keyword

        if op.type == "junk" or op.type == "notjunk" then
          local yes = op.type == "junk"

          keyword = s:flag(op.uids, "$Junk", yes)
          await(keyword)
          await(s:flag(op.uids, "$NotJunk", not yes))
        end

        -- Archive and Delete are a move to the mailbox for that use; Delete
        -- in the Trash, or with no Trash, is the server's delete.
        local to = op.type == "move" and box_named(a, op.to)
                   -- Gmail has no Archive: archiving there is All Mail
                   -- keeping it and the Inbox not.
                   or op.type == "archive" and (box_for(a, "archive") or box_for(a, "all"))
                   or op.type == "delete" and box_for(a, "trash")
                   or op.type == "junk" and box_for(a, "junk")
                   or op.type == "notjunk" and b.use == "junk" and box_for(a, "inbox")

        if to and to.name ~= b.name then
          r = s:move(op.uids, to.name)
        elseif op.type == "delete" then
          local mark = s:flag(op.uids, "deleted", true)

          await(mark)
          r = s:expunge(op.uids)
        end

        done = true

        -- Junk with no Junk mailbox to go to: the keyword is all of it, and
        -- the messages stay where they are.
        if not r and keyword then r, done = keyword, false end
      end

      if r then
        await(r)
        note(a, ("%s %s in %s: %s"):format(op.type, imap.set(op.uids), b.title,
                                          r.ok and "done" or tostring(r.why)))

        if r.ok and done then forget_files(a, b, op.uids) end
      else
        note(a, ("%s in %s: there is no folder to put them in"):format(op.type, b.title))
      end
    end
  end

  return true
end

--------------------------------------------------------------------------
-- An account, from sign-in to IDLE and round again.
--------------------------------------------------------------------------

-- The account's password, from the keyring - under its incoming server,
-- IMAP or POP3, which is the one Add Account keeps; the same signs in to
-- send (an app password for Gmail is one password for both).
local function password_of(a)
  if a.candidate then return a.candidate end

  local service = service_of(a.account)
  local password, why = fs.mail_password(service, a.address)

  if not password then return nil, "no password kept for " .. service .. ": " .. tostring(why) end

  return password
end

-- An authority of the account's own, a test's.
local function anchors_of(a)
  if not a.account.certificate then return nil end

  local der = fs.read(a.account.certificate)

  return type(der) == "string" and { der } or nil
end

--
-- **An OAuth 2 account's access token** (`docs/mailrework.md` R6): held
-- here for its hour, and asked for with the refresh token the keyring
-- keeps when it has run out, when a server refused it (`fresh`), or when
-- there is none. Inside an account's coroutine the POST yields while it is
-- out, so no other account waits on it.
--
local function oauth_account(a)
  return a.account.auth == "oauth"
end

local function provider_of(a)
  local acc = a.account
  local spec = type(acc.oauth) == "table" and acc.oauth or acc.provider
  local id = type(spec) == "table" and (spec.id or "test") or tostring(spec)
  local p, why = oauth.provider(spec)

  -- A test's provider is trusted by the account's own authority, as its
  -- servers are; a real one by the system's.
  if p and not p.anchors then p.anchors = anchors_of(a) end

  return p, id, why
end

local function seconds_now() return sys.ticks() // counter_hz end

local function token_of(a, fresh)
  if not fresh and a.token and a.token.access and (a.token.expires_at or 0) - 60 > seconds_now() then
    return a.token.access
  end

  local p, id, why = provider_of(a)

  if not p then return nil, why end

  local refresh = a.token and a.token.refresh or oauth.kept(id, a.address)

  if not refresh then return nil, "not signed in: Sign in with " .. (p.name or id) .. " again" end

  local yielding = coroutine.isyieldable()
  local t, twhy, word = oauth.refresh(p, refresh, {
    now = seconds_now(), pause = yielding and function() coroutine.yield() end or nil })

  if not t then
    -- Taken back: the person signs in again; nothing here can.
    if word == "invalid_grant" then a.token = nil end
    return nil, twhy
  end

  if t.refresh and t.refresh ~= refresh then
    local kept, kwhy = oauth.keep(id, a.address, t.refresh)

    if not kept then note(a, "couldn't save the new refresh token: " .. tostring(kwhy)) end
  end

  a.token = t
  note(a, "a new access token from " .. (p.name or id))
  return t.access
end

local function session_of(a, fresh)
  local acc = a.account
  local password, token, why

  if oauth_account(a) then
    token, why = token_of(a, fresh)

    if not token then return nil, why end
  else
    password, why = password_of(a)

    if not password then return nil, why end
  end

  local anchors = anchors_of(a)

  local s, oops = imap.open{ host = acc.imap.host, port = acc.imap.port or 993,
                             tls = acc.imap.tls ~= false, name = acc.tls_name,
                             anchors = anchors, user = acc.user or a.address,
                             password = password, token = token }

  -- The password is not kept past the sign-in it was read for.
  password = nil

  return s, oops
end

local function run_account(a)
  while true do
    a.wake = false
    set_state(a, "signing in")

    local s, why = session_of(a)
    local can

    if s then
      a.session = s
      can, why = await(s.ready)
    end

    -- A token refused - it ran out early, or was taken back - is asked for
    -- again at once, and the sign-in tried once more.
    if not can and s and s.refused_token and oauth_account(a) then
      note(a, "the server refused the access token; asking for a new one")
      s:fail("signing in again")
      a.token = a.token and { refresh = a.token.refresh } or nil
      s, why = session_of(a, true)

      if s then
        a.session = s
        can, why = await(s.ready)
      end
    end

    if not can then
      note(a, "could not sign in: " .. tostring(why))
      set_state(a, "error", tostring(why))
      if s then s:fail("given up") end
      a.session = nil

      if ONCE then return end

      pause(a, RETRY_SECONDS)
    else
      note(a, "signed in")
      set_state(a, "syncing")

      a.gmail = s.can["X-GM-EXT-1"] == true

      -- Said at once, so the window's sidebar has the mailboxes before the
      -- first look at the Inbox is done.
      list_mailboxes(a, s)

      local inbox = { name = "INBOX", title = "INBOX" }

      for _, b in ipairs(a.list) do
        if b.use == "inbox" then inbox = b end
      end

      a.inbox_folder = folder_of(a, inbox)

      local first = true
      local ok, swhy = true, nil

      while ok and not s.broken do
        a.wake = false

        -- A message waiting to be sent for a token: asked for here, in the
        -- account's own coroutine (`start_send`).
        if a.need_token then
          a.need_token = false

          local _, twhy = token_of(a, true)

          -- Said to what waits for it, which fails with why (`step_sending`).
          a.token_failed = twhy

          if twhy then note(a, "no access token to send with: " .. tostring(twhy)) end
        end

        -- What the window asked, then every mailbox it has open, then the
        -- Inbox last - which is the one IDLE holds.
        ok, swhy = do_ops(a, s)

        for name in pairs(a.wanted) do
          local b = box_named(a, name)

          if ok and b and b.name ~= inbox.name then ok, swhy = sync(a, s, b, true) end
        end

        if not ok then break end

        ok, swhy = sync(a, s, inbox, false)

        if not ok then break end

        if first then
          note(a, ("%d messages kept, %d unseen"):format(a.messages, a.unseen))
          first = false
        end

        say_arrived(a)
        set_state(a, "idle")

        if ONCE then
          await(s:logout())
          return
        end

        if can.IDLE then
          local idle = s:idle()
          local until_ = seconds_from_now(IDLE_SECONDS)

          while not s.news and not a.wake and #a.ops == 0 and not s.broken
                and sys.ticks() < until_ do
            coroutine.yield()
          end

          s:done()
          await(idle)
        else
          pause(a, POLL_SECONDS)
        end

        set_state(a, "syncing")
      end

      note(a, "connection lost: " .. tostring(swhy or s.broken))
      set_state(a, "error", tostring(swhy or s.broken))

      if not s.broken then s:fail("given up") end
      a.session = nil

      if ONCE then return end

      pause(a, RETRY_SECONDS)
    end
  end
end

--------------------------------------------------------------------------
-- A POP3 account (`docs/mail.md`, *POP3*): signed in, what is new fetched,
-- what was deleted here deleted there, signed out, and again in two minutes.
--------------------------------------------------------------------------

-- Its two folders, both kept here: what arrives, and what was sent.
local POP_BOXES = { { name = "INBOX", title = "INBOX", use = "inbox", selectable = true },
                    { name = "Sent", title = "Sent", use = "sent", selectable = true } }

-- What a folder of a POP3 account keeps of itself: `ids`, each message the
-- server has by its unique id - the number it is kept under here, or false
-- for one that is not (older than the first look, or deleted here) - and
-- `next`, the number the next message kept is given.
local function pop_state(folder)
  local t = fs.read(folder .. "/state")

  if type(t) ~= "table" then return nil end

  t.ids = type(t.ids) == "table" and t.ids or {}
  t.next = math.tointeger(t.next) or 1
  return t
end

-- A message put into one of the account's own folders, under the next
-- number, its facts worked out: what was sent, kept in Sent. The file is
-- moved, not copied; its path here, or nil.
function keep_here(a, box, from, flags)
  if not box then return nil end

  local folder = folder_of(a, box)

  files.make_folder(folder)

  local state = pop_state(folder) or { ids = {}, next = 1 }
  local uid = state.next
  local path = ("%s/%d.eml"):format(folder, uid)

  if not files.move(from, path) then
    note(a, "could not keep " .. from .. " in " .. box.title)
    return nil
  end

  state.next = uid + 1
  fs.write(folder .. "/state", state)

  local f = facts(path, uid, flags or {})

  if f then keep_facts(path, f) end

  counted(a, box, folder)
  publish()
  return path
end

-- The Inbox brought up to date: what the window deleted, deleted on the
-- server; what is new, fetched. Nothing on the server is a reason to take a
-- message away from here: the copy here is the account's mail.
local function pop_sync(a, s, list, quiet)
  local box = POP_BOXES[1]
  local folder = folder_of(a, box)
  local state = pop_state(folder)
  local first = state == nil

  files.make_folder(folder)
  state = state or { ids = {}, next = 1 }

  -- Deleted here: the server's copy marked, to go at QUIT.
  local by_uid, deleted = {}, 0

  for id, uid in pairs(state.ids) do
    if uid then by_uid[uid] = id end
  end

  while #a.ops > 0 do
    local op = table.remove(a.ops, 1)

    if op.type == "delete" and op.mailbox == box.name then
      for _, uid in ipairs(op.uids) do
        local id = by_uid[uid]

        for _, m in ipairs(list) do
          if id and m.id == id then
            local _, why = await(s:delete(m.n))

            if why then return nil, why end

            deleted = deleted + 1
          end
        end

        if id then state.ids[id] = false end
        files.remove(("%s/%d.eml"):format(folder, uid))
      end
    elseif op.type == "delete" and op.mailbox == "Sent" then
      forget_files(a, POP_BOXES[2], op.uids)
      counted(a, POP_BOXES[2], folder_of(a, POP_BOXES[2]))
    elseif MOVES[op.type] then
      note(a, ("%s in %s: a POP3 account has no folder to put them in"):format(op.type, op.mailbox or "?"))
    end
    -- A flag is the window's, on the file here; the server has none.
  end

  -- What the server has that is not known here, oldest first; on a first
  -- look, only the newest hundred, the rest known and left there.
  local new = {}

  for _, m in ipairs(list) do
    if state.ids[m.id] == nil then new[#new + 1] = m end
  end

  if first and #new > FIRST_KEEP then
    for i = 1, #new - FIRST_KEEP do state.ids[new[i].id] = false end
    table.move(new, #new - FIRST_KEEP + 1, #new, 1)
    for i = #new, FIRST_KEEP + 1, -1 do new[i] = nil end
  end

  local why, fetched = nil, 0

  for i, m in ipairs(new) do
    local uid = state.next
    local path = ("%s/%d.eml"):format(folder, uid)
    local got, oops = await(s:fetch(m.n, path, m.size))

    if not got then
      why = oops
      note(a, ("message %s not fetched: %s"):format(m.id, tostring(oops)))
      break
    end

    state.next = uid + 1
    state.ids[m.id] = uid
    fetched = fetched + 1

    local f, about = facts(path, uid, {})

    if f then keep_facts(path, f) end

    if not first and not quiet then
      a.arrived[#a.arrived + 1] = { path = path, uid = uid, facts = f or {}, about = about }
    end

    -- A long first look is seen arriving, ten at a time, and what it has
    -- kept is remembered as it goes.
    if i % 10 == 0 then
      fs.write(folder .. "/state", state)
      counted(a, box, folder)
      publish()
    end
  end

  if not first and not quiet and fetched > 0 then apply_rules(a, nil, box) end

  -- What the server no longer has is no longer asked about.
  local present = {}

  for _, m in ipairs(list) do present[m.id] = true end

  for id in pairs(state.ids) do
    if not present[id] then state.ids[id] = nil end
  end

  fs.write(folder .. "/state", state)

  for _, b in ipairs(POP_BOXES) do
    redo_facts(a, b, folder_of(a, b))
    counted(a, b, folder_of(a, b))
  end

  if not first and fetched + deleted > 0 then
    note(a, ("INBOX: %d new, %d deleted on the server"):format(fetched, deleted))
  end

  if why then return nil, why end

  return true
end

function run_pop_account(a)
  local acc = a.account

  a.list = POP_BOXES
  a.inbox_folder = folder_of(a, POP_BOXES[1])
  fs.write(a.dir .. "/mailboxes", POP_BOXES)

  for _, b in ipairs(POP_BOXES) do
    files.make_folder(folder_of(a, b))
    counted(a, b, folder_of(a, b))
  end

  publish()

  local first = true

  while true do
    a.wake = false
    set_state(a, first and "signing in" or "syncing")

    local password, why = password_of(a)
    local s, can

    if password then
      s, why = pop3.open{ host = acc.pop3.host, port = acc.pop3.port or 995,
                          tls = acc.pop3.tls ~= false, name = acc.tls_name,
                          anchors = anchors_of(a), user = acc.user or a.address,
                          password = password }
      password = nil
    end

    if s then
      a.session = s
      can, why = await(s.ready)
    end

    local ok = can ~= nil

    if ok then
      if first then note(a, "signed in") end
      set_state(a, "syncing")

      local list

      list, why = await(s:list())
      ok = list ~= nil

      if ok then ok, why = pop_sync(a, s, list, false) end
      if ok then await(s:quit()) end
    else
      note(a, "could not sign in: " .. tostring(why))
    end

    if s and not s.broken then s:fail(ok and "signed out" or "given up") end
    a.session = nil

    if ok then
      if first then
        note(a, ("%d messages kept, %d unseen"):format(a.messages, a.unseen))
        first = false
      end

      say_arrived(a)
      set_state(a, "idle")
    else
      set_state(a, "error", tostring(why))
    end

    if ONCE then return end

    -- Until the next look, or until the window asks for one or deletes.
    local until_ = seconds_from_now(ok and POLL_SECONDS or RETRY_SECONDS)

    while sys.ticks() < until_ and not a.wake and #a.ops == 0 do coroutine.yield() end
  end
end

--------------------------------------------------------------------------
-- The accounts, from /Home/Mail.
--------------------------------------------------------------------------

-- An account read from its folder, ready to run; nil when the folder
-- holds no account.
local function account_from(name)
  local dir = HOME .. "/" .. name
  local account = fs.read(dir .. "/account")
  local incoming = type(account) == "table" and (account.pop3 or account.imap)

  if type(incoming) ~= "table" or not incoming.host then return nil end

  local a = { address = account.address or name, account = account, dir = dir,
              state = "waiting", arrived = {}, messages = 0, unseen = 0,
              counts = {}, wanted = {}, ops = {}, pop = account.pop3 ~= nil }
  local run = a.pop and run_pop_account or run_account

  a.co = coroutine.create(function() return run(a) end)

  return a
end

for _, name in ipairs(fs.list(HOME) or {}) do
  local a = account_from(name)

  if a then accounts[#accounts + 1] = a end
end

-- With no account, there is nothing to bring up to date; kept running, the
-- window's Add Account has somewhere to send the first one.
if #accounts == 0 then
  print("maild: no accounts in " .. HOME .. " yet")

  if ONCE then return end
end

publish()

-- Mail's own name, for the window to ask.
local control = not ONCE and sys.endpoint() or nil

if control then fs.send("/Running", { type = "register", name = "maild" }, control) end

function account_named(address)
  for _, a in ipairs(accounts) do
    if a.address == address then return a end
  end

  return nil
end

-- UIDs as the window sent them: a set as IMAP writes it, "3:5,9" (the
-- window's way since R3, `imap.set`), or a table of whole numbers - at most
-- UIDS_MAX either way, so a set of "1:4000000000" is not a loop that long.
local UIDS_MAX = 100000

local function uids_of(list)
  local out = {}

  if type(list) == "string" then
    for part in list:gmatch("[^,]+") do
      local a, b = part:match("^(%d+):(%d+)$")

      a = math.tointeger(tonumber(a or part:match("^(%d+)$")))
      b = math.tointeger(tonumber(b)) or a

      if a and b and a > 0 then
        if b < a then a, b = b, a end
        for u = a, math.min(b, a + UIDS_MAX - #out - 1) do out[#out + 1] = u end
      end

      if #out >= UIDS_MAX then break end
    end

    return out
  end

  if type(list) ~= "table" then return out end

  for i = 1, math.min(#list, UIDS_MAX) do
    local u = math.tointeger(list[i])

    if u and u > 0 then out[#out + 1] = u end
  end

  return out
end

--------------------------------------------------------------------------
-- Sending (M6): a message from the Outbox, by SMTP, beside the accounts'
-- IMAP and stepped by the same loop.
--------------------------------------------------------------------------

-- An id as the window makes them: letters and digits, nothing that walks
-- out of a folder.
local function id_ok(id)
  return type(id) == "string" and #id > 0 and #id <= 64 and id:match("^[%w%-]+$") ~= nil
end

local begin_job

local function send_failed(o, why)
  o.state, o.why, o.job = "failed", why, nil
  print(("maild: not sent %s: %s"):format(o.id, tostring(why)))
  publish()
end

-- A message in the Outbox, sent: its envelope read, the account's server
-- spoken to. Nothing here waits; the loop steps the job.
local function start_send(id)
  if not id_ok(id) then return false, "no such message" end

  local o = outbox[id]

  if o and (o.state == "sending" or o.state == "held" or o.state == "later") then return true end

  local env = fs.read(OUTBOX .. "/" .. id .. ".send")
  local path = OUTBOX .. "/" .. id .. ".eml"

  if type(env) ~= "table" or not fs.getattr(path) then return false, "no such message in the Outbox" end

  o = { id = id, account = tostring(env.account or ""), subject = tostring(env.subject or ""),
        state = "sending", env = env, path = path }
  outbox[id] = o

  local a = account_named(o.account)
  local rcpt = {}

  for i, who in ipairs(type(env.rcpt) == "table" and env.rcpt or {}) do
    if i <= 500 and type(who) == "string" and who:match("^[^%s<>]+@[^%s<>]+$") then rcpt[#rcpt + 1] = who end
  end

  if not a then send_failed(o, "no account " .. o.account) return true end
  if #rcpt == 0 then send_failed(o, "it has no recipient") return true end

  o.rcpt, o.a = rcpt, a

  --
  -- **Sent later** (D4b): `send_at` is seconds since 1970, UTC, as
  -- `/Devices/clock` counts them. It is turned into this process's own clock
  -- once, here, so the loop compares two counter readings and never reads the
  -- clock device on a pass; a `maild` started again works it out again from
  -- what the envelope says. A moment already past sends now.
  --
  local send_at = math.tointeger(env.send_at)

  if send_at then
    local dev = fs.read("/Devices/clock")
    local now = type(dev) == "table" and math.tointeger(dev.epoch)

    if now and send_at > now then
      o.state, o.send_at, o.at = "later", send_at, seconds_now() + (send_at - now)
      print(("maild: sending %s in %d s"):format(id, send_at - now))
      publish()
      return true
    end
  end

  -- Held for Undo Send: half a minute at most, on this process's clock,
  -- and stepped below once the time has come. A `maild` started again
  -- holds a message left in the Outbox for its seconds again.
  local hold = math.tointeger(env.hold)

  if hold and hold > 0 then
    o.state, o.at = "held", seconds_now() + math.min(hold, 30)
    print(("maild: holding %s for %d s"):format(id, math.min(hold, 30)))
    publish()
    return true
  end

  return begin_job(o)
end

--
-- The job itself, once its credentials are here. An OAuth account whose
-- access token has run out waits for its coroutine to ask for one
-- (`need_token`) rather than asking from here, which would wait.
--
function begin_job(o)
  local a = o.a
  local acc = a.account
  local password, token, why

  if not (acc.smtp and acc.smtp.host) then send_failed(o, "the account has no server for sending mail") return true end

  if oauth_account(a) then
    if a.token and a.token.access and (a.token.expires_at or 0) - 60 > seconds_now() then
      token = a.token.access
    else
      o.waiting = true
      a.need_token, a.wake = true, true
      print(("maild: %s waits for an access token"):format(o.id))
      return true
    end
  else
    password, why = password_of(a)

    if not password then send_failed(o, why) return true end
  end

  o.waiting = false

  local job, oops = smtp.send{ host = acc.smtp.host, port = acc.smtp.port or 587,
                               security = acc.smtp.security, name = acc.smtp_tls_name or acc.tls_name,
                               anchors = anchors_of(a), user = acc.user or a.address,
                               password = password, token = token, from = a.address,
                               to = o.rcpt, path = o.path }

  password = nil

  if not job then send_failed(o, oops) return true end

  o.job = job
  print(("maild: sending %s to %d"):format(o.id, #o.rcpt))
  publish()
  return true
end

-- Each message being sent, stepped; one done is kept in Sent where the
-- server does not keep it, and its draft's copy taken away.
local function step_sending(conns)
  for id, o in pairs(outbox) do
    -- Held long enough for Undo Send, or its time come: sent now.
    if (o.state == "held" or o.state == "later") and seconds_now() >= o.at then
      o.state = "sending"
      begin_job(o)
    end

    -- Waiting for a token, which has come - or for a second try after a
    -- refused one.
    if o.waiting and o.a and not o.a.need_token and o.a.token_failed then
      send_failed(o, o.a.token_failed)
    elseif o.waiting and o.a and not o.a.need_token and o.a.token and o.a.token.access then
      begin_job(o)
    end

    local job = o.job

    if job and job.done and not job.ok and job.refused_token and not o.retried then
      o.retried, o.job = true, nil
      o.a.token = o.a.token and { refresh = o.a.token.refresh } or nil
      o.waiting = true
      o.a.need_token, o.a.wake = true, true
      print(("maild: %s: the server refused the access token; asking for a new one"):format(id))
      job = nil
    end

    if job and not job.done then
      job:step()
      if not job.done and job.stream and job.stream.conn then conns[#conns + 1] = job.stream.conn end
    end

    if job and job.done then
      if job.ok then
        local a, env = o.a, o.env
        local remove = { o.path, OUTBOX .. "/" .. id .. ".send" }

        print(("maild: sent %s"):format(id))
        outbox[id] = nil

        -- Gmail keeps what it sent by itself; any other server is given
        -- it, and a POP3 account, which has nowhere there, keeps it here.
        if a.pop then
          keep_here(a, box_for(a, "sent"), o.path, { seen = true })
          for _, p in ipairs(remove) do files.remove(p) end
        elseif a.account.kind ~= "google" then
          a.ops[#a.ops + 1] = { type = "append", use = "sent", path = o.path, flags = { "seen" },
                                id = id, remove = remove }
        else
          for _, p in ipairs(remove) do files.remove(p) end
        end

        -- The draft the window kept, for an Undo Send, goes now.
        if id_ok(env.draft) then
          files.remove(DRAFTS .. "/" .. env.draft .. ".draft")
          if fs.getattr(DRAFTS .. "/" .. env.draft .. "-files") then
            files.remove(DRAFTS .. "/" .. env.draft .. "-files")
          end
        end

        if id_ok(env.draft) or env.replaces then
          local r = type(env.replaces) == "table" and env.replaces or {}

          a.ops[#a.ops + 1] = { type = "undraft", id = id_ok(env.draft) and env.draft or nil,
                                mailbox = type(r.mailbox) == "string" and r.mailbox or nil,
                                uid = math.tointeger(r.uid) }
        end

        a.wake = true
        publish()
      else
        send_failed(o, job.why or "the server refused it")
      end
    end
  end
end

-- What was left in the Outbox when `maild` last stopped, sent now.
local function send_left()
  for _, name in ipairs(fs.list(OUTBOX) or {}) do
    local id = tostring(name):match("^(.+)%.send$")

    if id and not outbox[id] then start_send(id) end
  end
end

send_left()

--
-- A flag the window set on a message's file, put in its index line too -
-- written with the rest at the next save, not once a press.
--
function index_flag(a, mailbox, uids, flag, on)
  local b = box_named(a, mailbox)

  if not b then return end

  local ix = index_of(folder_of(a, b))

  for _, uid in ipairs(uids) do ix:update(uid, { [flag] = on }) end
end

local saved_at = 0

-- Every index with a change, written - at most once a couple of seconds.
local function save_indexes()
  if sys.ticks() - saved_at < 2 * counter_hz then return end

  saved_at = sys.ticks()

  for folder, ix in pairs(indexes) do
    local ok, why = ix:save()

    if not ok then print(("maild: couldn't write %s's index: %s"):format(folder, tostring(why))) end
  end
end

-- When the window last asked: for a while after, the loop looks more often,
-- so a press is answered in a fiftieth of a second rather than a tenth.
local asked = 0

local function answer()
  while control do
    local req, who, cap = sys.receive(control, true)

    if not req then return end

    local reply = { ok = false }
    local t = type(req) == "table" and req.type

    -- What arrived, and who wants to be told (`mailarrived.lua`): a
    -- subscriber's endpoint comes as the capability passed beside it.
    local told = type(req) == "table" and use("/Kosmos/Libraries/mailarrived.lua").answer(req, cap)

    if told then
      pcall(sys.reply, who, told)
      goto next
    end
    local a = type(req) == "table" and account_named(tostring(req.account or ""))

    asked = sys.ticks()

    if t == "status" then
      reply = status()
      reply.ok = true
    elseif t == "sync" then
      for _, each in ipairs(accounts) do each.wake = true end
      send_left()
      reply = { ok = true }
    elseif t == "send" then
      local ok, why = start_send(req.name)

      reply = { ok = ok, why = why }
    elseif t == "unsend" and id_ok(req.name) then
      -- Undo Send, or Don't Send for one sent later: a message still
      -- waiting taken out of the Outbox; its draft is still here, for the
      -- window to open again.
      local o = outbox[req.name]

      if o and (o.state == "held" or o.state == "later") then
        outbox[req.name] = nil
        files.remove(o.path)
        files.remove(OUTBOX .. "/" .. req.name .. ".send")
        print(("maild: unsent %s"):format(req.name))
        publish()
        reply = { ok = true }
      else
        reply = { ok = false, why = "Mail already sent it" }
      end
    elseif t == "send_now" and id_ok(req.name) then
      -- One waiting to be sent later, sent at the next pass.
      local o = outbox[req.name]

      if o and (o.state == "held" or o.state == "later") then
        o.at = 0
        print(("maild: sending %s now"):format(req.name))
        reply = { ok = true }
      else
        reply = { ok = false, why = "it is not waiting" }
      end
    elseif t == "draft" and a and id_ok(req.name) then
      local path = DRAFTS .. "/" .. req.name .. ".eml"

      if fs.getattr(path) then
        a.ops[#a.ops + 1] = { type = "draft", id = req.name, path = path }
        reply = { ok = true }
      else
        reply = { ok = false, why = "no such draft" }
      end
    elseif t == "undraft" and a then
      local r = type(req.replaces) == "table" and req.replaces or {}

      a.ops[#a.ops + 1] = { type = "undraft", id = id_ok(req.name) and req.name or nil,
                            mailbox = type(r.mailbox) == "string" and r.mailbox or nil,
                            uid = math.tointeger(r.uid) }
      reply = { ok = true }
    elseif t == "add" and type(req.account) == "string" and req.account:match("^[^/]+@[^/]+$") then
      --
      -- **An account the window has just written**, signed in now: its
      -- folder read again, and one already running started over with what
      -- the folder says - a password typed again after a refusal.
      --
      local fresh = account_from(req.account)

      if fresh then
        if a then
          if a.session and not a.session.broken then a.session:fail("signing in again") end

          for i, each in ipairs(accounts) do
            if each == a then accounts[i] = fresh end
          end
        else
          accounts[#accounts + 1] = fresh
        end

        note(fresh, "added")
        publish()
        reply = { ok = true }
      else
        reply = { ok = false, why = "no account in " .. HOME .. "/" .. req.account }
      end
    elseif t == "password" and a and type(req.password) == "string" and req.password ~= ""
           and #req.password <= 512 then
      --
      -- **A new password, tried** (D5b): the account started over as `add`
      -- starts it, signing in with this one; kept only once the server has
      -- taken it (`settle_candidate`), so a mistyped one never replaces the
      -- right one - the bug `mail.md` names.
      --
      local fresh = a.account.auth ~= "oauth" and account_from(req.account) or nil

      if fresh then
        if a.session and not a.session.broken then a.session:fail("trying a new password") end

        fresh.candidate, fresh.tried = req.password, "trying"

        for i, each in ipairs(accounts) do
          if each == a then accounts[i] = fresh end
        end

        note(fresh, "trying a new password")
        publish()
        reply = { ok = true }
      else
        reply = { ok = false, why = a.account.auth == "oauth" and "it signs in with its provider"
                                    or "no account in " .. HOME .. "/" .. req.account }
      end
    elseif t == "remove" and a then
      if a.session and not a.session.broken then a.session:fail("removed") end

      -- Removed from Settings: its password goes from the keyring too.
      if req.forget then
        local gone = 0

        for _, e in ipairs(fs.mail_passwords() or {}) do
          if e.account == a.address and fs.mail_password_forget(e.id) then gone = gone + 1 end
        end
        print(("maild: %s: %d password%s forgotten"):format(a.address, gone, gone == 1 and "" or "s"))
      end

      for i = #accounts, 1, -1 do
        if accounts[i] == a then table.remove(accounts, i) end
      end

      note(a, "removed")
      publish()
      reply = { ok = true }
    elseif t == "open" and a and type(req.mailbox) == "string" then
      -- A POP3 account's folders are both here; nothing to look at there.
      if not a.pop then
        a.wanted[req.mailbox] = true
        a.wake = true
      end

      reply = { ok = true }
    elseif t == "flag" and a and a.pop and FLAGGABLE[req.flag] then
      -- Kept on the file by the window; POP3 has no flags to tell.
      index_flag(a, req.mailbox, uids_of(req.uids), req.flag, req.on ~= false)
      reply = { ok = true }
    elseif t == "flag" and a and type(req.mailbox) == "string" and FLAGGABLE[req.flag] then
      a.ops[#a.ops + 1] = { type = "flag", mailbox = req.mailbox, uids = uids_of(req.uids),
                            flag = req.flag, on = req.on ~= false }
      index_flag(a, req.mailbox, a.ops[#a.ops].uids, req.flag, req.on ~= false)
      reply = { ok = true }
    elseif (t == "older" or t == "body") and a and a.pop then
      reply = { ok = false, why = "a POP3 account already has all its mail here" }
    elseif t == "older" and a and type(req.mailbox) == "string" then
      a.ops[#a.ops + 1] = { type = "older", mailbox = req.mailbox }
      a.wake = true
      reply = { ok = true }
    elseif t == "body" and a and type(req.mailbox) == "string" and math.tointeger(req.uid) then
      a.ops[#a.ops + 1] = { type = "body", mailbox = req.mailbox, uid = math.tointeger(req.uid) }
      a.wake = true
      reply = { ok = true }
    elseif t == "folder" and a and FOLDER_ACTS[req.act] and type(req.id) == "string" then
      if a.pop then
        reply = { ok = false, why = "a POP3 account has no folders" }
      elseif not a.session or a.session.broken or not a.list then
        reply = { ok = false, why = "Mail is not connected to the server." }
      else
        a.ops[#a.ops + 1] = { type = "folder", act = req.act, id = req.id,
                              mailbox = type(req.mailbox) == "string" and req.mailbox or nil,
                              name = type(req.name) == "string" and req.name or nil }
        reply = { ok = true }
      end
    elseif MOVES[t] and a and type(req.mailbox) == "string" then
      a.ops[#a.ops + 1] = { type = t, mailbox = req.mailbox, uids = uids_of(req.uids),
                            to = type(req.to) == "string" and req.to or nil }
      reply = { ok = true }
    end

    pcall(sys.reply, who, reply)

    ::next::
  end
end

while true do
  local conns, alive = {}, 0

  for _, a in ipairs(accounts) do
    if a.session and not a.session.broken then
      a.session:step()
      conns[#conns + 1] = a.session.stream.conn
    end

    if coroutine.status(a.co) ~= "dead" then
      local ok, err = coroutine.resume(a.co)

      if not ok then
        note(a, "stopped on an error: " .. tostring(err))
        set_state(a, "error", tostring(err))

        if a.session and not a.session.broken then a.session:fail("stopped") end
        a.session = nil

        -- And started again, after the pause any failure gets.
        a.co = coroutine.create(function()
          pause(a, RETRY_SECONDS)
          return (a.pop and run_pop_account or run_account)(a)
        end)
      end
    end

    if coroutine.status(a.co) ~= "dead" then alive = alive + 1 end
  end

  step_sending(conns)
  save_indexes()

  if alive == 0 and (ONCE or not control) then break end

  answer()

  local tick = math.max(1, (sys.ticks() - asked < 30 * counter_hz) and hz // 50 or hz // 10)

  if #conns > 0 then
    fs.poll("/Network", conns, {}, nil, tick)
  else
    sys.sleep(tick)
  end
end

print("maild: done")
