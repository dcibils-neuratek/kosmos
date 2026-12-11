<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos Backlog

An application for writing down what Kosmos should do next while using
it: a bug seen, something small to fix, a feature, a new application, an
idea, a change to how something looks. Each item can carry screenshots.
Claude reads the items from the Mac, puts them on the roadmap, and writes
back what became of each one, so the item in the window says where it
stands.

Diego, 10 December 2026: "lets make an app for kosmos that i will be using
to add new requests, bug reports, fixes, features while using kosmos on a
daily basis", "so i need to be able to upload screenshots, request a new
idea, app, product, highlight a bug that i found", "It needs to be an app
that you, claude, will use to add things to the roadmap to fix, create,
design, etc", "so the app is a kosmos development feedback tool that runs
on kosmos, stores all data in a local database or file, and then claude can
read it and create a backlog of items", "the app can be called "Kosmos
Backlog"", "lets design it first and we will agree on the feaure set,
ideas, design, etc".

This document is the feature set and the architecture. `docs/backlog.html`
is the window, drawn to the Human Interface Guidelines (`hig.md`), and
`docs/backlog-architecture.png`, from `docs/backlog-architecture.html`, is
the picture of what it stands on. **Designed for Diego to agree; not
built.**

---

## Part 1. What a person can do

1. **Write an item** in a sheet over the window: its kind, a title, what
   happened or what is wanted in as many lines as it takes, the
   application it is about, and how soon it matters. Add (Return) keeps
   it; the sheet never loses what was typed when it is closed by mistake
   (`hig.md` 9, R1-8).
2. **Six kinds**, each with its icon and colour (decision 3):
   - **Bug** - something broken: it crashed, it drew wrong, it did not do
     what it said;
   - **Fix** - something that works but is wrong in a small way: a word, an
     alignment, a colour, a slow step;
   - **Feature** - something new in an application or part that exists;
   - **New app** - an application Kosmos does not have;
   - **Idea** - something larger or not yet shaped: a product, a direction,
     a question to think about;
   - **Design** - how something looks or feels, usually with a picture.
3. **How soon**: Later, Soon or Now (decision 4). Soon unless changed.
4. **Which part it is about**, chosen from a list of every application in
   `/Kosmos/Apps` and `/Home/Apps` with its icon, then *The desktop*,
   *The system* and *Other*. It starts on the application used last before
   Backlog, so a bug seen in Mail is already about Mail.
5. **The facts filled in by themselves**: the machine's name ("Lenovo
   ThinkCentre M700"), the Kosmos version, the screen's size and the date.
   Shown under the fields, never typed.
6. **Screenshots, attached five ways** (decision 5):
   - **Super+B, from anywhere**: a picture of the screen as it is, then
     Backlog opens with a new item and the picture in it. The picture is
     taken before Backlog's window appears, so the window is never in it.
   - **The screenshot banner's Add to Backlog.** Print Screen, Control Alt
     1 and Super+Shift+3 work as now; their "Screenshot saved" banner gains
     a button, Add to Backlog; a press on the banner still opens the picture.
   - **The recent captures**, the newest six in `/Home/Captures` as
     thumbnails in the sheet: one press adds one.
   - **Add Picture…**, the Open window (`panel.lua`), and a file dropped on
     the sheet.
   - **Paste** a picture copied in any application (the clipboard's
     picture kind).
   A picture is copied into the backlog, so deleting the capture later
   does not take it from the item. Any number per item.
7. **Mark a picture** before it is kept (decision 6): a box round the
   wrong thing, an arrow at it, a line drawn by hand, and Hide, which blurs
   a part that should not leave the machine (an address, a message).
8. **Attach the log.** For a bug, a tick that is on by default keeps the
   last 400 lines of the machine's log beside the item, as `log` at the
   prompt would print them.
9. **See every item** in a list: kind, number, title, the part it is
   about, a picture's mark, how soon, and where it stands. Newest first,
   or by how soon. The sidebar chooses which: Open, Waiting for me, Done
   and All, then each kind with its count.
10. **Read an item** in the pane beside the list: everything written, its
    pictures (a press shows one large, in Photo Viewer), the facts, and the
    conversation under it - Diego's notes and Claude's answers in the order
    they were written.
11. **Where it stands**, said by one word and a dot (`hig.md` 8, Status):
    - *New* - written, not yet read by Claude;
    - *Read* - Claude has it;
    - *Question* - Claude asks something before going on, and the question
      is the last line of the conversation;
    - *Planned* - on the roadmap, with where ("roadmap.md, Release 1,
      R1-11");
    - *Designing* - a document or mockup is being drawn ("docs/sheets.md");
    - *Built* - in a version, "Built in 0.12.341 - check it";
    - *Done* - Diego said it works;
    - *Withdrawn* - Diego took it back.
12. **Answer back.** On a Question, a field to reply. On Built, two
    buttons: **Works**, which makes it Done, and **Still Broken**, which
    opens it again with a note. A note can be added to any item at any
    time.
13. **Told when Claude answers**: a banner, "Claude answered #12 - Built in
    0.12.341", whose press opens the item. Do Not Disturb holds it as it
    holds any other.
14. **Search** in the header, over titles, descriptions, notes and the
    part each is about.
15. **Edit, withdraw or delete** an item. Delete moves its files to the
    Trash.
16. **Export as text** (⋮): an item as one Markdown file and its pictures
    in a folder, for a GitHub issue or a mail (decision 10).
17. **Open from Tracker**: an item's file opens Backlog at that item.

What it does not do: it does not send anything anywhere by itself. Items
stay on the machine's `/Home` until Claude fetches them from the Mac.

---

## Part 2. Where the items live

### 2.1 What exists

Kosmos has no database, and nothing here needs one. What it has, and what
was looked at:

- **`prefs.lua`**, the settings kit: a table as text in
  `/Home/Preferences`. Made for a few keys an application, written whole
  on every change. A hundred items with their notes in one settings file
  would be rewritten whole for every note.
- **`mailindex.lua`**, Mail's index: one line per message in a file beside
  the messages, so a mailbox of 10,000 opens with one read. The right shape
  for ten thousand; a backlog has tens to a few hundred items.
- **File attributes** (`fs.setattr`, `fs.getattr`), which Tracker uses for
  icons and kinds. Kept by the disk and invisible to anything that copies
  the file off the machine, which is the one thing Claude has to do.
- **`launchwhy.lua`**'s facts file: `key value` lines, the shape Did Not
  Start reads. Plain text a person and a program both read.

### 2.2 Recommended: a folder of plain files

**`/Home/Backlog/`**, one folder, every item in it as plain text, its
pictures beside it:

```
/Home/Backlog/
  12.md            the item, as Diego wrote it, with his notes
  12.answers.md    Claude's answers, written only by `report answer`
  12-1.png         its pictures, numbered
  12-2.png
  12.log           the log's last 400 lines, when attached
  13.md
  ...
```

An item, `12.md`: a few `key: value` lines, a blank line, what was
written, then each note under a heading with its time.

```
kind: bug
title: The Deskbar's clock covers the Wi-Fi indicator
about: Deskbar
soon: now
state: open
machine: Lenovo ThinkCentre M700
version: 0.12.329
screen: 1280x800
written: 2026-12-10 14:32
pictures: 12-1.png 12-2.png
log: 12.log

At 1280 by 800 the clock sits over the Wi-Fi arcs, and pressing the
arcs opens the calendar.

## 2026-12-11 09:10
Still there after 0.12.341, the first time after a boot.
```

Its answers, `12.answers.md`, the same shape:

```
state: built
where: roadmap.md, Release 1, R1-11
version: 0.12.341

## 2026-12-10 16:02 read
## 2026-12-10 16:05 planned
On the roadmap as an OPEN fix under R1-11.
## 2026-12-11 08:40 built
Built in 0.12.341: the indicators are measured before the clock is placed.
```

Why this shape:

- **Claude reads it as it is.** Markdown and PNGs need no tool to
  understand them on the Mac; a picture is read as a picture.
- **One writer a file.** The window writes `12.md`; the `report` program
  writes `12.answers.md` when Claude answers. Neither ever writes the
  other's, so there is nothing to lock and no edit can be lost. This is
  the single-producer rule the regions follow (`CLAUDE.md`), for files.
- **One folder** means one folder watch (`window:watch_folder`, which
  watches one folder and the names in it): an answer arriving, a note
  written from another window, an item deleted in Tracker - each pulses
  the window, which reads what changed. A folder an item would be a
  hundred folders, and a watch sees only one.
- **The state shown is the newest one written**, by either side, by time:
  Claude's Built at 08:40 and Diego's Still Broken at 09:10 show *Open*
  with the note. One rule, in one function of the library.
- **Numbers** are the highest in the folder plus one. Each machine has its
  own `/Home` and its own numbers, so Claude says "M700 #12".
- **The file type.** Each `.md` is written with the type
  `kosmos/backlog-item` (`filetypes.lua`, by type before extension), so
  Tracker opens it in Backlog and other Markdown still opens in the Text
  Editor.

---

## Part 3. How Claude gets them, and answers

### 3.1 The ways onto a machine, looked at

- **Telnet** (`telnetd`, `tools/kosmos_telnet.py`): already how Claude runs
  commands on the M700 and the ThinkPad. It has `run`, `get` (a file whole,
  in base64, its length checked) and `put`. QEMU forwards it with `make
  TELNET=2323 qemu`. A machine with a password takes it from the Mac's
  Keychain.
- **SFTP** (`sshd`, the Servers app) and **SMB** (`smbd`,
  `docs/sharing.md`): both serve `/Home`, both need a server turned on and,
  for SFTP, a key. More moving parts for the same files.
- **HTTP** (`httpd`, the Servers app's Web): serves files, takes nothing
  back.
- **The disk image itself**, for a QEMU machine that is not running:
  `tools/kfs.lua get build/kosmos.img /Home/Backlog/12.md` reads it with
  the same code the disk server runs.

**Recommended: Telnet**, through one tool on the Mac and one program on
the machine (decision 2). It is the path used every day already, and it
carries both directions.

### 3.2 `report`, the program on the machine

The program's name is `report`, because the application has `backlog`
(as Weather's window is `weather` and its program `forecast`):

```
report list              every item, one line each: number, kind, state,
                         changed, and its files with their sizes
report show 12           the item and its answers, as text
report new bug "title"   an item from the prompt, its text read from the
                         lines that follow (a crash log can write one)
report answer 12 FILE    an answer: FILE's state, where, version and text,
                         checked and added to 12.answers.md
```

`report answer` refuses a state it does not know, an item that does not
exist and a file over 64 KB, and says why; on success it posts the banner
(feature 13). It is the only writer of an answers file, so the format's
rules live in one place, the Backlog library.

### 3.3 `tools/backlog.py`, on the Mac

```
tools/backlog.py pull [MACHINE...]     fetch what is new or changed
tools/backlog.py list [--open]         every item, every machine, from the copy
tools/backlog.py show MACHINE 12       one item, with the paths of its pictures
tools/backlog.py answer MACHINE 12 --state planned \
        --where "roadmap.md, Release 1, R1-11" --text "..."
```

- **The machines** are named in `~/Kosmos/backlog/machines`, one line
  each, `m700 192.168.x.y` or `qemu localhost:2323`. Outside the
  repository, since addresses are Diego's.
- **The copy** is `~/Kosmos/backlog/<machine>/`, a mirror of each
  `/Home/Backlog`. Outside the repository too: the repository is public,
  and a screenshot holds whatever was on the screen. A picture from it
  goes into `docs/` only when Diego asks.
- **`pull`** runs `report list`, compares each file's size and the item's
  changed time with the copy, and `get`s only what differs. It prints the
  new and changed items, a line each. A QEMU machine that is not running
  is read from its disk image with `tools/kfs.lua`, read only.
- **`answer`** writes the answer to a file, `put`s it into `/Temporary`,
  and runs `report answer` on it. A machine that is off cannot be
  answered; the tool says so, and the answer waits.

### 3.4 What Claude does with an item

1. `tools/backlog.py pull` at the start of a session where a machine
   answers, and whenever Diego says "check the backlog" (decision 8).
2. Reads each new item: the text, the pictures (the Read tool shows a PNG
   as a picture), the log.
3. Answers *Read* at once, so the window shows the item was seen.
4. Puts it where it belongs, by kind (decision 7):
   - a **Bug** or a **Fix** goes on `docs/roadmap.md` as an **OPEN** line
     in the section of the part it is about, with Diego's words quoted and
     the item named ("Backlog, M700 #12"), and is answered *Planned* with
     where;
   - a **Feature**, **New app**, **Idea** or **Design** goes on the roadmap
     as **ASKED**, and is answered *Question* with what Claude needs to
     know or the choice to make. When Diego agrees, the roadmap line
     becomes WANTED, the answer *Planned* or *Designing*, and an
     application starts with its four documents as always (`CLAUDE.md`).
5. When it is built, answers *Built* with the version, and the item waits
   for Diego's Works or Still Broken.

Nothing about the way work is agreed changes. The backlog is where a
request is written; the roadmap is still where it is agreed and the order
of work is still `state.md`'s and `release1.md`'s.

---

## Part 4. The architecture

### 4.1 Its shape

A **browser window** (`hig.md` 2.1) with a reading pane, as Mail's: the
sidebar, whose head says "Backlog"; the list; the item on the right.

**The sidebar** (`hig.md` 6): *Items* - Open, Waiting for Me (a Question
or a Built to check), Done, All - each with its count; *Kinds* - Bug, Fix,
Feature, New App, Idea, Design, each with its icon and count. Waiting for
Me carries the accent dot when something is.

**The header** (`hig.md` 3.1): the sidebar's toggle; the subject, the
sidebar's choice ("Open"), with the sub-line "2 answered since you
looked"; the band; Search; the go button, **New Item**; ⋮ last.

**The list** (`hig.md` 7): rows 50 high, two lines each - the kind's icon in its colour,
the number, the title, the part it is about, a picture's mark, how soon,
the state as a dot and a word, the date. Columns with a sorted one marked.

**The item**: a page of cards. The title in the title face with its kind
and number; a card with what was written; the pictures as thumbnails in a
row; a card of facts (about, how soon, machine, version, screen, written,
the log); the conversation, each entry with who and when; and at the
bottom what can be done now - the reply field on a Question, Works and
Still Broken on Built, Add Note always.

**The new item** is a sheet (`hig.md` 9): Kind as segments with icons;
Title; the text; About (a dropdown with icons) and How Soon (segments);
Pictures - the attached ones with an × each, then the recent captures
dimmed, then Add Picture…; Attach the Log (a tick, for a bug); the facts
in the dim face; Cancel and Add Item. Return in the title goes to the
text; Control-Return adds.

**Marking a picture** is a sheet of its own over the new item's: the
picture large, Box, Arrow, Pen and Hide as segments, a colour, Undo, and
Cancel and Done.

**⋮** (`hig.md` 4.2): tiles New Item (Control N) and Add Picture;
**Item**: Edit… (Return), Add Note…, Add Picture…, Show in Tracker,
Export as Text…, Withdraw, Move to Trash (Delete); **View**: Sidebar
(Control B), Sort by Date ✓ / by How Soon, Show Done; foot: Shortcuts.

**Empty states** (`hig.md` 10): "No items yet" with New Item…; a sidebar
choice with nothing in it says "Nothing waiting for you".

**The foot**: "14 open, 2 waiting for you" at the left; the last time
Claude fetched, from the newest `read` answer, at the right: "Claude
fetched today at 16:02".

### 4.2 Who else wants this

Asked of every piece (`CLAUDE.md`, *Kits, servers and drivers supply;
applications orchestrate*):

- **The items themselves - yes.** Release 1 asks that "a crash leaves a
  log on `/Home` that a person can attach to a GitHub issue" (`release1.md`
  R1-12). That is a backlog item of kind Bug, written by the system: the
  program that stopped, the log, the facts. Did Not Start (`launchfail`)
  could offer **Report…** the same way. So the format and its rules are
  **the Backlog library**, `user/lib/backlog.lua`, one door: the
  window, `report`, and later the crash log and Did Not Start all write
  and read items through it.
- **Marking a picture - yes.** A box, an arrow, a line and a blur over a
  picture are wanted by the screenshot banner (Mark Up), Mail's composer,
  Photo Viewer, and the PDF Viewer's markup that `photoedit.md` lists
  among the Brush Kit's users. So it is **a library of its own,
  `annotate.lua`**: a list of marks, drawn over a surface by gfx's own
  primitives (`line`, `polyline`, `rim`, `blur`), flattened into a new
  surface on Done. Lua decides where; C draws. (`markup.lua` is taken: it
  escapes text for HTML.)
- **Taking a picture of the screen - exists.** `screenshot` already
  borrows the screen from the window manager (`wmproto.screen`) and saves
  a PNG. Backlog does not take pictures itself; Super+B runs `screenshot
  --backlog`, which saves as now and then asks the window manager to open
  Backlog with the file, in place of the banner.
- **The rest exists**: the window, lists, sheets and menus (`ui.lua`), the
  Open window (`panel.lua`), pictures decoded and kept (`pictures.lua`),
  files copied and trashed (`files.lua`), the banner (`notify.lua`), the
  machine's name (`hardware.lua`), the version (`sys.build()`), the
  applications used last (`recent.lua`), the log (`sys.log`), the
  clipboard's pictures (`wmproto.paste_into("picture")`).

### 4.3 Every piece, and who supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The window, sidebar, list, cards, sheets, ⋮, segments, dropdown, empty states | **`ui.lua`**, the Window Kit; menus by the window manager's `win:open_menu` | exists |
| Reading and writing without the window waiting | **`window:ask`** and its worker (`nowait.md`) | exists |
| Being told the folder changed | **`window:watch_folder`**, on `diskfs`'s folder watches (`pulses.md` P4) | exists |
| Items: parse, format, number, state, list, write | **the Backlog library**, `user/lib/backlog.lua` | **new**, Lua |
| `report` at the prompt and over Telnet | `user/bin/programs/report.lua`, on the library | **new**, Lua |
| The window | `user/bin/apps/backlog.lua` | **new**, Lua |
| The icon | Kosmos's own set, `assets/icons/`, drawn in `tools/icons.py`: a clipboard holding a list, two items ticked and one open | **built** 0.12.351: `backlog.png`, 16, 32, 64 |
| The kinds' icons | **Lucide's line icons** (`assets/icons/lucide/`): `bug`, `wrench`, `sparkles`, `app-window`, `lightbulb`, `palette`, plus `camera`, `image-plus`, `paperclip`, `square`, `move-up-right`, `pen-line`, `eye-off` | art exists; names added to `tools/lineicons.py` |
| A picture of the screen | **`screenshot`**, on `wmproto.screen` | exists; gains `--backlog` and an Add to Backlog button on its banner |
| Super+B | **`wm/keys.lua`**'s table of desktop keys, beside Super+Shift+3 | one row added |
| Pictures decoded, thumbnails | **`pictures.lua`** (`from`, `kept`) and gfx's `stretch` | exists |
| Marking a picture | **`annotate.lua`**, on gfx's `line`, `polyline`, `rim`, `blur`, `encode_png` | **new**, Lua (decision 6) |
| Choosing a file | **`panel.lua`**, the Open window | exists |
| A dropped file, a pasted picture | `ui.window{ drops = true }`; `wmproto.paste_into("picture")` | exist |
| The machine, the version, the screen | **`hardware.lua`** (`hardware.name(sys.info())`), `sys.build().version`, the window's screen size | exist |
| The part it is about | `/Kosmos/Apps` and `/Home/Apps` with their headers' names and icons (`files.program_icon`); the default from **`recent.lua`** | exist |
| The log | `sys.log`, written by `regions.write_string`, as `log save` does | exists |
| Files copied, moved to the Trash | **`files.lua`** (`copy`, `to_trash`, `make_folder`) | exists |
| The banner | **`notify.lua`**, posted by `report answer` | exists |
| Opening from Tracker | **`filetypes.lua`**, a type `kosmos/backlog-item` | one row added |
| The Mac's side | **`tools/backlog.py`**, on `tools/kosmos_telnet.py`'s session; `tools/kfs.lua` for a stopped QEMU | **new**, Python |

**New, in all**: two Lua libraries, one Lua program, one Lua application,
an icon, a key, a file type, one flag on `screenshot`, and a tool on the
Mac. No server, no C, no protocol header. Nebula, the servers and the kits
are untouched.

### 4.4 What crosses where

- **No stream.** An item is a few hundred bytes written when a person
  presses Add; a picture is one file of one to three megabytes copied
  once. Both are files on `/Home`.
- **Pictures** move as files: `files.copy` from `/Home/Captures` into
  `/Home/Backlog`, or a surface encoded once (`gfx.encode_png`) for a
  pasted or marked one. A picture's pixels are a surface over a region, as
  every picture here is, and never a Lua table.
- **The log** is up to a quarter of a megabyte read from the ring; its last
  400 lines are written through a region (`regions.write_string`), as
  `log save` writes it.
- **Being told**: the folder watch's pulse, which says only that a name in
  `/Home/Backlog` changed. The window reads the files whose size or time
  moved.
- **To the Mac**: Telnet's `get`, a file whole in base64 with its length
  checked; **from the Mac**: `put` into `/Temporary`, then `report answer`.

### 4.5 C or Lua

All Lua. Nothing is a loop over bytes in Lua: pictures are decoded,
scaled, blurred and encoded by gfx and the Picture Kit, which are C, and
copied whole. Nothing sits on a deadline: a person presses Add, and a
fetch from the Mac happens a few times a day. `report` answers nobody's
timing, so it is a program and no server.

### 4.6 The busiest path, and where the time goes

**Super+B to an item kept** is the path a person feels, and it is the one
to make quick, because a bug is reported while it is on the screen or not
at all.

1. The window manager runs `screenshot --backlog`. The screen is borrowed
   (`wmproto.screen`, `watch`), encoded to PNG (`gfx.encode_png`, C), and
   written to `/Home/Captures`. This is today's screenshot path; the
   encode and the write are most of it, on a 1920 by 1080 screen.
2. `screenshot` asks the window manager to open `backlog new <path>`. The
   window opens with the sheet drawn at once and a grey frame where the
   picture goes (`hig.md` 15).
3. On the window's worker: the PNG decoded (`pictures.from`, C) and
   scaled to a thumbnail (`gfx.stretch`); the frame is filled when it
   arrives. The window's own thread has already taken the first key.
4. Add: on the worker, `12.md` written in one request, the picture
   copied, the log written. The sheet closes at the press; the row is in
   the list from what the window already knows, and the pulse confirms
   it.

**Opening the window with 300 items**: one `list` of the folder, then the
header of each `.md` and `.answers.md` read on the worker - 600 small
reads - and kept in memory by name, size and time, so a pulse rereads only
what changed. The list paints the rows as they come. If B3 measures this
over 100 ms on the M700, the library keeps an index file of the headers,
as `mailindex.lua` does; not before.

**Measured under QEMU (TCG, x86-64) in B3, 10 December**: 300 items, the
first 20 rows painted after 1.2 s and the last header read at 1.9 s,
`x86-backlog`'s numbers. TCG says nothing about the M700, where B5
measures it; the 100 ms rule above is held to that figure, not this one.

---

## Part 5. Decisions for Diego

**Agreed, 10 December 2026: every recommendation below** (Diego: "agree
all backlog recommendations, build it"). B1 to B7 are being built in
order.

1. **Where and how items are kept.** One folder, `/Home/Backlog`, an item
   a Markdown file with a few `key: value` lines, its pictures and log
   beside it, Claude's answers in a file of their own. Or one file for the
   whole backlog. Or a database. *Recommended: the folder of plain files*
   (2.2): Claude reads it as it is, each file has one writer, and one
   folder watch sees everything.

2. **How Claude reaches it.** Telnet, through `tools/backlog.py` and the
   `report` program; or SFTP; or an SMB share; or HTTP to read and Telnet
   to answer. *Recommended: Telnet*, the path already used every day, both
   ways; the disk image for a QEMU machine that is off, read only.

3. **The kinds.** Bug, Fix, Feature, New App, Idea, Design - or fewer
   (Bug, Request, Idea). *Recommended: the six*, because each goes to a
   different place: a Bug or a Fix straight onto the roadmap, the rest
   asked first.

4. **How soon.** Later, Soon, Now; or a number from one to five; or none.
   *Recommended: Later, Soon, Now*, in words, Soon by default.

5. **Screenshots.** Super+B (a picture of now and a new item), the
   screenshot banner's Add to Backlog, the recent captures in the sheet,
   Add Picture… and dropping, and paste. Or also a Take Screenshot button
   inside Backlog with a countdown, which would need the kit to let a
   window hide itself (it cannot now: minimising is the window manager's
   alone). *Recommended: the five*, and no countdown; Super+B is quicker
   and its picture never has Backlog in it.

6. **Marking a picture.** Box, Arrow, Pen and Hide (a blur) in B6, as the
   library `annotate.lua` that Mail, Photo Viewer and the screenshot banner
   can use later; or no marking, a picture as it was taken. *Recommended:
   the four, in B6*: "highlight a bug that i found" is most often a box
   round it, and Hide keeps a private line off the Mac.

7. **What Claude does with an item.** Bugs and Fixes onto the roadmap as
   OPEN at once, answered Planned; Features, New Apps, Ideas and Designs
   onto it as ASKED, answered Question, until Diego agrees. Or every item
   asked first. *Recommended: the split by kind.* Nothing gets designed or
   built that would not have been without Backlog.

8. **When Claude looks.** At the start of each session in which a machine
   answers, and whenever Diego says so; or only when he says so.
   *Recommended: both.* A line for it goes into `CLAUDE.md`'s *How to work
   here* when this is agreed.

9. **One backlog per machine, or one for all.** Each machine's
   `/Home/Backlog` on its own, joined in the copy on the Mac, items named
   "M700 #12" and "T14 #3"; or one backlog shared through the package
   server or an SMB share. *Recommended: per machine*: it works with
   nothing else running, and the Mac already joins them.

10. **Release 1.** In the image for everyone, with Export as Text for a
    GitHub issue, and the crash log of R1-12 written as a Bug item; or
    only on Diego's machines, as a package. *Recommended: in the image*:
    a stranger's crash and Diego's bug are the same thing, and one place
    for both is simpler than two.

11. **When it is built.** `release1.md` Phase 0 says no new designs start
    but Wi-Fi's; this one Diego asked for himself. *Recommended: B1 to B5
    as soon as the work in hand is committed, B6 and B7 after*: it stands
    only on what exists, it is small, and it is the instrument for Phase
    5's "an hour of real use of each main application" (R1-12). The
    sooner it is used, the more of Release 1's bugs are written down while
    they are on the screen.

---

## Part 6. Steps

Each step ends in a permanent test with a control: a wrong input or a
broken piece the test has to catch, so a passing test is known to bite.
Each suite names its subjects in `tools/suite_subjects.py` and fits the
gate's budget. Fixtures are made up and live in `tools/backlog/`: a bug
with two pictures and a log, a feature with a question answered, an item
Built then Still Broken, one with a key the library does not know.

- **B1 - the Backlog library.** `user/lib/backlog.lua`: `parse` and
  `format` for an item and its answers, `state` (the newest of both sides),
  `next_number`, `list` (headers of every item, by name, size and time),
  `write` (in one request, which the disk server takes as one step), `answer` (checks, then appends). Held on
  the Mac by `tools/test_backlog.lua` against the fixtures, with
  `build/host/lua` as `test_launchwhy.lua` is held. *Controls*: an answer
  with the state `finished` is refused with a sentence and the file is
  unchanged; Diego's Still Broken written a minute after Claude's Built
  reads Open, and a minute before reads Built; a key the library does not
  know is kept through a read and a write, byte for byte.

- **B2 - `report` and `tools/backlog.py`.** The program, and the Mac's
  pull and answer. Held by `x86-backlog`'s first half: QEMU started with
  `TELNET=`, `report new` writes three items, `tools/backlog.py pull`
  copies them and compares every byte, `answer` writes one back and
  `report show` prints it. *Controls*: a second pull with nothing changed
  `get`s nothing (the suite counts the gets); a picture rewritten on the
  machine is fetched again and nothing else is; an answer for item 99,
  which does not exist, is refused and no file appears.

- **B3 - the window.** `user/bin/apps/backlog.lua` to `backlog.html` detail
  by detail (`CLAUDE.md`, *built to its mockup*): the sidebar and its
  counts, the header, the list, the item's cards and conversation, ⋮, the
  empty states, the foot; the icon. Held by `tools/run_backlog.py`, a
  display suite, with the window put beside its page. *Controls*: `report
  answer` run over Telnet while the window is open changes the row's state
  without a press (the folder's pulse); 300 made-up items open with the
  first rows painted before the last header is read, and the time is
  printed and written into 4.6; the gate's lines for a window that waits
  (`nowait.md`) stay silent.

- **B4 - a new item.** The sheet: kinds, title, text, About with its
  default from `recent.lua`, How Soon, the facts, the recent captures, Add
  Picture…, a drop, a paste, Attach the Log. *Controls*: a capture added
  and then deleted from `/Home/Captures` still shows in the item (it was
  copied); with the log's tick off no `.log` is written; the sheet closed
  by Escape with a title typed asks before throwing it away.
  **What happened wraps** (0.12.342): the box is `docview`, the page Mail's
  message is written on, in the body face and wrapped to the box, with
  `pad_x` and `pad_y` so a box in a form keeps less room than a page. It
  was `ui.editor`, the IDE's monospace editor, which does not wrap.

- **B5 - Super+B and the banner.** The key's row in `wm/keys.lua`,
  `screenshot --backlog`, the banner's Add to Backlog. *Controls*: the
  picture Super+B attaches is compared with a screendump taken just
  before the key - they match, and no Backlog window is in it; with
  Backlog already open, Super+B opens a second sheet in the same window
  and no second window; the time from the key to the sheet is measured on
  the M700 and written into 4.6.
  **Built 10 December, but the banner** (0.12.341): Super+B runs
  `screenshot --backlog`, which takes the screen without the arrow, keeps
  it in `/Home/Captures` with no banner, and starts `backlog new PATH`. One
  Backlog is enough, as one Chat is: a second one started while a window
  is open writes the path into its `new` property and ends, and the open
  window opens the sheet with the picture, or adds it to a sheet already
  open. The banner's Add to Backlog waits for Screenshot's S5, which draws
  the banner. The time from the key to the sheet is still to be measured
  on the M700.

- **B6 - marking a picture** (decision 6). `annotate.lua` and its sheet:
  Box, Arrow, Pen, Hide, a colour, Undo. Held on the Mac by
  `tools/test_annotate.lua` for the marks' geometry, and in
  `x86-backlog`'s second half for the pixels. *Controls*: text under Hide
  no longer matches the font's glyphs at that place (the suite reads it
  back and finds nothing); Undo after three marks leaves the surface equal
  to the one after two; the picture kept is the marked one, and the
  capture in `/Home/Captures` is untouched.

  *Built in 0.12.348*: `user/lib/annotate.lua` keeps the marks as a list
  and draws them with gfx (`polyline` for Box, Arrow and Pen, `blur` over
  a view for Hide); `annotate.sheet` is the window piece, and the strip's
  Mark opens it. Done writes `<name>-marked.png` in `/Temporary/Backlog`
  and puts it in the capture's place. `testing.md` 18.1247.

- **B7 - answering back.** Works, Still Broken, the reply to a Question,
  Add Note, and the banner `report answer` posts. *Controls*: Works on an
  item that is not Built is not offered; a note written in the window
  while `report answer` writes the answers file leaves both intact (two
  files, two writers); under Do Not Disturb the banner is held and the
  row still changes.
  *Built in 0.12.350*: under the conversation, Still Broken and Works on
  a Built item and a reply field on a Question, as the page draws them;
  Add Note in the menu. Still Broken and Add Note open a sheet for the
  words. `report answer` posts "Claude answered #N" with Open Item, which
  runs `backlog N`, and an open Backlog shows the item: a banner's press
  opens a file with its type's opener, which for `N.md` is Text Editor.
  Building it found that no note had ever been written over an existing
  item on the disk: the library wrote beside and renamed over, and `kfs`
  refuses a rename onto a taken name. The Mac test's memory store
  replaced on rename, so it never showed. Items are now written in one
  request, which `diskfs` takes as one step. `testing.md` 18.1249.

### After

- **The crash log as an item** (R1-12): a program that stops writes a Bug
  through the library, with its last log lines and the facts.
- **Report… in Did Not Start**, opening a new Bug with the window's facts
  already in it.
- **Mark Up on the screenshot banner**, Mail's composer and Photo Viewer,
  on `annotate.lua`.
- **Export as Text** (decision 10), for strangers' GitHub issues.
- **A shared backlog** across machines, if per machine turns out to be in
  the way (decision 9).
