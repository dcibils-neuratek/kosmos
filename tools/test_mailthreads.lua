-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Conversations and a mailbox's index, held on the Mac with no machine
-- booted (`docs/mailrework.md` R4): `user/lib/mailthreads.lua`, which says
-- which messages belong together, and `user/lib/mailindex.lua`, the line a
-- message has in its mailbox's index, which `maild` writes and the window
-- reads.
--
-- Made-up headers, as `docs/mail.md` N1 lists them: a conversation of five
-- across Inbox and Sent; a reply whose References were cut short; two
-- messages with the same subject that must stay apart; Gmail's thread
-- number winning over the headers. Each check has a control that fails it
-- alone, marked "control".
--
--   build/host/lua tools/test_mailthreads.lua

local checks, failed = 0, 0

local function ok(what, cond)
  checks = checks + 1

  if not cond then
    failed = failed + 1
    print("  FAIL: " .. what)
  end
end

use = function(path) error("no " .. path .. " on the Mac") end

local threads = dofile("user/lib/mailthreads.lua")
local index = dofile("user/lib/mailindex.lua")

--------------------------------------------------------------------------
-- Ids out of a header.
--------------------------------------------------------------------------

local ids = threads.ids("<one@example.org>  <two@example.net>\r\n <three@example.com>")

ok("References' ids in order, without brackets",
   #ids == 3 and ids[1] == "one@example.org" and ids[3] == "three@example.com")
ok("a bare id in In-Reply-To taken whole", threads.ids("  four@example.com ")[1] == "four@example.com")
ok("nothing in nothing", #threads.ids(nil) == 0 and #threads.ids("") == 0)

--------------------------------------------------------------------------
-- A conversation of five, across Inbox and Sent.
--------------------------------------------------------------------------

-- Priya begins it; Lena answers from Sent; Tom answers Lena; Lena again;
-- Ana last - each carrying the chain as a client does.
local five = {
  { box = "INBOX", id = "<p1@example.com>" },
  { box = "Sent", id = "<l1@example.com>", in_reply_to = "<p1@example.com>",
    references = "<p1@example.com>" },
  { box = "INBOX", id = "<t1@example.org>", in_reply_to = "<l1@example.com>",
    references = "<p1@example.com> <l1@example.com>" },
  { box = "Sent", id = "<l2@example.com>", in_reply_to = "<t1@example.org>",
    references = "<p1@example.com> <l1@example.com> <t1@example.org>" },
  { box = "INBOX", id = "<a1@example.com>", in_reply_to = "<l2@example.com>",
    references = "<p1@example.com> <l1@example.com> <t1@example.org> <l2@example.com>" },
}

local keys = {}

for i, h in ipairs(five) do keys[i] = threads.key(h) end

ok("the five share one key, the first message's id: " .. table.concat(keys, ","),
   keys[1] == "p1@example.com" and keys[2] == keys[1] and keys[3] == keys[1]
   and keys[4] == keys[1] and keys[5] == keys[1])

-- control: In-Reply-To alone, no References, still finds the parent.
ok("a reply with In-Reply-To alone takes its parent's key",
   threads.key{ id = "<x@e>", in_reply_to = "<p1@example.com>" } == "p1@example.com")

--------------------------------------------------------------------------
-- A reply whose References were cut short: only the last two kept.
--------------------------------------------------------------------------

local kept = { ["l2@example.com"] = "p1@example.com", ["t1@example.org"] = "p1@example.com" }
local function known(id) return kept[id] end

local short = { id = "<b1@example.com>", in_reply_to = "<l2@example.com>",
                references = "<t1@example.org> <l2@example.com>" }

ok("cut short: joined by what is kept", threads.key(short, known) == "p1@example.com")
-- control: without what is kept, the first reference that is left.
ok("control: cut short with nothing kept is its own first reference",
   threads.key(short) == "t1@example.org")

-- A reply that arrived before the message it answers: the earlier one then
-- finds its own id already named.
kept["late@example.com"] = "late@example.com"
ok("a message whose reply came first joins it",
   threads.key({ id = "<late@example.com>" }, function(id) return kept[id] end) == "late@example.com")

--------------------------------------------------------------------------
-- The same subject from two people: two conversations.
--------------------------------------------------------------------------

local hello1 = threads.key{ id = "<h1@example.net>", subject = "Hello" }
local hello2 = threads.key{ id = "<h2@example.org>", subject = "Hello" }

ok("two Hellos stay apart", hello1 ~= hello2 and hello1 == "h1@example.net")
-- control: a message with no id and no references has no key.
ok("control: nothing named, no key", threads.key{ subject = "Hello" } == nil)

--------------------------------------------------------------------------
-- Gmail's number wins over the headers.
--------------------------------------------------------------------------

ok("X-GM-THRID wins", threads.key{ id = "<a1@example.com>", references = "<p1@example.com>",
                                   gm_thrid = "1781234567890" } == "gm:1781234567890")
-- control: an empty number is no number.
ok("control: an empty Gmail number is none",
   threads.key{ id = "<a1@example.com>", references = "<p1@example.com>", gm_thrid = "" }
   == "p1@example.com")

--------------------------------------------------------------------------
-- Rows into conversations.
--------------------------------------------------------------------------

-- Newest first, as the list keeps them: Ana's reply, a newsletter, Tom's,
-- one Hello, Priya's, the other Hello, and one with no key.
local rows = {
  { name = "a1", thread = "p1@example.com", seen = false },
  { name = "news", thread = "news@example.net", seen = true },
  { name = "t1", thread = "p1@example.com", seen = true },
  { name = "h2", thread = "h2@example.org", seen = false },
  { name = "p1", thread = "p1@example.com", seen = false },
  { name = "h1", thread = "h1@example.net", seen = true },
  { name = "lone", thread = nil, seen = true },
  { name = "lone2", thread = nil, seen = true },
}

local c = threads.group(rows, function(r) return r.thread end, function(r) return not r.seen end)

ok("seven rows of conversations, where each one's newest was: " .. #c,
   #c == 6 and c[1].newest.name == "a1" and c[2].newest.name == "news"
   and c[3].newest.name == "h2" and c[4].newest.name == "h1"
   and c[5].newest.name == "lone" and c[6].newest.name == "lone2")
ok("the five-message one holds three here, newest first, two unread",
   c[1].count == 3 and c[1].rows[2].name == "t1" and c[1].rows[3].name == "p1" and c[1].unseen == 2)
-- control: grouped by a key that is always the same, everything is one.
ok("control: one key, one conversation", #threads.group(rows, function() return "k" end) == 1)

-- Ten thousand rows in a few hundred conversations, timed on this Mac.
do
  local big = {}

  for i = 10000, 1, -1 do big[#big + 1] = { thread = "t" .. (i % 700) } end

  local t0 = os.clock()
  local g = threads.group(big, function(r) return r.thread end)
  local ms = (os.clock() - t0) * 1000

  ok("10,000 rows grouped into 700 conversations", #g == 700)
  print(("  10,000 rows grouped in %.1f ms on this Mac"):format(ms))
end

--------------------------------------------------------------------------
-- The index's line.
--------------------------------------------------------------------------

local e = { uid = 30, date = 1791443700, seen = true, flagged = false, answered = true,
            attachments = 1, thread = "p1@example.com", id = "<three@example.com>",
            from = "Ana Ruiz", from_address = "ana@example.com",
            subject = "The photos\tand a tab", preview = "Here they are.\nA second line \\ and a slash" }

local line = index.line(e)
local back = index.entry(line)

ok("a line has no line's end in it", not line:find("\n", 1, true))
ok("a line read back is the entry",
   back.uid == 30 and back.date == 1791443700 and back.seen == true and back.flagged == false
   and back.answered == true and back.attachments == 1 and back.thread == "p1@example.com"
   and back.id == "<three@example.com>" and back.from == "Ana Ruiz"
   and back.from_address == "ana@example.com" and back.subject == "The photos\tand a tab"
   and back.preview == "Here they are.\nA second line \\ and a slash")
ok("partial is kept", index.entry(index.line{ uid = 2, partial = true }).partial == true)
ok("a long preview cut to what a row shows, whole characters",
   #index.entry(index.line{ uid = 3, preview = ("é"):rep(200) }).preview <= index.PREVIEW
   and utf8.len(index.entry(index.line{ uid = 3, preview = ("é"):rep(200) }).preview) ~= nil)
-- control: a line that is not one is refused.
ok("control: a line without a UID is not an entry", index.entry("x\t\t\t\t\t\t\t\t\t") == nil)

local text = index.format({ { uid = 9, subject = "nine" }, { uid = 2, subject = "two" } })
local parsed = index.parse(text)

ok("the file oldest first, with its header",
   text:sub(1, #index.HEADER + 1) == index.HEADER .. "\n" and parsed[1].uid == 2 and parsed[2].uid == 9)
ok("control: a file of another version is not read",
   index.parse("kosmos-mail-index 0\n1\t\t\t0\t\t\t\t\t\t\n") == nil)

--------------------------------------------------------------------------
-- `maild`'s copy, over a disk in a table.
--------------------------------------------------------------------------

local files = {}
local io_ = { read = function(p) return files[p] end,
              write = function(p, t) files[p] = t return true end }

local ix = index.open("/Home/Mail/lena@example.com/INBOX", io_)

ok("a mailbox with no index yet", ix.found == false and #ix:entries() == 0)

ix:put{ uid = 1, id = "<p1@example.com>", thread = "p1@example.com", subject = "Plans" }
ix:put{ uid = 2, id = "<t1@example.org>", thread = "p1@example.com", subject = "Re: Plans", seen = true }
ix:put{ uid = 3, id = "<n1@example.net>", thread = "n1@example.net", subject = "News" }

ok("saved once, when something changed", ix:save() == true and files["/Home/Mail/lena@example.com/INBOX/index"])

local writes = 0
io_.write = function(p, t) writes = writes + 1 files[p] = t return true end

ix:save()
ok("not written again when nothing changed", writes == 0)

ok("a kept message's conversation by its id, brackets or not",
   ix:thread_of_id("<t1@example.org>") == "p1@example.com" and ix:thread_of_id("t1@example.org") == "p1@example.com")
ok("a cut-short reply keyed through the index",
   threads.key({ id = "<x@e>", references = "<t1@example.org>" },
               function(id) return ix:thread_of_id(id) end) == "p1@example.com")

ix:update(1, { seen = true })
ix:remove(3)
ix:save()

local again = index.open("/Home/Mail/lena@example.com/INBOX", io_)
local n, unseen = again:count()

ok("read back: two kept, none unread, the oldest 1", again.found and n == 2 and unseen == 0
   and again:oldest() == 1)
ok("a removed message's id names nothing", again:thread_of_id("<n1@example.net>") == nil)
-- control: a flag set to what it was is no change.
writes = 0
again:update(2, { seen = true })
again:save()
ok("control: a flag set to what it was writes nothing", writes == 0)

-- Ten thousand lines: formatted and parsed, timed on this Mac.
do
  local big = {}

  for i = 1, 10000 do
    big[i] = { uid = i, date = 1791443700 + i, seen = i % 3 == 0, attachments = i % 7 == 0 and 1 or 0,
               thread = "t" .. (i % 700) .. "@example.com", id = "<m" .. i .. "@example.com>",
               from = "Sender " .. (i % 50), from_address = "s" .. (i % 50) .. "@example.com",
               subject = "Subject number " .. i, preview = ("A line of words for the preview. "):rep(3) }
  end

  local t0 = os.clock()
  local text_ = index.format(big)
  local t1 = os.clock()
  local back_ = index.parse(text_)
  local t2 = os.clock()

  ok("10,000 lines read back", back_ and #back_ == 10000 and back_[10000].uid == 10000)
  print(("  10,000 lines: %d KB, formatted in %.1f ms, parsed in %.1f ms on this Mac")
        :format(#text_ // 1024, (t1 - t0) * 1000, (t2 - t1) * 1000))
end

if failed > 0 then
  print(("FAIL: %d of %d checks on conversations and the mail index"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on conversations and the mail index (five messages across Inbox and "
       .. "Sent as one, a cut-short reply joined by what is kept, two Hellos apart, Gmail's number "
       .. "first; rows grouped where each newest was; an index line read back as written, the file "
       .. "by UID, another version refused, maild's copy written only on a change)"):format(checks))
