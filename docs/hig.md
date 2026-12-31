# Kosmos Human Interface Guidelines

Diego, 4 December 2026: "we need to have one single kosmos Human INterface
GUideline document and follow it entirely", "perhaps we need to crate that
one first and then use it as the basis for all UX". And the same day: "we
need to be consistent and make good use of the screen real estate".

This is that document. Every window in Kosmos follows it: the applications,
the desktop's own windows, and every mockup drawn before an application is
written. Its drawings are in `docs/hig.html`.

**How it relates to the rest.**
- A mockup is drawn to these guidelines. If a mockup and the guidelines
  disagree, the mockup is wrong and is redrawn. Transfer, Chat and Remote
  Terminal were drawn without them, and were built as drawn.
- `ui.md` says how the kit is built: its widgets, its numbers, why each
  one is the way it is. This says what a window must look like and do.
  When `ui.md` gives a number, the number is the same here.
- `uireview.md`'s eight rules on words are section 11 here, unchanged.
- When a decision changes a rule, the rule changes here in the same
  session. A guideline that is written down and no longer true is worse
  than none.

**Agreed by Diego on 4 December 2026**: "Yes to all recomendations", to the
seven questions in section 18, whose answers are now the rules above. Every
application is brought to it one at a time (`roadmap.md`, H2 and H3).

---

## 1. Principles

Five, and when two disagree the first one wins.

1. **Consistent.** The same thing looks the same and is in the same place
   in every window. Somebody who has used Tracker can use any application
   without looking for where things are.
2. **The content gets the room.** One row at the top for the window's
   controls, and everything else is the document, the files, the
   conversation, the picture. A second toolbar, a menu bar or a strip of
   buttons under the header takes room from the content and is not allowed
   (2.6 has the two exceptions).
3. **Instant.** A control shows its new state the moment it is pressed,
   from what the application already knows. Nothing waits on a reply or a
   timer before it paints.
4. **Plain words.** Labels are what a person would say. Section 11.
5. **Only what works.** A command that is not built is not shown. One that
   cannot run right now is shown dimmed.

Tracker is the reference window. Where this document is unclear, do what
Tracker does.

### 1.1 The application says what it needs; the system draws it

Diego, 4 December 2026: "the ui kit and window manager in kosmos should
handle all standard UX compoents and layouts so apps just say 'i need a
menu with these items, this icons, this shortcuts' and the ux maanger will
draw them based on HIG", "If we leave each app to draw menus themselves we
will have a lot of different ux all over the place", "the ux maanger shuild
know how to draw main Ux pieces and not the app" - "thats not the case with
specific apps like maps, games, groove, etc", "which have specific UXs".

So **every standard piece is drawn by the kit and the window manager**, from
a description the application hands over:

| Piece | The application says | Drawn by |
|---|---|---|
| The header | subject, sub-line, left controls, search, tools in groups, go button | the kit (`ui.header`; `pk.header` in a window that draws its own pixels) |
| ⋮ and every menu | items: name, icon, group, shortcut, tick, submenu, value, tile | the window manager (`win:open_menu`) |
| Sidebar | rows: name, icon, heading, dot, count | the kit |
| Lists and columns | rows and columns | the kit |
| Controls | kind, label, state | the kit |
| Sheets, Open and Save, errors | title, fields, buttons | the kit |
| Foot, empty state | words, one button | the kit |
| Banners | title, words, an action | the notification server |

When the guidelines change, these pieces change in one place and every
application follows without being edited. **An application that draws one
of them itself is a defect**, as a second copy of any kit is (CLAUDE.md,
*Kits, servers and drivers supply*). What a piece cannot yet say is added to
the kit, never worked around in the application.

**The exception is content with a UX of its own**: a map, a game, Groove's
pads and sequencer, Cafesa3D's viewport, a fractal, Paint's canvas. That is
the application's to draw, in whatever way suits it. Its window's chrome -
the header, ⋮ and menus, sheets - is still the kit's, so even a game opens,
moves and offers its commands like every other window (decision 7).

---

## 2. The window

### 2.1 Four shapes

Every application window is one of these, and the mockup says which.

| Shape | What it is | Examples |
|---|---|---|
| **Browser** | a sidebar of places or groups on the left, a list or the content on the right | Tracker, Mail, Preferences, Passwords, Packages, Servers |
| **Document** | one document filling the window, its tools in the header | Write, Text Editor, Photo, PDF Viewer, Video |
| **Utility** | one page of controls or readings | Terminal, Mixer, This Machine, System Monitor, Bluetooth |
| **Canvas** | the application draws everything and the header is its only chrome, or it has none | Calculator, Paint, Cube, the games |

A browser window's sidebar has a head of its own, as tall as the header,
with the application's name in it (Tracker's "Tracker").

### 2.2 The header is the title bar

The window manager draws no tab and no border. The header row is the window's
title bar:
- its empty band moves the window, and a double-click there maximises it;
- the window manager draws the three window buttons at its right end:
  18-pixel circles, 12 in from the edge, 10 after the last control,
  coloured on the front window and grey behind;
- buttons, fields and the trail in it keep their own presses.

A window with no header (a canvas) keeps the window manager's bar at its
top. Super and a drag moves any window from anywhere in it.

Corner 10, the front window's shadow deeper than the rest.

### 2.3 Sizes

Everything is in points and scales with the one scale in Preferences
(100 to 200% in seven steps). The numbers below are at 100%.

---

## 3. The header row

### 3.1 What it holds, in order

From left to right:

```
[ left controls ] Subject  sub-line ......... [ search ] [ tools ] [ go ] [ ⋮ ]  ● ● ●
```

- **Left controls**, only when the window navigates: back, forward, and
  the place (Tracker's Home ▾). A browser window's sidebar toggle goes
  here too (Mail, Maps).
- **The subject**: what the window is showing. The document's name, the
  place, the account. In the title face.
- **The sub-line**: one fact the window would otherwise not say, beside
  the subject in the dim face - "3 pages, saved", "following · 127 lines",
  "Not connected". Shown whole or not at all, never cut.
- **The band**: empty space, which moves the window.
- **Search**, when the window has something to search. A field 31 high,
  with its icon and "Search" in it.
- **Tools**: the things done most, as icon buttons (3.3).
- **The go button**: at most one, the thing the window exists to start -
  Connect, Upload, Send, Render. Filled with the accent, with a word.
- **⋮**, always the last control, always there in a window that has
  commands. Section 4.

### 3.2 Numbers

```
head       46   the row; its rule is the last pixel
head_in    18   the subject, in from the left
head_edge  10   controls, in from either edge
head_gap    4   between two controls
group gap  12   between two groups of tools, with a 1-pixel rule
```

Controls are centred in the row. The subject is 14 semibold, the sub-line
12.5 in the dim colour.

### 3.3 Tools in the header

Tracker's header holds search, New Folder, View and ⋮ - four things - and
that is the size to aim for. A window that does a lot (Write, Mail, the
IDE, Cafesa3D) holds more, and the rules for that are:

- **A tool is a 26-pixel icon button**, the Lucide line icon at 15 in the
  dim text colour, no border; a fill while pressed. Its name shows in a
  tip when the pointer rests on it. Only the go button has a word.
- **Tools come in groups** of related things - Mail's reply, reply all,
  forward; Write's table, chart, shape, picture - with 12 between groups.
- **When the window is too narrow for every tool, the right-most groups
  fold into ⋮**, as Chrome folds its extensions. Every tool is in ⋮ already
  (4.2), so nothing becomes unreachable.
- **A tool is in the header only if it is used while working.** A command
  used once a session (Export, Print, Settings) is only in ⋮.

### 3.4 What never goes in a window's top

- A **second row** of buttons under the header.
- A **menu bar** (File, Edit, View).
- A **button that opens a menu of commands** (Write's File, View, Export).
  Commands are in ⋮.
- A **row of word buttons** where icons would do. The go button is the one
  word.

### 3.5 Search

Search is in the header, at the left of the tools, so it is in the same
place in every window. Ctrl-F (Cmd-F on a Mac keyboard) puts the caret in
it. A window whose search finds text inside one document (Write, Text
Editor, PDF Viewer) opens a find bar under the header while it is used, and
closes it when it is done; that bar is the one row allowed to come and go.

### 3.6 Tabs, and a transport

- **Document tabs.** A window that holds several documents at once (JetSki,
  Remote Terminal's sessions, the IDE's open files) shows them as tabs **in
  the header row**, in place of the subject, as Chrome does - so they cost
  no row (decision 3). The left controls stay before them and the tools
  after them. The kit's `ui.tabs{ in_header = true }`, in the header's
  `after`, is this tab strip.
- **A transport.** Music's now-playing band and Video's controls are the
  content's own controls, at the bottom of the window, never under the
  header.

---

## 4. The application menu (⋮)

Diego, 4 December 2026, with Chrome's menu beside it: "app menus should
always open from the 3 dot menu like chrome does", "in all the kosmos
apps", "and entire operating system".

### 4.1 Where

One ⋮ per window, the last control in the header. It opens a panel whose
right edge lines up with the button's, below the header.

### 4.2 What is in it

**Every command the application has**, including those that are also a
button in the header. It is the one complete list, so a person who cannot
find a button can always find the command.

From top to bottom:
1. **Tiles**, up to three, for the commands used most: New, Open, Save in
   a document application; New Window, New Folder in Tracker. An icon above
   a short name. Only where three commands stand out (decision 5).
2. **Groups**, each under a heading of one plain word (Document, Edit,
   View, Window). A group is a faintly raised band.
3. **A footer**: Help on the left if the application has pages, its
   Settings on the right if it has a settings window, otherwise Shortcuts.

### 4.3 A row

- 32 high (36 when the menu has icons), 8 of padding round the panel.
- An icon on the left, the name, and on the right one of: its shortcut,
  a › for a submenu, a tick when it is on.
- **The row under the pointer is lit the moment the pointer arrives**,
  across its whole width. Section 13 has the colour.
- A command that cannot run now is dimmed and never lit.
- A name ending in … opens a window.

### 4.4 Submenus and values

- A **submenu** opens beside its row when the pointer rests there, to the
  left of the panel, since the panel sits at the window's right edge. The
  row stays lit while the pointer is in the submenu.
- A **value** changes in place: Zoom is a − and a + inside its row, Text
  Size the same. Pressing them leaves the menu open. Choosing any other row
  runs it and closes the menu.

### 4.5 The keyboard

The arrows move the light, Right goes into a submenu and Left comes out,
Return chooses, Escape closes. Alt-F (and F10) opens ⋮ from the keyboard.

### 4.6 Who draws it

**The window manager**, as it draws every kit menu now (`win:open_menu`).
An application hands it the items - names, icons, groups, tiles, shortcuts,
ticks, values - and never draws a menu itself. So every application gets
the same panel and the same light, in every look. `pk.menu`, Write's
`inspector.lua` menus and Groove's `drawMenu` go.

---

## 5. Every other menu

**The same panel and rows as ⋮**, wherever it opens:
- a **right-click** menu, opened at the pointer;
- a **picker** opened by a tool (Write's Shape and Chart, the place button
  in Tracker), opened below its button;
- a **dropdown**'s choices;
- the **desktop**'s menus: the Deskbar's Kosmos menu, the desktop's right
  click, the dock's.

They open where they open now. What they share is how they look and
behave.

---

## 6. The sidebar

- Rows 32, 8 in, radius 7, the chosen row in the accent.
- A **heading** names a group: 24 high, dim, never chosen; it may carry
  one accent action ("Connect…").
- A row may carry a dot (live, warning, off), a count at the right, a
  lock, or be dimmed.
- A row that leads nowhere is quiet and ignores a press.
- In a window whose sidebar is its navigation, the arrows choose.
- Places come in the order Places, System, Drives.
- Search for what the sidebar lists goes in the header, not at the top of
  the sidebar (decision 1).

---

## 7. Lists, rows and cards

- **List and tree rows 32.** One click selects; a second click on the same
  row, or Return, opens.
- **Many at once**: Ctrl toggles, Shift extends, Shift and an arrow
  stretches, Ctrl-A chooses all. A right press chooses the row and opens its
  menu (section 5). A drag starts after 4 pixels.
- **Columns** have a header row with the sorted one marked; widths are
  measured, never counted in characters.
- **Cards of rows** for settings and readings: page 22 from the top and 26
  from the sides; a group's name 19, 26 to its card, 20 between cards;
  card radius 10, rows at least 48 with 14 in.
- **The scrollbar** is one pill 6 wide in a 16 column, no trough or arrows.
  A press above or below the pill pages.
- **A trail** (Tracker's path) has no dead pixels between parts; the last
  part is where you are and is not a button.

---

## 8. Controls

| Control | Size | Rules |
|---|---|---|
| Button | 31 high, radius 7, 13 either side of the word | the go button is filled with the accent; one inside a drawn row is `g:button`, never drawn by hand |
| Icon button | 26 square | no border; fill while pressed |
| Field | 31 high | its placeholder says what goes in it; secret fields show bullets and refuse copy |
| Dropdown | 31 high | its choices are a menu (section 5) |
| Segments | 31 high | the chosen word on a quiet fill, the others dim |
| Switch | 40 by 23, knob 18 | flips on Space and a press; Return is the window's default button |
| Tick box | 18, radius 5 | |
| Slider | track 4, knob 16 | |
| Status | an 8-pixel dot and one word | ok, warning, bad, off; a pill only for something pressable |

A disabled control is faded, takes no focus and answers nothing.

---

## 9. Sheets, dialogs and notices

- A **sheet** drops over its window, centred, the window dimmed behind it.
  Its buttons at the bottom right: Cancel, then the go button. Return is
  the go button, Escape is Cancel. It does not move when its content
  changes; its top is fixed by its tallest state.
- **Open and Save** are one window (`panel.lua`), with Tracker's sidebar
  and trail.
- An **error** has a short title that says what went wrong and one button
  that does something about it ("Couldn't reach the package server." -
  Try Again). Details are folded under Details.
- A **banner** (a notification) takes a press and never the keys. A **tip**
  takes neither. A **popup** takes the keys.

---

## 10. The foot and empty states

- A **foot** (status line) is 26 high, at the bottom of a browser window,
  with counts and the state of a long job. Never shortcuts, and no
  "loaded" on success. A count is said in one place.
- An **empty state** is a short title and at most one button, centred in
  the content: "No mail account" and Add Account…. Never a command, a path
  or a mention of the roadmap.

---

## 11. Words

`uireview.md`'s eight rules, agreed 1 December 2026, and a ninth:

1. No pills for state. A dot and a word.
2. No eyebrows and no capitals for emphasis. Headings in sentence case.
3. No captions explaining how something works. A note only where the label
   alone would mislead.
4. Labels are words a person says.
5. Say a fact once.
6. Never cut a word; show it whole or leave it out.
7. Standard command names, in Title Case, with … when they open a window:
   New, Open…, Save, Save As…, Move to Trash, Get Info, Replace All.
   Shortcuts sit beside menu items, never in a label or a foot.
8. Show only what works. Empty states are short.

9. Never the passive voice, and never complicated wording (31 December
   2026). Every message on screen or in a log says who does what, in one
   short sentence of everyday words: "Couldn't reach the server", never "it
   could not be reached"; "Wrong password. Try again.", never "that password
   was not accepted". A state is fine after "is": "The cable is connected".
   `tools/test_voice.py` reads every string in the tree and fails the
   passive ones.

And: count from one ("Core 1"), no "X, not Y".

### 11a. Type sizes

Every role is 18 (mono 16), and a group heading is set apart by weight.
Text that needs to be larger or smaller takes a step of the type scale
(`theme.scale`, `astra.md` 3.2), never a number of its own:

| Step | Size | Face | For |
|---|---|---|---|
| caption | 13 | label | a card's small line, a panel's title |
| small | 15 | text | who and when, a note under a row |
| body | 18 | text | words, controls, lists (`text`, `ui`) |
| title | 18 | title, semibold | a window's subject |
| heading | 18 | heading, semibold | the label above a group |
| page | 22 | heading, semibold | a page's own heading |
| display | 28 | title, semibold | one large figure or name |
| figure | 56 (72 on the machine) | title, semibold | the one reading a window exists to show - Weather's temperature (agreed 6 December 2026, `weather.md` decision 6; in `theme.scale` since Weather's W3). The drawings' 56, carried by the 1.30 every size crosses with (`theme.lua`), as the table's other sizes are the machine's |

Drawn with `ui.type("small")`. A step follows the look's face for its
role, and its size is the same in every look. The monospace face keeps
the sizes a person chooses in the terminal and Log View.
`tools/test_typescale.lua` fails on a size written into a `ui.sized` call
outside two letters drawn as pictures, at their picture's size.

---

## 12. Icons

- **Application and file icons** are Kosmos's own set, with a detailed
  drawing for 32 and up and a simple one for 16 and 24. Sizes a person
  chooses are 16, 32 and 64.
- **Icons on buttons and in menus** are Lucide line icons, 15 in a button,
  in the dim text colour; the go button's in the accent ink.
- Every row in a menu has an icon, or none in that menu has.

---

## 13. Looks and colour

- A look is chosen whole: its colours and its five type faces. **No look
  changes the layout**: every number in this document is the same in Night,
  Liquid Glass and the rest.
- Colours are named (`text_dim`, `accent`) and resolved when drawn, so a
  look changes everything at once.
- **The accent** marks what is chosen and what is lit: the chosen sidebar
  row, the go button, the lit menu row (decision 4), the selection.
- Warning amber has one source, `ui.warning_colours()`.

---

## 14. The keyboard

- **The system's keys are on Super**: Super-drag moves a window, Super and
  the arrows snap it, Super-Tab switches, Super-L locks.
- In a window: Ctrl-F search, Alt-F or F10 the ⋮ menu, Return the default
  button, Escape closes a sheet or a menu, Tab moves through controls in
  the order they were added (the sidebar before the page).
- Every command reachable by the pointer is reachable from the keyboard,
  through ⋮ at least.

---

## 15. Feedback

- A press paints its result at once, from what the application knows.
- Nothing on the desktop waits on a server. A window draws what it has and
  asks on its own clock; a long job shows its progress in the foot.
- A change made elsewhere arrives by being told (`watch`), never by asking
  every second.

---

## 16. The desktop

The Deskbar, the dock, the launcher pad, notifications' banners and the
window chrome follow the same sizes, menus (section 5) and words. They are
reviewed against their own drawings in H3's desktop half (`roadmap.md`).

**Where each stands** (the Astra review, begun 4 December 2026, each put
beside its drawing in QEMU at 1920 by 1080):

- **The launcher pad** (`launcher.html`): as drawn - the search, the
  sections down the side with their counts, Recent under All, the power
  row. Its two differences from the page were decided after it was drawn
  (`uireview.md`): the foot says the version without the time up, and
  "Recently used" is "Recent".
- **The dock** (`dock.html`): as drawn - the strip with the time at the
  left and the indicators at the right, the floating dock with the Kosmos
  button, the pinned and then the running, a dot under each running one.
  Quick settings, drawn under the indicators, are `astra.md` A6, agreed
  and not built. The desktop's icons on the right in round tiles were
  Night's, and went with Starlight's desktop on 29 November.
- **Notifications** (`notifications.html`): the banners and the history
  as drawn, but in sizes of their own - 15, 14 and 13, below every window
  beside them. **Fixed in 0.12.251**: the title face, the row's size for
  the words, the kit's small size (16) for who and when; the card 400
  wide and the history 420, so the words wrap where they did.
- **The Deskbar at the top**: a button per window, thirty of them cut to
  "..." with thirty windows open (`astra.md` 3.8), where `astra.md`'s
  decision 7, agreed on 17 November, had it group by application as the
  dock does. **Built in 0.12.252**: an application with one window is that
  window, as before; one with several is one button with its name and how
  many, and a click acts on one of them as the dock's does - the one you
  are in put away, else the first on the screen raised.
- **The Kosmos menu**: the kit's panel and rows, 36 high with their icons
  (4.3), a › on each section, the power rows behind a separator. **Fixed
  in 0.12.253**: Lock Screen shows its key, Super L, beside it (4.3, 11.7).
  Two things left as they are, for Diego to say otherwise: its icons are
  the system's own - a folder per section, each application's in the
  submenus, a padlock and a power button - where 12 has Lucide line icons
  in menus, since its rows are mostly things rather than commands; and
  Restart and Shut Down share one icon, as the set has no restart picture.
- **The desktop's right click** (`rightclick.html`, *Empty space*): the
  drawing's rows and separators, 32 high with no icons. Its words were
  changed after it was drawn, by `uireview.md`'s rule 7 - New Folder,
  Select All, Get Info for "Info on Home" - and "Normal icons" was always
  Medium. **Fixed in 0.12.253**: the sizes in Title Case, Small Icons,
  Medium Icons, Large Icons, as every command name is (11.7).
- **The window chrome** (2.2, 3.1, Tracker beside the drawings in this
  document): as drawn - no tab and no border, the header the title bar,
  the controls in 3.1's order with ⋮ last, and the three buttons at the
  right end in the drawing's order, green, amber, red.
- The type scale they draw from is section 11a, built in 0.12.254
  (`astra.md` A1); the notifications' small words are its `small`.

---

## 17. Where every application stands

From a survey of every window on 4 December 2026. "Follows" means one header
row with ⋮ drawn by the window manager.

**Follow it already** (13): Tracker, Packages, Text Editor, Terminal, Log
View, Photo, Gallery, Drives, Automations, System Monitor, Assistant,
Network, Remote Terminal's host list. Smaller fixes: Tracker's search
stood after ⋮, and stands before New Folder since 0.12.236, its drawing
(`docs/tracker-list.html`) redrawn first; Packages' was already before ⋮
when it was looked at again that day; System Monitor's legends are in the
header.

**One row, no ⋮** (13): Passwords, Shortcuts, Bluetooth, Launcher Editor,
This Machine, Mixer, Scheduler, Sandboxes, Preferences, Servers,
GPU Fractal, Video's empty window. Each gets ⋮ with its commands. The
menus are drawn in `docs/dots.html` (4 December 2026), from a survey of
every command each window has; Video's empty window got its ⋮ in
0.12.232, and the other twelve in 0.12.233, built to that page. The kit
supplies the button, `ui.dots(items)`, and the footer, `ui.shortcuts_foot()`,
so no window builds either itself. Commands that had only a key now have a
row too: Shortcuts' Add a Shortcut.

**A second row** (5):
- **The IDE**: a 64-high tool row and three tab strips. Its tools go into
  the header as icon groups; the open files' tabs stay (3.6).
  Built to this on 4 December 2026 (0.12.235), `docs/ide.html` redrawn
  first. The row is gone. The header holds the sidebar's toggle at its
  left, then Find a file, Build, Check and Stop, Console, and Run as the
  go button, ⋮ last; Console folds first and then the three when the
  window narrows, through the kit's `fold`. ⋮ has New File, Open and Save
  as tiles, then File, Edit, Run, View and Help, the tools among them with
  their keys, Help and Shortcuts at its foot. New and New Project, which
  were a menu on the New tool, are a tile and File's first row. The
  file tabs stay above the editor, where the drawing has them. The
  drawing's tools for what is not built yet - Preview, Debug, Profile,
  Tests, Layout, the app's page - arrive in the header with their
  features.
- **Transfer**: built to this on 4 December 2026 (0.12.228), its mockup
  redrawn first. The server's menu at the left of the header with who and
  how beside it, Download as an icon, Upload the go button, and ⋮ with
  Server (Connect to Server, Disconnect), Files (Upload, Download, New
  Folder) and Copies (Pause All, Clear Done), Shortcuts at its foot. The
  second row is gone.
- **LLM Monitor**: built to this on 4 December 2026 (0.12.236), both its
  drawings (`docs/llmviz.html`, `docs/llmstory.html`) redrawn first. Its
  row of tabs is gone: Overview, Inside and Story are segments in the
  header, at the left of ⋮, and ⋮ holds Page (the three, the one shown
  ticked) and Token (Step Back, Step Forward, Follow the Model, with Left,
  Right and End beside them), Shortcuts at its foot.
- **Remote Terminal's sessions**: built to this on 4 December 2026
  (0.12.238), its drawing (`docs/sshclient.html`) redrawn first. The tabs
  are in the header row, in place of the subject, and their own row is
  gone. The kit does it: `ui.tabs{ in_header = true }` in a header's
  `after` takes the room up to the right controls and hangs from the top
  margin to the foot, the chosen tab open to the content, and the band
  after the "+" still moves the window. JetSki and the IDE can take it the
  same way.
- **Music**: built to this on 4 December 2026 (0.12.237), its drawing
  (`docs/music.html`) redrawn first. The now-playing band is at the
  window's foot (3.6). Music had no ⋮; it has one, with Playback (Play or
  Pause, Next, Previous, Shuffle, Repeat All, Repeat One), View (Songs,
  Albums, Artists, The Song Playing, Big Spectrum) and Library (Search),
  Shortcuts at its foot.

**Drawn by the application, one row** (5): Mail, Cafesa3D, Camera, Maps,
Linux. They follow the layout; Mail's eleven tools are grouped with
folding (3.3); Linux's ⋮ is wired to a menu.

**Cafesa3D**: built to this on 4 December 2026 (0.12.239), its drawing
`docs/cafesa3d.html` redrawn first. Its tools had words - Add, Duplicate,
Script, Keys. They are icons in two groups now, Add and Duplicate before
the shading and Script and Keys after it, with Render the one word and ⋮
last; the groups fold into ⋮ from the right as the window narrows. ⋮ holds
every command in File, Object, View and Render, with Help (the tutorial)
and Shortcuts at its foot.

**Camera**: built to this on 4 December 2026 (0.12.240), its drawing
`docs/camera.html` redrawn first. Its header kept Record, the size box and
⋮. ⋮ was Mirror, a separator and the cameras; it is the kit's application
menu now, in Picture (Mirror, and the sizes as a submenu), Camera (which
one) and Recording (Record or Stop), with Shortcuts at its foot.

**Maps**: built to this on 4 December 2026 (0.12.241), its drawing
`docs/maps.html` redrawn first. The search left the top of the sidebar
for the header, left of ⋮, as decision 1 has it; what it finds is still
listed in the sidebar, which opens when something is typed. ⋮ was the
regions alone; it is the kit's application menu now, in Region (the
made-up city and the regions in `/Home/Maps`, the one open ticked) and
View (Sidebar, Zoom In, Zoom Out), with Shortcuts at its foot.

**Linux**: built to this on 4 December 2026 (0.12.242), its drawing
`docs/linux.html` redrawn first. The drawing had a menu bar - Linux, View,
Edit - that was never built, and the window had no menu at all. Its header
has ⋮ now, the kit's application menu: Linux (Stop while it runs, Start
once it is set up and stopped) and Files (Show Downloads, in Tracker),
with Shortcuts at its foot. The View and Edit commands join it when they
are built (`roadmap.md`).

**Mail**: built to this on 4 December 2026 (0.12.234), its drawing
`docs/mailrework.html` redrawn first ("The header as the window
narrows"). The search left the top of the list for the header, at the
left of the tools, with All at its end; the list's own head is the
mailbox and its count, 46 high where it was 86. The eleven tools are four
groups - New Message; Reply, Reply All, Forward; Archive, Move To, Junk,
Move to Trash, Flag; Get Mail - and when the window is too narrow, Get
Mail folds into ⋮ first, then the third group, then the second, with the
search never under 160. ⋮ holds every command under Message, Move,
Mailbox, View and Account, each with its key, Choose by Name and the
Mailboxes' Control-B among them, which only a key reached; Shortcuts at
its foot, since Mail has no settings window. Move To folded opens under
⋮. The arrows and Return work in an open menu.

**Write**: built to this on 4 December 2026 (0.12.227), the first
application fixed. Its tools are in the header in three groups - Page
Break; Table, Chart, Text Box, Shape, Picture, Comment; Format - with ⋮
last, and the second row is gone. ⋮ holds New, Open and Save as tiles, then
Document (Open Recent, Save As, New from Template, Export), Insert (every
tool, Chart and Shape as submenus) and View (Zoom stepped in place, Page
Thumbnails, Check Spelling, the Format panel), and Shortcuts at its foot.
Chart's and Shape's pickers are the kit's panel. Two differences from the
drawing, for Diego: the sub-line keeps the word count beside the pages
("3 pages, 412 words, saved"), since it is R1's; and there is no Help in
the footer, since Write has no pages of help (4.2). The Format panel's own
lists (style, font, paper, language) are still `inspector.lua`'s, H2's
last piece.

**Menu bars** (4): Chat, PDF Viewer, the Super Nintendo, Video while
playing. Each gets a header with ⋮ (decision 2).

**Chat**: built to this on 4 December 2026 (0.12.229), its mockup redrawn
first. The menu bar is gone. The header says the conversation, with its
network and how many people are in it beside it ("#kosmos", "Kosmos · 38
people"); then Join Channel and Show People as icons, and ⋮ with Chat
(Add Network, Settings, Quit), Conversation (Join Channel, Leave, Change
Topic, Change Nickname, Away), View (Show People, Show Joins and Parts)
and Edit (Copy, Paste), Shortcuts at its foot. The topic row under it
holds the topic alone.

**PDF Viewer**: built to this on 4 December 2026 (0.12.230), its mockup
redrawn first. The kit's band with File, Edit, View and Go is gone; the
header is the title bar. It says the document by its own title, or its
file's name, with its author beside it (`pdf.info`); then Find, before the
tools; the sidebar, the page between back and forward, the zoom; and ⋮
with File (Open, Open Recent, Close), Edit (Copy, Select All, Find), View
(Zoom stepped in place, Fit Width, Fit Page, Actual Size, Single Page,
Sidebar, Contents) and Go (First Page, Last Page, Go to Page, Back),
Shortcuts at its foot. Next and Previous Page are the header's arrows and
not repeated in ⋮.

**The Super Nintendo**: built to this on 4 December 2026 (0.12.231),
drawn first in `docs/snes.html`, which it had not been. The menu bar the
window manager drew over the picture is gone; the header is the title
bar, with the game's name ("Paused" beside it while it is), Pause or
Resume, and ⋮ with Game (Pause, Reset), File (Open ROM, Quit) and View
(the other size), Shortcuts at its foot. The picture is under the header.
Its window does not resize or fill the screen, so decision 2's header
shown at the top of a full screen waits for a full screen to exist.

**Video**: built to this on 4 December 2026 (0.12.232), its drawing
`docs/video.html` redrawn first. The menu bar is gone, the last of the
four. The header is the title bar, with the film's name ("Paused" beside
it while it is), Full Screen, and ⋮ with Play (Play or Pause, Back and
Forward 10 s, Louder, Quieter, Mute), View (Actual Size, Double Size, Fit
to Screen, Full Screen) and File (Open, Quit), Shortcuts at its foot. The
controls stay under the picture, as a transport (3.6). Full screen is
the film alone, as before, and Escape comes back; a header at the top of
it, as decision 2 gives a game, is not built, and is Diego's to ask for.
The window with nothing to play has ⋮ beside Open.

**JetSki**: tabs above its own bar of kit controls. Kept as a browser
(3.6), its bar made the header.

**Groove**: its own drawing throughout, capitals, and its own menus. Brought
to the guidelines, its own colours kept for the pads.

**Canvases with no header** (Calculator, Paint, Cube, the games, dialogs):
as they are.

---

## 18. Decisions

Diego, 4 December 2026: "Yes to all recomendations". Each was asked as a
question with a recommendation; the recommendation is the rule.

1. **Where search sits.** Tracker has it at the far right, after ⋮. These
   guidelines put ⋮ last in every window, Chrome's way, and search before
   the tools - so Tracker's search moves left of New Folder. And Mail's,
   Maps' and Remote Terminal's search move from the top of their sidebar
   or list into the header. **Agreed.**
2. **Menu bars go**, the Super Nintendo's and Video's included: each gets a
   header with ⋮, and a game in full screen shows its header when the
   pointer reaches the top. This reverses 16.8h, which gave the Super
   Nintendo a menu bar on 18 September. **Agreed.**
3. **Document tabs**, in JetSki, Remote Terminal and the IDE: a row of their
   own under the header (as now), or in the header row in place of the
   subject (Chrome's way, which saves the row). **Agreed: in the
   header row.**
4. **The lit menu row**: filled with the accent, as every system menu does
   now, or a quiet raised fill as Chrome does and as its first drawing did.
   **Agreed: the accent**, which already works in every look and is what
   the chosen sidebar row uses.
5. **Tiles at the top of ⋮**: only where three commands stand out (New,
   Open, Save), or in every menu. **Agreed: only where they stand out.**
6. **More than three tools in a header** (Write, Mail, the IDE, Cafesa3D):
   allowed in groups that fold into ⋮ when the window narrows (3.3), which
   replaces `ui.md`'s "three is the rule". **Agreed.**

7. **The chrome of an application with its own UX.** Maps, the games,
   Groove and Cafesa3D draw their content themselves (1.1). Their header,
   ⋮ and menus: the kit's, so every window behaves alike, or theirs too,
   as Groove's top bar and menus are now. **Agreed: the kit's**, with
   Groove keeping its own colours inside its pads; a full-screen game hides
   the header until the pointer reaches the top.

## 19. Text elsewhere, corrected

`ui.md`, on 4 December 2026: a pointer to these guidelines at its top; the
old sizes (row 24, button 28, field 26) made 32, 31 and 31; the dimensional
look, the full-width amber bar and the frame of 4 marked as history; the
sub-line shown whole; "three is the rule" amended for decision 6; 16.8h's
menu bar marked reversed (decision 2); Pewter's 16.32 marked removed.

Comments in code, corrected with H2 when those files change anyway, so a
comment alone does not run every suite: `pixelkit.lua:18` ("none of them
draws with it today"; six do), `theme.lua:408` (a corner of 12; it is 10),
`tracker.lua:839` (search "a press away"; it is always there; corrected
in 0.12.236).
