# The Open and Save panel

Every application opens and saves through one panel, and it is the one
place a person meets the filesystem without Tracker. Diego, 6 December
2026: "the open file panel is really basic in kosmos. we need to rework it
and make it much more powerful".

Drawn in `docs/openpanel.html`; what it stands on in
`docs/openpanel-architecture.png`, from `docs/openpanel-architecture.html`.
**Designed on 6 December 2026, the mockup agreed the same day; O1 and O2 built on 7
December 2026** (Diego: "Continúe with open save 01", "go ahead with O2").

---

## What exists, read from the code

**`user/lib/panel.lua`, 370 lines**, written for USB step 6d in September
from `drives.html` (`roadmap.md` 6d). It is a library run in the
application's own process, after BeOS's `BFilePanel`, and seventeen files
use it: the Text Editor, Write, the IDE, Photo, the PDF Viewer, Reader,
Preferences, Servers, Network, Sandboxes, Cafesa3D, JetSki, Video, the
Super Nintendo, Mail's compose and reading panes, and the tutorial's Notes.

What it does today:

- **A window of its own**, 640 by 420 at 200,120, titled Open, Save or
  Choose a folder. It is no sheet: it can sit away from the window it
  belongs to, and nothing dims that window while it is up.
- **The sidebar** is `sidebar.lua`'s tree - the roots of the namespace,
  Places and Drives - inside a well, the way Tracker drew it before
  `tracker2.html`. Tracker stopped using that tree and lists its own rows
  (`tracker.lua` around line 953, "Tracker lists them itself because its
  sidebar is the drawing's list and not a tree"), so the panel and Tracker
  already show two different sidebars.
- **One list**: Name, Size and Kind in columns at fixed places. No icons,
  no dates, no sorting by a column, no other view.
- **A filter function** the application writes (`filter = function(name)
  ...`), so every application writes its own extension test, and Photo,
  Video and the Super Nintendo each have one.
- **Save** has a name field, the `as` row that changes the name's
  extension with the format (JetSki's Save Page As), and the Replace sheet
  before writing over a file (`texteditor-review.md` b3).
- **Choose a folder** lists only folders (`sharing.md` N12c-2).
- The keyboard starts on the list when opening and on the name when
  saving; the arrows and Return work.

What it does not have: a preview, a new folder, rename or delete, search,
typing a path, recent places, one file chosen out of several or several at
once, dropping a file in, a remembered size or folder, or a word for a
drive it cannot write to. `drives.html` listed most of these in September
as what the panel should grow into, and "Remembers the last folder each app
used" and "Read-only drives shown as read-only" are still open there.

**How it lists a folder is the expensive part.** It calls `files.entries`,
which is one `fs.list` and then one `fs.getattr` for every name
(`files.lua` line 292). A folder of 10,000 files is 10,001 calls. Mail
measured the same shape on 6 December - a getattr per message, 4.7 s at
10,000 messages (`roadmap.md`, *Mail's `maild` at 10,000 messages*) - and
`testing.md` 18.849 found `ls` taking 26 s over WebKit's folder of 3,606
records. And the panel does it in the window's own loop, so the window
stops for as long as it takes. Tracker moved its listing to the window's
worker (`win:ask`, `nowait.md` N3) and the panel never did.

**Tracker's file pane is Tracker's own.** The rows, the icons view, the
kit's columns, the rubber band, choosing many, dragging out and in, sorting
by a heading: all of it is in `tracker.lua`, 4,821 lines, and none of it
can be used by anything else. That is why the panel is "really basic": the
good file view in Kosmos exists, and it is locked inside one application.

---

## What the best panels do, and what Kosmos takes

- **macOS** (`NSOpenPanel`, the Save sheet): a sheet on the window, a
  compact Save that expands into the full browser, the same sidebar as the
  Finder, Recents, a column view, Quick Look, Go to Folder by typing `/` or
  `~`, Tags in Save, dimmed files that cannot be opened. *Taken*: the
  sheet, compact and expanded Save, the sidebar shared with the file
  manager, typing a path, tags.
- **GNOME** (GtkFileChooser): type anywhere to start a path or a search,
  Recent as a place, search in the current folder or everywhere, the
  filter in a dropdown at the bottom. *Taken*: typing starts something,
  search scoped to this folder or Home, the filter at the foot.
- **BeOS** (`BFilePanel`): the panel *is* Tracker, served by Tracker, with
  attributes shown and every Tracker trick working inside it; one panel can
  stay open for several saves. *Taken*: the file view is Tracker's own code
  and the attributes show.
- **Windows** (`IFileDialog`): a preview pane, recent folders per
  application kept by the system, file types an application declares as
  pairs of a name and patterns, the extension added for the type chosen.
  *Taken*: the preview pane, recent folders per application, types
  declared once, the extension followed.

What none of them is taken for: a panel that asks the person to approve
a file the application could already read. That belongs with the powerbox
question, below.

---

## Part 1. What a person can do

1. **Open a file from any application in a sheet over its window**: the
   window dims, the sheet drops from under the header, and Escape or
   Cancel puts the window back as it was.
2. **Get around the way Tracker does**: the same sidebar - Recents,
   Places (Home, Desktop, Documents, Downloads, Photos, Music, Movies and
   the rest), pinned folders and places on drives, Drives, Network - and
   the same trail of where you are, back and forward, and the parent with
   Alt-Up.
3. **See the folder three ways**: **List**, with Name, Size, Kind and
   Modified, sorted by any heading and with Tracker's column widths;
   **Icons**, with pictures as thumbnails; and **Columns**, a column per
   folder down the path, as the Finder's column view. The panel remembers
   which one each application used last.
4. **Preview what is selected**, beside the list: a picture, a PDF's first
   page, a Write document's first page, the first lines of a text or
   source file, a song's cover with its title and a play button, a film's
   first frame; and under it the facts - kind, size, pages or length,
   dimensions, modified - and the file's attributes and tags. Space shows
   the preview large, as Tracker's Quick Look does.
5. **Search** from the field in the sheet's header: in this folder and
   below it or in all of Home, on the index `search.md` agreed, names and
   words inside documents, `kind:` and `modified:` as everywhere else.
   Results are a list with a Where column, and the preview follows them.
6. **Type a path**: `/` or `~` anywhere in the sheet opens a line over the
   trail, `~` meaning `/Home`, and a place's name ("Photos/2024") taking
   you there; Tab completes the name, and a wrong one says which part does
   not exist.
7. **See only what the application opens**: the types it declares, from
   its own `kosmos: opens` line unless it says more, chosen in a Show menu
   at the foot ("Pictures", "PDF", ...) with **All files** last. The foot
   says how many files the choice leaves out. Saving, other kinds are
   listed dim, so the folder's contents show and a press cannot take their
   names.
8. **Make a folder** with New Folder (Ctrl-Shift-N), named in place;
   **rename** a file or folder in place (F2); **move one to the Trash**
   (Delete), from which Tracker's Put Back brings it back.
9. **Recent places for this application**: the folder it last opened from
   and saved to, each kept apart, and the five before them in the trail's
   menu. A new application starts in its own standard place - Photo in
   Photos, Music in Music.
10. **Recents across applications**: a row at the top of the sidebar with
    the files opened or saved through any panel, newest first, kinds
    filtered as the folder is.
11. **Choose several at once** where the application takes several (Mail's
    attachments, Music's queue): Ctrl and Shift as in Tracker, Ctrl-A, and
    the button says how many ("Attach 3").
12. **Drop a file in from Tracker** or from the desktop: a file dropped on
    the list is selected in its folder, a folder dropped there is opened,
    and a file dropped on Save's name field gives its name and folder.
13. **Save** with a name, its extension shown and kept in step with the
    format chosen, the name's stem selected so typing replaces it; the
    place chosen from a menu of recent folders and places, or from the
    whole browser when the sheet is expanded; **tags** written with the
    file; and a sheet that asks before replacing a file, or says why it
    cannot ("PHOTOS 2024 is read only").
14. **Choose a folder** for applications that want one (Servers' Share a
    Folder, Cafesa3D's render folder, the IDE's project): files shown dim
    so you can see where you are, folders chosen, New Folder there too.
15. **Work from the keyboard alone**: the list has the keys when opening
    and the name when saving, type-ahead selects a name, every command has
    a key (*The keyboard*, below).
16. **Have it the size you left it**: the sheet's size, the view, the sort,
    the preview shown or hidden, kept per application.
17. **Use it in a small window**: in a narrow window the sidebar folds into
    the place pill at the left of the sheet's header and the preview
    hides; a window too small for the sheet gets the sheet over its whole
    surface.
18. **Watch the folder change**: a file written by another program while
    the sheet is open appears in it, told by the folder watch, with the
    selection kept.

What it does not do: copy or move files between folders (that is
Tracker, and a drag from the panel to a Tracker window does it there);
show `/Kosmos` or `/Devices` as places (they are one press away through
the place pill's menu, as in Tracker); and change what opens a type
(Preferences' File types).

---

## Part 2. The architecture

### 2.1 Its shape

**A sheet** (`hig.md` 9), drawn by the kit over the application's window.
Inside it, a browser window in small (`hig.md` 2.1): the sidebar on the
left with no head of its own, the files in the middle, the preview on the
right, and a foot at the bottom.

```
 ┌ sheet ──────────────────────────────────────────────────────────────────┐
 │ ‹ ›  Home › Documents › Trips          [Search      ] [≡ ⊞ ⫴] [+folder] │  46, the header
 ├──────────┬─────────────────────────────────────────┬────────────────────┤
 │ Recents  │ Name                 Size  Kind Modified │  first page        │
 │ Home     │ ▸ Colonia                   folder  Mon  │  ┌──────┐          │
 │ Desktop  │ ▪ Trip to Colonia   48 KB  Write  10:42  │  │      │          │
 │ Documents│ ▪ Packing list       3 KB  Text   Fri    │  └──────┘          │
 │ ...      │                                         │  Write document    │
 │ Drives   │                                         │  48 KB · 6 pages   │
 │ Network  │                                         │  tags: travel      │
 ├──────────┴─────────────────────────────────────────┴────────────────────┤
 │ Show: Write documents ▾      2 other files       [Cancel]  [  Open  ]   │  56, the foot
 └─────────────────────────────────────────────────────────────────────────┘
```

The header holds what `hig.md` 3.1 puts in a header, in its order: back and
forward, the trail as the subject, search, the three views as segments, New
Folder, and no ⋮ (a sheet has its buttons at the foot). The foot holds the
Show menu and the count at its left and, at its right, Cancel and the go
button (`hig.md` 9: Return is the go button, Escape is Cancel).

**Save, compact**: a sheet 520 wide with Name, Where (a menu of recent
folders and places), As (the format) and Tags, a chevron that expands it,
Cancel and Save. **Expanded**, it is the browser above with the name and the
format in the foot. The sheet's top stays where it was and it grows
downward, as `hig.md` 9 says a sheet does.

**Sizes.** The sheet starts at 900 by 560 or the window less 40 each way,
whichever is smaller; it is never smaller than 560 by 400; a person drags
its bottom-right corner, and the size is kept per application. Under 720
wide the sidebar folds into the place pill and the preview hides; a window
smaller than 560 by 400 gets the sheet over its whole surface, with no
margin.

### 2.2 How an application asks for it

One call per job, on the window, since a sheet belongs to a window:

```lua
win:open{
  title   = "Open",                 -- the sheet's go button says the same
  types   = { { "Pictures", "png jpg jpeg gif webp heic" } },
                                    -- left out: the application's own `kosmos: opens`
  many    = false,                  -- true: several may be chosen
  start   = "/Home/Photos",         -- the first time only; then where it was last
  on_choose = function(chosen) open_picture(chosen.path) end,
  on_cancel = function() end,
}

win:save{
  name  = "Trip to Colonia",        -- the stem; the extension follows `as`
  as    = { { "write", "Write document", "write" },
            { "docx",  "Word document",  "docx"  },
            { "pdf",   "PDF",            "pdf"   } },
  tags  = true,                     -- offer Tags
  on_choose = function(chosen) save(chosen.path, chosen.as, chosen.tags) end,
}

win:choose_folder{
  title = "Share a Folder", button = "Share",
  on_choose = function(chosen) share(chosen.path) end,
}
```

**What the application is handed is a table, `chosen`**: `path`, or
`paths` when `many`; `as`; `tags`. Today it is handed a string. A table
lets a powerbox hand over something more than a path later (2.11) without
one application changing again.

**What it no longer writes**: a filter function, a start folder kept in
its own settings, its own Recent folder logic. `types` is a name and a list
of extensions, and an application that says nothing gets what its header
already says it opens (`filetypes.declared(source, "opens")`, the line the
right click's Open With reads). A Pictures filter is then written once, in
Photo's header.

The seventeen callers move in one step (O6), because there is nothing to
stay compatible with and two panels in the tree would be the second copy
the premise forbids.

### 2.3 Every piece, and what supplies it

| Piece | Supplied by | New or existing | C or Lua |
|---|---|---|---|
| The sheet: layout, modes, foot, Replace, the name and format | **`filepanel.lua`**, replacing `panel.lua` | new, from `panel.lua` | Lua |
| `win:open`, `win:save`, `win:choose_folder` | `ui.lua`, three short methods calling `filepanel.lua` | new | Lua |
| The sheet itself, dimming, Escape and Return | `ui.sheet` | existing | Lua; pixels in `gfx` |
| **The file view**: list, icons, columns, choosing many, rubber band, type-ahead, sort, rename in place, drag out and in | **`fileview.lua`**, moved out of `tracker.lua` | new, from Tracker | Lua |
| The columns' headings and widths | `ui.columns` | existing | Lua |
| **The sidebar**: Recents, Places, pinned, Drives, Network | `sidebar.lua`, given Tracker's rows (`place_items`, `network_items`) | grown | Lua |
| Places and pins | `places.lua` | existing | Lua |
| Kinds, icons, what an application opens | `filetypes.lua` | existing | Lua |
| **A folder's rows, sorted and filtered** | **the Folder Kit**, `/Kosmos/Kits/folder` | new | C |
| A folder's rows from `/Home` in one call | `diskfs`, **`DISK_OP_ROWS`** | new operation | C |
| The same from `/Temporary`, `/Drives`, `/Network` | the namespace kit's fallback, then each server's own `ROWS` | fallback new | Lua, then C |
| Case and accents in sorting and type-ahead | `fold.c`, the Index Kit's (`search.md` Q1) | agreed | C |
| Search | the Index Kit, `index.ask` and `index.hold` (`search.md` Q3, Q4) | agreed | Lua over C |
| The preview | `preview.lua`, with text added | grown | Lua over kits |
| Pictures, thumbnails | `pictures.lua` and the Picture Kit's decoders | existing | C |
| PDF pages | the PDF Kit | existing | C |
| Write's first page | Write's page kit, as Write's thumbnails draw it | existing | Lua over C |
| Songs, films | `media.lua`, `video.lua`, the Media Kit | existing | C |
| Recent folders per application | `recentdocs.lua`, in the application's settings (`prefs.lua`) | existing | Lua |
| Recents across applications | `recentdocs.lua`, in one settings file of its own | existing, new file | Lua |
| Off the window's loop | `win:ask`, and a **second worker** for previews | grown | Lua |
| The folder changing | `window:watch_folder`, folderwatch (`pulses.md` P4) | existing | C server |
| A file dragged from Tracker | the window manager's drag, `on_drop_row` | existing | Lua |
| Tags | an attribute, `tags`, on the file | new attribute | - |

Four things are new: `filepanel.lua`, `fileview.lua`, the Folder Kit and
`DISK_OP_ROWS`. Everything else is there or agreed.

### 2.4 The file view is Tracker's, with one door

**`fileview.lua` is Tracker's file pane, moved out.** Tracker's rows,
icons, rubber band, sort, drag and type-ahead go into a library, Tracker
becomes its first user and the panel its second. The question the premise
asks - does another application want this? - has two answers already:
the panel, and the Search window `search.md` Q5 draws with the same rows. So it is a library from the start, and the panel gets
everything Tracker can do because it *is* Tracker's code.

What stays in Tracker: what a file manager does with files - copy, move,
compress, extract, Info, Open With, the right click's menu, the desktop's
icons. `fileview.lua` hands the caller a press, an open, a drag and a right
click, and the caller decides, as `sidebar.lua` already does ("What a caller
does with a row ... stays the caller's").

**Columns view is new to both.** It is drawn by `fileview.lua`, so Tracker
gains it the day the panel does.

**The sidebar is one list.** Tracker's `place_items` and `network_items`
move into `sidebar.lua`, which gains Recents, and the tree `sidebar.lua`
draws today goes. The panel and Tracker then show the same rows from the
same code, as `drives.html` said in September they would ("An app's Open
and Save windows have the same sidebar as Tracker").

### 2.5 A folder's rows: the Folder Kit and `DISK_OP_ROWS`

**`DISK_OP_ROWS`** asks `diskfs` for a folder's rows into a region the
caller hands: for each entry a fixed record - inode, kind, size, modified,
created, the type the file's attributes say, read-only and pinned marks,
where its name starts - and the names after them. It is `DISK_OP_LIST`
with the facts the scan already reads (`search.md`: the node's facts are
"tested without reading anything") and one region in place of a page of
names per message. A folder too large for the region says so with
`more`, and the next call carries on.

Other servers answer `ROWS` as they are brought to it. Until they do, the
namespace kit answers it for them with `list` and `getattr` and writes the
same records into the region, so the panel never knows which server it is
reading. A share that is slow is slow on the worker, never in the window.

**The Folder Kit**, `/Kosmos/Kits/folder`, is the region read: a userdata
over it that sorts the rows by name (folded, `fold.c`), size, kind or date,
filters them by extensions and by the search words, finds a name for
type-ahead, and hands Lua the rows it asks for by number. Sorting 10,000
rows is a loop over bytes, and the lesson of 29 September holds here: C
over Lua values is slower than the interpreter, and C over a region is
where the gain is (`roadmap.md`, *C is worthless over Lua values*). So the
rows never become 10,000 Lua tables. Lua holds only the rows on screen.

Does another application want it? Tracker, for the same folder. Mail's
`sync`, whose getattr per message is the 4.7 s at 10,000. Music's library
refresh, which walks folders with `files.entries`. The IDE's Find a File.
`ls`. So it is a kit.

### 2.6 The preview, off the window's loop

**The preview is `preview.lua`**, Tracker's Quick Look, as its first lines
say it would be: "the Open window's preview and Mail's attachments want
exactly this next, so it is written once". It gains one kind, **text**: the
first 40 lines of a text, Markdown or source file, read from its first 16
KB, in the monospace face for source. Tracker's Quick Look gains it too.

Two changes in how it is held:

- **The facts are drawn at once**, from the row the Folder Kit already has
  (*Instant feedback*), and the picture, page or poster when it arrives.
- **Decoding runs on a second worker.** `win:ask` has one worker a window,
  and a second ask waits behind the first (`nowait.md`). A listing of a
  slow share would hold up every preview behind it. So a window may ask on
  a worker of its own name - `win:ask{ on = "preview", ... }` - and the
  panel uses one for listings and one for previews. The picture is decoded
  into a surface in this process's memory and lent to the painter by name
  (`ui.lend_picture`), so it crosses with no copy. An answer for a row no
  longer selected is dropped, by the sequence number Tracker's `show`
  already uses.

A song or a film does not play on its own in the panel: it shows its cover
or first frame and a play button. `preview.lua` plays at once in Quick
Look, which a person opened to look; in the panel the arrows go past
twenty files a second.

Thumbnails in Icons are the same: `thumb:WxH:` names, decoded on the
preview worker for the rows on screen and the next screen, and kept in the
process while the sheet is open.

### 2.7 Search

**The field asks the Index Kit**, `index.ask` with an `in:` of the folder
shown or of `/Home` (the two segments under the field), and holds the
answer with `index.hold` while the sheet is open, so a file written
meanwhile appears (`search.md` 4, 6, 9). The answers come into a region as
rows, and the Folder Kit reads them the same way it reads a folder - the
file view has one kind of rows to draw. A Where column appears, and the
Show menu's kinds are added to the query as `kind:` terms.

Until `search.md` Q3 is built, the field filters the folder shown, in the
Folder Kit, by the same folded match. Searching Home arrives with `indexd`,
and the panel's code for it does not change.

`/Drives` and `/Network` are not indexed (`search.md`, *Not here*): there
the field filters the folder shown, and the This Folder segment is the only
one.

### 2.8 What travels where

| What | How | Why |
|---|---|---|
| A folder's rows | `DISK_OP_ROWS` into a region the panel holds | 10,000 rows is 600 KB, against a 2 KB message |
| Search answers | the Index Kit's region (`searchproto.h`) | as `search.md` agreed |
| Pixels of a preview or a thumbnail | a surface, lent by name | pixels never in a message or a Lua table |
| The chosen file | a table to `on_choose`, in the process | the panel runs in the application's process |
| A file dragged in | the window manager's drag, a message with paths | one-shot, as today |
| A folder changing | a pulse from folderwatch | told, never asked on a clock (`hig.md` 15) |
| Recent folders, size, view, sort | the application's settings, `prefs.lua` | a file a person can read |
| Recents across applications | `/Home/Preferences/recents`, `recentdocs.lua`'s format | one list, bounded at 50 |
| A tag | an attribute set with the file's save | found by `tags:` in search |

### 2.9 C and Lua

| Part | Language | Why |
|---|---|---|
| `filepanel.lua`, `fileview.lua`, `sidebar.lua`, `preview.lua` | Lua | layout, choosing and orchestration; no loop over bytes |
| The Folder Kit | C | sorting, filtering and folding 10,000 rows is a loop over bytes |
| `DISK_OP_ROWS` | C | in `diskfs`, a server |
| `fold.c`, decoders, the PDF and Media Kits | C | existing |

### 2.10 The busiest path: a folder of 10,000 files, listed and scrolled

These are estimates, to be measured in O3 under QEMU and on the M700.

1. **The click paints first.** The row in the sidebar or the folder in the
   list lights at once, the trail changes, and the list says "Opening…" in
   its place (*Instant feedback*).
2. **One call on the worker.** The listing worker asks `diskfs` for
   `ROWS` into the panel's region: one message out, one back. `diskfs` reads
   the folder's blocks - kept by its cache whatever their size since
   18.849 - and writes 10,000 records and names. The scan's cost is about
   3 us a file under QEMU, so about 30 ms; today's 10,001 calls are seconds.
3. **Sorted in C.** The Folder Kit sorts the rows in the region by folded
   name, folders first: 10,000 rows, about 2 ms on real cores.
4. **A pulse, then a draw.** The worker's answer reaches the window's loop.
   The file view asks the kit for the 20 to 30 rows on screen, reads their
   name, size and kind into Lua strings, and draws. Target: the first
   screen under 100 ms after the click under QEMU, and under 30 on the M700.
5. **Scrolling.** The file view keeps the strings for the rows on screen
   and a screen either side, about 90 rows, and reads a new row only as it
   comes into view: a scroll of one row allocates one row's strings. No
   10,000-row table exists anywhere, so the collector has nothing large to
   walk (*when a Lua process is on a deadline, ask what it allocates*).
6. **The preview follows the selection** on its own worker (2.6), so the
   arrows held down keep moving at the list's speed; a preview arrives for
   the row the arrows stopped on.

A folder changing while shown is listed again the same way, with the
selection kept by name - one call, so a folder that changes often costs one
call per change.

### 2.11 Capabilities, and a powerbox

**The panel runs in the application's process, so it shows exactly what
that process can reach**, as `panel.lua`'s comment says. Today that is all
of `/Home` for every program: init hands `/Home` to everything it starts,
and News' lane found on 6 December that a program cannot yet be held to its
own folders (`roadmap.md`, *a program cannot be held to its own folders of
`/Home`*). So the panel cannot show anything the application could not
read by itself, and it cannot keep anything from it either.

**A powerbox** is the other shape: the application is given no `/Home`, the
panel is drawn by a process that holds it, and what crosses back is a door
to the one file the person chose. It is the capability idea carried to the
person: choosing the file *is* the grant. It is where Kosmos belongs in the
end - "what you were not handed, you cannot reach" - and it needs three
things Kosmos does not have yet:

1. A program started without `/Home`, or with a part of it (the init
   change News is waiting for, `multiuser.md`, per-launcher permissions).
2. `diskfs` minting a door at run time with a root of one file or folder.
   Its doors today are fixed when it is compiled (`multiuser.md`, *The disk
   server's main door*).
3. A sheet drawn by another process over the application's window: the
   window manager composing a second surface into the window, as it
   composes the menus it draws for applications (`hig.md` 1.1).

**Recommended: the panel in the application's process now, shaped for a
powerbox later.** A powerbox today would protect nothing, because the
application already holds `/Home`. What can be done now costs nothing: the
application receives a `chosen` table and never reaches into the panel,
so when the three pieces exist the panel moves into a process of its own
and `chosen` gains a door, with no application changing. Decision 9.

### 2.12 The keyboard

The same keys as Tracker where Tracker has one.

| Key | Does |
|---|---|
| Return | the go button: opens, saves, chooses; on a folder, goes in |
| Escape | Cancel; first closes the path line or the search |
| arrows, Home, End, Page Up and Down | move in the list; Left and Right in Icons and Columns |
| letters | type-ahead: the first name that starts with them |
| `/` or `~` | the path line, over the trail |
| Ctrl-L | the path line, with the path in it |
| Ctrl-F | search |
| Alt-Up, Backspace | the parent folder |
| Alt-Left, Alt-Right | back, forward |
| Ctrl-1, Ctrl-2, Ctrl-3 | List, Icons, Columns |
| Space | the preview large; again to close it |
| Ctrl-Shift-N | New Folder |
| F2 | rename in place |
| Delete | move to the Trash |
| Ctrl-A | choose all, where `many` |
| Ctrl-Shift-D, Ctrl-Shift-H | Desktop, Home |
| Tab | sidebar, list, preview, name, buttons, in that order |

### 2.13 Tests

- **`tools/test_folderkit.c`** on the host: sorting by every key with
  folded names in Spanish and German, filtering, type-ahead, a region at
  its edges and `more`.
- **`x86-disk`**: `DISK_OP_ROWS` against `list` and `getattr` for the same
  folder, entry for entry, and a hostile request refused with the server
  unchanged.
- **`x86-openpanel`**, a new suite: a folder of 10,000 files built on the
  host by `kfs.lua`, opened in the panel, the time to the first screen
  printed; the arrows held and the preview arriving for the last row;
  Save with a taken name, a read-only drive, a format change; choosing a
  folder; a file written by another process appearing; the sheet's size
  kept. Its subjects in `tools/suite_subjects.py`: `filepanel`, `fileview`,
  the Folder Kit.
- **Tracker's suites** hold `fileview.lua` from the other side, since
  Tracker moves onto it.
- **The display harness** puts the sheet beside `openpanel.html` at three
  window sizes before the panel is called done (CLAUDE.md, *the application
  is built to its mockup*).

---

## Not here

- **Copying, moving and compressing**: Tracker's. A drag from the panel to
  a Tracker window does it there.
- **A thumbnail cache on disk**, shared by Tracker, Photo and the panel:
  wanted once Icons is used on big folders of pictures; the in-process
  thumbnails come first.
- **Tags as a group in the sidebar** (macOS's coloured tags): `tags:` in
  search finds them; a sidebar group is cheap after.
- **A panel left open for several saves**, BeOS's way: nothing here asks
  for it yet.
- **Opening a file over the network by a link** (`smb://`): Transfer and
  `/Network` are how a share is reached.

---

## Part 3. For Diego to decide

1. **The panel is a sheet over its window**, as `hig.md` 9 says a sheet
   is, where today it is a window of its own. *Recommended: yes.* It cannot
   be lost behind another window, and the window it belongs to is plain.
2. **The file view is moved out of Tracker into `fileview.lua`**, and
   Tracker and the panel both stand on it. *Recommended: yes*, as the first
   step; it is the one way the panel gets Tracker's views without a second
   copy of them.
3. **Three views: List, Icons and Columns**, Columns new to Tracker as
   well. *Recommended: yes*, List and Icons first (O4), Columns after
   (O8).
4. **A new operation, `DISK_OP_ROWS`, and a new C kit, the Folder Kit**,
   for a folder's rows in one call into a region, sorted in C.
   *Recommended: yes.* It is what turns 10,001 calls into one, and Tracker,
   Mail's sync, Music and `ls` all want it.
5. **Types from the application's own `kosmos: opens` line**, unless it
   names more; files the choice leaves out *hidden* when opening, with the
   foot counting them, and *dim* when saving. *Recommended: yes.* Dimmed
   in Open is the macOS way, and it keeps a folder of 10,000 pictures
   10,000 rows long when you are looking for a PDF; in Save, seeing what
   else the folder holds is the point, and a dim row cannot lend its name
   by a slip.
6. **Recents across applications**, a sidebar row of files opened or saved
   through any panel, kept in one file of 50. *Recommended: yes.* Without
   it the sidebar's Recent in `tracker2.html` has stayed "a row that leads
   nowhere" (`tracker.lua` line 957), and the same row goes into Tracker.
7. **Tags**: a Tags field in Save, written as a `tags` attribute, shown in
   the preview and Info, found by `tags:` in search. *Recommended: yes*,
   with no sidebar group for now.
8. **Search in the panel on the Index Kit**, filtering the folder shown
   until `search.md` Q3 is built. *Recommended: yes*, so the panel is built
   now and gains Home's search the day `indexd` arrives.
9. **The panel in the application's process, shaped for a powerbox
   later**: `on_choose` handed a table, and the panel moved into a process
   of its own once programs can be started without `/Home` and `diskfs`
   can mint a door for one file. *Recommended: yes.* A powerbox now would
   protect nothing, since every program holds `/Home`.
10. **The call is `win:open`, `win:save` and `win:choose_folder`**, and
    `panel.lua` goes with all seventeen callers moved in one step.
    *Recommended: yes.* A sheet belongs to its window, and two panels in the
    tree would be the second copy the premise forbids.
11. **Songs and films do not play by themselves in the panel's preview**:
    a cover or first frame and a play button. *Recommended: yes*; the arrows
    pass too many files for sound to start on each.
12. **When**: Release 1 is the focus, and the panel is in every
    application a person uses in it. *Recommended*: O1 to O6 in Release 1,
    as a lane beside Wi-Fi and Bluetooth; O7 to O10 after.

---

## Build plan

Each step ends with a permanent test and is small enough for a lane.

- **O1 - The file view out of Tracker.** `fileview.lua` with List and
  Icons, choosing many, the rubber band, sort, type-ahead and drag, moved
  from `tracker.lua` as it is; Tracker on it. Nothing a person sees
  changes. *Test*: Tracker's suites unchanged, and a host test of
  `fileview.lua`'s choosing and type-ahead.
  **Built 7 December 2026.** `user/lib/fileview.lua` holds the rows view -
  List with the kit's columns and Icons, the desktop's placed icons, a
  click, a double click, the rubber band, sorting by a heading, dragging
  out, the wheel and the arrows - with its state (`fv.selected`,
  `fv.marked`, `fv.sort_by`, `fv.mode`), moved from `tracker.lua` with its
  comments; Tracker makes it with `fileview.new{...}` and keeps opening,
  the right click's menus, a drop, Quick Look and where the columns'
  widths are kept. Tracker is 852 lines shorter (4,821 to 3,969). **Tracker had no
  type-ahead** to move, so it is not here: it arrives with the Folder
  Kit's folded names in O3. *Test*: `tools/test_fileview.lua` in `host`,
  33 checks, and Tracker's suites.
- **O2 - One sidebar.** Tracker's `place_items` and `network_items` into
  `sidebar.lua`, its tree gone; Tracker on it. *Test*: Tracker's suites,
  and `test_places.lua` over the rows.
  **Built 7 December 2026.** `sidebar.lua` is Tracker's rows now -
  `side.items()` gives Home, Desktop, the places a person keeps, what they
  pinned, the Trash, the drives and a Network group the caller hands it,
  and `side.chosen` the row for a folder shown - and the tree, with its
  System group, is gone. Tracker hands it the Network group its clock
  builds; the panel draws the same rows with `ui.sidebar`, its Network
  group the servers `/Network` lists (`sidebar.network_listed`), and
  reaches the system's mounts through its trail. *Test*: 9 checks of the
  rows added to `test_places.lua` (37 in all) - the order, a place on a
  plugged drive and one whose drive is away, `/Drives` asked once a
  refresh, the chosen row; a second ask of `/Drives` fails three of them
  (the control).
- **O3 - A folder's rows.** `DISK_OP_ROWS` in `diskfs`, the namespace kit's
  `fs.rows` with its fallback for other servers, the Folder Kit with sort,
  filter and type-ahead, and `fileview.lua` drawing from it. *Test*:
  `test_folderkit.c`; `x86-disk` holding `ROWS` to `list` and `getattr`;
  10,000 files listed in Tracker with the time printed, under QEMU and on
  the M700.
  **First half built 7 December 2026** (`testing.md` 18.1208):
  `rowsproto.h`, `DISK_OP_ROWS` in `diskfs`, `fs.rows` with its fallback
  in `init.lua`, and the Folder Kit with `fold.c` in `user/kits/fold/`
  for the Index Kit to share. *Test*: `test_folderkit.c`, 48 checks;
  `x86-disk`'s rows check. **Second half built 8 December 2026**
  (`testing.md` 18.1209): Tracker lists a folder on a disk with one
  `fs.rows` into a region the window keeps, doubled when a folder outgrows
  it, and `fileview.rows` makes a Lua entry only for a row that is drawn.
  Sorting, the typed filter and type-ahead are the kit's. A launcher's
  icon and program are asked for on the worker; the desktop and `/Network`
  are listed as before. Sorting by Kind goes by the type or the extension,
  where it went by the words Kind shows.
- **O4 - The sheet.** `filepanel.lua` and `win:open`, `win:save`,
  `win:choose_folder`: the sheet over the window, the header with the
  trail, back and forward, List and Icons, the foot with Show and its
  count, types from `kosmos: opens`, the size kept, the narrow layout.
  *Test*: `x86-openpanel`'s first half - open, save, choose a folder, a
  narrow window - and the sheet beside `openpanel.html`.
- **O5 - Save, whole.** Compact and expanded, the stem selected, the
  extension following the format, Where's menu of recent folders, Replace,
  a read-only place refused with its sentence, New Folder, rename and
  Delete in place, recent folders per application. *Test*:
  `x86-openpanel`'s second half.
- **O6 - Every application on it.** The seventeen callers moved to
  `win:open` and friends, their filter functions replaced by `types` or
  their headers, and `panel.lua` removed. Paint takes it when it gains
  Open and Save in its own steps.
  *Test*: each application's suite opening and saving through the sheet.
- **O7 - The preview.** `preview.lua` in the panel, text added, a second
  worker for decoding, thumbnails in Icons, Space for large. *Test*: the
  arrows held over 200 pictures in `x86-openpanel`, and the preview there
  for the row they stopped on.
- **O8 - Columns, Recents and tags.** Columns in `fileview.lua`, for Tracker
  too; Recents across applications in the sidebar; the Tags field and the
  `tags` attribute. *Test*: in `x86-openpanel`, a file saved with a tag
  found in Recents and by `tags:`.
- **O9 - Paths and drops.** The path line with `~`, places' names and Tab;
  a file or folder dropped in from Tracker. *Test*: typed paths, right and
  wrong, and a drag from a Tracker window in the display harness.
- **O10 - Search.** The field on the Index Kit when `search.md` Q3 is
  built, This Folder and Home, the Where column; until then the filter of
  O3. *Test*: in `x86-search`, a word inside a document found from the
  panel and the file opened.
