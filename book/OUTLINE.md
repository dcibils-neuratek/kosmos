# The Kosmos Book - how it is written

**The book is HTML, read in JetSki** (Diego, 29 November 2026: "remember
you need to write the manual in html so i can open it in jetski", "the
kosmos book (like we discussed about the Be Book) as an html-based book
that explains the entire operating system"). This file said the book was
Markdown chapters composed into one PDF, in the order a reader goes from
front to back. That was a book about how Kosmos was built; what is wanted
is the Be Book's: by area, each page readable on its own, for using the
system, programming it, and understanding it.

`index.html` is the contents and the list of pages. A page that the
contents do not reach does not exist, and the book's check says so.

The image carries this folder as `/Kosmos/Documentation/book/`
(`IMAGE_DOCS` in the Makefile), and the menu's *The Kosmos Book* opens
`index.html` in JetSki. On the Mac, open `book/index.html` in any browser.

## Where the pages are

```
book/index.html            the contents
book/glance.html           Kosmos at a glance: one page at the root, with a
                           contents section of its own between the Prologue
                           and Using
book/book.css              the one stylesheet; no page has a style of its own
book/using/                Using Kosmos
book/programming/          Programming Kosmos
book/kits/                 one page per kit, and index.html listing them
book/system/               How Kosmos works
book/design/               Design
book/appendix/             glossary, keys, numbers
book/images/               pictures, named for the page or subject: PNG for
                           diagrams, JPEG for pictures of the screen; the
                           whole folder under about 12 MB, since the image
                           carries it
```

`01-what-kosmos-is.md` and `02-thirty-years-of-notes.md` were the sources
of two early Design pages, *What Kosmos is* and *Notes on other operating
systems*, which were taken apart on 29 November 2026 (below); they are kept
as sources and are not pages. `logbook.md` stays Markdown: it is the
running record the pages draw on, not a page.

### One home for each subject

**Nothing is told twice** (Diego, 29 November 2026, on the old
`design/why.html`: "sounds repetitive as we already say the lua thing and
why in previous pages"). Each subject has one page that tells it in full;
every other page that needs it says a sentence and links there. A page that
finds itself retelling a story with its numbers - the audio server's
garbage, the Ethernet driver that blanked the Deskbar, the two clocks - is
the place to cut, not to copy.

| Subject | Its one home |
|---|---|
| Diego's story, why Kosmos exists, no users and no deadline, what Kosmos aims at (the four goals, media) | `prologue/why-my-own.html` |
| The history of other systems (Unix, Mach, QNX, NT, OS/2, BeOS, Plan 9, IRIX) | the Prologue's pages |
| Who the book is for, what Kosmos is not, the checkable goal | `index.html`'s front text |
| Running Kosmos: QEMU on both architectures, a USB stick for a PC, network boot, the first boot, installed applications | `using/running.html`, the first page of Using; other pages say a sentence and link there |
| What you see on the screen | `using/desktop.html` |
| The three names, what a microkernel is here and what it costs | `system/architecture.html` |
| One protocol for every resource, what a process can see (`hello`) | `system/namespace.html` |
| Every server, the protocol (call/receive/reply, declared shapes, regions, pulses), restarting | `system/servers.html`, *Servers and protocols* |
| Writing a server, step by step | `programming/servers.html`, between *C* and *Drivers*; `system/servers.html#writing` keeps a paragraph and a link |
| The three names, the four layers and six words, told in a sentence each | `glance.html`, *Kosmos at a glance*: a summary only, every entry links to its home |
| Each principle, with the measurement or failed attempt behind it; the two clocks (`#clocks`), declared shapes and the tables thesis (`#shapes`), control by message (`#regions`), not waiting (`#waiting`) | `design/principles.html` |
| Why Lua and where C, collector pauses, hot reload, the namespace as a kit, LuaJIT, Rust | `design/lua-and-c.html` |
| What Kosmos took from each system and what it left out | `design/lineage.html`, *Where the ideas came from* |
| The design's history by theme, without retelling a principle | `design/decisions.html` |
| The Lua language itself, and what Kosmos leaves out of it | `programming/lua.html` |

Astra is the only desktop since 29 November 2026: Pewter and Starlight were
removed, and Starlight is one of Astra's looks (`user/lib/themes.lua`). A
page that describes a desktop chooser, a menu-bar desktop or a choice of
desktops is out of date.

## Every page

**Written as a person writes** (Diego, 29 November, on the Prologue: "i dont like phrases like \"One subject, not two\" that say something and then \"not\" something else", "the wriging needs to be more personal and less AI"). No "X, not Y", "X rather than Y" or "not X but Y"; no aphorism to close a paragraph, no triplet for rhythm, no sentence that repeats the one before as a moral. Say what a thing is, plainly; in Diego's own pages, in the first person, and never with a memory he has not told.

**Plain headings, plain expressions, and the humanizer** (Diego, the same day: "i dont really say things like 'The machine with its lid off'", "i am worried those titles and expressions sound very AI", "nobody wants to read AI text"). A heading names its subject - "Unix", "Scheduling" - with no metaphor and no tagline after a colon; an expression is one a person would say out loud. Every page is written or revised through `.claude/skills/humanizer/SKILL.md`.

**Kosmos is never made smaller than it is** (Diego, 29 November: "we cant say that it runs on 5 machines!", "just say it targets arm and x86-64 architectures", "make sure we dont minimizse the capabilites of kosmos by saying it just runs on my thinkpad and m700! it will run in many other systems!"). Kosmos targets two 64-bit architectures, AArch64 and x86-64; the PC side is written for the PC as a standard. The ThinkPad, the M700 and the Mac Pro are where it is developed and tested, or where a number was measured, never the list of what it runs on.

- Diego, 29 November, later: "we agreed that we are not going to write things that specify qemu or thinkpad machines or any other specific devices, we need to be broad and talk about architectures not specific machines unless we need to write about a scenario or an example". So a page names architectures (AArch64, x86-64) and hardware classes (Intel Gen9 GPUs, Intel I219 Ethernet, HD Audio codecs, xHCI USB, a UEFI PC, a Broadcom BCM57762); a sentence about what Kosmos is, supports, has or does never names a machine. It is written around the architecture, the device class or the general case: a machine with no disk, a machine with one processor, a virtual machine.
- Diego, 30 November, flagging a "Try it" box that still read "A machine under QEMU with no disk has its /Home in memory": the fact is about a machine with no disk, and QEMU has nothing to do with it. **"Try it" boxes, notes and explanations are not exceptions.** A named machine (the ThinkPad T14, the ThinkCentre M700, the Mac Pro 2013, the Raspberry Pi 5 as "the target") stays only inside a measurement, better still naming its hardware ("on an Intel Core i5-6500"), or inside a story clearly told as one, such as the Prologue's account of the machines Kosmos was built on.
- **QEMU is named on two pages only**: `using/running.html` and `programming/testing.html`, whose subject is how to run and test Kosmos, and there only in the instructions, never in a claim about what Kosmos supports. Elsewhere a page says "a virtual machine", "an emulated processor" or "a machine with no disk", and links to *Running Kosmos* for the commands.

**A little humour, never much** (Diego, 29 November: "i love to read books that add some jokes or funny anecdotes or realizations", "I use irony myself a lot", "do not abuse with them"). Dry irony aimed at history, the industry or the author, one or two on a page at most and many pages with none; never at a person, never an anecdote nobody told, never a joke that bends a fact.

**Games and other people's work are never said to come with Kosmos** (Diego, 29 November: "i dont think we can say doom or snes or quake are bundled in kosmos as they have copyrights from their owners!"). Kosmos has ports of Doom's and Quake's engines, which id released as free software, and a Super Nintendo emulator; the games' data - a WAD, a pak, a ROM - is the reader's own copy, or a shareware episode its owner let people share.

**The book states decisions and their reasons; it does not reproduce the conversations they came from** (Diego, 29 November, on `design/decisions.html`: "i dont want to show so much internal conversation with claude in the book", "there is no need to show that level of detail"). Outside the Prologue and *About the author*, a page does not quote chat messages, say who asked, chose or agreed, or describe sessions, lanes, gates as somebody's workflow, or anything "for Diego to decide". What was decided, the month, and the technical reason are written plainly in the third person; where the only reason is the author's preference, the page says "the author chose" and does not quote him. A message with typos is never quoted.

- What stays, and is sharpened, is the engineering story (Diego: "what i do like is that we show how we decided things by measuring and trying ideas that didnt work", "that shows human criteria", "and critical thinking"). Decisions are shown through measurements and failed attempts: a plausible explanation that a measurement proved wrong, a principle questioned and changed with its reason, a number that settled an argument, a cost admitted. Where a passage mixes the two, the experiment and its result stay and only the who-said-what goes. Where a source document holds the reasoning or the failed attempt behind a result, the page keeps it; nothing is invented.
- **Only what is built is written** (Diego, 29 November: "things that are not agreed should not be written yet"; and 30 November, below). Something only analysed, explored, proposed or waiting for a decision (Android, the Graph Kit, writing to a stick, Corona and the like) is left out, and since 30 November so is anything agreed and not built, the login included. `CLAUDE.md`'s list of documents and `docs/roadmap.md` say which is which.

**Nothing pending, nothing time-sensitive** (Diego, 30 November: "we agreed on not talking about whats pending and else in the book. this will be printed so we cant talk about things that are pending or to be done as they will be for sure done and the book will become obsolete if it says things that are time-sensitive"). He flagged *The architecture*'s "What is not done yet" (drivers still in Nebula, no `hal/` for the Pi 5, sixteen interrupt lines "still compiled in").
- No section of pending work: "What is not done yet", "Not yet", "Not built yet", "Still to do", "What comes next", "What is planned", open questions, roadmap lists, steps of unbuilt work (L4, U2 and the like). A section that held only that goes, with any link to it.
- No "yet", "still", "for now", "today", "at the moment", "currently", "next", "will", "planned", "is being worked on", "not built", and no "since November 2026" or a version number standing for the present. A page describes what Kosmos is and does. A fact that holds until something is built is stated as how that part works ("NVMe is driven from the kernel"), or dropped when it only makes sense as a to-do. An unbuilt feature is not described at all.
- History keeps its dates: "in October 2026 every window began drawing itself" is a record; "since October 2026" is a claim about now. The Prologue's "today" means the industry's present, and stays.

**A printed book** (Diego, 30 November: "remember the book is a printed on paper book"). The HTML is the source, and every sentence must also work on paper.
- No "click the link", "follow the link", "hover", "scroll", "this page" in a web sense: a page is "this chapter", and a cross-reference names the chapter or section in words ("the chapter *The boot*", "*Running Kosmos* has the commands"), so it reads without the link. The `<a>` stays.
- Nothing carried by colour alone, by animation or by an interactive widget. A figure's red line is also named in words ("the red line of system calls", "step 2, in red"), and numbered where it can be.
- No "today", "this week", "as of this writing", "the latest version", or a date used as the present.

**The book is light, always** (Diego, 29 November: "its a book", "should be light themed"). `book.css` has no dark theme and sets `color-scheme: light`; a page never adds one, and code sits in pale panels rather than dark ones.

```html
<!DOCTYPE html>
<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>The shell - The Kosmos Book</title>
<link rel="stylesheet" href="../book.css">
</head>
<body>
<nav class="trail"><a href="../index.html">The Kosmos Book</a>
  <span>Using Kosmos</span>
  <a class="next" href="automations.html">Next: Automations</a></nav>

<p class="part">Using Kosmos</p>
<h1>The shell</h1>
<p class="lead">One or two sentences: what this page lets you do.</p>

...

<nav class="trail foot"><a href="../index.html">Contents</a>
  <a href="desktop.html">Previous: The desktop</a>
  <a class="next" href="automations.html">Next: Automations</a></nav>
</body>
</html>
```

- **Previous and Next follow the contents' order** within a part; the first
  page of a part has no Previous, the last no Next.
- **The words are the system's.** *Kosmos* the system, *Nebula* the kernel,
  *Astra* the desktop (`CLAUDE.md`). An *app* has a window, a *program*
  prints (`docs/glossary.md`); a *kit* is code you run, a *server* is
  someone you ask.
- **Written for the reader, not the tree.** `docs/` is for somebody about to
  change the code; this is for somebody learning the system. Name a file in
  the tree where it helps a programmer find more (`user/lib/ui.lua`), never
  as a substitute for explaining.
- **Every claim from the code**, read rather than remembered. A page that
  describes what was intended rather than what is built has failed, and
  what is not built is not described.
- **Plain English**, active voice, short paragraphs. No marketing.

## Figures

**Every picture is a `<figure>` with alt text and a `<figcaption>`** saying
what it shows and when, and its path is relative (`../images/...`). A
diagram of Kosmos's own is drawn in the page as inline SVG inside
`<figure class="diagram"><div class="frame">`, with a `<title>` and a
`<desc>`, using `book.css`'s diagram classes and never a colour of its own.
They draw in the manner of a technical drawing (Diego, 29 November 2026:
"draw new ones with a new style so they dont look like regular claude
drawings!"): black ink, square corners, `.box` for a part and `.box.k` for
the heavy one the figure is about, hatching from a `<pattern>` for a fill,
`.tint` on at most one thing, and the one red (`.cut`, `.wire-r`, `.r`) for
the privilege boundary or the path a message takes, so a figure prints in
black and white. Text is `.t` (a name, bold mono), `.m` (mono), `.n` (a note,
in the italic of the text face), `.f` (small), `.h` (tracked capitals) and
`.tag` (what a box is written in); a step the caption explains is a
`.co` circle with its number. The units are pixels at 680 wide, so the text
stays readable when the print edition shrinks a figure to the column. Every box in one is checked against the code. A
diagram copied from `docs/` is checked against its `.md` first and dated in
its caption; one that has stopped being true is left out. A screenshot is
taken from the newest `docs/screenshots/` or made fresh.

## Examples

Something to type at the prompt is a `pre.try`. Each line typed starts with
`kosmos> ` inside a `<kbd>`; what comes back follows, plain:

```html
<pre class="try" data-expect="4 lines|apple"><kbd>kosmos&gt; cd /Temporary</kbd>
/Temporary
<kbd>kosmos&gt; echo apple &gt; fruit.txt</kbd>
...
</pre>
```

**The book's suite types every `pre.try`**, a page's in the order they come
on one boot of the machine, and fails the page when anything in its
`data-expect` - substrings, separated by `|` - is not in what came back. So
`data-expect` names what is stable (a word, a count) and not what changes
from boot to boot (a process number, a time, a free-memory figure). An
example that cannot run in QEMU - it needs an Intel GPU, a USB stick, a
person at the screen - is a plain `pre`, never a `pre.try`.

Lua or C to read is a `pre.code`. A key is `<kbd>Super</kbd>`, a control's
name in a window is `<b>Save</b>`.

**Every kit, and every piece that deserves one, has a worked example**
(Diego, 29 November 2026: "every kit and every piece that deserves needs to
have an example written for the reader, i dont see an example in the gfx kit
page"). Not a line of each call: a complete short program a reader copies,
saves under `/Home` and runs with `./name.lua` - its `use(...)` line and
every call checked against the source - under an `h2` "An example", ahead of
the reference, with a sentence on what it does and what to look at. A
drawing kit's opens a window and draws; a byte kit's does its job on a real
file. Where the kit answers at a plain prompt, a `pre.try` as well.

## The checks

- **`book` (host)**: every page in `index.html` exists, every link inside
  the book resolves, every page has the licence line, the stylesheet and
  both trails, no page carries a `<style>`, and every kit in
  `user/kits/` that is not a test kit has a page in `kits/`.
- **`x86-book`**: every `pre.try`, typed, held to its `data-expect`; and
  JetSki opening `/Kosmos/Documentation/book/index.html`.
