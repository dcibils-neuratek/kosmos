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

`01-what-kosmos-is.md` and `02-thirty-years-of-notes.md` are the sources
of `design/why.html` and `design/notes.html`. `logbook.md` stays Markdown:
it is the running record the pages draw on, not a page.

## Every page

**Written as a person writes** (Diego, 29 November, on the Prologue: "i dont like phrases like \"One subject, not two\" that say something and then \"not\" something else", "the wriging needs to be more personal and less AI"). No "X, not Y", "X rather than Y" or "not X but Y"; no aphorism to close a paragraph, no triplet for rhythm, no sentence that repeats the one before as a moral. Say what a thing is, plainly; in Diego's own pages, in the first person, and never with a memory he has not told.

**Plain headings, plain expressions, and the humanizer** (Diego, the same day: "i dont really say things like 'The machine with its lid off'", "i am worried those titles and expressions sound very AI", "nobody wants to read AI text"). A heading names its subject - "Unix", "Scheduling" - with no metaphor and no tagline after a colon; an expression is one a person would say out loud. Every page is written or revised through `.claude/skills/humanizer/SKILL.md`.

**Kosmos is never made smaller than it is** (Diego, 29 November: "we cant say that it runs on 5 machines!", "just say it targets arm and x86-64 architectures", "make sure we dont minimizse the capabilites of kosmos by saying it just runs on my thinkpad and m700! it will run in many other systems!"). Kosmos targets two 64-bit architectures, AArch64 and x86-64; the PC side is written for the PC as a standard. The ThinkPad, the M700 and the Mac Pro are where it is developed and tested, or where a number was measured, never the list of what it runs on.

**A little humour, never much** (Diego, 29 November: "i love to read books that add some jokes or funny anecdotes or realizations", "I use irony myself a lot", "do not abuse with them"). Dry irony aimed at history, the industry or the author, one or two on a page at most and many pages with none; never at a person, never an anecdote nobody told, never a joke that bends a fact.

**Games and other people's work are never said to come with Kosmos** (Diego, 29 November: "i dont think we can say doom or snes or quake are bundled in kosmos as they have copyrights from their owners!"). Kosmos has ports of Doom's and Quake's engines, which id released as free software, and a Super Nintendo emulator; the games' data - a WAD, a pak, a ROM - is the reader's own copy, or a shareware episode its owner let people share.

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
  describes what was intended rather than what is built has failed; what is
  not built yet is said to be not built yet.
- **Plain English**, active voice, short paragraphs. No marketing.

## Figures

**Every picture is a `<figure>` with alt text and a `<figcaption>`** saying
what it shows and when, and its path is relative (`../images/...`). A
diagram of Kosmos's own is drawn in the page as inline SVG inside
`<figure class="diagram"><div class="frame">`, with a `<title>` and a
`<desc>`, using `book.css`'s diagram classes (`.app`, `.lib`, `.kit`,
`.srv`, `.neb`, `.low` for the layers; `.t`, `.m`, `.f`, `.h` for text) and
never a colour of its own. Every box in one is checked against the code. A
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
example that cannot run in QEMU - it needs the M700's GPU, a USB stick, a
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
