# Welcome

Kosmos introduced to the person using it: what it is, its main ideas, the
desktop, the applications and how to use them - and, after every update,
what changed. Diego, 4 December 2026: "i want to create a welcome app that
introduces the user to kosmos, its main ideas, concepts, apps and how to
use it", and "also i want this app to show update changelogs and what has
changed with each update".

It is the first application designed after the Human Interface Guidelines
were agreed (`hig.md`), so it is their first test as well. Drawn in
`docs/welcome.html`; what it stands on in `docs/welcome-architecture.png`,
from `docs/welcome-architecture.html`. **Designed for Diego to agree; not
built.**

---

## Part 1. What a person can do

1. **Read about Kosmos in five pages**, chosen in the sidebar:
   - **Welcome**: what Kosmos is, in a few lines, and the three things to
     try first (the Kosmos menu, Super for the launcher pad, Tracker).
   - **The desktop**: the Deskbar or the dock, the launcher pad, windows
     and their header, ⋮, notifications, the looks - each a short card with
     its key.
   - **Applications**: every application the menu has, by its section, with
     its icon and one line on what it is for. A press opens it.
   - **How Kosmos works**: the ideas, in plain words - one machine of small
     programs that ask each other, a window drawn by its application,
     nothing reachable that was not handed over, `/Kosmos` and `/Home`.
     Each card ends with a link to its page in the book.
   - **What's new**: what changed in each version, newest first.
2. **See what's new after an update.** The first time the desktop opens
   after Kosmos was updated, Welcome opens on What's new, at the versions
   since the one this person last saw.
3. **Meet it once.** The first time the desktop opens on a new `/Home`,
   after the first password, Welcome opens on its Welcome page.
4. **Choose whether it opens by itself**: Show at Startup, in ⋮ and in
   Preferences' Startup page, the same setting in both.
5. **Go further**: the book, from Help in the foot and from each card;
   Shortcuts from the foot; an application from its row.
6. **Use it from the keyboard**: the arrows choose a page in the sidebar,
   Tab goes into the page, Return opens a row's application or link.

What it does not do: it is no tutorial with steps to follow (the IDE has
one for programming, Cafesa3D one for 3D), and it explains no single
application's controls; those have their own Help.

---

## Part 2. The architecture

### 2.1 Its shape

A **browser window** (`hig.md` 2.1): a sidebar of the five pages with its
own head saying "Welcome", and the page on the right. The header's subject
is the page's name; its tools are none, and ⋮ is last. The foot has Help at
its left, which opens the book, and Shortcuts at its right.

⋮ holds, in groups (`hig.md` 4.2):

- **Go**: the five pages, the one shown ticked, with Ctrl 1 to Ctrl 5.
- **Welcome**: Show at Startup, ticked when it does; Open the Book.
- Shortcuts at the foot.

### 2.2 Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The window, the sidebar, cards of rows, the header, ⋮, the foot | the UI kit (`ui.lua`): `ui.sidebar`, `ui.header`, `ui.dots`, `ui.shortcuts_foot`, cards (`hig.md` 7) | no |
| A page's words: headings, paragraphs, a card per idea, links | **the pages, as text files** in `/Kosmos/Documentation/welcome/`, drawn by the kit's paragraph view, `ui.text`, which wraps on words | the files are new; the reader is not |
| The Applications page's list: each application, its section, icon and name | `deskbarmenu.lua`, which reads the launchers the menu is made of - so the page lists exactly what the menu has | no |
| An application's one line | its launcher's header: a new `-- kosmos: about` line beside `name` and `icon`, carried by `binfs` into the launcher as `name` is | one header line, and a field in the launcher |
| Opening an application or the book | the window manager's `launch` (`/Running/wm`), as the menu does; the book through `book.lua` | no |
| What's new: the versions and what changed in each | **a changes library**, `lib/changes.lua`, reading `/Kosmos/Documentation/changes/` | **new, and a kit from the start** |
| Which version this person last saw; Show at Startup | the settings kit (`prefs.lua`), `prefs.open("welcome")`: `seen` and `startup` | two settings |
| Opening by itself at the first desktop, and after an update | `startup.lua`, which the window manager already asks what to open when the desktop does: it opens Welcome when Welcome's `startup` is on and its `seen` is not this build's version | a rule in `startup.lua` |

### 2.3 Changes: one door, more than one user

A changelog needs words a person reads, which `git log`'s subjects are not:
"0.12.241: Maps' search in the header, and its dots" says what moved in
the code, and a person wants "Maps: search from the top of the window". So
the changes are **written by hand, as a file per minor version**, in the
tree at `user/changes/0.12.txt` and carried in the image as
`/Kosmos/Documentation/changes/0.12.txt`:

```
0.12.242
Linux: Stop, Start and Show Downloads in its menu.

0.12.241
Maps: search from the top of the window.
Maps: choose a region or the zoom from its menu.
```

A version, then a line per change a person can see, a blank line between
versions. Lines start with the application or the part of the desktop
they are about, so What's new can group them and Packages can pick out
one package's. A revision with nothing a person sees has no entry.

**Who else wants this, and why it is a kit**: Packages, to say what an
update brings before it is installed (`docs/packages.md`); About
Kosmos, to say what this version is; and a release's notes on the website,
made from the same file rather than written twice. So `lib/changes.lua` is
the one door - `changes.since(version)`, `changes.of(version)`,
`changes.about(name)` - and Welcome is its first user. Lua is right for it:
a few kilobytes of text read when a page opens, no loop over bytes and no
deadline.

**And who writes it**: whoever lands a change a person can see adds its
line in the same commit, as `testing.md` gets its section. `make bump`
puts the new version's heading at the top of the file, so an entry has a
place to go.

### 2.4 What travels where

Nothing here is a stream. The pages and the changes are files read with
`fs.read` when a page is shown; the application list is the menu's, read
once when Applications opens; a launch is one message to the window
manager. No region, no thread of its own, no server.

### 2.5 C and Lua

All Lua. It is an application, its libraries are text and tables, and the
pixel work is the kit's, already in C.

### 2.6 The busiest path

Opening Applications: about sixty launchers read and laid out as rows with
icons. The menu reads the same tree in the Deskbar today and opens without
a pause, and the icons are the kit's cache. Nothing on this path waits on a
server that could be busy: `/Kosmos` is `binfs`, in memory.

---

## Part 3. For Diego to decide

Each is asked with a recommendation. **All five taken as recommended**, 4
December 2026: the first four answered by Diego, the fifth, the pages as
files, taken with them.

1. **When it opens by itself**: at the first desktop on a new `/Home`, and
   once after every update on What's new. *Recommended: both*, with Show at
   Startup to turn it off.
2. **Where the changes' words come from**: a file per minor version,
   written by hand with each change a person can see. *Recommended*; the
   other way is to take each commit's subject, which needs no writing and
   reads as code.
3. **The pages as files** in `/Kosmos/Documentation/welcome/`, so their
   words change without touching Welcome's code. *Recommended.*
4. **An application's one line from its header** (`-- kosmos: about`),
   so a new application brings its own. *Recommended*; otherwise Welcome
   keeps a list, which goes stale.
5. **The name**: Welcome. Other names asked about: "Getting Started",
   "Tour". *Recommended: Welcome*, as the first thing it says.

### Built

- **W1, the changes library (0.12.249).** `user/lib/changes.lua`, one
  door: `all`, `of`, `since`, `about`, `newest`, `split`. The words are
  `user/changes/0.12.txt`, written back to 0.12.0 from each revision's
  commit and `testing.md` section - 150 versions with lines, the ones a
  person cannot see left out - and carried as
  `/Kosmos/Documentation/changes/` in every image. `make bump` writes the
  new version's heading at the top, and a heading left empty is the next
  bump's to replace. `tools/test_changes.lua`, in the host suite, holds the
  library and the tree's files.
- **W2, the window (0.12.249).** `user/bin/apps/welcome.lua`, as the
  mockup draws it: the sidebar with its head, the header with the page's
  name and the version, the page's lead and cards of rows with icons, and
  a foot with Help and Shortcuts. Welcome, The desktop and How Kosmos
  works are files in `user/welcome/`, carried as
  `/Kosmos/Documentation/welcome/`, a line each - `lead`, `group`, `row
  icon | title | words | right`, the right `key`, `open` or `book`.
  Applications reads the Kosmos menu's own launchers and lays them in two
  columns. What's new lists every version, a dot beside each one after the
  last seen and none on a first look; opening it counts them seen. ⋮ has
  Go (Ctrl 1 to Ctrl 5), Show at Startup and Open the Book.
  - Different from the page: no date beside a version, since the changes
    files carry none.
- **W3, each application's line (0.12.250).** `-- kosmos: about` in the
  header of every application the Kosmos menu lists, and in each page
  launcher's file (`user/pages`), since a page's program is JetSki and
  JetSki's line is about JetSki. `binfs` carries it in `bin_reply`'s new
  `about`, eighty bytes taken from the chunk; the namespace hands it on as
  `attrs.about`. `tools/check_needs.py` refuses a menu application or page
  without one, and a line longer than /bin holds.
- **W4, by itself (0.12.250).** `startup.lua`'s `welcome()` chooses: the
  Welcome page on a /Home that has never seen it, What's new when the
  changes files have lines since the version last seen, nothing when Show
  at Startup is off. The window manager opens it after the Startup items;
  opened by itself on its first page it counts the newest version seen,
  so it comes back only after an update. Preferences' Startup page has the
  same switch, *Show Welcome at startup*, kept in Welcome's own settings.
  The display harness's suites boot with `opt/kosmos/welcome=off`, so
  their desktops open what they were written against.
- **W5 (0.12.250).** `x86-welcome` holds W1 to W4 in 11 checks over four
  boots, and Welcome is in `make shot`'s gallery.

### What building it would take

W1 the changes library and the first file, filled back to 0.12.0 from the
`testing.md` sections; W2 the window, its sidebar and the pages as files;
W3 Applications from the menu, with `-- kosmos: about` in every
application's header; W4 opening by itself, in `startup.lua` and
Preferences; W5 a suite, `x86-welcome`, and Welcome in `make shot`'s
gallery.
