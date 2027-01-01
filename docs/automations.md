# Automations

Tasks strung together and run on a trigger - open an application, press one
of its buttons, send a mail, look at a web page, copy a file - by a person,
for themselves. Diego, 12 October 2026: "It's a new app that allows us to
automate certain tasks in Kosmos, like open an app, send an email, check a
website, copy a file. So let's design an app called Automations, which is
intended for a user like me to automate certain tasks in the OS. I'm basing
my premise that every app is scriptable, meaning we can press a button, we
can click an item, we can do whatever we want right now with the UI kit,
right? From a script."

This document is the feature set and the architecture; `automations.html`
is the window and `automations-architecture.png` the picture of what it
stands on. Written before any of it is built, for Diego to agree.

## Is every application scriptable? Yes, through the kit (26 December 2026)

Every window the kit makes answers for everything in it, and no application
writes anything for it (Diego: "The ui kit should automatically handle all
that", "So every app automatically inherits script ability"):

- **its controls**, by kind and label: `button/Save`, `field/Search`;
- **what it only drew**, by its words or its icon's name: `words/Add`,
  `icon/plus`. The kit draws the window into a list, keeps what is in sight
  over a view that answers the pointer, and a press is a click there. Words
  drawn twice take the first words of their row: `words/Keyboard K380/Add`;
- **a window that draws its own pixels** - Maps, Mail, Write, Groove - the
  same way: the kit listens to `surface:text` and to `pixelkit`'s icons for
  one redraw, and only while a script is asking;
- **an open menu's rows**: `menu/open/Rename`;
- **a place, a key, and closing**, for a canvas with nothing in it to name:
  `automate click Sketch 200 150`, `automate key Maps +`, `automate close Maps`.

A label alone finds a control first and drawn words second. What it does not
reach: the inside of a web page in JetSki, a program's own screen (Doom, a
sandbox) beyond clicks and keys, and rows scrolled out of sight.

The rest of this section is how it was in October, before any of it.

## Is every application scriptable? Half, in October.

**What is true today.** Every window the UI kit makes publishes itself at
`/Running/<name>` and answers reads and writes there like files - `title`,
`x`, `y`, `width`, `height` - with nothing written by its author
(`ui.lua`, `window:publish`; `docs/beos.md`, "a scripting architecture, not
a scripting solution"). `cat /Running/gallery/title` works. The Deskbar and
Music publish a few properties of their own, and nothing else does.

**What is not.** A button cannot be pressed from a script, nor a menu item
chosen, nor a row in a list clicked, nor a field typed into. The suites and
the Mac's VNC tool do those by moving a pointer to a place on the screen -
which works for a test, and is no foundation for a person's automation: a
window moved, a different size, a list scrolled, and the click lands on
something else.

**So the first piece is the kit's, and it is the larger idea.** BeOS made
every application scriptable because every application was built from the
same kits, which named their parts - "the Save item of the File menu",
"the selected row" - and answered messages about them. Kosmos has the same
position: every window is a tree of the kit's views. If the kit publishes
**every control by name** - its label, where it sits in the tree, what it
can be asked to do - then every application is scriptable the day it is
written, and Automations is the first program that uses it, not the only
one: the IDE, a Terminal, `make test` and an AI agent driving Kosmos all
want the same door.

## What a person can do

- **See their automations** in a list: each one's name, what starts it, when
  it last ran and whether that went well, and a switch to turn it off.
- **Make one** from a trigger and a list of steps, chosen from menus - never
  typed as code - each step a card that says in a sentence what it does.
- **Triggers** - what starts it:
  - at a time, on chosen days, or every so many minutes or hours;
  - when Kosmos starts;
  - when a file appears in, or changes in, a folder;
  - when a drive or a stick appears, by its name;
  - when a mail arrives, from someone or with words in its subject;
  - when a message in Chat mentions me, on a network or in a channel
    (`irc.md` C7);
  - by hand: a button in the window, an icon in the Deskbar's Automations
    menu, or a key in Shortcuts.
- **Steps** - what it does:
  - **open** an application, or a file with its application;
  - **press**, **choose**, **type into** or **read** a control in an open
    application - picked from that application's published controls, so
    "Mail - Send", never a place on the screen;
  - **send a mail**, through Mail's account and Outbox;
  - **post to a channel** in Chat, or to a person, through `chatd`
    (`irc.md` C7);
  - **check a web page**: fetch it, and go on only if it has - or has stopped
    having - some words, or has changed since last time;
  - **copy** or **move** files, to a folder, a drive or a share;
  - **notify**: a banner, with what the earlier steps found;
  - **wait** a while, or until an application is open;
  - **run** a Lua program or one of Kosmos's programs;
  - **stop unless** something is true - the only branch, to keep a list a
    list.
- **Pass what a step found to the next**: a page's title, a file's name, a
  mail's sender - named and offered in the next step's menus as `{page
  title}`, `{file}`.
- **Run it now** and watch each step light as it runs.
- **See its history**: every run, each step's outcome and how long it took,
  and the reason for any that failed, in words.
- **Keep them as files** in `/Home/Automations`, one each, which Tracker
  shows and a double-click runs, and which can be copied to another machine.
- **Write one as a Lua script** instead of cards - Diego, 12 October 2026,
  agreeing the design: "I would add is a way to script those automations
  via Lua scripts as well ... like we do with Cafesa 3D, which we have like
  a design, but also you can actually do that by script", "a script that
  automates things and a script that you can use to open programs, click
  buttons, open menus". The editor has **Steps** and **Script**; a script is
  run on a trigger like any other automation, with the same history.
- **Turn cards into a script** - "Copy as script" writes the Lua the cards
  were doing, so an automation can start as cards and grow into code.
- **Drive Kosmos from any Lua program**: the same verbs, `use`d by a program
  at the prompt, the IDE or a test, to open applications, press buttons and
  choose menu items.

## What it is made of

**The application is the thinnest layer there is** (`CLAUDE.md`): it shows
and edits automations. Running them belongs to a process that is there
whether the window is open or not, and every verb a step uses belongs to
something another program could use.

| Piece | Supplied by | New or as it is |
|---|---|---|
| The window, the list, the cards, the menus | the UI kit | as it is |
| **Every control published by name** - `press`, `choose`, `type`, `read` | **the UI kit** (`ui.lua`), at `/Running/<app>/controls/...`, a name from the control's label and its place in the window | **new, and the larger part**: every application scriptable without its author writing anything |
| **The verbs** - open, press, mail, fetch, copy, notify, wait, run | **a library**, `automate.lua`: each verb a function taking a table and returning what it found, used by the runner, the window's "Run now", the IDE and any program | **new**, mostly calls into what exists |
| Opening an application | the window manager's `launch`, as `open` asks it | as it is |
| Sending a mail | the Outbox and `maild` | **moved**: the Outbox writing comes out of Mail's compose window into a library both use (`mailout.lua`) - not copied |
| Checking a web page | `http.lua` | as it is |
| Copying and moving | `files.copy`, `files.move` | as it is |
| A banner | `notify.lua`, `/Notifications` | as it is |
| **A script's editor** | the IDE's editor (`ui.editor`), Lua's colours, errors by line | as it is |
| **A script run on its own** | `autod` starting a process with the script and `auto`, as the IDE's Run starts one | new, in `autod` |
| **Running them on their triggers** | **`autod`**, a background program the desktop starts, as it starts `maild`: reads `/Home/Automations`, waits on every trigger at once, runs each automation's steps, writes its history | **new** |
| A file appearing or a drive arriving | `autod` looking every few seconds at the folder's listing and at `/Drives` - a small cost, and nothing new in a server | new, in `autod` |
| A mail arriving | `maild`, telling `autod` - its `/Running/maild` name gains one request, "tell me what arrives" | **new**, small |
| At a time | the scheduler's clock, `sys.sleep` until the next | as it is |
| An automation's file | `/Home/Automations/<name>.automation`, a table in text - its trigger, its steps, nothing executable | **new**, and a file type Tracker knows |

**Asked, not polled where a server can tell**: a mail's arrival is told to
`autod`; a folder or a drive is looked at, because nothing in the file
system can say "this changed" today and adding that to every filesystem
server is a project of its own, written down rather than started here.

**C or Lua.** Lua, all of it. Nothing here is a loop over bytes or sits on a
frame's or a period's deadline: an automation runs a few steps a minute at
most. The one cost worth watching is `autod` looking at folders - a listing
every few seconds - and that is a number to measure on the M700, not a
reason for C.

## Scripts

A script is the same automation written as Lua, and it calls the same verbs
the cards do - the cards are a script whose lines are chosen from menus:

```lua
-- Good morning, as a script.
return automation {
  when = auto.at("8:00", { "mon", "tue", "wed", "thu", "fri" }),

  run = function()
    local mail = auto.open("Mail")
    mail:press("Get Mail")

    local page = auto.check("https://kosmos-os.org/builds", { has = "-stable" })
    if not page then return end              -- "stop unless", in Lua

    mail:menu("Message", "New Message")
    mail:type("To", "dcibils@gmail.com")
    mail:type("Subject", "A stable build: " .. page.title)
    mail:press("Send")

    auto.notify("Good morning - " .. page.title)
  end,
}
```

- **What a script is handed**: `auto` - its verbs and the applications it
  opens or finds (`auto.open`, `auto.app`), each with `press`, `menu`,
  `type`, `choose` and `read` on its published controls - and Lua's own
  `string`, `table` and `math`. Not `fs`, `sys` or `use`: as a Cafesa3D
  script is handed the scene and nothing else (`roadmap.md`, Cafesa3D
  scripting), what it was not handed it cannot reach. A step that copies a
  file goes through `auto.copy`, which is what lets the history say what a
  script did and the consent step mean something.
- **Each run is a process of its own**, started by `autod` with the script
  and `auto`: a script that loops for ever or faults ends itself and is
  written in the history with its line, and `autod` and every other
  automation go on.
- **Errors come back with their line**, in the history and under the editor,
  as the IDE shows them.
- **Copy as script**: every card is one line of a script, so the cards can
  always be written as one; a script cannot always be shown as cards - a
  loop has no card - so the editor shows a script as a script from then on.
- **The same verbs outside an automation**: `use("/Kosmos/Libraries/
  automate.lua")` in a program gives the same `auto`, with the program's
  own powers beside it - so a program at the prompt, the IDE's console or a
  suite can open Mail and press Send by name. A program pressing another
  application's controls asks as an automation does, the first time.

## Publishing every control

### How a control is named

Diego, 12 October 2026: "How are ui kit elements addressed in Lua
automations?" **By what a person sees, never by where it is on the
screen**, in three levels:

**1. The application, by its name in `/Running`.** A window registers under
its title, and a second window of the same application under the same name
and a number, as `/Running` already does (`wm`, `wm2`):

```lua
local mail  = auto.app("Mail")                      -- the first Mail window
local notes = auto.app("Text Editor", { file = "Notes.md" })  -- one of several
auto.windows("Text Editor")                         -- every one, with its title
```

**2. A control, by its kind and its label**, as a path under the window:

| Control | Its address | What it can be asked |
|---|---|---|
| a button | `button/Send` - its words | `press` |
| an icon button | `button/more` - its icon's name, or the name the application gave it | `press` |
| a menu item | `menu/Message/Reply`; the dots' menu is `menu/more/Bytes a second` | `press` |
| a field | `field/To` - the label beside it, or its placeholder | `read`, `type` |
| a list | `list/Messages`; a row `list/Messages/3`, or the row whose text matches | `read`, `choose`, `press` (a double-click) |
| a tab, a segment | `tab/Rendered`, `segment/Markdown` | `choose`, `read` |
| a switch, a checkbox | `switch/Wi-Fi`, `checkbox/Remember` | `read`, `set` |
| a dropdown | `dropdown/Theme`, chosen by an item's words | `read`, `choose` |
| a slider | `slider/Volume`, a number | `read`, `set` |

**3. When two controls would share an address**, the card or group around
them names them apart - `Network/field/Address` and `Proxy/field/Address`,
by their cards' headings - and only if that is still not enough, the order
they are read in: `button/OK#2`. An open sheet's are
read before its window's, so `button/OK` is the sheet's. **An application may name a control
itself** (`name = "Get Mail"` in its spec), and that name wins over its
words: it stays the same when the words change, which an address an
automation depends on should.

**In a script, the label alone is enough when it is unambiguous**:

```lua
mail:press("Send")                       -- the one control labelled Send
mail:press("button/Send")                -- the same, said exactly
mail:menu("Message", "Reply")            -- menu/Message/Reply
mail:type("To", "dcibils@gmail.com")     -- field/To
mail:choose("Messages", { from = "Ana" })  -- the first row whose From is Ana
local rows = mail:read("Messages")       -- the rows, as a table of tables
```

and a label that names two controls is refused with both addresses, so the
script is told how to say which rather than pressing one at random.
The one exception is a tool and its own row in ⋮, which since the
guidelines (`hig.md` 4.2) every tool has: those are one command, and the
label means the tool - `mail:press("New Message")` presses the button, and
`menu/more/New Message` names the row (0.12.234).

**Finding the addresses.** `mail:controls()` lists them; `ls
/Running/mail/controls` at the prompt does the same; and the window's
controls picker shows them by window part (`automations.html`). A later
step could let a person point at any control - a key held while hovering -
and see its address, as a browser's inspector does.

**Timing.** A press is answered when the control's own handler has run, so
the next line sees its result. A control not there yet - a window still
opening, a dialog not shown - is waited for up to a few seconds
(`mail:wait("button/Send")` says how long), and a disabled control refuses
with "disabled" rather than doing nothing.

Each answers what it can be asked: `read` says what it shows; `write`
types into a field or chooses a row; `press` - a new request on the same
name - presses a button or chooses a menu item, **exactly as a click
would**: the same handler, the same instant feedback, so an automation can
do nothing a person could not. A control with no label is named by its kind
and place (`button 3 of the header`), and an application may give one a
name of its own, as it may give its window a title.

**Who may press them.** Today any process may write a window's title. A
control that sends mail is not a title, and *what you were not handed, you
cannot reach* is the rule this system keeps. So pressing and typing need
the capability to the application's `/Running` name, which `autod` holds
because the person gave it: **the first time an automation would press a
control in an application, Kosmos asks** - "Let Automations use Mail?" -
and remembers the answer, the consent step `roadmap.md` already wants for
launchers. Reading stays open, as it is today.

## The busiest path

**A trigger firing**: `autod` wakes - at a time, or from a listing that
changed, or told by `maild` - reads nothing from disk it has not already
read, and runs the steps in turn, each a call into `automate.lua`, writing
one line of history a step. A press is one message to the application,
answered when its handler has run. Nothing here is on anybody's frame.

**`autod` idle**: asleep until the nearest time, and looking at the folders
and drives it was asked to watch every five seconds - a listing each. Ten
automations watching folders is ten listings every five seconds, which is
nothing beside a Tracker window that is open.

## Steps

1. **A1 - every control published**: the kit names buttons, menu items,
   fields and lists and answers `read`, `write` and `press` at
   `/Running/<app>/controls`; a guest suite presses Calculator's buttons and
   reads its display, and chooses a Text Editor menu item, by name. The
   largest step, and useful the day it lands without Automations.
   **Built 0.11.218** (`testing.md` 18.613): `window:controls()` and
   `window:control_reply()` in `ui.lua`; buttons, checkboxes, switches,
   dropdowns, fields, segments, tabs, sliders, a menubar's items and an
   icon button's own `menu` (the dots' menu, `menu/more/...`) describe
   themselves; a view an application drew itself says `control`, `label`
   and `read` or `press` - Calculator's keys and display. Two of one
   address are told apart by `#2`; the cards' names (`Network/field/...`)
   are not built.
2. **A2 - the verbs**: `automate.lua`, and `mailout.lua` moved out of Mail;
   a program, `automate`, runs one step at the prompt.
   **Built 0.11.220** (`testing.md` 18.615): `automate.lua` - `open`
   (by the name an application declares, `kosmos: name Calculator`, or a
   program's path; found when it is open), `app`, `windows`, `wait_for`,
   and on an application `press`, `menu`, `read`, `type`, `set`, `choose`,
   `wait`, `controls`; `mail`, `check` (`has`, `lacks`, `changed`), `copy`,
   `move`, `notify`, `wait`, `run`. A label alone when one control has it,
   refused with every address when two do. `mailout.lua` is the Outbox's
   one door, which the composer now writes through. **Two things the kit
   did not do and does now**: a window's controls come a page at a time
   (`addresses`), since a message is 2048 bytes; and a window that runs
   its own loop - Mail, Groove, Cafesa3D - answers its `/Running` name in
   every `wmproto.poll`, where before a request to it waited for good.
   **Not yet**: a window that draws its own controls - Mail's buttons are
   pixels - publishes none until it names them, as Calculator's keys do;
   that is a step of its own before `mail:press("Send")` works.
   **A1b, a window that draws itself names its controls** - begun 0.11.221
   with Mail (`win:publish_controls`; `roadmap.md`): its header, the dots'
   menu and its search. **Done for every window by the kit in 0.12.442**
   (`testing.md` 18.1342): what a window draws is published by its words.
   `publish_controls` stays for a name better than the words drawn.
3. **A3 - `autod`**: triggers, history, `/Home/Automations`; started by the
   desktop.
   **Built 0.11.223** (`testing.md` 18.618): `automations.lua` - the file
   (a table: `name`, `on`, `when = { kind = at | every | start | folder |
   drive | hand, ... }`, `steps` of `{ verb = ..., ... }`), checked in
   words; when each fires next; `{name}` filled from what earlier steps
   found; the run and its history (`/Home/Automations/History/<name>`, the
   last fifty). `autod` - started at login when there is an automation -
   sleeps until the nearest time, looks at folders and drives every five
   seconds, a mail arriving as `maild` writes it down (0.11.226; pulses
   will replace the file, `roadmap.md`), answers `run`, `status` and
   `reload` at `/Running/autod`
   between steps, and says a failure once. `automate automation <name>` and
   `automate automations`.
4. **A4 - the window**: as drawn - the list, the editor, the controls
   picker, the history.
   **Built 0.11.224** (`testing.md` 18.619): `Automations` in
   `/Kosmos/Apps` - the list grouped by what starts each, with how its last
   run went and a switch; the chosen one's When card and its steps as
   cards, their words in boxes; Run now through `autod`, the running step
   lit and each card's time and outcome after; + New, Change (the
   trigger's sheet), Add a step (a verb, then its words' sheet, with Pick
   for an open application's controls), History, Rename, Duplicate,
   Delete. The window publishes its own rows, switches, steps and verbs,
   so it is driven by name as everything else is. **Not yet**: the Script
   side (A6), consent (A5), and a step's boxes edited one at a time - a
   press on a card opens all of its words in one sheet.
   **Chat's two, C7** (`irc.md`; written 3 December, not yet run in a
   guest): the step `post` - `network`, `channel`, `text`, handed to
   `chatd` as `input` - and the trigger `mention` - `network` and
   `channel`, finding `{sender}`, `{text}`, `{network}` and
   `{conversation}` - which `autod` hears as it hears mail: watching
   `chatd` by pulse, renewed on the five-second look, and asking `since`
   when pulsed. In the window as *Post to a channel* and *When a message
   mentions me*; `x86-automations` holds both against an IRC server on
   the Mac.
5. **A5 - consent**: the first press in an application asks, and remembers.
   **Built 0.12.444** (`testing.md` 18.1344), `user/lib/wm/consent.lua`:
   - **a window asks before it does as it is told.** A `press`, `write`,
     `click`, `keys` or `close` under `controls` is put to the window manager
     with the process it came from, as the kernel says it (`SYS_SENDER`).
     Reading and listing stay open. An application's own properties,
     `/Running/Deskbar/size` and the like, are not covered;
   - **who is behind it** is found by following who started whom: `autod` is
     *Automations*, and a program from outside `/Kosmos` is itself, wherever
     in the chain it stands. So one that starts `automate` to press for it is
     the one asked about. A program started through the window manager keeps
     who asked for it. A chain broken by a process that has ended is refused;
   - with neither in the chain it is the person: `automate` at a prompt, the
     launcher pad, the system's own applications. Those are not asked about;
   - **the question** (`allowdrive.lua`) is the one drawn, one at a time, and
     says what is about to be pressed. The caller is told to try again and
     does so for a minute, `autod` answering others meanwhile. Only the
     sheet's own process can answer, and nothing may press its buttons;
   - **both answers are kept**, in `/Answers/automation` (0.12.574), and are
     switches on Preferences' new **Automation** page. *Don't Allow* fails
     the step with that said. A sheet closed without an answer counts as no
     for ten seconds, and is asked again after.

   This replaced the design of the same day, a key for each window lent
   through a door: the kernel already says who is asking, so there was
   nothing to hand out. **What it does not hold against**: a program that can
   write in `/Home` can write its own yes in that file, until each program
   has its own folders (`confine.md`); and one allowed to use Preferences can
   turn on the rest.
6. **A6 - scripts**: built in 0.12.445 (`testing.md` 18.1345). The library is
   `autoscript.lua`, and `autod` starts `/Kosmos/Programs/autoscript.lua` for
   each run. An automation that is a script keeps its text in the same file,
   under `script`, with the trigger the text named when it was last kept.
   - **Steps shown as a script are read only**, with **Edit as Script** to
     make them one. It asks first, because a script cannot go back to steps.
   - **What the page has and the window differs in**: the list of automations
     stays on the left beside a script, where the page gives the script the
     whole window; and the name is over the text rather than in the header.
   - **A verb that fails stops the script** with its line; `pcall` catches it.
     `auto.check` answers nil and why when the page lacks the words.
   - **A script is stopped after a thousand million Lua instructions.** Waiting
     costs none, so one that waits may run for days. Turning an automation off
     or deleting it ends its script.
   - Scripts run beside each other and beside the steps of another automation.
     One already running is not started again.
   - Lesson 16 of the IDE's tutorial teaches both ways, a program and a script.

## For Diego to decide

- **The name of the background program** - `autod` here, by `maild`'s
  pattern.
- **Watching folders by looking every five seconds**, or a change
  notification in the filesystem servers first - the second is right and
  is a project of its own.
- **Recording**: an automation made by watching a person do it, as macOS's
  Automator had - every control a person presses becomes a step. A1 makes it
  possible; it is not in A1-A5.
- **Whether an automation may run while nobody is signed in** - today there
  is one person and the question does not arise.
