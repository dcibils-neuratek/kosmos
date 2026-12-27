-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text files
-- kosmos: icon mail
-- kosmos: name Mail
-- kosmos: section Internet
-- kosmos: about Your mail: mailboxes, conversations, and writing back
-- kosmos: needs keyring-mail
-- kosmos: image webkit optional
--
-- Kosmos Mail: mailboxes down the side, the messages in the middle, the one
-- chosen on the right (`docs/mail.md` M4; the windows `docs/mail.html`,
-- agreed by Diego on 8 October 2026: "as recommended, go ahead and build
-- it").
--
--   mail                    the accounts in /Home/Mail, as `maild` keeps them
--   mail --add              Add Account, at once
--
-- **The thinnest layer** (`CLAUDE.md`, kits supply and applications
-- orchestrate): `maild` speaks to the servers and keeps each message as a
-- file with its facts as attributes; the Mail Kit reads a message; Write's
-- engine (`pageset`, `pagedraw`) sets its text on a page as wide as the pane
-- and as tall as the text. This decides what is shown and what a press
-- does - and **never speaks IMAP, and never waits on the network**.
--
-- **What a person does is shown at once and sent after**: a message read,
-- flagged, archived or deleted changes here in the frame it was pressed,
-- and `maild` is asked to make the server agree. What `maild` learns comes
-- back through `/Temporary/maild/status`, read on this window's own clock.
--
-- A window that draws its own pixels (`pixelkit`), as Maps and Write are:
-- a message's page is drawn into a surface of its own and copied in.
--
-- **An HTML message is drawn as its sender drew it** (`docs/mailweb.md`):
-- by WebKit, the engine JetSki uses - Mail runs in Kosmos's WebKit image
-- (`-- kosmos: image webkit optional`) - with no scripts and no forms; a
-- picture sent inside it (`cid:`) shown at once, from the Mail Kit's part;
-- the network held by WebKit's own content rule until Load Pictures is
-- pressed, because fetching a picture tells its sender the message was
-- read. Links open in JetSki (`weblink.lua`). On a machine without the
-- WebKit image Mail starts in the system's own, and shows the message's
-- text, offering WebKit.
--
-- **Writing** (M6) is the composer's (`mailcompose.lua`), a window of its
-- own for each message, polled here beside this one: New Message, Reply,
-- Reply All and Forward open one, and a draft pressed in Drafts opens in
-- one. What it writes `maild` sends; the Outbox's state is in the header.

--
-- **One environment, and a file for each pane** (`docs/mailrework.md` R1).
-- Mail was one chunk at Lua's limit of two hundred locals, so every new
-- feature meant moving an old one into a table first. Now every name of
-- the window lives in one table, `M`, which this file and its panes run
-- in: `mailside.lua` (the mailboxes), `maillist.lua` (the list),
-- `mailpane.lua` (the message) and `mailsheet.lua` (Add Account). Each pane
-- file is a function given `M` as its `_ENV`, so a name one sets is the
-- name the others read, exactly as when they were one file - which is what
-- let them be moved without a line of them changing. A name not in `M` is
-- looked up in the program's own environment, `sys`, `fs`, `gfx` and Lua's.
--
local M = setmetatable({}, { __index = _ENV })
local _ENV = M

ui = use("/Kosmos/Libraries/ui.lua")
wmproto = use("/Kosmos/Libraries/wmproto.lua")
keys = use("/Kosmos/Libraries/keys.lua")
files = use("/Kosmos/Libraries/files.lua")
markup = use("/Kosmos/Libraries/markup.lua")
regions = use("/Kosmos/Libraries/regions.lua")
clock = use("/Kosmos/Libraries/clock.lua")
richtext = use("/Kosmos/Libraries/richtext.lua")
mailtext = use("/Kosmos/Libraries/mailtext.lua")
writedoc = use("/Kosmos/Libraries/writedoc.lua")
pageset = use("/Kosmos/Libraries/pageset.lua")
pagedraw = use("/Kosmos/Libraries/pagedraw.lua")
faces = use("/Kosmos/Libraries/faces.lua")
pk = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
mailkit = use("/Kosmos/Kits/mail")
http = use("/Kosmos/Libraries/http.lua")
imap = use("/Kosmos/Libraries/imap.lua")
compose = use("/Kosmos/Libraries/mailcompose.lua")
prefs = use("/Kosmos/Libraries/prefs.lua")

-- **WebKit draws an HTML message** (`docs/mailweb.md` W5), when Mail runs
-- in the WebKit image; anywhere else there is no kit by that name, and the
-- message is its text.
--
-- **Private, as a private window is** (`docs/private.md` P1): Mail's pages
-- keep nothing - no cookie a picture's server sets, no cache - and its
-- network process is handed no `/Home`. A message's pictures, once loaded,
-- leave nothing behind for the next message's sender to read.
webkit_found, webkit = pcall(use, "/Kosmos/Kits/webkit")

if not webkit_found or type(webkit) ~= "table" then webkit = false end

if webkit then
  webkit.private()
  print("mail: HTML by WebKit")
else
  print("mail: no WebKit here; HTML is shown as text")
end

webkit_asked = false
theme = ui.theme
L = ui.layout

HOME = "/Home/Mail"
STATUS = "/Temporary/maild/status"

counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

screen = gfx.screen()
sw, sh = 1280, 800

if screen then sw, sh = screen:size() end

W = math.min(1220, sw - 60)
H = math.min(740, sh - 100)

-- The status bar along the bottom.
STAT = 26

-- `drops`: messages dragged from the list onto a mailbox come back here
-- (`docs/mailrework.md` R3).
win = ui.window{ title = "Mail", w = W, h = H, direct = true, header = true,
                       resizable = true, centre = true, drops = true }

if not win or not win:surface() then
  print("mail: no window")
  return
end

--
-- **Copy, cut, paste and select-all** (`docs/clipboard.md`): the field with
-- the keyboard's - the sheet's, the chooser's or the search - and with
-- none, select-all chooses every message; the kit answers the rest with
-- its notice until the list copies (N-series). The kit hands each here
-- (`window:dispatch_edit`), and draws the window again after.
--
win.on_edit = function(_, kind)
  local f, after = focused_field()

  if f then
    local was = f.text
    local done = f:edit(kind)

    if done and f.text ~= was then after() end

    print(("mail: edit %s in a field: %s"):format(kind, done and "done" or "refused"))

    -- What a sheet's field holds after it, for the harness - a password's
    -- never.
    if sheet then
      local _, field = sheet_focused()

      print(("mail: account field %s holds %s"):format(field.key,
            field.secret and "(secret)" or ("%q"):format(f.text)))
    end

    return done
  end

  if kind == "selectall" and not sheet then
    choose_every()
    print("mail: edit selectall: every message chosen")
    return true
  end

  -- Copy with no field: the words selected on WebKit's page, when there
  -- are any (`docs/mailweb.md`).
  if kind == "copy" and not sheet then
    local words = page_selected()

    if words and wmproto.copy(words) then
      print(("mail: copied %d characters from the page"):format(#words))
      return true
    end
  end

  return false
end

-- A composer's address book is gathered on this window's worker, never in
-- this loop (`docs/mailrework.md` R2, `mailcompose.lua`'s `gather_book`).
compose.asker = win

-- The pointer's moves with no button held, while Mail has focus: a link's
-- address goes in the status bar before it is pressed (D2).
wmproto.track(win.handle, true)

-- **Woken when WebKit has news** (as JetSki is, `testing.md` 18.855): the
-- window manager's code for this window and its door handed to the kit,
-- which pulses them once a slice, so a page's picture, its end and a link
-- pressed answer the poll rather than waiting for its tick. The pulse comes
-- as a `changed` event with that code, and is nothing else to do.
if webkit then
  local r = fs.send("/Running/wm", { type = "watch_code", window = win.handle })

  if r and r.code and r.passed then
    webkit.wake(r.passed, r.code)

    local code, folder_changed = r.code, win.folder_changed

    function win:folder_changed(ev)
      if ev.code == code then return end
      return folder_changed(self, ev)
    end
  end
end

SIDE_W, LIST_W = 230, 360
ROW_H = 76
sidebar = true

-- The paper a message is set on: the drawing's, light in every look, as a
-- letter is.
PAPER = 0xfff7f7f5
INK = "#22252b"
QUOTE_INK = "#5b6677"

-- Points to pixels: 96 to the inch on a screen, 72 points to it.
SCALE = 4 / 3

--------------------------------------------------------------------------
-- What `maild` says, and the accounts as they are kept.
--------------------------------------------------------------------------

status = { accounts = {}, version = -1 }
accounts = {}             -- { address, name, boxes = { ... } }
current = nil             -- { account, box } - the mailbox shown
said = ""                 -- the list's line under the mailbox's name

-- The mailboxes in the drawing's order: what each is for, then the rest by
-- name.
ORDER = { inbox = 1, drafts = 2, sent = 3, archive = 4, junk = 5, trash = 6 }
USE_ICON = { inboxes = "inbox", inbox = "inbox", drafts = "page", sent = "sent", archive = "archive",
                   junk = "junk", trash = "trash", all = "archive", flagged = "flag",
                   important = "star" }

--
-- **A mailbox as a person reads it** (the M700, 8 October: Gmail's came out
-- as `[Gmail]/Sent Mail` and `[Airmail]/Done`): its last name, indented
-- under its parent - and Gmail's own `[Gmail]`, which holds Gmail's
-- mailboxes and cannot be opened, left out of the path and the list. A
-- mailbox kept for a use is named by its last name alone and comes first.
--
function shaped(b)
  local path = tostring(b.title or b.name):gsub("^%[Gmail%]/", "")
  local parts = {}

  for part in path:gmatch("[^/]+") do parts[#parts + 1] = part end

  b.path = path
  b.label = b.use == "inbox" and "Inbox" or parts[#parts] or path
  b.depth = b.use and 0 or math.max(0, #parts - 1)

  return b
end

function sorted_boxes(boxes)
  local out = {}

  for _, b in ipairs(boxes or {}) do
    if b.selectable ~= false and tostring(b.name) ~= "[Gmail]" then
      out[#out + 1] = shaped(b)
    end
  end

  table.sort(out, function(x, y)
    local ox, oy = ORDER[x.use] or (x.use and 50) or 99, ORDER[y.use] or (y.use and 50) or 99

    if ox ~= oy then return ox < oy end
    return x.path:lower() < y.path:lower()
  end)

  return out
end

--
-- The accounts: `maild`'s status when it is running, and what each
-- account's folder keeps when it is not - so a window opened with `maild`
-- stopped still shows the mail already kept.
--
said_boxes = nil

function read_accounts()
  local from_status = {}

  for _, a in ipairs(status.accounts or {}) do from_status[a.address] = a end

  local out = {}

  for _, name in ipairs(fs.list(HOME) or {}) do
    local account = fs.read(HOME .. "/" .. name .. "/account")

    local incoming = type(account) == "table" and (account.imap or account.pop3)

    if incoming then
      local st = from_status[account.address or name] or {}
      local boxes = st.boxes

      if not boxes or #boxes == 0 then
        boxes = {}

        for _, b in ipairs(fs.read(HOME .. "/" .. name .. "/mailboxes") or {}) do
          boxes[#boxes + 1] = { name = b.name, title = b.title, use = b.use,
                                folder = HOME .. "/" .. name .. "/" .. (b.title or b.name),
                                selectable = b.selectable, delimiter = b.delimiter }
        end
      end

      out[#out + 1] = { address = account.address or name, name = account.name,
                        kind = account.pop3 and "pop3" or account.kind, host = incoming.host, state = st.state,
                        why = st.why, gmail = st.gmail, folder = st.folder,
                        boxes = sorted_boxes(boxes) }
    end
  end

  table.sort(out, function(x, y) return x.address < y.address end)
  accounts = out

  -- What a composer may write from (M8).
  local from = {}

  for _, a in ipairs(accounts) do from[#from + 1] = { address = a.address, name = a.name or "" } end
  compose.set_accounts(from)

  -- Said when they change, as a person reads them: a dash a level down.
  local words = {}

  for _, acc in ipairs(accounts) do
    for _, b in ipairs(acc.boxes) do
      words[#words + 1] = ("-"):rep(b.depth or 0) .. tostring(b.label)
    end
  end

  words = table.concat(words, ", ")

  if words ~= said_boxes and words ~= "" then
    said_boxes = words
    print("mail: mailboxes " .. words)
  end
end

function account_of(address)
  for _, a in ipairs(accounts) do
    if a.address == address then return a end
  end

  return nil
end

function box_of(a, name)
  for _, b in ipairs(a and a.boxes or {}) do
    if b.name == name then return b end
  end

  return nil
end

function box_for(a, use)
  for _, b in ipairs(a and a.boxes or {}) do
    if b.use == use then return b end
  end

  return nil
end

--------------------------------------------------------------------------
-- Asking `maild`: after the frame that shows what was asked.
--------------------------------------------------------------------------

outbox = {}
launched = false

-- A request's UIDs go as IMAP writes them, "3:5,9": two hundred chosen
-- were two hundred numbers in a table, more than a message holds, where
-- the range is a few bytes however many are chosen.
function ask(req)
  if type(req.uids) == "table" then req.uids = imap.set(req.uids) end
  outbox[#outbox + 1] = req
end

-- `maild` started if it is not running: by the window manager, as the
-- Deskbar would, so it outlives this window.
function start_maild()
  if fs.getattr("/Running/maild") or launched then return end

  launched = true
  fs.send("/Running/wm", { type = "launch", program = "maild", wait = false })
  print("mail: maild started")
end

--
-- **Every request to `maild` is made on the window's worker** (`docs/mailrework.md`
-- R2, `win:ask`, `docs/nowait.md` N3): a `maild` busy or slow to answer
-- holds the worker and never a frame. The requests a pass gathered go as
-- one job, in the order they were asked, and each that `maild` did not
-- take is said when the job comes back. A worker runs Lua text in a state
-- of its own, so the job is text and the requests its arguments.
--
ASK_MAILD = [[
local list = ...
local refused = {}

for _, req in ipairs(list) do
  local reply, why = fs.send("/Running/maild", req)

  if not (reply and reply.ok) then
    refused[#refused + 1] = ("%s: %s"):format(tostring(req.type), tostring(reply and reply.why or why))
  end
end

return refused
]]

function send_asked()
  if #outbox == 0 then return end

  if not fs.getattr("/Running/maild") then
    start_maild()
    return                          -- kept, for when it has its name
  end

  -- As many of them as one message to the worker holds; the rest wait for
  -- the next pass, still in the order they were asked.
  local list, rest = {}, {}

  for _, req in ipairs(outbox) do
    if #rest == 0 then
      list[#list + 1] = req
      if #list > 1 and not sys.fits(list) then rest[1], list[#list] = req, nil end
    else
      rest[#rest + 1] = req
    end
  end

  outbox = rest

  win:ask(ASK_MAILD, list, function(refused, why)
    if not refused then
      print(("mail: %d requests not asked of maild: %s"):format(#list, tostring(why)))
      return
    end

    for _, words in ipairs(refused) do print("mail: maild did not take " .. words) end
  end, "maild")
end

--------------------------------------------------------------------------
-- The panes, each a file of its own run in this environment: the list
-- first, since the others read its rows.
--------------------------------------------------------------------------

use("/Kosmos/Libraries/mailperson.lua")(M)
use("/Kosmos/Libraries/maillist.lua")(M)
use("/Kosmos/Libraries/mailpane.lua")(M)
use("/Kosmos/Libraries/mailsheet.lua")(M)
use("/Kosmos/Libraries/mailside.lua")(M)
use("/Kosmos/Libraries/mailfolder.lua")(M)

read_people()

--------------------------------------------------------------------------
-- Drawing.
--------------------------------------------------------------------------

controls = {
  side = { icon = "sidebar" },
  compose = { icon = "compose" },
  reply = { icon = "reply" },
  replyall = { icon = "replyall" },
  forward = { icon = "forwardmail" },
  archive = { icon = "archive" },
  move = { icon = "moveto" },
  junk = { icon = "junk" },
  delete = { icon = "trash" },
  flag = { icon = "flag" },
  fetch = { icon = "reload" },
  dots = { icon = "more" },
}

-- The drawing's groups (`docs/mailrework.html`): writing, answering, what
-- happens to the message, and getting mail. Mark as Read is the right
-- button's and Control-Shift-U's, as the page has it.
RIGHT = { "compose", "|", "reply", "replyall", "forward", "|", "archive", "move", "junk",
                "delete", "flag", "|", "fetch", "dots" }

--
-- **When the window is too narrow, the right-most groups fold into ⋮**
-- (`hig.md` 3.3, `mailrework.html`): Get Mail first, then what happens to
-- a message, then answering. New Message stays. Every tool is in ⋮ already
-- (`dots_items`), so nothing folded is out of reach. The search beside them
-- is 240 wide where there is room and never under 160.
--
GROUPS = { { "compose" }, { "reply", "replyall", "forward" },
           { "archive", "move", "junk", "delete", "flag" }, { "fetch" } }
SEARCH_W, SEARCH_MIN = 240, 160

said_places = nil

function place_controls()
  local three = (win.lights and win.lights.w) or 68
  local x = W - L.lights_in - three - L.head_edge - 26

  controls.side.x, controls.side.y = L.head_edge, pk.centre(26)
  controls.dots.x, controls.dots.y = x, pk.centre(26)

  -- What the subject needs: the sidebar's button, "Mail" and a little of
  -- its sub-line.
  local least = controls.side.x + 26 + 10 + gfx.measure("Mail", "title") + 8 + 90
  local kept = 1

  for k = #GROUPS, 1, -1 do
    local w = 0

    for g = 1, k do w = w + #GROUPS[g] * 30 + 10 end
    kept = k
    if x - w - 12 - SEARCH_MIN >= least then break end
  end

  for g, group in ipairs(GROUPS) do
    for _, name in ipairs(group) do controls[name].folded = g > kept or nil end
  end

  x = x - 10

  for g = kept, 1, -1 do
    for i = #GROUPS[g], 1, -1 do
      local name = GROUPS[g][i]

      x = x - 30
      controls[name].x, controls[name].y = x, pk.centre(26)
    end

    if g > 1 then x = x - 10 end
  end

  for g = kept + 1, #GROUPS do
    for _, name in ipairs(GROUPS[g]) do controls[name].x, controls[name].y = -100, -100 end
  end

  local right = x - 12
  local w = math.max(SEARCH_MIN, math.min(SEARCH_W, right - least))

  search.x, search.y, search.w, search.h = right - w, pk.centre(31), w, 31
  search_scope.x, search_scope.y = search.x + search.w - 44, search.y + 4
  search_scope.w, search_scope.h = 40, search.h - 8

  local where = ("compose %d,%d reply %d,%d replyall %d,%d forward %d,%d side %d,%d archive %d,%d move %d,%d junk %d,%d delete %d,%d flag %d,%d fetch %d,%d dots %d,%d list %d,%d rows %d")
    :format(controls.compose.x, controls.compose.y, controls.reply.x, controls.reply.y,
            controls.replyall.x, controls.replyall.y, controls.forward.x, controls.forward.y,
            controls.side.x, controls.side.y, controls.archive.x, controls.archive.y,
            controls.move.x, controls.move.y, controls.junk.x, controls.junk.y,
            controls.delete.x, controls.delete.y, controls.flag.x, controls.flag.y,
            controls.fetch.x, controls.fetch.y,
            controls.dots.x, controls.dots.y, sidebar and SIDE_W or 0, L.head + LIST_HEAD, ROW_H)
    .. (" folded %d"):format(#GROUPS - kept)

  if where ~= said_places then
    said_places = where
    print("mail: places " .. where)
  end
end

-- What the Outbox is doing, for the header: "Sending 1 message", or why
-- one was not sent.
function outbox_said()
  local sending, failed, later = 0, nil, {}

  for _, o in ipairs(status.outbox or {}) do
    if o.state == "sending" then sending = sending + 1 end
    if o.state == "failed" and not failed then failed = o end
    if o.state == "later" then later[#later + 1] = o end
  end

  if failed then
    return ("Not sent: %s \u{2014} %s"):format(failed.subject ~= "" and failed.subject or "(no subject)",
                                            tostring(failed.why))
  end

  if sending > 0 then
    return ("Sending %d %s\u{2026}"):format(sending, sending == 1 and "message" or "messages")
  end

  -- Sent later (D4b): when, for one; how many, for several - each is in
  -- the menu's Waiting to Send.
  if #later == 1 then return "1 message to send " .. later_words(later[1].send_at) end
  if #later > 1 then return ("%d messages waiting to be sent"):format(#later) end

  return nil
end

--
-- **When a message sent later goes**, as a person says it: "Tomorrow at
-- 08:00", "Today at 18:30", "Mon 7 Dec at 08:00".
--
function later_words(epoch)
  local now = clock.now()

  epoch = math.tointeger(epoch)
  if not (now and epoch) then return "later" end

  local t = clock.at(epoch, now.offset)
  local day = (epoch + now.offset * 60) // 86400 - (now.epoch + now.offset * 60) // 86400
  local words = day == 0 and "Today" or day == 1 and "Tomorrow"
                or ("%s %d %s"):format(clock.DAYS[t.weekday + 1], t.day, clock.MONTHS[t.month])

  return ("%s at %02d:%02d"):format(words, t.hour, t.min)
end

--
-- **Waiting to Send**, in the menu while anything is (D4b): each message
-- sent later by its subject and when it goes, and from it Send Now, or
-- Don't Send, which takes it back from `maild` and opens it again to write
-- on, as Undo Send does.
--
function waiting_items()
  local out = {}

  for _, o in ipairs(status.outbox or {}) do
    if o.state == "later" then
      local id = o.id

      out[#out + 1] = {
        text = (o.subject or "") ~= "" and o.subject or "(no subject)", hint = later_words(o.send_at),
        submenu = {
          { text = "Send Now", on_choose = function() ask{ type = "send_now", name = id } end },
          { text = "Don't Send", on_choose = function() dont_send(id) end },
        },
      }
    end
  end

  return out
end

-- Taken back from `maild` and opened again: Undo Send's path, from the menu.
function dont_send(id)
  local ok, reply = pcall(fs.send, "/Running/maild", { type = "unsend", name = id })

  if ok and type(reply) == "table" and reply.ok then
    print("mail: did not send " .. id)
    opened(compose.reopen(id, next_place()))
  else
    print("mail: too late to keep " .. id)
  end
end

function draw_header(s)
  local sub = current and ("%s \u{00b7} %d unread"):format(current.box.label or current.box.title,
                                                       current.box.unseen or 0)
              or ""

  sub = outbox_said() or sub

  pk.header(s, 0, 0, W, "Mail", sub, search.x - 12, controls.side.x + 26 + 10)
  draw_search(s)

  local row = chosen_row()
  local f = row and facts_of(row) or {}

  controls.side.pressed = sidebar
  controls.flag.pressed = f.flagged == true
  controls.flag.icon = f.flagged and "flagged" or "flag"

  for _, name in ipairs({ "archive", "move", "junk", "delete", "flag", "reply", "replyall", "forward" }) do
    controls[name].disabled = row == nil
  end

  controls.compose.disabled = #accounts == 0

  for name, b in pairs(controls) do
    if name ~= "|" and not b.folded then pk.iconbutton(s, b) end
  end

  -- The rules between the groups that are shown, as the drawing parts them.
  for g = 2, #GROUPS do
    local after = controls[GROUPS[g][1]]

    if not after.folded then s:fill(after.x - 6, pk.centre(20), 1, 20, theme.line_soft) end
  end
end





--
-- **The status bar** (Diego, 9 October 2026: "mail app needs a status bar at
-- the bottom like the browser has"): what Mail and `maild` are doing, from
-- `maild`'s own status - signing in, checking, sending, an account's error
-- - and when nothing is happening, that every account is up to date - at
-- its right, as `mailrework.html` draws it, with how many conversations and
-- how many unread at its left.
--
statusbar = { said = nil }

--
-- **Undo Send** (`docs/mailrework.md` D4): for the seconds `maild` holds a
-- message, the status bar says who it was sent to and offers Undo Send,
-- which takes it back from `maild` and opens its composer again.
--
undo = nil                      -- { id, to, until_at, at = its place }

function statusbar.words()
  local busy, broken = {}, nil

  for _, a in ipairs(status.accounts or {}) do
    if a.state == "signing in" then
      busy[#busy + 1] = "Signing in to " .. tostring(a.address)
    elseif a.state == "syncing" then
      busy[#busy + 1] = "Checking " .. tostring(a.address)
    elseif a.state == "error" and not broken then
      broken = ("%s: %s"):format(tostring(a.address), tostring(a.why or "an error"))
    end
  end

  if undo then return "Sent to " .. tostring(undo.to), false end

  local sending = outbox_said()

  if sending then return sending, sending:match("^Not sent") ~= nil end
  if #busy > 0 then return busy[1] .. "\u{2026}", false end
  if broken then return broken, true end

  if #accounts == 0 then return "", false end
  if not fs.getattr("/Running/maild") then return "Not checking for mail", false end

  return "Up to date", false
end

-- What the mailbox holds, at the bar's left as the drawing has it: "48
-- conversations, 3 unread".
function statusbar.counts()
  if not current then return "" end

  local n = #shown
  local what = conversations and query == "" and (n == 1 and "conversation" or "conversations")
               or (n == 1 and "message" or "messages")
  local unread = current.box.unseen or 0

  return unread > 0 and ("%d %s, %d unread"):format(n, what, unread) or ("%d %s"):format(n, what)
end

hovered_link = nil

function statusbar.draw(s)
  local y = H - STAT
  local left, bad = statusbar.words()
  local counts = ui.fitted(hovered_link or statusbar.counts(), W // 2 - 20)
  local ty = y + (STAT - gfx.height()) // 2
  local right = W - 10

  s:fill(0, y, W, STAT, theme.window)
  s:fill(0, y, W, 1, theme.line_soft)

  -- Undo Send, in the accent at the bar's right end, its words before it.
  if undo then
    local uw = gfx.measure("Undo Send")
    local at = { x = right - uw, y = y, w = uw, h = STAT }

    s:text(at.x, ty, "Undo Send", theme.accent)

    if not undo.at or undo.at.x ~= at.x or undo.at.y ~= at.y then
      print(("mail: undo send at %d,%d"):format(at.x + uw // 2, at.y + STAT // 2))
    end

    undo.at = at
    right = at.x - 16
  end

  local room = right - 10 - (counts ~= "" and gfx.measure(counts) + 24 or 0)
  local words = ui.fitted(left, math.max(0, room))

  s:text(10, ty, counts, theme.text_dim)
  s:text(right - gfx.measure(words), ty, words, bad and (theme.bad or theme.text) or theme.text_dim)

  if left ~= statusbar.said then
    statusbar.said = left
    print("mail: status " .. left)
  end
end

function draw_all()
  local s = win:surface()

  place_controls()

  if #accounts == 0 then
    draw_no_account(s)
  else
    draw_list(s)
    draw_message(s)
    draw_sidebar(s)
  end

  draw_header(s)
  if #accounts > 0 then statusbar.draw(s) end
  draw_sheet(s)
  draw_chooser(s)
  draw_folder_sheet(s)
  draw_person(s)

  return win:commit{ x = 0, y = 0, w = W, h = H }
end

--------------------------------------------------------------------------
-- Keys and presses.
--------------------------------------------------------------------------

decode = keys.decoder()

-- The search's words changed: the list filtered again.
function searched()
  query = search.text
  filter()
  print(("mail: %d shown for %q%s"):format(#shown, query, search_all and " in all mail" or ""))
end

--
-- **The field with the keyboard** - the sheet's, the chooser's or the
-- search - or nil, and what to do once its words changed. Copy, cut,
-- paste and select-all go to it (`on_edit` below); every field is a
-- `pk.textfield`, edited as the kit's own fields are.
--
function focused_field()
  if sheet then
    local e, field = sheet_focused()

    return e, function() sheet[field.key] = e.text end
  end

  if chooser then return chooser.edit, function() chooser.lit = 1 end end
  if person_sheet then return person_field(), function() end end
  if folder_sheet and folder_sheet.edit then return folder_sheet.edit, function() end end
  if search_focused then return search, searched end

  return nil
end

function key(c)
  local k, mods = keys.parts(c)

  if sheet then return sheet_key(k, mods, c) end
  if chooser then return chooser_key(k, mods, c) end
  if folder_sheet then return folder_key(k, mods, c) end
  if (person_card or person_sheet) and person_key(k, mods, c) then return true end
  if person_sheet then return false end

  if search_focused then
    if k == keys.ESCAPE then
      search_focused = false
      print("mail: search left")
    elseif k == keys.ENTER or k == 10 then
      search_focused = false
    else
      local was = search.text

      if not search:key(c) then return false end
      if search.text ~= was then searched() end
    end

    return true
  end

  -- **Mail's keys are Control's** (`docs/mailrework.md` R3, decision 7):
  -- shown beside each command in the right button's menu, and not in
  -- Shortcuts, which lists the desktop's keys. Control and a letter is one
  -- byte; with Shift as well it is the letter and both modifiers
  -- (`hal/keys.c`), so Control-R and Control-Shift-R are two keys.
  local cs = keys.CTRL | keys.SHIFT
  local function ctrl_shift(letter) return mods == cs and k == letter:byte() end

  if c == 2 or (k == 98 and mods & keys.CTRL ~= 0) then
    sidebar = not sidebar
  elseif c == 14 then
    write_new()
  elseif c == 18 then
    if chosen_row() and not several() then write_answer("reply") end
  elseif ctrl_shift("r") then
    if chosen_row() and not several() then write_answer("replyall") end
  elseif ctrl_shift("f") then
    if chosen_row() and not several() then write_answer("forward") end
  elseif ctrl_shift("u") then
    flag_chosen("seen")
  elseif ctrl_shift("l") then
    flag_chosen("flagged")
  elseif ctrl_shift("a") then
    take_away("archive")
  elseif ctrl_shift("j") then
    local row = chosen_row()

    take_away(row and row.box and row.box.use == "junk" and "notjunk" or "junk")
  elseif ctrl_shift("m") then
    open_chooser()
  elseif k == 44 and mods & keys.CTRL ~= 0 then
    open_settings()
  elseif c == 6 then
    search_focused = true
    print("mail: search focused")
  elseif c == 1 then
    choose_every()                  -- Control-A, when it comes as a key
  elseif k == keys.DOWN and (mods & ~keys.SHIFT) == 0 then
    move_choice(1, mods)
  elseif k == keys.UP and (mods & ~keys.SHIFT) == 0 then
    move_choice(-1, mods)
  elseif k == keys.DELETE or k == 8 or k == 127 then
    take_away("delete")
  elseif (k == keys.PAGEDOWN or k == 32) and paper_at and shows_html() then
    page_wheel(paper_at.x + paper_at.w // 2, paper_at.y + paper_at.h // 2, -6)
  elseif k == keys.PAGEUP and paper_at and shows_html() then
    page_wheel(paper_at.x + paper_at.w // 2, paper_at.y + paper_at.h // 2, 6)
  elseif k == keys.PAGEDOWN or k == 32 then
    scroll = scroll + 300
  elseif k == keys.PAGEUP then
    scroll = scroll - 300
  else
    return false
  end

  return true
end

-- What the dots open - also published as `menu/more/<item>`. A field of
-- the dots' own entry: this file's chunk is at Lua's two hundred locals.
function controls.dots.items()
  local row = chosen_row()
  local f = row and facts_of(row) or {}
  local one = row ~= nil and not several()
  local junk_box = row and row.box and row.box.use == "junk"
  local none = row == nil or nil

  local items = {
    { heading = true, text = "Message" },
    { text = "New Message", line = "compose", hint = "Ctrl N", disabled = #accounts == 0 or nil,
      on_choose = function() write_new() end },
    { text = "Reply", line = "reply", hint = "Ctrl R", disabled = not one or nil,
      on_choose = function() write_answer("reply") end },
    { text = "Reply All", line = "replyall", hint = "Ctrl Shift R", disabled = not one or nil,
      on_choose = function() write_answer("replyall") end },
    { text = "Forward", line = "forwardmail", hint = "Ctrl Shift F", disabled = not one or nil,
      on_choose = function() write_answer("forward") end },
    { text = "Save as PDF\u{2026}", disabled = not one or nil, on_choose = function() save_as_pdf() end },

    { heading = true, text = "Move" },
    { text = "Archive", line = "archive", hint = "Ctrl Shift A", disabled = none,
      on_choose = function() take_away("archive") end },
    { text = "Move To", line = "moveto", disabled = none, submenu = row and move_items() or {} },
    { text = junk_box and "Not Junk" or "Junk", line = "junk", hint = "Ctrl Shift J", disabled = none,
      on_choose = function() take_away(junk_box and "notjunk" or "junk") end },
    { text = "Move to Trash", line = "trash", hint = "Delete", disabled = none,
      on_choose = function() take_away("delete") end },
    { text = f.flagged and "Unflag" or "Flag", line = "flag", hint = "Ctrl Shift L", disabled = none,
      on_choose = function() flag_chosen("flagged") end },
    { text = f.seen and "Mark as Unread" or "Mark as Read", hint = "Ctrl Shift U", disabled = none,
      on_choose = function() flag_chosen("seen") end },

    { heading = true, text = "Mailbox" },
    { text = "Get Mail", line = "reload", on_choose = function() controls.fetch.run() end },
    { text = "Choose by Name\u{2026}", hint = "Ctrl Shift M", on_choose = function() open_chooser() end },
  }

  if older_count() > 0 then
    items[#items + 1] = { text = "Load Older Messages", on_choose = function() ask_older() end }
  end

  local waiting = waiting_items()

  if #waiting > 0 then
    items[#items + 1] = { heading = true, text = "Waiting to Send" }
    for _, it in ipairs(waiting) do items[#items + 1] = it end
  end

  items[#items + 1] = { heading = true, text = "View" }
  items[#items + 1] = { text = "Mailboxes", hint = "Ctrl B", mark = sidebar,
                        on_choose = function() controls.side.run() end }
  -- By Message, ticked while each message is a row of its own; the list is
  -- by conversation otherwise, as the drawing has it.
  items[#items + 1] = {
    text = "By Message", mark = not conversations,
    on_choose = function()
      conversations = not conversations
      prefs.open("mail", { conversations = true }):set("conversations", conversations)
      filter()
      print("mail: conversations " .. (conversations and "on" or "off"))
    end,
  }

  if message and message.html then
    items[#items + 1] = {
      text = "Show as Plain Text", mark = message.as_text == true,
      on_choose = function()
        message.as_text = not message.as_text
        scroll, band_for = 0, nil
        print("mail: shown as " .. (message.as_text and "text" or "HTML"))
      end,
    }
  end

  items[#items + 1] = { heading = true, text = "Account" }
  items[#items + 1] = { text = "Add Account\u{2026}", on_choose = function() open_sheet() end }
  items[#items + 1] = { text = "Settings\u{2026}", hint = "Ctrl ,", on_choose = function() open_settings() end }
  items[#items + 1] = ui.shortcuts_foot()

  return items
end

--
-- **Mail's settings** (`docs/mailrework.md` D5): a window of their own,
-- `mailsettings.lua`, started by the window manager as the Deskbar would.
-- It reads and writes the files Mail and `maild` read, so nothing is told.
--
function open_settings(page)
  fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/mailsettings.lua",
                           args = page or "", wait = false })
  print("mail: settings opened")
end

function dots_menu()
  local m = win:open_app_menu(controls.dots, controls.dots.items())

  -- Where it opened, for whoever drives Mail from outside.
  if m then print(("mail: dots menu at %d,%d, %d wide, rows of %d"):format(m.x, m.y, m.w, m.row)) end
end


--------------------------------------------------------------------------
-- Writing: composers, each a window of its own.
--------------------------------------------------------------------------

composers = {}

-- The account a message is written from: the mailbox shown's, or the first.
-- The account a message is written from: the chosen message's - in All
-- Inboxes, the account it came to - or the mailbox shown's, or the first.
function writing_account()
  local row = chosen_row()
  local a = row and row.account or current and current.account or accounts[1]

  return a and { address = a.address, name = a.name or "" } or nil
end

function own_addresses()
  local out = {}

  for _, a in ipairs(accounts) do out[#out + 1] = a.address end
  return out
end

-- Composers stand down and right of this window, each a little further.
function next_place()
  local n = #composers

  return { x = (win.origin_x or 0) + 140 + n * 28, y = (win.origin_y or 0) + 60 + n * 28 }
end

function opened(c)
  if c then composers[#composers + 1] = c end
end

function write_new()
  local a = writing_account()

  if not a then return end

  local place = next_place()

  opened(compose.open{ account = a, x = place.x, y = place.y })
end

function write_answer(kind)
  local row = chosen_row()
  local a = writing_account()

  if not (row and a) then return end

  local spec = compose.answer(row.path, kind, own_addresses())

  if not spec then return end

  local place = next_place()

  spec.account, spec.x, spec.y = a, place.x, place.y
  opened(compose.open(spec))

  -- Answered is a flag the server keeps, for the list's arrow.
  if kind ~= "forward" then
    ask{ type = "flag", account = row.account.address, mailbox = row.box.name,
         uids = { row.uid }, flag = "answered", on = true }
  end
end

function write_draft(row)
  local a = writing_account()

  if a then
    opened(compose.continue(row.path, row.box.name, row.uid, a, next_place()))
  end
end


-- A link pressed: opened in the browser if the button comes up over it.
link_held = nil

function release(x, y)
  if field_held then
    field_held:release()
    field_held = nil
    return true
  end

  if pk.release(x, y) then return true end
  if release_rows() then return true end

  -- On WebKit's page: the end of a press or a selection, and a link
  -- pressed is WebKit's to report (`tend_page`).
  if page_mouse("release", x, y) then return false end

  if link_held then
    local url = link_held

    link_held = nil

    if link_at(x, y) == url then
      print("mail: link " .. url)
      use("/Kosmos/Libraries/weblink.lua").open(url)
    end

    return true
  end

  return false
end

--
-- **What each header button does**, by the name a script presses it by
-- (`docs/automations.md` A1b): the click below runs these and so does a
-- press from outside, so there is one of each. `row` marks the ones that
-- need a message chosen; without one they are disabled, as they do nothing
-- when clicked. Fields of each button's own entry in `controls`, since this
-- file's chunk is at Lua's two hundred locals.
--
do
  local function act(key, name, needs_row, run)
    controls[key].name, controls[key].row, controls[key].run = name, needs_row, run
  end

  act("side", "Sidebar", false, function()
    sidebar = not sidebar
    print("mail: sidebar " .. (sidebar and "shown" or "hidden"))
  end)
  act("compose", "New Message", false, function() write_new() end)
  act("reply", "Reply", true, function() write_answer("reply") end)
  act("replyall", "Reply All", true, function() write_answer("replyall") end)
  act("forward", "Forward", true, function() write_answer("forward") end)
  act("fetch", "Get Mail", false, function()
    ask{ type = "sync" }
    said = "Getting mail\u{2026}"
  end)
  act("flag", "Flag", true, function() flag_chosen("flagged") end)
  act("archive", "Archive", true, function() take_away("archive") end)
  -- Move To's menu under its button, the mailboxes as the right button
  -- offers them.
  act("move", "Move To", true, function()
    local b = controls.move.folded and controls.dots or controls.move

    menu_at(b.x, b.y + 30, move_items(), "move")
  end)
  act("junk", "Junk", true, function()
    local row = chosen_row()
    local in_junk = row and row.box and row.box.use == "junk"

    take_away(in_junk and "notjunk" or "junk")
  end)
  act("delete", "Move to Trash", true, function() take_away("delete") end)
end

--
-- **Mail, published by name** (`window:publish_controls`, A1b): the header's
-- buttons by what they do - `button/Reply` - the dots and their menu as
-- `menu/more/...`, and the search field. Its buttons are pixels, so it says
-- what they are; a press runs what the click runs. While the account sheet
-- is up the header answers nothing, as it does to a click.
--
win:publish_controls(function()
  local row = chosen_row()
  local out = {}

  if folder_sheet then
    folder_controls(out)
    return out
  end

  person_controls(out)
  if person_sheet then return out end

  for _, key in ipairs({ "side", table.unpack(RIGHT) }) do
    local c = controls[key]

    if c and key ~= "dots" then
      out[#out + 1] = { kind = "button", label = c.name, press = c.run,
                        disabled = sheet ~= nil or (c.row and not row) }
    end
  end

  out[#out + 1] = { kind = "button", label = "more", press = function() dots_menu() end,
                    disabled = sheet ~= nil }

  for _, e in ipairs(ui.menu_controls("more", controls.dots.items())) do out[#out + 1] = e end

  -- The right button's menu on what is chosen, and Move To's mailboxes, by
  -- name (`docs/mailrework.md` R3): `menu/message/Junk`,
  -- `menu/Move To/Archive`. Choose Every Message is Control-A's.
  if not sheet then
    for _, e in ipairs(ui.menu_controls("message", message_items())) do out[#out + 1] = e end
    for _, e in ipairs(ui.menu_controls("Move To", move_items())) do out[#out + 1] = e end

    -- The right button's menu on the mailbox shown.
    if current then
      for _, e in ipairs(ui.menu_controls("mailbox", mailbox_items(current.account, current.box))) do
        out[#out + 1] = e
      end
    end

    out[#out + 1] = { kind = "button", label = "Choose Every Message", press = function() choose_every() end }
    out[#out + 1] = { kind = "display", label = "Chosen", read = function() return tostring(picked:count()) end }
  end

  out[#out + 1] = { kind = "field", label = "Search", read = function() return search.text end,
                    write = function(text)
                      search:set_text(text)
                      searched()
                    end }
  return out
end)

function press(x, y, mods)
  list_held = nil                   -- a press on a row sets it again

  -- Undo Send: the message back from `maild`, and its composer open again.
  if undo and undo.at and not sheet and x >= undo.at.x and x < undo.at.x + undo.at.w
     and y >= undo.at.y then
    local ok, reply = pcall(fs.send, "/Running/maild", { type = "unsend", name = undo.id })
    local id = undo.id

    undo = nil

    if ok and type(reply) == "table" and reply.ok then
      print("mail: undid sending " .. id)
      opened(compose.reopen(id, next_place()))
    else
      print("mail: too late to undo " .. id)
    end

    return
  end

  if sheet then
    if y < L.head then win:take_hold(x, y) else press_sheet(x, y, mods) end
    return
  end

  if chooser then
    if y < L.head then win:take_hold(x, y) else press_chooser(x, y, mods) end
    return
  end

  if folder_sheet then
    if y < L.head then win:take_hold(x, y) else press_folder_sheet(x, y, mods) end
    return
  end

  if press_person(x, y, mods) then return end

  local row = chosen_row()

  -- The header's buttons: held on the press, done on the release over them
  -- (`pk.hold`). The dots open their menu on the press, as a menu does.
  if pk.inside(controls.dots, x, y) then
    dots_menu()
    return
  end

  for _, key in ipairs({ "side", table.unpack(RIGHT) }) do
    local c = controls[key]

    if c and c.run and not c.folded and (row or not c.row) and pk.inside(c, x, y) then
      pk.hold(c, c.run)
      return
    end
  end

  if pk.inside(search_scope, x, y) then
    pk.hold(search_scope, function()
      search_all = not search_all
      search_focused = true
      filter()
      print(("mail: searching %s, %d shown for %q"):format(search_all and "all mail" or "this mailbox",
            #shown, query))
    end)
    return
  end

  search_focused = search:press(x, y, mods)

  if search_focused then
    field_held = search
    return
  end

  if y < L.head then
    win:take_hold(x, y)
  else

    if sidebar and press_side_dot(x, y) then return end

    for _, r in ipairs(side_rows) do
      if pk.inside(r, x, y) then open_box(r.account, r.box) return end
    end

    if press_sender(x, y) or press_conversation(x, y) then return end

    if load_older and pk.inside(load_older, x, y) then
      ask_older()
      return
    end

    for _, r in ipairs(list_rows) do
      if pk.inside(r, x, y) then
        press_row(r, x, y, mods)
        return
      end
    end

    if unsub_button and not unsub_button.disabled and pk.inside(unsub_button, x, y) then
      pk.hold(unsub_button, unsubscribe)
      return
    end

    for _, b in ipairs(several_buttons or {}) do
      if pk.inside(b, x, y) then
        pk.hold(b, b.run)
        return
      end
    end

    if add_button and pk.inside(add_button, x, y) then
      pk.hold(add_button, open_sheet)
      return
    end

    if load_button and pk.inside(load_button, x, y) then
      pk.hold(load_button, load_pictures)
      return
    end

    if install_button and pk.inside(install_button, x, y) then
      pk.hold(install_button, install_webkit)
      return
    end

    if always_button and pk.inside(always_button, x, y) then
      pk.hold(always_button, function()
        senders.trust(message and message.address)
        load_pictures()
      end)
      return
    end

    for _, chip in ipairs(attachment_chips) do
      if pk.inside(chip, x, y) then
        attachment_menu(chip)
        return
      end
    end

    -- On WebKit's page: the press is the page's - a link, a word, the
    -- start of a selection.
    if page_mouse("press", x, y, mods) then return end

    -- A link in the message's text: held, and opened on the release over it.
    link_held = link_at(x, y)
  end
end

function wheel(x, y, n)
  if sheet or chooser or folder_sheet or person_card or person_sheet then return end

  if sidebar and x < SIDE_W then
    -- Three rows a notch, as everything the kit scrolls, to where the last
    -- mailbox is in view.
    side_scroll = math.max(0, math.min(side_scroll - n * ui.WHEEL_ROWS * 34,
                                       math.max(0, side_total - (H - STAT - L.head))))
    print(("mail: sidebar from %d"):format(side_scroll))
    return
  end

  local px = (sidebar and SIDE_W or 0) + LIST_W

  if x >= px then
    -- WebKit's page scrolls itself.
    if page_wheel(x, y, n) then return end

    -- A turn down is negative, as the kit has it (`ui.WHEEL_ROWS`).
    scroll = scroll - n * 48
    clamp_scroll()
  elseif x >= (sidebar and SIDE_W or 0) then
    -- To where the last message is in view, and no further.
    local fits = (H - STAT - L.head - LIST_HEAD) // ROW_H

    top = math.max(1, math.min(top - n * ui.WHEEL_ROWS, math.max(1, #shown - fits + 1)))
    print(("mail: list from %d (a turn of %s at %d,%d)"):format(top, tostring(n), x, y))
  end
end

--------------------------------------------------------------------------
-- What `maild` has written since the last look.
--------------------------------------------------------------------------

looked = 0

function look()
  if sys.ticks() - looked < counter_hz // 2 then return false end

  looked = sys.ticks()
  read_when_due()

  -- Mail Settings' Group by conversation, changed there.
  local grouped = (prefs.read("mail") or {}).conversations ~= false

  if grouped ~= conversations then
    conversations = grouped
    filter()
    dirty = true
  end

  local st = fs.read(STATUS)

  if type(st) ~= "table" or st.version == status.version then return false end

  status = st
  read_accounts()
  folder_heard()

  -- A message shown with only its head: read again once its body is kept.
  if message and message.partial and chosen then
    local now = fs.getattr(chosen) or {}

    if not now.partial then
      facts[chosen] = nil
      choose(chosen)
    end
  end

  if sheet_heard() then return true end

  -- The mailbox shown, as `maild` now counts it, and its messages again if
  -- its folder changed.
  if current then
    local a = current.account and account_of(current.account.address)
    local b = current.box.virtual and current.box or a and box_of(a, current.box.name)

    if b then
      current = { account = a, box = b }

      -- Its rows again, against the accounts as they are now, when any of
      -- the folders it gathers changed: listed on the worker, and compared
      -- when they come back.
      local was = listing

      read_rows(true, function()
        if listing ~= was then
          said = ""
          picked:keep(shown)

          if chosen and not chosen_row() then
            chosen, message = nil, nil
          end
        end
      end)
    end
  elseif accounts[1] then
    local inbox = box_for(accounts[1], "inbox") or accounts[1].boxes[1]

    -- Several accounts open on All Inboxes, as drawn; one on its Inbox.
    if #accounts > 1 then open_box(nil, VIRTUAL.inboxes) elseif inbox then open_box(accounts[1], inbox) end
  end

  return true
end

--------------------------------------------------------------------------
-- Start.
--------------------------------------------------------------------------

start_maild()
status = type(fs.read(STATUS)) == "table" and fs.read(STATUS) or status
read_accounts()

if accounts[1] then
  local inbox = box_for(accounts[1], "inbox") or accounts[1].boxes[1]

  if #accounts > 1 then open_box(nil, VIRTUAL.inboxes) elseif inbox then open_box(accounts[1], inbox) end
end

if #accounts == 0 or tostring(args or ""):match("%-%-add") then open_sheet() end

print(("mail: %d accounts"):format(#accounts))

if not draw_all() then return end

dirty = false

while win.running do
  -- A composer open is typed in, so the wait is short: its keys are read
  -- here, after this window's.
  local reply = wmproto.poll(win.handle, (dirty or #composers > 0
                                          or (message and message.html and not message.finished)
                                          or (win.soon_list and #win.soon_list > 0)) and 1 or 12)

  if not reply then break end

  -- Something pressed or typed from outside (`publish_controls`), answered
  -- inside the poll: drawn as a click would be.
  if win.served_change then
    win.served_change = false
    dirty = true
  end

  for _, ev in ipairs(reply.events or {}) do
    if win:direct_event(ev) then
      dirty = true
    elseif ev.type == "resize" then
      W, H = ev.w, ev.h
      band_for = nil
      if message then message.set, message.laid_w = nil, nil end
      dirty = true
    elseif ev.type == "close" then
      win:close()
    elseif ev.type == "theme" then
      dirty = true
    elseif ev.type == "key" then
      local a, b = decode(ev.code)

      for _, c in ipairs({ a, b }) do
        if win.menus and #win.menus > 0 and win:menu_key(c) then
          dirty = true
        elseif key(c) then
          dirty = true
        end
      end
    elseif ev.type == "wheel" then
      wheel(ev.x or 0, ev.y or 0, ev.n or 0)
      dirty = true
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press"
           and ev.button == "right" then
      -- The right button (R3): a message's menu over the list, a mailbox's
      -- over the column.
      if not (sheet or chooser or folder_sheet or person_card or person_sheet) and (context_on_list(ev.x or 0, ev.y or 0) or context_on_side(ev.x or 0, ev.y or 0)) then
        dirty = true
      end
    elseif ev.type == "mouse" and not ev.menu and ev.action == "press"
           and ev.button ~= "right" then
      -- `mods`: Shift and Control, when the window manager says which are
      -- held (`ui.SHIFT`, `ui.CTRL`).
      press(ev.x or 0, ev.y or 0, ev.mods)
      dirty = true
    elseif ev.type == "mouse" and not ev.menu and ev.action == "move" and field_held then
      -- A drag that began in a field: its selection follows the pointer.
      if field_held:drag(ev.x or 0, ev.y or 0) then dirty = true end
    elseif ev.type == "mouse" and not ev.menu and ev.action == "move" and list_held then
      if drag_rows(ev.x or 0, ev.y or 0) then dirty = true end
    elseif ev.type == "mouse" and not ev.menu and ev.action == "move"
           and page_mouse("move", ev.x or 0, ev.y or 0, ev.mods) then
      -- On WebKit's page: a drag selecting, or the pointer over a link,
      -- which WebKit says (`tend_page`).
    elseif ev.type == "mouse" and not ev.menu and ev.action == "move" then
      -- Over a link: its address in the status bar, as a browser says it,
      -- before it is pressed.
      local over = link_at(ev.x or 0, ev.y or 0)

      if over ~= hovered_link then
        hovered_link = over
        if over then print("mail: over the link " .. over) end
        dirty = true
      end
    elseif ev.type == "drop" then
      -- Messages dragged onto a mailbox in the column.
      local took = false

      if ev.kind == "mail" then
        for _, r in ipairs(side_rows) do
          if pk.inside(r, ev.x or 0, ev.y or 0) then took = dropped_on_box(ev.payload, r.account, r.box) end
        end
      end

      pcall(ui.dropped, win, took)
      list_held = nil
      dirty = true
    elseif ev.type == "mouse" and not ev.menu and ev.action == "release"
           and ev.button ~= "right" then
      if release(ev.x or 0, ev.y or 0) then dirty = true end
    end
  end

  -- The batch has ended: an Escape the decoder still holds started no
  -- sequence, and is the key itself (`keys.lua`) - without this a search's
  -- Escape waited for the next key, and was taken by whatever had it then.
  do
    local held = decode(nil)

    if held and win.menus and #win.menus > 0 and win:menu_key(held) then
      dirty = true
    elseif held and key(held) then
      dirty = true
    end
  end

  if not win.running then break end

  for i = #composers, 1, -1 do
    local c = composers[i]

    if not c:tend() then
      -- Sent and held by `maild`: Undo Send for as long as it holds it.
      if c.sent and c.held then
        local hold = math.tointeger(prefs.open("mail", { undo = 10 }).undo) or 10

        undo = { id = c.id, to = c.sent_to, until_at = sys.ticks() + hold * counter_hz }
        dirty = true
      end

      table.remove(composers, i)
    end
  end

  if undo and sys.ticks() >= undo.until_at then
    undo = nil
    dirty = true
  end

  if look() then dirty = true end
  if sheet_tick() then dirty = true end

  -- What WebKit said: the page finished, a link pressed, the pointer over
  -- a link - or only a new picture, which is painted into the paper and
  -- put on the screen alone.
  local page = tend_page()

  if page == "picture" and not dirty then
    if paint_page(win:surface()) then
      win:commit{ x = paper_at.x, y = paper_at.y, w = paper_at.w, h = paper_at.h }
    end
  elseif page then
    dirty = true
  end

  -- What the kit was asked to do on this pass (`window:soon`): a worker's
  -- job run in the window where there is no worker. `run` does this for a
  -- window of views; this one runs its own loop.
  if win.soon_list and #win.soon_list > 0 then
    local list = win.soon_list

    win.soon_list = {}

    for _, fn in ipairs(list) do fn() end

    dirty = true
  end

  -- A worker's answer taken in the poll (`win:ask`): the window drawn again.
  if win.dirty then
    win.dirty = false
    dirty = true
  end

  if dirty then
    dirty = false
    if not draw_all() then break end
  end

  -- Asked after it is shown: the press is on the screen before `maild` is.
  send_asked()
end

-- Mail closed with a message half written: kept as a draft, as closing the
-- composer would.
for _, c in ipairs(composers) do c:close() end
