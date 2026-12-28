<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Mail, reworked

Diego, 2 December 2026: "lets rework and update the mail client app which
is lacking a lot of updated new features we have been developing in the UX
toolkit and else." **Agreed the same day**, every decision as recommended:
"mail and remote terminal are great!", "go ahead with your
recommendations". Built after Remote Terminal and Transfer
(`release1.md`, section 6).

This is the rework's feature set and architecture, written before any of
it is built, under the rule for a new application (`CLAUDE.md`, *And an
app is designed before it is written*), as Preferences' System page was
(`prefsystem.md`). The windows are drawn in `mailrework.html`; what Mail
stands on is drawn in `mailrework-architecture.png`, from
`mailrework-architecture.html`.

It does not replace `mail.md`. That document is how Mail was built (M0 to
M8, POP3) and the next version agreed on 17 November (N1 to N5). This one
says what changed in the system since then, and how Mail is rebuilt to use
it. *N1 to N5, kept, changed or moved* says what happens to each agreed
item. Nothing agreed is dropped.

Every name and address here and in the mockup is made up.

---

## What Mail is today

Read from `user/bin/apps/mail.lua` (2684 lines), `user/bin/programs/maild.lua`
(1416), `user/lib/mailcompose.lua` (1222), `mailout.lua`, `mailarrived.lua`,
`addresses.lua`, `imap.lua`, `smtp.lua`, `pop3.lua` and the Mail Kit
(`user/kits/mail/`), as they are at 0.12.203.

### What works

- **Accounts**: Gmail with an app password, any IMAP server, and POP3.
  Add Account checks the password with the server before it is kept, and
  the password goes to the keyring's mail door (`fs.mail_password_keep`).
  Passwords already lists Mail's entries as a kind of their own.
- **`maild`** runs from the desktop's start: one connection per account,
  IDLE, CONDSTORE to catch up, each message a file in `/Home/Mail` with its
  facts as attributes, a notification for each new message (one banner for
  more than five at once, `SAY_EACH`), the Outbox sent, drafts copied to
  the server, and the mail trigger for Automations (`mailarrived.lua`).
- **The window**: mailboxes by their use with unread counts, then the
  account's folders indented; All Inboxes and Flagged across accounts; the
  list with its unread dot, flag and clip; a message's HTML drawn by
  NetSurf's engine with remote pictures held until Load Pictures, and
  senders whose pictures always load (`prefs` "mail", `pictures_from`);
  plain text set by Write's engine (`richtext`, `pageset`, `pagedraw`);
  attachments opened or saved to Downloads; search in one mailbox or in all
  mail; a status bar.
- **The header's tools**: New Message, Reply, Reply All, Forward, Archive,
  Delete, Flag, Mark as Read, Get Mail and the dots. The dots hold Add
  Account..., Get Mail and Show as Plain Text.
- **The composer**, `mailcompose.lua`, a window of its own in the same
  process: To, Cc and Bcc as chips completed from the mail kept, a plain
  text body in `docview`, files by the paperclip or dropped from Tracker
  (25 MB in all), the draft kept within two seconds of the last key,
  Control-Return to send. Closing it keeps the draft.
- **Its controls are published by name** (`automations.md` A1b), so
  `mail:press("Send")` works from a script.
- **The plain-words rows** for Mail in `uireview.md` are done: "No mail
  account" and Add Account..., "Pictures not loaded", "Shown as plain text",
  "Couldn't send: ...", "Add a recipient".

### Where it falls behind

Each checked in the code:

- **It draws its own pixels** (`direct = true`, `pixelkit`), so none of
  the kit's views can be used in it. Its sidebar, list, sheet, fields,
  buttons and menus are drawn by hand. `ui.sheet`'s own comment says it:
  "Mail draws one of its own". `shortcuts.md` says the same of Add Account.
- **No right button.** The loop drops every right press
  (`ev.button ~= "right"`). The only menus are the dots and an
  attachment's Open and Save....
- **One message at a time.** There is one `chosen` path; nothing chooses
  several.
- **No conversations.** Nothing reads `References`; there is no thread key.
- **Nothing can be moved to a mailbox** from the window, though `maild`
  takes a `move` request. Junk is listed and nothing marks a message as
  junk.
- **Hardly any keys**: the arrows, Delete, Space, Page Up and Down, and
  Control-B for the sidebar. No Control-N, which Diego asked for in October.
- **The window asks and waits.** Every request to `maild` is an
  `fs.send` that blocks until `maild` replies. `maild` replies at once and
  queues the work, so it is quick, but it is still the pattern
  `nowait.md` exists to remove. Opening a mailbox is an `fs.list` of its
  folder in the loop, and every row drawn is one `fs.getattr`.
- **Only the newest 100 of a mailbox are ever kept.** `FIRST_KEEP` in
  `maild` takes the newest hundred on a first look, and nothing in the
  window can ask for older mail. A mailbox of five years shows its last
  hundred messages and new ones.
- **The composer opens slowly on a big mailbox**: `addresses.gather` does
  one `getattr` for each message kept, in the window's loop, when a
  composer opens.
- **The composer has its own suggestion list** (`draw_suggestions`)
  where `ui.suggestions` is the kit's, and the roadmap names Mail's as one
  to move onto it.
- **No clipboard in the list or the message.** `clipboard.md` lists Mail
  as P: the composer answers, the list and the reading pane answer
  nothing, and NetSurf's pane cannot select text.
- **Settings do not exist.** An account cannot be edited, and the bug in
  `roadmap.md` stands: a wrong password typed again over an account
  replaces the right one before the server has said yes.
- **`mail.lua` is at Lua's limit of 200 locals in one chunk** (its own
  comment, at `controls.dots.items`). A new feature in that file now means
  moving an old one into a table first.
- **HTML is still NetSurf**, with `MAIL_SHEET` and `widths_as_wishes` to
  make newsletters fit. `mailweb.md` W1, W2 and half of W4 are built;
  W3, W5 and W6 are not.
- **Gmail only by app password.** OAuth 2 is not built. Outlook.com, as far
  as I know, no longer accepts app passwords for IMAP (Microsoft turned
  them off in 2024). That is from memory and not checked against
  Microsoft's pages today. `release1.md` section 4 asks for exactly this
  check.

---

## What the system offers now that Mail does not use

Read from `user/lib/ui.lua` and the applications reworked since October:
Preferences, Packages, Servers, Network, Bluetooth, Tracker, Passwords and
System Monitor.

| What | Where it is | Who uses it | What it would give Mail |
|---|---|---|---|
| A header of the drawings' measures, with `left`, `after` and `right` controls | `ui.header` | 27 applications | The tools, the dots and the subject line, placed by the kit |
| A sidebar with headings, indented rows, a dim note at the right, a state dot, scrolling | `ui.sidebar` | Preferences, Packages, Network, Servers, Passwords, Tracker, System Monitor, Shortcuts, Music | The mailboxes column: an account as a heading, a folder indented, its unread count as the note, the account's state as the dot |
| Cards of rows, each a label and a control | `ui.cards` | Network, Servers, Mixer, Preferences' settings | Mail's Settings, as Preferences is drawn |
| A sheet over the window, the window dimmed | `ui.sheet` | Network, Packages, Bluetooth, Servers, Tracker and four more | Add Account, Change Password, Move To by name |
| A state as a dot and a word | `ui.status` | Packages, Sandboxes | "Connected", "Wrong password", "Offline" for each account (rule 1) |
| Segments, two or three words in one box | `ui.segments` | Servers, the IDE, System Monitor and five more | Plain Text / Styled in the composer; By Conversation / By Message |
| Suggestions under a field | `ui.suggestions` | JetSki's address field | The composer's address completion |
| The right button, for any view | `on_context`, and `window:open_menu` | every views window | The right button on a message, a mailbox, an address |
| Line icons in the look's colour | `gc:line_icon` | Preferences, Bluetooth, Tracker and ten more | The mailboxes' and tools' icons, in every look |
| The five looks and Liquid Glass | `user/themes/`, `ui.theme`, the glass ground | every views window, without code | Mail in Starlight's colours or the glass with no work of its own |
| Something to do on the next pass | `window:soon` | Tracker, Music | Older mail, pictures, a mailbox's grouping, one piece a pass |
| A picture an engine draws, laid over the window | `window:inset` | JetSki | The message's page from WebKit with no copy into the window |
| Ask before closing | `window:ask_before_closing` | Text Editor, the IDE | The composer, if Diego wants it to ask (decision 5) |
| A worker for anything that can wait | `window:ask`, `nowait.md` N2-N3 | agreed today, not built | Opening a big mailbox, the address book, a search, all off the window's thread |
| The clipboard in a region, kinds of text, files and pictures | `clipboard.md` C1-C8 | agreed, next after `nowait.md` N3 | Copy a message's text and an address; files pasted as attachments (C5); pictures pasted into the body (C6) |
| One door for search | `search.md`, `indexd` | agreed, not built | Mail's search box asking the same index the Search window does, over the words `maild` keeps |
| Controls by name | `window:publish_controls` | Mail already, Tracker, PDF Viewer | Kept; the list and the mailboxes published as lists (A1b's last part) |
| Local keys on Control, shown beside menu items | `shortcuts.md`, `uireview.md` rule 7 | the IDE, Terminal | Mail's keys in its menus |
| WebKit as one door, views with options, content rule lists | `user/kits/webkit/`, `mailweb.md` | JetSki | HTML mail as Safari draws it, text that can be selected, pictures held by WebKit's own rule |
| Styled typing out of Write | `textedit.lua` (`office.md` O1, built in 0.11.463) | Write | The styled composer of N2 |

What is **not** there yet and Mail would want: the Spelling Kit (O3),
`richhtml.lua` (O5), the People Kit (O6), and actions on a notification's
banner. The first three are agreed in `office.md` and Mail waits for them,
as N2 and N3 already said. Banners with buttons are not agreed anywhere,
and this design does not ask for them.

---

## What the reworked Mail does

What a person can do, in the order they meet it. **New** is new since
today; *N1* to *N5* name the agreed item it comes from.

### The window

- **Built of the kit's views**: the header, the mailboxes, the list and
  the reading pane, so it looks like Preferences, Packages and Tracker in
  every look, Liquid Glass included, and changes with them. **New.**
- **The mailboxes column** as Preferences' sidebar draws it: All Inboxes
  and Flagged at the top, then each account as a heading with its
  mailboxes under it, their unread counts at the right, and the account's
  state as a dot when it is not well. Pressing the heading's dot says why:
  "Wrong password" with Change Password..., or "Offline". **New.**
- **The list by conversation**, each listed once under its newest message
  with how many it holds; By Message in the View menu shows them one by
  one. *N1.*
- **Several chosen**: Shift and Control with a press, Shift with the
  arrows, Control-A. Every tool and menu acts on all of them, and the
  reading pane says "4 messages chosen". *N1.*
- **The right button** on a message: Reply, Reply All, Forward; Mark as
  Read or Unread; Flag; Move To; Archive; Junk or Not Junk; Delete; Save as
  PDF...; Copy Address. On a mailbox: Mark All as Read, Get Mail, and for a
  folder of the account's, New Folder..., Rename... and Move to Trash.
  *N1*, and the mailbox's menu is **new**.
- **Move to a mailbox** by Move To, by dragging the chosen messages onto
  a mailbox in the column, or by Control-Shift-M and typing its name. *N1.*
- **Junk and Not Junk**, by the server's Junk and the `$Junk` and
  `$NotJunk` keywords. *N1.*
- **The keys are Control's**, shown beside each command in the menus and
  in the right button's menu (rule 7): Control-N, Control-R,
  Control-Shift-R, Control-Shift-F, Control-Shift-U, Control-Shift-L,
  Control-Shift-J, Control-Shift-A, Delete, Control-F, Control-Comma for
  Settings. *N1*, changed: not in Shortcuts (decision 7).
- **Older mail when it is wanted**: scrolled to the end of what is kept,
  the list says "Older messages on the server" with Load Older, and `maild`
  fetches the next 500 headers. A message's body comes when it is opened.
  **New.**
- **It never waits.** The window draws what it already knows at once: the
  mailboxes, the newest rows, the chosen message's head. A big mailbox's
  grouping, the address book and a search run on the window's worker
  (`window:ask`, `nowait.md` N3) and arrive as their answers do. Requests to
  `maild` go from the worker too, so a busy `maild` never stops the
  window. While `maild` is fetching, the
  header's line says "Getting mail..." and nothing else changes. **New.**
- **Copy** a message's text, a link or an address (`clipboard.md`).
  **New.**

### Reading

- **HTML by WebKit**, the engine JetSki uses, in a view with scripts off,
  `cid:` pictures served from the message, and every network load held by
  WebKit's own content rule until Load Pictures (`mailweb.md` W3 to W6, the
  main session's). Text can be selected and copied; a link shows its
  address in the status line before it is pressed and opens in JetSki.
- **Plain text** as today, by Write's engine.
- **A conversation opened** as a stack, oldest to newest, the earlier
  messages folded to a line each and opened by a press. Your own replies
  from Sent are part of it. *N1.*
- **Unsubscribe** above a message that carries `List-Unsubscribe`, RFC
  8058's one-click POST where offered. *N5.*
- **Save as PDF...** of a message: plain text through `pageset` and
  `pdf.write`; HTML through WebKit's printing once JetSki has it. *N5.*

### Writing

- **The composer built of views** as well: the address rows with
  `ui.suggestions` in place of its own list, the body below. **New.**
- **Styled text** on `textedit` and `richtext`, sent as HTML with a plain
  text part, Plain Text a segment away. *N2*, waits for `richhtml.lua`.
- **Signatures**, one or more per account. *N2.*
- **Undo Send** for ten seconds, and **Send Later**. *N2*, moved earlier:
  both stand on the Outbox and `maild` alone, and need nothing from
  `office.md` (step R5).
- **Paste** files as attachments and pictures into the body
  (`clipboard.md` C5 and C6). **New.**
- **Spelling** as it is typed, once the Spelling Kit exists. *N2.*
- **Closing keeps the draft**, as today (decision 5).

### Accounts and Settings

- **Add Account as a sheet** (`ui.sheet`), with Gmail, iCloud, Outlook,
  IMAP and POP as its choices; each names what it needs in a few words
  ("Gmail needs an app password" and where it is made). **New**, from
  Mail's own sheet.
- **Sign in with Google**, and with Microsoft for Outlook, by OAuth 2:
  Google's page opened in JetSki, the answer taken on a loopback address,
  the token kept by the keyring. *N5*, moved forward for Release 1
  (decision 6).
- **Settings**, Control-Comma, a window of Mail's own built as Preferences
  is: `ui.sidebar` down the left, `ui.cards` on the right. Its pages:
  Accounts (name, address, servers and ports, Change Password..., Remove
  Account...), Signatures, Composing, Reading (conversations, when a
  message counts as read, the senders whose pictures load), Rules, and
  Notifications as a button that opens Preferences' page for Mail. *N4.*
- **A password is changed only once the server takes the new one**, which
  fixes the bug in `roadmap.md`. *N4*, moved into step R2 because it is a
  bug.
- **Rules** run in `maild` before the banner. *N4.*

### Finding

- **Search in Mail's own box** as today, as it is typed, in a mailbox or
  in all mail, and once `indexd` exists through it, so Mail and the Search
  window find the same thing in the same way (`search.md`).
- **Search on the server** when what is kept runs out. *N4.*

### People

- **Contacts** from the People Kit: Add to Contacts, a contact's name for
  their address, groups, `.vcf` cards. *N3*, unchanged, after `office.md`
  O6.

### Not in this rework

- **Buttons on a banner** (Reply, Archive from the notification). The
  notification protocol has a title, a body and what a press opens, and
  nothing else (`notifyproto.h`). A design of its own if Diego wants it.
- **Encryption** (S/MIME, OpenPGP) and **Calendar's invitations**: as
  `mail.md` has them, later.

---

## N1 to N5, kept, changed or moved

| Agreed on 17 November | In the rework |
|---|---|
| N1 conversations, several chosen, Move To, the right button, keys, junk | **Kept whole**, built on the views window (R3, R4). One line changed: the keys are shown in Mail's menus, and not listed in Shortcuts, because `shortcuts.md` says Shortcuts lists global keys only (decision 7) |
| N1's conversation key in an attribute and the mailbox's `list` | **Kept**, and the `list` becomes the mailbox's `index`, written by `maild` (decision 4). It is what makes grouping 10,000 messages one read |
| N2 styled text, signatures, spelling | **Kept**, still waiting for `richhtml.lua` (O5) and the Spelling Kit (O3) |
| N2 Undo Send, Send Later | **Moved earlier** (R5): they need only the Outbox |
| N3 contacts | **Kept**, after the People Kit (O6) |
| N4 the Settings window | **Kept, as its own window**, now drawn with `ui.sidebar` and `ui.cards` |
| N4 a password changed only when the server takes it | **Moved earlier** (R2): it is a bug |
| N4 rules, search on the server | **Kept** |
| N5 Save as PDF, Unsubscribe | **Kept** |
| N5 OAuth 2 | **Moved forward** to R6, for Release 1, if Diego agrees (decision 6) |
| N5 invitations, encryption | **Kept** for later |
| The roadmap's order: N1-N5 after `mailweb.md` W5 | **Kept and joined**: R1 builds the views window and W5 puts WebKit's pane into it, so the pane is written once (decision 2) |

---

## The architecture

### At a glance

Every piece and what supplies it. *Exists* is used as it is; *grows* gains
something; *new* is new, and a kit wherever another application could
want it.

| Piece | Supplied by | |
|---|---|---|
| The window, its header, tools and dots | `ui.window` (views), `ui.header`, `ui.iconbutton`, `window:open_menu` | exists |
| The mailboxes column | `ui.sidebar`: `heading` rows for accounts, `indent` for folders, `note` for unread counts, `dot` for an account's state | exists |
| **The message list: rows of three lines, several chosen, dragged** | **`ui.list` grows `many` (several chosen, Shift and Control) and `draw_row` (a row its owner draws, of a height it names)** | **grows, in the kit** (decision 3) |
| The right button | `on_context` on the list and the sidebar, `window:open_menu` | exists |
| Dragging messages onto a mailbox | the list's drag, the sidebar as a drop target | **grows** (`ui.sidebar` takes a drop; not checked whether it does today) |
| The reading pane, HTML | **the WebKit Kit's view** (`mailweb.md` W3-W5), shown through `window:inset` | grows, the main session's |
| The reading pane, plain text | `richtext`, `pageset`, `pagedraw`, into a surface shown as an inset | exists |
| A message parsed, a part taken out, a message built | **the Mail Kit**, `user/kits/mail/` | exists; **grows** `multipart/alternative` and `related` for N2 |
| A conversation's key | **`mailthreads.lua`**, pure Lua, on the Mac (`mail.md` N1) | **new** |
| **A mailbox's index**: uid, date, flags, thread, sender, subject, one line a message | **`maild` writes it** beside the folder; **`mailindex.lua`** reads and writes the format, so `maild` and the window share one copy | **new**, Lua |
| Anything that can wait - a big mailbox's grouping, the address book, a search | **`window:ask`** (`nowait.md` N3) | **new in the kit**, agreed today |
| Something to do on the next pass | `window:soon` | exists |
| Several windows in one process (Mail, its composers, Settings) | **`window:step`**, one pass of `window:run`, so one loop drives them | **grows, in the kit** (not checked whether `ui.lua` can drive two windows of views today) |
| Requests to `maild` | `fs.send` as today, **made on the window's worker** (`window:ask`) so the window never waits on it. A pulse (`pulses.md`) is 16 bytes, too small for a request with 200 UIDs | **moved** off the window's thread |
| IMAP: COPY, keywords, SEARCH, older headers, OAuth | **`imap.lua`** grows `copy`, `store` keywords, `search`, `older(n)`, `AUTHENTICATE XOAUTH2` | **grows** |
| SMTP with OAuth | **`smtp.lua`** grows `AUTH XOAUTH2` | **grows** |
| **OAuth 2: a sign-in page, a loopback answer, a refreshed token** | **`oauth.lua`**, a library: JetSki opened at the provider's page, a listening socket on 127.0.0.1 (the Network Kit), the code exchanged over `http.lua` and the TLS Kit | **new**, Lua; Calendar's Google account will want it (decision 6) |
| The password and the token | **the keyring's mail door** grows a token beside the password | **grows** |
| Rules | **`mailrules.lua`** (`mail.md` N4), run by `maild` | **new** |
| The composer | `mailcompose.lua`, rebuilt on views; `ui.suggestions` for addresses; `textedit` for the body | **grows** |
| Addresses completed | `addresses.lua`, gathered on the worker | exists, moved off the window's thread |
| The body as HTML | `richhtml.lua` (`office.md` O5) | new, Write's |
| Spelling | the Spelling Kit (O3) | new, Write's |
| Contacts | the People Kit (O6) | new, Write's |
| Copy and paste | the clipboard (`clipboard.md`): `text`, `files`, `picture` | new, the main session's |
| Undo Send, Send Later | the Outbox: an entry's `send_at`, which `maild` waits for on its own clock; `unsend` takes it back | **grows** |
| Settings | `ui.sidebar`, `ui.cards`, `ui.sheet`; kept in the account's folder and `prefs` "mail" | exists |
| Search | Mail's box today; `indexd` once built (`search.md`) | exists, then the agreed door |
| A notification | `notify.lua` | exists |
| Controls by name | `window:publish_controls`; the list and the column published as lists | grows (A1b's last part) |
| Save as PDF | `pageset` and `pdf.write`; WebKit's printing | exists; later |

**No new server, no new system call, no new kit in C.** The kit pieces
that grow (`ui.list`'s several chosen, `window:step`, the sidebar's drop)
are in `ui.lua` because Tracker, Music and the Search window want the same
things. The libraries that are new (`mailthreads`, `mailindex`,
`mailrules`) are Mail's; `oauth.lua` is the one another application will
want, and it is a library from the start.

### C or Lua

All of the rework is Lua: layout, choosing, menus, a conversation's key,
rules, the index's lines. None of it is a loop over bytes. The byte work
stays where it is: the Mail Kit in C, the TLS Kit, WebKit in C++, `gfx`.

The one place that needs watching is **reading a mailbox's index**: a line
per message, parsed in Lua. For 10,000 messages that is about 1 MB of
lines; it runs on the worker, so the window does not feel it, and step R0
measures it. If it is slow on the worker as well, the Mail Kit grows a
reader for the index, and the format stays the same.

### Region or message

- **A message's bytes**: its file into a region, the Mail Kit, a part into
  another region, as today. Never a Lua string between two C stages.
- **The HTML page**: the HTML handed to the WebKit view once, as a string,
  when the message opens (a one-shot payload). WebKit's picture comes back
  through the inset, two buffers in a region the window manager lays over
  the window, so nothing copies it into Mail's own pixels.
- **A request to `maild`**: a small table, a message, sent from the
  worker. **200 messages moved** is one request with 200 UIDs, sent to the
  server as one `UID MOVE`.
- **A worker's answer**: a serialised table copied once over the channel
  (`nowait.md`). A grouped mailbox of 10,000 is well under a megabyte.
- **The index**: a file `maild` writes and the worker reads in one read.

### The busiest paths

**Opening a mailbox of 10,000 messages.** Today: one `fs.list` of the
folder in the window's loop, the names sorted by UID, and one `getattr` for
each row drawn, about twelve. That is quick for one mailbox and cannot
group conversations, because grouping needs every row's thread.

After:

1. **The first frame**, from what the window has: the mailbox's name and
   the newest rows, from the index's last lines if it was read before, or
   by `fs.list` and `getattr` as today on the first open. Nothing waits.
2. **On the worker**: the index read in one read, the lines grouped by
   thread into one table, the newest forty conversations first.
3. **Back in the loop** as one answer: the list redrawn grouped. While it
   is not there, the rows show ungrouped, which is right and only less
   tidy.

Where the time goes: the read and the grouping on the worker, measured in
R0. The window's part is drawing forty rows.

**An HTML message with pictures.**

1. The message's head (who, when, the subject) drawn at once from the
   row's facts.
2. Its file read into a region and parsed by the Mail Kit; the HTML part
   into a region and then to the view as a string.
3. WebKit parses, styles and lays it out in its web process, asking for
   `cid:` pictures, which Mail answers from the Mail Kit's parts. Every
   `http:` load is refused by the content rule.
4. The page arrives as an inset. Load Pictures lifts the rule for this
   view and WebKit's network process fetches the pictures itself, in
   place of today's `http.get_many` in Mail's loop.

Where the time goes: WebKit's image, read once a boot, 2.3 s on the
M700's stick (`mailweb.md`); then parsing and layout in the web process,
which JetSki does for Wikipedia in under a second. The first HTML message
after a boot pays the image. So the web process starts the first time an
HTML message is chosen, with "Opening..." where the page goes, and a
plain message never starts it.

### How it is tested

As M1 to M8 are: against `tools/mailpeer.py` and made-up mail, never a real
mailbox. `x86-mail`, `x86-mail-2` and `x86-mail-3` keep every check they
have, on the new window. Each step below adds its own, each with a control
that fails it alone. `mailthreads.lua`, `mailindex.lua` and `mailrules.lua`
are held on the Mac. `mailpeer.py` grows `COPY`, keywords, `SEARCH`, a
mailbox of 10,000 messages, and an OAuth endpoint of its own that hands out
made-up tokens.

---

## Steps

Each leaves a test that is never deleted.

- **R0. Measured first.** `mailpeer.py` serves a mailbox of 10,000
  made-up messages. Timed in the guest: `fs.list` and a `getattr` per
  message, against an index file of the same messages read and grouped
  in Lua. The numbers decide decision 4. *Test*: the mailbox opens with
  its newest row on the first frame.
- **R1. The window on views**, with the reading pane on WebKit
  (`mailweb.md` W5, the main session's, in the same step). Header,
  sidebar, list, pane; every look and Liquid Glass; the dots menu with
  standard names; Add Account as a `ui.sheet`; `mail.lua` split into the
  window and a file for each pane. Everything Mail does today still works.
  *Test*: `x86-mail-3`'s checks unchanged, a screenshot in each look,
  and a script that presses every published control.
  The sidebar is built (0.12.453, `testing.md` 18.1353): the kit's own, in
  Mail's window, and so are the header (0.12.454, 18.1354) and Add
  Account's sheet (0.12.456, 18.1356)
  and the message list (0.12.457, 18.1357) and the
  pane's buttons (0.12.458, 18.1358). The folder sheet and Choose by Name on
  the kit's sheet, and a suite that presses every control (0.12.459, 18.1359).
  Pictured in each look and in Liquid Glass (0.12.460, 18.1360): R1 is done.
- **R2. Never waiting, and accounts.** The window's worker
  (`window:ask`) for requests to `maild`, opening a mailbox and gathering
  addresses; an account's state as a dot; Change Password... that keeps the
  old password until the server takes the new one. *Test*: `maild`
  stopped, the window still draws and takes keys; a wrong password does
  not replace a right one.
- **R3. N1, first half**: several chosen in `ui.list`, the right button,
  Move To and dragging onto a mailbox, Junk and Not Junk, the keys.
  *Test*: 200 messages moved in one `UID MOVE`, checked at the server.
- **R4. N1, second half**: `mailthreads.lua`, `mailindex.lua`, `maild`
  keeping the index and the thread attribute, conversations in the list and
  the pane, older mail by Load Older. *Test*: a conversation of five
  messages across Inbox and Sent shown as one; two messages with the same
  subject kept apart; Gmail's thread number used.
- **R5. The composer on views**, `ui.suggestions`, Undo Send, Send Later,
  files and pictures pasted once `clipboard.md` C5 and C6 exist. *Test*:
  a message sent and taken back within ten seconds never reaches the
  server.
- **R6. OAuth 2** (decision 6): `oauth.lua`, `imap.lua` and `smtp.lua`
  with XOAUTH2, the keyring's token, Sign in with Google and with
  Microsoft. *Test*: against `mailpeer.py`'s own OAuth endpoint; a refused
  token signs in again.
- **R7. Settings and rules** (N4): the Settings window, signatures, rules
  in `maild` before the banner, search on the server. *Test*: a rule that
  files a message and makes no banner.
- **R8. The rest as `office.md` delivers**: the styled composer when O5
  exists, spelling when O3 does, contacts when O6 does, Save as PDF and
  Unsubscribe (N2, N3, N5).

R1 to R4 need nothing that is not agreed. R2 needs `nowait.md` N3, and R5
needs the clipboard; both are ahead in the main session's queue.

**R8's styled composer is built** (0.12.430, `testing.md` 18.1330). The row
over the message has Plain Text and Styled, with the signature at its right,
and Styled brings a row of tools: bold, italic, underline, a bulleted list, a
link and a quote.

- `richview.lua` is the view, for any window that draws its own pixels:
  `textedit` types, `pageset` sets one endless page, `pagedraw` draws it.
- `mailtext.lua` makes text paragraphs and paragraphs text. The reading pane
  uses it too, so there is one reader of quotes and addresses.
- The Mail Kit's `build` takes `html` beside `text` and writes
  `multipart/alternative`, inside `multipart/mixed` when there are files.
- A draft keeps the styled body as `rich` beside its text. A styled message
  made plain keeps its styles until its text changes, so changing back
  returns them.
- New messages are plain until Mail Settings, Composing, New messages says
  Styled. A draft opened on another computer has its text alone.
- **Pictures in the text and styled signatures** are built (0.12.489,
  `testing.md` 18.1390). A PNG, JPEG or GIF pasted or dropped on a styled
  message goes in at the caret, and so does one chosen with a seventh tool,
  Picture, which the page does not draw. The message carries it beside its HTML
  in `multipart/related`, by a Content-ID. Made plain, a message has its
  pictures as attachments until it is styled again.
- `richfield.lua` is styled text as a control of the kit, with its four tools
  over it. Mail Settings writes signatures in it, and the file keeps each as
  `rich` beside `text`.
- Left of N2: the size and the colour, a choice for each account, and a picture
  in a signature.

### What is built, 2 December 2026

Written by a lane beside the main session, before its gate ran; the
suites named here are what the gate has to pass.

- **R0.** `run_mail.py --part 8` makes 10,000 messages with their
  attributes in the guest and opens the folder both ways: `fs.list` and a
  `getattr` each, and `fs.list` with the index read and gathered into
  conversations. It prints both times and fails if the index is not four
  times quicker or if the newest row differs. The reading of the code
  settled decision 4 before the number: `maild`'s `counted` already asked
  every message's attributes on every look, and a mailbox grouped into
  conversations needs every row's facts, so 10,000 `getattr`s at the
  round trip `testing.md` 18.273 measured is seconds, against one read.
  On this Mac, 10,000 index lines are 2 MB, formatted in 36 ms and parsed
  in 40 ms, and grouped in under a millisecond (`tools/test_mailthreads.lua`).
- **R1, in part.** `mail.lua` is split into the window (`mail.lua`) and a
  file for each pane - `maillist.lua`, `mailpane.lua`, `mailsheet.lua`,
  `mailside.lua` - each run in the window's environment, so the split is
  free of Lua's two hundred locals and changes nothing a test sees. The
  panes are still drawn by `pixelkit`: moving them onto `ui.list`,
  `ui.sheet` and the other views, and the reading pane onto WebKit, are
  left. WebKit's needs W3 (a page from a string, `cid:`, remote loads held)
  in the WebKit Kit first.
- **R4.** `mailthreads.lua` (the key and the grouping) and `mailindex.lua`
  (the index's one format) with 32 host checks. `maild` keeps a mailbox's
  index beside its messages, the `thread` attribute (facts version 5,
  Gmail's `X-GM-THRID` first), and counts from the index rather than a
  `getattr` each. It answers `older` (the next 500 below the oldest kept,
  by their heads, marked `partial`) and `body` (a partial message fetched
  whole). The window seeds a mailbox's facts from its index, shows a
  conversation's count on its rows, gathers them with Show Conversations
  in the dots menu, lists the rest of a conversation above the text -
  Sent's messages too - and ends the list in Load Older when the server
  holds more. `run_mail.py --part 8` checks the index, the conversation of
  five across Inbox and Sent, two Hellos apart, Load Older's 500 and a
  body asked for. Gmail's number is held by the host checks and
  `mailpeer.py`'s `gm`, not yet by a suite.
- **R6, in code.** `oauth.lua` (PKCE, the loopback redirect, the
  exchange and refresh, Google's and Microsoft's addresses) with 24 host
  checks; XOAUTH2 in `imap.lua` and `smtp.lua`, a refused token said as
  `refused_token`; `maild` signing an `auth = "oauth"` account in with an
  access token it refreshes, once more on a refusal, the outbox waiting
  for a token; Sign in with Google and with Microsoft in Add Account.
  `mailpeer.py` has its own provider (`start_oauth`), and `run_mail.py
  --part 9` signs in against it. Three pieces outside Mail are needed
  before it passes: `http.post` in `http.lua`; a loopback route in `net.c`
  so the browser can come back to `127.0.0.1` (the suite stands in for the
  browser and does not need it); and a keyring door for a secret longer
  than `KEY_SECRET_MAX`'s 128 bytes, since Microsoft's refresh tokens are
  longer - until then `oauth.keep` refuses such a token rather than cut it.
  *As built, 3 December 2026, by a lane:* the loopback route is
  `VIA_LOOP` in `net.c`. A packet to 127.0.0.0/8 never reaches the card
  or the tunnel. It goes into a queue of 64 packets that `drain` empties
  before the stack blocks, through `ip_receive`, so the connection is the
  same TCP as any other. A connect to 127/8 needs no address from DHCP and
  never takes a port a listener holds. A packet from or to 127/8 that
  arrives by the card or the tunnel is dropped, and a looped datagram
  reaches only a port a program bound, never the stack's own DHCP and DNS.
  Listening still needs the network up, as it did before. The keyring has
  a long shape, `key_long_request` and `key_long_reply` in `keyproto.h`:
  GET, PUT and REVEAL of up to `KEY_LONG_SECRET_MAX` (1536 bytes), told
  apart by length. The short shapes are unchanged, and a GET or REVEAL in
  them of an entry kept long says `KEY_ERR_TOO_LONG` rather than cut it.
  The file's records grow to fit (`keyfile.c`): it stays version 1, which
  older builds read, while every secret is 128 bytes or less, and becomes
  version 2, with whole records, from the first longer one.
  `fs.mail_token` and `fs.mail_token_keep` speak the long shape through
  the `mail` door, `oauth.keep` and `oauth.kept` use them, and Passwords'
  Show asks again in the long shape. Held by `tools/test_keyfile.c` (the
  two versions, every header byte and a stride through a long file,
  version 1 held to 128 bytes), `tools/test_oauth.lua` (980 bytes kept
  whole, one past the most refused) and `run_mail.py --part 9`: the
  browser's GET over 127.0.0.1, and maild keeping the 1,000-byte refresh
  token `mailpeer.py` now hands back on a refresh.

- **R2, the requests.** Every request from the window to `maild` goes
  from the window's worker (`win:ask`): the requests a pass gathered go as
  one job, in order, and each `maild` refused is said when the job comes
  back. Opening a mailbox lists its folders and reads their indexes on the
  worker too; the rows are made when the answer comes, an answer to a
  mailbox already left is dropped, and what an older ask was to do (say
  "opened", show the newest) is done when the newest one lands. Sign in
  with Google or Microsoft exchanges its code on the worker; the refresh
  token comes back and is kept from the window. Mail runs its own loop, so
  it runs the kit's `window:soon` list itself, for a window with no worker.
  **Not done of R2**: the address book gathered on the worker (the
  composer's), an account's state as a dot, and Change Password... keeping
  the old password until the server takes the new one.
- **R3's kit half.** `ui.list` takes `many`, `key_of`, `row_h` and
  `draw_row`, `drag`, `on_drop_row` and an `on_context` that chooses the row
  under it first; the rules for choosing are `ui.list_choice`, one copy that
  Mail's own list uses too. A named list is published as `list/<name>`.
  `ui.md` 16.21a. A press reaches a view with the modifiers held
  (`v:mouse(action, x, y, mods)`), but the window manager does not send them
  yet, so Shift-press and Control-press wait for one line in
  `wm/pointer.lua`. `run_controls.py` part 4 checks the rest.
- **R3 in Mail.** Several chosen: Shift and Control with a press (once the
  window manager sends them), Shift with the arrows, Control-A. The pane
  says "4 messages chosen", and Flag, Mark as Read, Archive, Delete, Junk
  and Move To act on all of them, one request a mailbox, so 200 moved are
  one `UID MOVE`. The right button on a message opens its menu (Reply,
  Reply All, Forward, Mark as Read or Unread, Flag, Move To, Archive, Junk
  or Not Junk, Delete, Copy Address) with each key beside it; on a mailbox,
  Get Mail and Mark All as Read. The chosen messages are dragged onto a
  mailbox in the column. `maild` takes `junk` and `notjunk`: the keywords
  `$Junk` and `$NotJunk`, then the move to Junk or back to the Inbox. The
  keys: Control-N, Control-R, Control-Shift-R, Control-Shift-F,
  Control-Shift-U, Control-Shift-L, Control-Shift-A, Control-Shift-J,
  Control-Shift-M (Move To as a menu), Control-F, Control-A, Delete. The
  menus and Move To are published by name (`menu/message/...`, `menu/Move
  To/...`). `run_mail.py --part 10` holds Shift-Down, Control-A, Junk with
  its keyword at the server, and 200 moved in one `UID MOVE`. **Not done of
  R3**: Move To by typing a mailbox's name (it is a menu), and the
  mailbox's New Folder..., Rename... and Move to Trash, which want requests
  `maild` does not answer yet. Dragging has never been run in a guest.
- **R3, the folders (0.12.427).** The right button on a mailbox, or on an
  account's name, has New Folder...; a folder of the person's own has
  Rename... and Move to Trash... too. New Folder on a folder makes one inside
  it, and on the Inbox or another mailbox with a use, at the top. One sheet
  (`mailfolder.lua`) asks for the name or says what will go, and stays until
  the server has answered, with the server's words when it refuses.
  `mailnames.lua` decides which names can be used and where a folder goes,
  for the window and for `maild` alike.
  - **Move to Trash** moves the messages of the folder, and of those inside
    it, to the server's Trash and deletes the empty folders. `maild` deletes
    a folder only after the server says it holds nothing. On Gmail a folder
    is a label: the label goes and the messages stay in All Mail, and the
    sheet says so.
  - **Rename** moves the mail kept here with the folder, so nothing is
    fetched again, and the window follows the folder it was showing.
  - A name goes to the server in IMAP's own spelling (`imap.name`), and a new
    folder is subscribed to, since some programs show only those.
  - A POP3 account has no folders, and is not offered any.
- **R8's spelling (0.12.428).** The composer's text is checked as it is
  written (`office.md` O3). A message does not say its language, so each line
  is checked in the one that finds fewest words wrong (`spelling.either`),
  and a tie stays in the last line's. Left alone: the word being typed, what
  a reply quotes, a forwarded message and the signature. The right button on
  a marked word offers six others, Ignore and Add to Dictionary, which is one
  list for every application. Check spelling, in Mail Settings' Composing,
  turns it off for the next message opened. The marks are `docview`'s, so the
  Text Editor can have them with one more line; the wave is `pagedraw`'s,
  Write's own.
- **R1, the move onto views: not started.** Mail is a window that draws
  its own pixels and runs its own loop. Putting its sidebar on
  `ui.sidebar`, its list on `ui.list` and Add Account on `ui.sheet` is a
  window of views with the reading pane as a view of its own, which is the
  whole window written again, and every coordinate and log line the nine
  suites read moves with it. It is left for the main session, with the
  WebKit pane (W3) that has to land in the same window.

### To the drawing, from 3 December 2026

Diego, 3 December: "all the new apps need to match the design language and
specs as we agreed on the mokcups, all the detail needs to be implemented".
Each picture in `mailrework.html` put beside the window QEMU shows, and the
differences built, a revision each.

- **D1, the main window (0.12.222).** The header's tools as drawn: New
  Message; Reply, Reply All, Forward; Archive, Move To, Junk, Move to
  Trash, Flag; Get Mail and the dots. Mark as Read left the header for the
  right button and Control-Shift-U, where the page has it. The list is by
  conversation unless By Message is ticked in the dots, and says "5
  conversations"; a conversation's row names its people - "Priya Nair,
  Tomás", "you" for the account's own - with its count in a pill after the
  subject. A chosen row, one or several, is on the accent. The status bar
  has the counts at its left, "5 conversations, 4 unread", and what `maild`
  is doing at its right. An account that is not well has a red dot beside
  its heading, and the dot says why. Several chosen shows a stack of pages,
  how many, and Archive, Move To..., Mark as Read and Move to Trash. Move To
  has the account as a heading and ends in **Choose by Name...**
  (Control-Shift-M), a small sheet whose field narrows the mailboxes as it
  is typed. The keys are written `Ctrl Shift R`, as elsewhere. Three line
  icons were added: `moveto`, and `cloud` and `idcard` for Add Account.
  - Different from the page: the search keeps its All, which searches every
    mailbox (*Finding*); the idle status says "Up to date", which the page,
    drawn while busy, does not show; the dot's menu has Get Mail and not yet
    Change Password..., which comes with Settings (D5).
- **D2, reading (0.12.223).** A conversation opens as the page has it: its
  subject over "4 messages · Tomás Ferreira, Ana Kowalski and you · in Inbox
  and Sent", the older messages folded into rows of their own - a disc with
  the initial, the name, a line of the text, the date; "3 earlier messages"
  when there are more than four - and the newest open in a card, its sender
  in a strip at the top. One message alone has its sender's disc, subject
  and "from · to you · when" in the head, and **Unsubscribe** at the
  head's right when the message names a list: one press (RFC 8058, a POST
  over HTTPS from the window's worker) where the list promises it, the
  list's page in JetSki where it gives only a page, and a new message to
  its address where it gives only that. The pictures bar runs the pane's
  width, on a warm ground, Load Pictures then Always for This Sender. A
  message's files are chips under the card, a picture's with the picture
  icon, the size dim beside the name. The pointer over a link puts its
  address in the status bar's left, as a browser does - Mail asks the
  window manager for the pointer's moves (`wmproto.track`), which it had
  never done. **Save as PDF...** is in the message's menu: the head and
  the text set by Write's engine and written by the PDF Kit, through the
  Save window at Documents.
  - Different from the page: a message in HTML is saved as its text, since
    Write's engine sets paragraphs and the PDF Kit has no page of HTML to
    draw; a web-only unsubscribe opens the page rather than pressing for
    the person.
- **D3, Add Account (0.12.224).** The sheet as drawn: five kinds as tiles,
  each its line icon over its name - Gmail, iCloud, Outlook, IMAP, POP -
  the chosen one framed in the accent with a soft ring. Gmail has **Sign
  in with Google...** across the sheet, then "or with an app password"
  between two rules, then Name, Address and App password, and the note
  "Made in your Google account, under Security, App passwords." iCloud is
  new: an app password at Apple's servers, `imap.mail.me.com` and
  `smtp.mail.me.com`. Outlook is new as a kind: Sign in with Microsoft...
  and the address, and Sign In does the same, since Microsoft no longer
  takes a password over IMAP. Signing in says "Signing in..." where the
  note is, and the server's own words if it refuses. The window behind is
  seen through a dim, as on the page, and with no account it is "No mail
  account" and Add Account... in its middle, with no empty columns. The
  sheet's top stays put as the kinds change its height, so the tiles never
  move under the pointer. `pk.icon` takes a size, for the tiles' 19.
  - Different from the page: IMAP and POP add the four server fields below
    the password, which the page, drawn for Gmail, does not show.
- **D4, the composer**: From, addresses as chips with suggestions, Send's
  arrow and Send Later, the signature, Undo Send in the main window.
  - **D4a, Undo Send (0.12.244).** Send writes the message into the Outbox
    with `hold` in its envelope - Mail's `undo` setting, ten seconds unless
    a person chose otherwise, half a minute at most - and `maild` holds it
    that long on its own clock before speaking to the server. Meanwhile
    Mail's status bar says "Sent to Priya Nair and Marta Ruiz" with **Undo
    Send** in the accent at its right end; a press asks `maild` to
    `unsend`, which takes the message out of the Outbox while it is still
    held, and the composer opens again from its draft, which stays in
    `Drafts here` until the message has gone and `maild` removes it. A
    `maild` started again holds what it finds in the Outbox for its
    seconds again. Settings (D5) will show `undo`; until then it is the
    `mail` settings file's.
  - **D4b, Send Later (0.12.245).** Send has its arrow at the right end,
    behind a fine rule, and the arrow opens the drawing's menu: Send (Ctrl
    Return), then **Send Tomorrow at 08:00**, **Send Monday at 08:00** (the
    next Monday, a week on when it is Monday) and **Send Later...**, a sheet
    over the composer with a day - today and the four weeks after it - and
    a time in half hours, stepped with arrows; it will not go for a time
    already past. The moment goes in the envelope as `send_at`, seconds
    since 1970 in UTC, and `maild` turns it into its own counter once, when
    it reads the envelope, so its loop never reads the clock device. While
    one waits Mail's status bar says "1 message to send Tomorrow at 08:00",
    and ⋮ has a **Waiting to Send** group, each message by its subject and
    when it goes, with **Send Now** (`send_now`) and **Don't Send**, which
    takes it back as Undo Send does and opens its draft. A message sent
    later is not held for Undo Send as well, since it can be taken back
    from the menu until its time.
    - Different from the page: the page draws Send Later... as a menu row
      and not its sheet; the sheet is drawn here as Add Account's is, in
      the composer's own pixels.
  - **D4c, the signature (0.12.246).** An account's signatures are a
    `signatures` file in its folder, read and written through one door,
    `mailsigs.lua`: a list of a name and its text, and the one chosen for
    a new message. A new message, a reply or a forward starts with the
    chosen one at the foot of what is written, above the quoted or
    forwarded message; a draft opened again keeps the one it was left
    with. While the account has any, the composer has a row with
    "Signature: Home" at its right, and a press opens None and each of
    them, the one in use ticked; choosing another changes the text where
    it was put, and a signature written over by hand is left as it is.
    Choosing another account in From changes to that account's. A message
    with nothing but its signature counts as empty when it is closed.
    Signatures are written in Settings' Signatures page (D5); until then
    the file is the way in.
    - Different from the page: the page puts "Signature: Home" on the row
      of the Plain Text and Styled segments, and it has been there since
      0.12.430.
- **D5, Settings**: a window of its own, Accounts first, Change Password...
  - **D5a, the window (0.12.247).** `mailsettings.lua`, an application of
    its own kept out of the menu (`kosmos: section none`), opened from
    Mail's dots, Settings..., or Control-Comma, by the window manager's
    `launch`. Built as Network and Preferences are: the pages down a
    `ui.sidebar`, each a page of `ui.cards`. **Accounts** shows each
    account's state as `maild` says it - read a second apart, the page
    made again only when one changed - its name, address, and servers, or
    who it is signed in with. **Signatures** (D4c's file, through
    `mailsigs.lua`) chooses the account when there are several, the one a
    new message starts with, and each signature as a name field and a text
    box that wraps (`docview`), kept as typed, with Remove and Add
    Signature. **Composing** sets Undo Send's seconds: Off, 5, 10, 20 or
    30. It holds nothing: each page is read when shown, each change
    written when made, and Mail and `maild` read the same files. Every
    control is published by name, the signature's text box among them.
  - **D5b, the account's sheets (0.12.248).** Reading, Rules and
    Notifications follow with R7.
    - **A password tried before it is kept.** A new request to `maild`,
      `password`, carries a candidate for one account. `maild` starts the
      account over with it, as `add` does, and signs in with the candidate
      in place of the keyring's. When the account reaches `syncing` the
      candidate is kept in the keyring and forgotten, and any entry the
      account had under other servers goes; when it reaches `error` the
      candidate is forgotten and the old password stays where it was.
      `maild`'s status says which, per account (`tried`: "taken", or
      "refused: " and the server's words), and `set_state` is the one place
      both are decided.
    - **The same fixed the known bug** (`mail.md`): Add Account, for an
      account already kept, sends the password it was given as a candidate
      instead of keeping it first. A kept account typed again with a wrong
      password and Cancelled still signs in with the right one.
    - **Change Password...** is a `ui.sheet`: the new password, Cancel and
      Change. It says "Signing in..." while `maild` tries, the server's
      words if it refuses, and goes when the password is taken - read from
      `maild`'s status on the window's own clock, a quarter of a second
      apart while it waits. An OAuth account has no Change Password or
      Servers: it signs in with its provider.
    - **Servers...**: the incoming and outgoing host and port, written to
      the account file, and `add` asked. A password is kept under its
      incoming server, so when that changes the one kept goes to `maild` as
      a candidate: tried at the new server, kept under it once taken.
    - **Remove Account...**: a sheet saying what goes - the mail kept here,
      the drafts, the password - and that the server keeps its mail; then
      `remove` asked of `maild` with `forget`, which takes the account's
      passwords from the keyring, and the folder removed.
    - Every request goes from the window's worker (`win:ask`), and every
      control is published by name, the buttons under each account among
      them ("Change Password <address>").

---

## Decisions for Diego

**All eight taken as recommended**, 2 December 2026.

1. **Rebuild Mail's window of the kit's views**, with the message's page as
   an inset, in place of drawing every pixel itself. *Recommended: yes.* It
   is what every other part of this rework stands on: the sidebar, the
   sheets, the right button, the looks. What stays drawn by Mail is only
   what an engine draws: the page.
2. **R1 and `mailweb.md` W5 as one step**, so the reading pane is moved
   once, onto WebKit and into the new window together. *Recommended: yes.*
   The roadmap already puts N1-N5 after W5; this joins them instead of
   writing the pane twice.
3. **Several chosen, and rows of several lines, in `ui.list`** rather than
   in Mail. *Recommended: in the kit.* Tracker chooses several on its own
   today, and the Search window's results and Music's tracks want the same.
4. **A mailbox's index written by `maild`**, one line a message, read in
   one read. *Recommended: yes, if R0's numbers say a `getattr` per
   message is too slow for 10,000.* `mail.md` asked the same question at M4
   and left it to a measurement; conversations are what make it matter.
5. **Closing the composer keeps the draft without asking**, as today, with
   Delete Draft in its dots. Or the kit's Save, Don't Save, Cancel sheet.
   *Recommended: keep the draft.* Nothing is lost, which is what R1-8 in
   `release1.md` is for, and a question on every close would be a question
   whose answer is almost always yes.
6. **OAuth 2 for Release 1**, for Gmail and Outlook. *Recommended: yes,
   as R6.* Without it Outlook does not work at all, and Gmail needs
   two-step verification and an app password, which a stranger will not
   know how to make. What it costs: a client registered with Google and
   with Microsoft in Diego's name, and Google treats full mail access as a
   restricted scope, which for an application that is not verified limits
   it to people added by hand and makes a token run out after some days.
   That is from memory and **not checked** against Google's pages today;
   R6 starts by checking it. If it holds, Release 1 keeps app passwords
   for Gmail and says how in the sheet, and OAuth comes when the client is
   verified.
7. **Mail's keys shown in its menus**, beside each command, and not in the
   Shortcuts window. *Recommended: yes.* `shortcuts.md` says Shortcuts lists
   the global keys on Super and not an application's own keys on Control;
   `mail.md` N1 said Mail's would be listed there, which contradicts it.
   This corrects N1 rather than Shortcuts.
8. **Older mail by Load Older**, 500 headers at a time, at the end of the
   list. Or everything fetched in the background over the first nights.
   *Recommended: Load Older.* `maild` keeping the newest hundred was decided
   so a first evening is not a night's download, and that reason still
   holds.

---

## What was not checked

- Whether `ui.lua` can drive two windows of views from one loop. If not,
  R1 adds `window:step`.
- Whether `ui.sidebar` takes a drop today.
- Outlook.com's and Google's current rules on app passwords and OAuth, as
  said in decision 6.
- Any time in this document that is not quoted from another document. R0
  measures the ones that matter.
