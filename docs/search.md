# Search on one door

*Daily driver 4 (`roadmap.md`, *A daily driver*, and the order of 18
November 2026: "(4) search on one door"). Designed on 29 November 2026;
agreed 30 November 2026, every decision as recommended; not built. The windows are
`search.html`; the diagram is `search-architecture.png`, from
`search-architecture.html`.*

The roadmap's line: "Search: the indexer and a search window over names
and contents, on kfs's attributes and live queries - BeOS had it first".
Diego asked for the first half of it on 8 October, at the launcher: "could
we do the search bar a global search like spotlight in mac that not only
searches apps but searches files?" (`roadmap.md`, the launcher's *WANTED
next*), and that entry already said what it would need: "an index kept by a
server as files change ... asked through one door any program can use".

**One door** means one server and one kit that every search box asks, and
one rule for what matches. Today there are eleven search boxes with seven
rules between them, and nothing that can find a file by what it says.

## What a person can do

1. **Type a few letters and find anything in `/Home`**, from the launcher
   pad (Super+Space), from the Search window (Super+F), and from Tracker's
   search box. Results come as the letters are typed, grouped:
   Applications, Folders, Files, Documents (found by their words), Mail.
2. **Find a file by its name**, any part of it, in any folder: `harb`
   finds `Harbour at dusk.jpg` three folders down.
3. **Find a document by what it says**: a word inside a Write document, a
   PDF, a mail message, a plain text, Markdown or source file. The row
   shows the line it was found in, the word marked.
4. **Find by what a file is and when**: `kind:pdf`, `kind:picture`,
   `kind:folder`, `modified:today` (or `week`, `month`, `year`),
   `in:/Home/Work` - written in the field or chosen from the chips under
   it.
5. **Find by an attribute**, as BeOS did: `from:Ana` in mail, `type:` on a
   launcher, any attribute `attr` set - exact values, as `find` matches
   today.
6. **Live results**: a search left open in Tracker or the Search window
   changes as files are made, renamed, written or removed, by any program,
   with nothing asked on a clock.
7. **Accents and case do not matter**: `cancion` finds `Canción.write`,
   `MUNCHEN` finds `München`.
8. **Open what was found** with Return or a double click, the way Tracker
   would; **show it in its folder** with Super+Return; drag a row anywhere
   a file can be dropped.
9. **Search inside one folder and below it**, from Tracker ("This folder"
   or "Home", beside the field).
10. **Keep a search**: Save in the Search window writes a file that opens
    as a live folder in Tracker - BeOS's saved query.
11. **Say what is left out**: Preferences' Search page lists folders not
    searched and the kinds of file whose words are read, shows how far the
    reading has got ("Reading documents: 3,214 of 10,021"), and rebuilds.
12. **The same matching everywhere**: the launcher's applications,
    Shortcuts, Passwords, Preferences' File types, Mail's box, the IDE's
    Find a file and JetSki's suggestions all match the way the Search
    window does, accents and all.
13. **Go straight to a place inside an application** (Diego, 16 December
    2026): `wallpaper` or `screen` lists Preferences' Wallpaper page,
    `ethernet` Network's Ethernet page, and an application's menu commands
    by their names, under Settings and Commands in the launcher pad; Return
    opens the application at that page or runs that command.

## What exists, read from the code

**The filesystem answers a query by scanning.** `diskfs.c`'s `op_query`
walks the folder asked about and everything under it (`scan`), testing each
node against the terms in `matches`: equality only, compared as Lua's
`tostring` writes each value. The node's facts - `name`, `size`, `mtime`,
`modified`, `created`, `extents`, `kind` - are tested without reading
anything, and an attribute block is read only when a term asks for a stored
attribute. The whole answer is kept for its next pages while `generation`
has not moved. Diego chose the scan on 29 September over an index, on
step 3b's numbers: 2,000 files by name in 6 ms under QEMU, 200 answers in
12 to 15 ms (`diskfs.md`, `design.md` 8, `testing.md` 18.283). `design.md`
wrote it down as a judgement of scale that "stops holding at a file count
this system is nowhere near".

What the scan cannot do, from the same code:

- **No substring, prefix or word.** `name=report.pdf` finds that name
  exactly; `report` finds nothing. Nothing reads a file's contents.
- **An answer is at most 256 KB of paths** (`FOUND_BYTES`), about 4,000
  paths of 60 bytes, and a walk holds at most 64 KB of folders still to
  visit (`PENDING_BYTES`). Past either the query fails with
  `DISK_ERR_ANSWERS` or `DISK_ERR_SEARCH`. `find kind=file` on a full
  `/Home` would fail, since a node with no `kind` attribute answers `file`.
- **Each stored-attribute term reads a block per file.** On a disk of
  100,000 files that is up to 100,000 reads: at the 3,824 random reads a
  second measured in 3b, about 26 seconds.

**`/Temporary` keeps an index and live queries.** `ramstore.c` answers
`RAM_OP_QUERY` from its tables and parks a `watch` until a query's answer
changes; `watch kind=note` at the prompt is that. Nothing on `/Home` has it.

**Folders tell, one at a time.** `folderwatch.c` (`pulses.md` P4) pulses
whoever watches a folder when a name *directly in it* changes: the parent
of the changed path is compared with each watch, exactly. Tracker uses it
(`window:watch_folder`), and `window:watch_code` gives any window a code
and a door to the window manager for anything else that pulses. Nothing
watches a subtree, and nothing gets told about every change on the volume.

**The search boxes, and what each one does**:

| Where | What it searches | How |
|---|---|---|
| Tracker's box, a plain word | the folder shown | `e.name:lower():find(want)` over the rows in hand |
| Tracker's box, `name:value` | the volume under the folder | `fs.query`, exact; asked again twice a second while shown (`QUERY_WAIT`) |
| launcher pad (`launchgrid.filter`) | applications | lowercase prefix first, then contains |
| `find` | every mount | `fs.query` per mount, exact attributes |
| Mail | one box, or every box with All | contains, over `from`, `subject`, `preview` and `words` - the first 900 bytes of text `maild` keeps on each `.eml` as an attribute |
| Shortcuts | the system's keys | every word, in what a row does or in its keys |
| Passwords | kept entries | contains |
| Preferences, File types | the types | its own filter (`filetypes.page`) |
| IDE, Find a file | the project, `/Kosmos/Apps`, `/Kosmos/Programs`, `/Kosmos/Libraries` | a walk at the first letter, 6 deep and 3,000 files at most, prefix first then shorter |
| IDE, Search | the project's lines | its own |
| JetSki's suggestions | History and Favorites | read once a typing, filtered in memory |

Find *inside* a document is already one door - `findbar.lua`, for Write,
the Text Editor, the PDF Viewer and JetSki - and is not part of this.

**Every one of the in-memory rules folds case with Lua's `string.lower`**,
which knows ASCII and nothing else (`text.lua` says so of `upper`): `ó`
and `Ó` are different letters to all of them, and `cancion` never finds
`Canción`.

**What can already read the text of a file**, each written for its own
application: `docfile.lua` and `richtext.plain` a Write document; `pdf.text`
a PDF's page (`pdfpage.lua`, on the C scanner); the Mail Kit's `mime.c` a
message; `tags.lua` a song's title and artist; `text.lua` lines. Nothing
puts them behind one call.

**Comments that say something that is no longer true** - to be corrected in
Q1, since each is read as a fact:

- `find.lua`: "The filesystem answers out of an index, so this costs the
  size of the answer and not the size of the filesystem." On `/Home` it has
  been a scan since 29 September.
- `tracker.lua`, the search box: "it is what M7's index was built for";
  "A query over names is not available ... a file's name is not one of
  them" (`name` is a fact `matches` tests); and that a live query needs "a
  select - or a second thread - and neither exists yet". Threads exist,
  and the window manager delivers pulses as events since P4.
- `qbench.lua`: "whether a query uses the index". On `/Home` there is none.

**A disk of 100,000 files is a disk of at least 6.25 GB.** `kfs_format`
makes `blocks / 16` inodes: a 2 GB stick's `/Home` holds 32,768 files at
most. The M700's SATA `/Home` is the machine where 100,000 is real.

## Architecture

```
 launcher pad   Search window   Tracker   find   Mail   Shortcuts, Passwords, ...
      \______________|____________|_______|______|________/
                            |
            index.lua - the Index Kit, one door (Lua)
            ask, hold, drop, match; the query read into a declared shape
                            |                       \
     searchproto.h: a call, the answer in           fold.c - case and accents,
     the caller's region; a pulse when a            the one rule (C, a kit,
     held answer changes                            linked by indexd too)
                            |
            indexd - the index (C server)  <-- text in a region --  indexer (Lua, IDLE)
            names, facts, attributes, words                          textof.lua: Write, PDF,
            in memory; the words saved in                            Mail, text, Markdown,
            /Home/System/Index                                       source - on the kits
                            ^
              the change feed: a ring in a region, a pulse when it fills
              the volume's nodes: a walk into a region, once a boot
                            |
            diskfs (C) - /Home on kfs        (fs.query keeps its scan, unchanged)
```

### Who keeps the index: a server of its own

**`indexd`, a C server**, holds the index in memory and answers every
search. It is a server because it is someone you ask; it is C because what
it does is loops over bytes - folding names, scanning them, merging
posting lists - and because a search box asks it as a person types, where a
collector's pause would be felt (*Language split*).

**`diskfs` gains two operations and changes nothing else.** The scan stays
the answer to `fs.query`, so the decision of 29 September holds for the
filesystem itself: no request is put in the disk's spelling for an index,
and no lookup is added to the path of a read. What `diskfs` supplies is
what only it knows:

- **The volume's nodes, once**: `DISK_OP_NODES` walks the volume into a
  region the caller hands, a megabyte a page - each node's inode number,
  its parent's, its name, its facts and its packed attributes. It is the
  scan's walk with a different output.
- **Every change after that**: a ring of changes in a region shared with
  `indexd` - made, written, removed, renamed, attributes set - each with a
  sequence number, the inode, its parent and the name. `diskfs` only
  writes it and `indexd` only reads it, and the two indices are the only
  thing both touch (*Control by message, data by shared memory*: a copy of
  ten thousand files is a stream of changes). `diskfs` pulses `indexd` when
  it writes into an empty ring; the kernel coalesces the rest. A ring that
  fills before `indexd` reads it is marked lost, and `indexd` walks again.

**The feed is a door of its own, made by init** - the keyring's shape
(`diskfs.c`, *Two doors*): init makes it, hands it to `diskfs` and to
`indexd`, and to nothing else. A program holding `/Home` can list `/Home`,
so the feed tells it nothing new; it is one door so that there is exactly
one subscriber and the ring has one reader.

**The index is keyed by inode, never by path.** A node is its inode number,
its parent's, and its name in an arena; a path is built only for an answer,
by walking parents. A rename is then one record changed, and a folder of a
thousand files moved is one change.

### What it holds, and what it costs on 100,000 files

These are estimates to be measured in Q3, on the M700 and under QEMU.

| Part | Size for 100,000 files | Built from |
|---|---|---|
| Nodes: inode, parent, kind, size, modified, created, the type | about 4 MB | `DISK_OP_NODES` at boot, then the feed |
| Names, folded and as written | about 2.5 MB (25 bytes a name) | the same |
| Attributes, short values, for exact terms | a few MB, mostly mail | the same |
| Words: a dictionary and posting lists | 5 to 10 MB for 10,000 documents | the indexer |

**At boot**: the walk is the scan's, about 3 us a file under QEMU, so 0.3
s for the nodes plus a block read for each file that has attributes - a
second or two with a few thousand messages. It runs on `indexd`'s second
thread, in the LOW band; until it is done the Search window says "Indexing
names", and the launcher pad shows applications.

**The busiest path is a letter typed.** The field paints the letter at
once (*Instant feedback*), and the kit asks:

1. `index.ask` packs the query - the words folded, the chips, the folder,
   how many rows - into `searchproto.h`'s 256-byte request. One call.
2. `indexd` scans the folded names arena for every word (a vector compare
   of the word's first bytes across 2.5 MB, then a check), looks the last
   word up as a prefix in the sorted dictionary and the others whole,
   intersects their posting lists, filters by the chips and the folder,
   ranks (a name that starts with the word, then a name containing it, then
   words inside; newer before older), and builds the paths of the first 40.
3. The rows - path, kind, size, date, and a line of text with the word's
   place in it for a document - are written into a region the kit handed
   once when the window opened; the reply says how many.

Target: **under 2 ms on the M700 and under a frame under QEMU** for the
whole of it. Names are what most of it is: 2.5 MB scanned at memory speed
is a fraction of a millisecond on real cores. A one-letter word searches
names only; words inside documents start at three letters, since `a`
matches half a dictionary. Letters typed while a call is out are kept and
sent as one when it returns, so a fast typist costs one call in flight.

`indexd`'s answering thread never calls `diskfs`: the walk, the feed and
saving the words are its second thread's. So an answer waits on memory
only (*Nothing waits on hardware*).

### How the words are read: the indexer and `textof`

**Reading a document is not done by `indexd`.** It is done by **`indexer`,
a Lua program in the IDLE band**, started by init beside `indexd`. It asks
`indexd` for the next file to read, reads its text through one library,
and hands the text back in a region; `indexd` splits it into words, folds
them and adds them, in C.

Two reasons for the split. A PDF or a mail message comes from anywhere, and
the code that parses it is the code a bad file can stop: in `indexer`, a
crash costs that file, which `indexd` marks unreadable, and the next start
(init restarts it, `restart.md`) goes on. And the parsing already exists in
Lua over the kits, so nothing is written twice: Lua orchestrates, the kits'
C does the bytes, and the text crosses into `indexd` once, in a region.

**`textof.lua`, the text of a file, one door** - a new library, because
other applications want it: Xavier answering about a document, Quick Look's
preview of text, Mail's own `words`. `textof.read(path, emit)` calls
`emit(chunk)` with the file's text a piece at a time, so a 600-page book
never sits in a 2 MB heap:

| Kind | Read by |
|---|---|
| Write (`.write`) | `docfile.lua`, then `richtext.plain` per paragraph |
| PDF | `pdf.file` and `pdf.text` per page (the C scanner) |
| Mail (`.eml`) | the Mail Kit's MIME: the text part, or the HTML part with its tags taken out |
| Plain text, Markdown, Lua, C, source | read as it is |

At most the first megabyte of text of a file is read (*Decisions*, D3).
Which kind a file is comes from `filetypes.kind_of`, the one door the File
types page already uses. A file is read again when its inode's modified
stamp or size changes.

**The first reading is long and nobody waits for it.** At the C scanner's
4.7 ms a PDF page, a 300-page book is about 1.5 seconds; ten thousand
documents is minutes to an hour on the M700. It runs in the IDLE band, so it
takes only what nothing else wants, and Preferences says how far it got.

### Saved, and checked

`design.md` 8 says the index is not stored: "derivable state that is also
stored is state that can disagree with itself - which on a filesystem means
a query returning a file that is not there". **Names and attributes follow
it**: rebuilt from the walk at every boot, in a second or two. **The words
depart from it, deliberately** (D2): rebuilding them means reading every
document again, which is the hour above at every boot.

What the principle protects is kept another way. The words are saved as
one file, `/Home/System/Index/words`, written whole by the second thread a
minute after the last change and at shutdown, each document's postings
under its inode, created stamp, modified stamp and size. At boot each
document's four are checked against the walk: one that differs is read
again, one whose inode is gone is dropped. And **every answer is checked
against the names**, which are always fresh: a word that points at a
removed file finds no node and is never shown. A stale words file can cost
a miss for a moment; it cannot show a file that is not there.

### Live queries, on pulses

A window keeps a search open with `index.hold`: the kit asks the window
manager for a code and a door (`window:watch_code`, as JetSki and the audio
list do) and hands both to `indexd` with the query. When the feed brings a
change, `indexd` tests the changed node against each held query - a
handful, so microseconds - and pulses the code of each whose answer
changed. The window manager turns the pulse into an event in that window's
poll; the window asks for the answer again. **A pulse says that, a call
says what** (`pulses.md`), and nobody waits.

That replaces Tracker's twice-a-second `fs.query` while a query shows
(`QUERY_WAIT`), and gives `watch` at the prompt `/Home` as well as
`/Temporary`. Closing the window drops its codes, and `indexd` lets the
held query go at the next pulse refused, as `folderwatch.c` does.

### Who may search what

- **`indexd` reaches `/Home` by the ordinary door and nothing else.** It is
  never handed the keyring's door, so `/Keyring` is outside it by
  construction - it cannot read what it is meant never to index.
- **The search door is handed with `/Home`, and never without it.** The
  namespace's `/Home` mount carries two capabilities, the disk and its
  index, and `index.lua` finds the second through the first. A process not
  given `/Home` - JetSki's network process in a private window
  (`private.md`) - is not given search. Holding the search door therefore tells a program nothing
  it could not read, which is the whole argument for its being safe.
- **A search door has a root**, as `diskfs`'s doors do, stamped by init:
  an answer outside it is never written. Today every door is `/Home`. When
  per-launcher permissions hand an application only its own folder, that
  application's search door is minted at that folder, and search narrows
  with reading.
- **A Deskbar replicant** is narrowed by `ui.restricted` in its own
  process; `index.lua` under it answers only paths it permits, the same
  strength as its `fs` today.
- **The other mounts answer for themselves**, as now: `/Temporary` from
  `ramfs`'s own index and `watch`, `/Drives` and `/Network` not at all
  (`smbfs.c`: "a share has no attributes to search by"). `index.ask` with
  no folder asks `indexd` for `/Home` and `fs.query` for `/Temporary`, the
  way `find` loops the mounts now.
- **The words of every document are in one file**, readable by whatever
  can read `/Home` - which can read the documents. Folders left out in
  Preferences are neither walked for words nor answered.

### The matching rule, one copy

`fold.c` folds a word for comparison: case, and accents for the Latin,
Greek and Cyrillic letters (`ñ` to `n` with D4's A), written once. It is a
kit, `/Kosmos/Kits/index`, so Lua reaches it as `index.fold` and
`index.match(text, query)` - true, a score, and the ranges matched, for the
highlight - and `indexd` links the same file. Every in-memory filter in the
table above moves onto `index.match`, and the seven rules become one.

### C and Lua, region and message

| Piece | Language | Why |
|---|---|---|
| `indexd` | C | scans, folds and merges bytes, on a person's typing |
| `fold.c` | C | a loop over bytes; one source for the server and the kit |
| `diskfs`'s two operations | C | it is the filesystem |
| `index.lua` | Lua | packs a query and hands rows to a window |
| `indexer`, `textof.lua` | Lua | orchestrates kits; IDLE, no deadline |
| Search window | Lua | an application |

| Travels | How |
|---|---|
| a query | a call, `searchproto.h`, 256 bytes |
| its rows | the caller's region, handed once |
| a held query changed | a pulse |
| a document's text | a region, from `indexer` to `indexd` |
| the volume's nodes | a region, a megabyte a page |
| every change | a ring in a region, `diskfs` to `indexd` |

## Steps

Each ends with a permanent test, and each suite names its subjects in
`tools/suite_subjects.py`.

- **Q1 - One rule.** `fold.c` and the Index Kit's `fold` and `match`; the
  launcher pad, Tracker's filter, Shortcuts, Passwords, File types, Mail's
  box, the IDE's Find a file and JetSki's suggestions on it. The three
  stale comments corrected. *Test*: `tools/test_fold.c` on the host -
  Spanish, Portuguese, German, French, Greek and Cyrillic pairs, and a
  string of every UTF-8 length - and `test_launchgrid.lua` finding
  `Canción` by `cancion`.
- **Q2 - What `diskfs` supplies.** `DISK_OP_NODES` into a region; the
  change feed's ring, its door from init, its pulse and its lost mark.
  *Test*: `tools/test_changefeed.c` on the host, the ring at its edges and
  full, as `test_folderwatch.c` holds folderwatch; and `x86-disk` checking
  that every kind of change appears in the ring once and in order, and
  that a request of each new shape from a hostile caller is refused with
  the server's state unchanged.
- **Q3 - `indexd`, names and attributes.** The server, `searchproto.h`,
  `index.ask` with words, `kind:`, `in:`, `modified:` and exact
  attributes; `find` on it. *Test*: `x86-search`, on a disk of 100,000
  files built on the host by `kfs.lua`: an answer as letters are typed,
  the same paths as `fs.query`'s scan for every exact term, a rename, a
  folder moved and a removal seen; the times of a letter and of the walk
  printed, and measured on the M700.
- **Q4 - Live.** `index.hold`, the pulse, and Tracker's query clock gone;
  `watch` on `/Home`. *Test*: in `x86-search`, a file written by another
  process enters a held answer, its window told once; a closed window's
  query let go.
- **Q5 - The windows.** The Search window (Super+F); the launcher pad's
  Files, Documents and Mail under its applications; Tracker's box on the
  index, This folder and Home; Save as a live folder. *Test*: the display
  harness types in each, sees the rows, opens one with Return; and the
  Search window joins `make shot`'s picture.
- **Q6 - Words.** `textof.lua`, `indexer`, words in `indexd`, the saved
  file and its check at boot; the Documents rows with their line.
  *Test*: `tools/test_textof.lua` on the host over a Write document, a PDF
  and an `.eml` from the tree's fixtures; in `x86-search`, a word written
  into a document found, edited out and gone, and after a reboot found
  with no document read again.
- **Q7 - Preferences and Mail.** The Search page - folders left out,
  kinds read, progress, Rebuild; Mail's All on the index. *Test*: a folder
  left out leaves the answers in `x86-search`; Mail's suite finds a
  message in another mailbox by a word in its text.

- **Q8 - Places inside applications** - **built in 0.12.393** (`testing.md`
  18.1291) (wanted 16 December 2026, after the
  Surface Go). An application declares its pages and commands with the
  words that find them - Preferences' Wallpaper page with `wallpaper`,
  `background`, `screen`, `desktop` - read by the launcher pad as it reads
  icons and categories; choosing one starts the application, or tells the
  one running, to open that place. Its door is to be decided with the
  design: a word on the command line, as `open` passes a file, or a
  message to `/Running`. *Test*: `test_launchgrid.lua` finding the
  Wallpaper page by `wallpap` and by `screen`, and the display harness
  opening Preferences on that page from the pad. Drawn and decided on 24
  December 2026 (P1 to P4, below); it does not wait for Q1 to Q7.

## Decided (30 November 2026)

Diego, 30 November 2026: "Go ahead with your recommendations". Every
question below was decided as recommended.

**D1. The index lives in a server of its own, `indexd`, fed by `diskfs`.**
The filesystem keeps its scan and its request path as they are, and the
index - which reads documents and grows with what a person keeps - is a
process that can be restarted without unmounting anything.

**D2. Names and attributes are rebuilt at every boot; the words are saved,
each document checked by inode, created, modified and size, and every
answer checked against the names.** A stale file can miss a word for a
moment and never shows a file that is gone. This departs from `design.md`
8, and the departure is to be written there.

**D3. The words are read from Write, PDF, Mail, plain text, Markdown and
source files, the first megabyte of text of each.** These are the kinds a
person writes and keeps, and all have readers in the tree.

**D4. Accents are folded: `cancion`, `Canción` and `CANCIÓN` are one
word**, for a Spanish speaker's machine first.

**D5. The field takes words, the last one as a prefix, and `kind:`, `in:`,
`modified:` and `attribute:value` exactly.** Everything in it is something
the index answers exactly - the rule Tracker's comment gives for having no
grammar.

**D6. Mail is in the search: messages under Mail in the Search window and
the launcher pad, opened in Mail.** They are files in `/Home/Mail`.

**D7. Whoever holds `/Home` may search, by a door handed with it.**
Searching tells a program nothing it could not read.

**D8. Super+Space stays the launcher pad, which finds files too; Super+F
opens the Search window.** Super+F is free.

## Decided: places inside applications (Q8, 24 December 2026)

Drawn in `search.html`, *The launcher pad, finding places inside
applications*, which answers as it is typed into. Diego, 24 December 2026:
"go with your recommendations for the launcher search".

- **P1. A row is a page, a single setting or a command.** Preferences'
  Wallpaper is a page; Scale is a setting, and opens Displays with that row
  lit for a moment. The settings' names come from `settings.lua`.
- **P2. Only commands that make sense with nothing open**, each application
  naming its own. Photo Viewer's Set as Wallpaper needs a picture, so it is
  not listed.
- **P3. The door is the one each application has.** A page is a word on the
  command line (`wm preferences:wallpaper`), which Preferences, Network,
  Servers, System Monitor and Mail Settings already take; a command is the
  menu item pressed by its name, as Automations does it. A window already
  open is raised and turned to the page: `launch` with `show = true` sends
  it an `open` event with the same words, and the kit answers it for every
  application with a sidebar.
- **P4. Return takes the best match in any group**, so `lock` opens the
  Lock page. An application wins a tie.

## Not here

- **Searching other mounts' contents**: `/Drives`, `/Network` and SMB
  shares are not indexed. A stick is someone else's disk and comes and
  goes.
- **Searching inside a document while it is open**: `findbar.lua`, done.
- **Searching the web from the field**: JetSki's address field does it.
- **Pictures by what is in them**, and sound by what is said: Xavier's
  ground, later, on the same door.
- **Preferences' pages and Shortcuts' rows as results** in the Search
  window: cheap once Q5 is there, and wanted after it.
- **A query grammar of comparisons** (`size > 10 MB`): when D5 is
  revisited.
- **Ranking by what a person opens most**: `recentdocs.lua` could feed it,
  later.
