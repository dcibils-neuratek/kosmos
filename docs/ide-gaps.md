<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos IDE - what it lacks for big Lua and C projects

Written on 1 December 2026, from reading the code. Diego, the same day:
"analyze kosmos ide and see all is missing to be a really powerful IDE
with lua and c compiling with big projects".

`docs/ide.md` (17 November, every recommendation agreed) is the plan for
the next IDE, and its steps I1 to I15 are about making *an app*: the
preview, the debugger, the profiler, packaging. None of I1-I15 is built
yet (`user/kits/inspect/` does not exist, nor do `luaindex.lua`,
`luafmt.lua`, `diff.lua` or `versions.lua`). This document asks a
different question: what breaks, or is missing, when a project has
hundreds of files and tens of thousands of lines of Lua and C. Where an
I-step already covers a gap, the gap says so, and the order at the end
merges the two.

Nothing here was run. Every claim is read from the source and cited by
file and line; the costs are worked out from the code and say so where
they are estimates.

---

## What exists today

### The pieces

| Piece | File | Lines |
|---|---|---|
| The application | `user/bin/apps/ide.lua` | 3,091 |
| The editor view | `ui.editor` in `user/lib/ui.lua` (from line 6866) | part of 11,459 |
| Text, caret, selection, undo | `user/lib/textbuf.lua` | 828 |
| Colouring | `user/lib/lualex.lua`, `user/lib/clex.lua` | 250, 219 |
| Checking | `user/lib/lint.lua` (Lua's parser and vendored luacheck) | 194 |
| Suggestions | `user/lib/libdoc.lua` (Lua), `user/lib/cdoc.lua` (C headers) | 235, - |
| Building C | `user/lib/tccbuild.lua`, the C Kit `user/kits/tcc/` | 130, ~980 |
| Names for addresses | the Debug Kit, `user/kits/debug/` | ~380 |
| Templates and examples | `user/templates/` (5), `user/examples/CubeC` | |
| Tests | `tools/run_ide.py` (643), `tools/test_textbuf.lua` (418), `tools/test_lint.lua` (127), suites `x86-ide`, `x86-editor`, `x86-tcc` | |

### Editing

- **Text is an array of Lua strings, one per line** (`textbuf.lua:35`
  `split`, `:57` `set`). Not a piece table or a rope. Every edit is one
  `replace` (`textbuf.lua:185`), which calls `splice` (`:152`).
- **What an edit costs.** `splice` removes lines with `table.remove`
  inside a loop (`:157`) and adds them with `table.insert` inside a loop
  (`:167`). Each of those shifts every line after it. So typing on one
  line is cheap, but pasting or deleting *k* lines in a file of *L* lines
  costs about *k* x *L* slot moves. Pasting 1,000 lines into the middle
  of `ui.lua` (11,459 lines) is about 5 to 6 million moves in the
  interpreter; at a guess 50-200 ms on the M700 (not measured). Undo and
  redo replay the same `splice`, so they cost the same.
- **Undo** is unlimited (`textbuf.lua:262`): every step keeps the removed
  and inserted strings forever, for as long as the file is open. Typing
  groups into steps of up to 32 characters (`GROUP_MOST`, `:32`).
- **One caret and one selection.** No multiple carets, no column
  (block) selection.
- **No horizontal scrolling and no wrapping.** A line longer than the
  view is cut at `columns` (`ui.lua:7298`); the part past the edge
  cannot be seen. Tabs inside a file are drawn as one cell (not
  verified on screen).
- **No folding, no bracket matching, no auto-closing of brackets or
  quotes, no minimap, no split view of one file.**
- **Colouring is incremental**: line states are cached and an edit
  forgets them from its first line (`ui.lua:7219-7232`). Drawing only
  lexes down to the last visible row, so the cost of a key is bounded by
  the screen, which is good. Jumping to the end of a large file lexes
  every line once.
- **Every file is read whole** with `fs.read` (`ide.lua:296`) and saved
  whole with `table.concat` (`textbuf.lua:69`, `ide.lua:378`). No size
  check on open.
- **No detection of a file changed on disk** by another program. No
  autosave and no recovery of unsaved buffers after a crash; only which
  files were open is remembered (`ide.lua:239`).
- **Find in the file**: plain text, case on or off (`textbuf.lua:737`).
  No regular expressions (Kosmos has Lua patterns only; `grep.lua`
  explains why) and no whole-word option. Replace one and replace all,
  one undo step (`textbuf.lua:812`).

### Project model

- **A project is a folder** and nothing more: no project file, no list of
  sources, no build settings. The tree is lazy (`ide.lua:407`).
- **Find a file** (Ctrl P) walks the project and three system folders on
  the first key, at most 6 deep and 3,000 files (`ide.lua:1957`,
  `:1980`). A larger project is cut off silently at 3,000.
- **Search in the project** (Ctrl Shift F, `ide.lua:2443`) walks the
  whole project and reads every file synchronously, in the IDE's own
  event loop, each time Enter is pressed. Plain text only, skips `build`
  and dot folders. There is **no replace across files**.
- **Outline** is a regular expression per line for `function` heads in
  Lua and a guess at C function heads (`ide.lua:496`). It is one file
  only.

### Lua

- **Run** (F5) starts the file in front as its own process, with the IDE
  serving its console (`ide.lua:1006`). A changed file is written to
  `/Home/.ide-run` and run from there; other changed files of the project
  are not, so a module the program `use()`s runs from its last save.
- **Errors**: the console text is matched for `path:line:` of *the file
  that was run* (`ide.lua:1148`). An error inside another project module
  is printed but not marked or jumped to. There is no stack trace.
- **Checking**: Lua's own parser 0.4 s after typing stops
  (`ide.lua:1365`, `:1415`), over the whole file each time; luacheck on
  open, save and F7 (`ide.lua:1435`), in the IDE's own process, so the
  window waits for it. luacheck sees one file; nothing checks names
  across files of a project.
- **Suggestions** after a name bound by `use`, after `win:`, and for
  `sys`, `fs`, `gfx` and kits (`libdoc.lua`). Not for the project's own
  modules, `self.`, parameters or table fields. No hover, no signature
  help.
- **No go to definition, no find references, no rename.** (`ide.md`
  I6.)
- **No debugger.** `debug` is absent from every process on purpose, and
  `lint.lua:39` says "no debugger yet". (`ide.md` I7, I8.)
- **No formatter.** (`ide.md` I2.)

### C

- **Build** (F6, `ide.lua:910`) compiles **every `.c` file at the top of
  the project folder** (`c_sources`, `ide.lua:869`) - not in subfolders -
  and links them with the whole userland in one object, `runtime.o`
  (`Makefile:5026`, "the 21 MB runtime"), into one image in `build/`.
- **Every build compiles every file and links everything again.** No
  object files are kept, so there is nothing incremental. TinyCC is
  fast, so this is fine at five files and becomes the cost at five
  hundred. The image (about 20 MB) is written whole every time; `tinycc.md`
  names that write as the slow step.
- **The build runs inside the IDE's process and event loop**
  (`tccbuild.build`, called from `ide.lua:921`), so the window does not
  answer while it builds. This breaks the system's own rule that nothing
  on the desktop waits.
- **Staleness looks at `.c` files only** (`stale`, `ide.lua:968`). A
  change to a header does not make Run rebuild, and Run saves changed
  `.c` editors but not `.h` ones (`ide.lua:992`). A project whose header
  changed can run an old image without saying so.
- **Include paths**: `/Home/Developer/include` and the source's own
  folder (`tccbuild.lua:94`). A project cannot add its own `-I`, its own
  defines except through `-- kosmos: define` lines in its Lua
  (`tccbuild.lua:33`), or its own libraries. No static libraries (`.a`)
  of the project's own, and no way to build several images from one
  project.
- **Options**: only `-nostdinc -nostdlib -static` and the link address
  (`tcc_kosmos.c:220`). No `-Wall`, no `-g`, no `-bcheck` (TinyCC's
  bounds checker).
- **Headers a C program can include** are TinyCC's, the libc's, Lua's,
  the protocol headers, `kosmos_window.h` and `kosmos_gl.h`
  (`Makefile:5049-5065`). The other kits are linked into `runtime.o` but
  have no header in the pack, so C reaches them through Lua.
- **Problems** come from TinyCC's error callback, split into file, line
  and text, listed and marked, the first one opened (`ide.lua:931-962`).
  This part is solid.
- **C suggestions**: names from the headers a file includes, read and
  cached by `cdoc.lua`, and struct fields after `.` and `->`
  (`ide.lua:1652-1825`). Recomputed on every edit for the file in front.
  No go to definition, no "go to header", no references.
- **No C debugger.** `ide.md` decides against stepping through C: Nebula
  has no way for one process to stop another and read its registers.
  The Debug Kit names a function from an address using `.symtab` only,
  with no file or line (`docs/debug.md`). Whether a TinyCC-linked image
  keeps a `.symtab` the Debug Kit can read was not checked.

### Everything else

- **Profiling**: none in the IDE. `profile` and `frames` exist as
  programs, and `profile`'s report is drawn on the Mac. (`ide.md` I9.)
- **Version control**: none. The Git client is on the roadmap
  (`roadmap.md`, 12 October), not designed. `ide.md` I13 plans a history
  of saves first.
- **Terminal**: none inside the IDE. The Console panel is the running
  program's console only.
- **Build system**: none beyond "every top-level `.c`". No build file, no
  targets, no tasks.
- **Documentation lookup**: the comment above a library's function, in
  suggestions. F1 opens the tutorial in JetSki.
- **Refactoring**: none.
- **Tests for a person's project**: none. (`ide.md` I12.)

---

## What is missing, by area

Size: **S** a few days, **M** one to two weeks, **L** more. "Kit" means
a new piece other applications use as well, per *kits supply, apps
orchestrate*.

### 1. Editor core and scale

**1a. A text store whose edits do not grow with the file.** *Why*: a
paste, a block delete, a replace-all and every undo of them are *O(k x L)*
today. At 10,000-line files this is the difference between instant and a
visible stall, and replace-all of a common name in a big file is
thousands of `replace` calls each shifting the table. *Supplied by*:
`textbuf.lua` grows - a single `table.move` per splice instead of a loop
of `table.remove`/`table.insert` takes it to *O(L)* per edit and is a
small change; a piece table or a gap buffer of lines in C would take it
to *O(k)*. Text Editor and Cafesa3D's Script panel share `textbuf`, so
all three gain. *Size*: S for `table.move`, M for a C line store.
*Depends on*: a measurement first (`ide.md` I1 already plans to measure
a key on `ui.lua`; add a 1,000-line paste and a replace-all).

**1b. Bounded undo memory.** *Why*: a long session on a big file keeps
every removed string. *Supplied by*: `textbuf.lua` - a byte budget for
the undo stack. *Size*: S.

**1c. Horizontal scrolling, or wrapping.** *Why*: C and generated code
have long lines; today their ends cannot be seen at all. *Supplied by*:
`ui.editor`. *Size*: S to M.

**1d. Multiple carets and column selection.** *Why*: the everyday tool
for editing many similar lines in large code. *Supplied by*: `textbuf`
(a list of carets, each edit applied back to front, already the shape
`replace_all` uses). *Size*: M.

**1e. Bracket matching, auto-closing, folding.** *Why*: navigating long
functions and nested tables. *Supplied by*: `ui.editor` over
`lualex`/`clex`, which already know strings and comments. *Size*: S for
matching, M for folding.

**1f. Split view and several views of one file.** *Why*: reading a
header beside its `.c`, or two places in one long file. *Supplied by*:
`ui.editor` with two views over one `textbuf`, and `ui.splitter`
(exists, unused; `ide.md` I1). *Size*: M.

**1g. Files changed on disk, autosave and recovery.** *Why*: with a
Git client, a build writing files, or Xavier editing, the editor must
notice. A crash today loses every unsaved change. *Supplied by*: pulses
(`docs/pulses.md`, built - Tracker is live on them) for change
notification; `/Home/.ide-run` style scratch copies for recovery.
*Size*: S to M.

**1h. Everything slow off the event loop.** *Why*: project search,
luacheck, the parse after a pause, and the C build all run in the IDE's
loop today, so the window stops while they work, and each grows with the
project. *Supplied by*: the pattern `ide.md` I1 picked for luacheck -
`lint --report` as a process of its own - applied to search and build
too: a `build` program (it exists as `tcc` at the prompt) and a search
program, each writing results the IDE reads when they finish. *Size*: M
in total. *Depends on*: nothing.

### 2. Project and build

**2a. A project file.** *Why*: a big project has subfolders of sources,
several images, its own include folders, defines, files to leave out,
and a run command. Today all of that is either impossible or read from
`-- kosmos:` lines in a Lua file. *Supplied by*: a declared, data-only
file (`project.lua` read as a table with no code allowed, as `ide.md`
plans for form files), read by a small library that `tcc` at the prompt
also reads, so the prompt and the IDE build the same way. *Size*: M.

**2b. Sources in subfolders, and include paths.** *Why*: no big C
project is flat. *Supplied by*: `tccbuild.lua` given a list from 2a;
the C Kit already takes `includes`. *Size*: S once 2a exists.

**2c. Incremental builds with dependency tracking.** *Why*: this is the
largest single cost for a big C project. Today 500 files means 500
compiles and one 21 MB link on every F6. *Supplied by*: the C Kit grows
"compile one file to an object in a region" (TinyCC does `-c` and `-MD`
natively, `TCC_OUTPUT_OBJ` and `tcc_set_options(s, "-MD")`), and a Lua
build library keeps each object and its dependency list in `build/`,
recompiling a `.c` only when it or a header it included is newer. The
link still reads `runtime.o` each time; see 2d. *Size*: M. *Depends
on*: 2a, 2b.

**2d. A cheaper link.** *Why*: every image links the whole userland
(`runtime.o`, 21 MB) and writes about 20 MB. For a project that changes
one file, the link and the write dominate. *Supplied by*: options worth
measuring first - keeping `runtime.o` mapped in a region between builds
(the IDE is a long-lived process), writing the image to `/Temporary`
for a run (`tinycc.md` question 4), or a smaller runtime archive so
TinyCC pulls only the objects used. *Size*: M. *Depends on*: a
measurement of where a build's time goes on the M700, by stage.

**2e. Headers in staleness, and the build off the event loop.** *Why*:
two defects today: a header change does not trigger a rebuild
(`ide.lua:968`), and the window freezes during a build. *Supplied by*:
2c's dependency lists fix the first; 1h's build program fixes the
second. Until then, a one-line fix: count `.h` files in `stale` and
save them in `start`. *Size*: S.

**2f. Warnings and checked builds.** *Why*: `-Wall` catches the
mistakes a big C project makes; TinyCC's `-bcheck` turns out-of-bounds
writes into a report with a line, which is the nearest thing to a C
debugger Kosmos can have without new kernel powers. *Supplied by*: the
C Kit passing options through; a Debug build and a Release build in
2a. *Size*: S for `-Wall`; M for `-bcheck` (its runtime needs porting
to Kosmos's libc and checking). *Depends on*: 2a for the setting.

**2g. Libraries of the project's own, and several images.** *Why*: a
big project has a core used by more than one program, and tools beside
the app. *Supplied by*: the C Kit writing an archive (TinyCC has `-ar`),
and 2a naming targets. *Size*: M.

**2h. Kit headers in the developer pack.** *Why*: C cannot call the
Playback Kit, the 3D Kit or the Storage Kit directly today; it goes
through Lua. For a media application in C that is a lot of glue.
*Supplied by*: each kit's own header, copied by the `DEV` rule in the
Makefile, with the protocol stamp already guarding version mismatch.
*Size*: S per kit, and a decision on which kits have a C door.

**2i. Tasks.** *Why*: a big project runs more than Build and Run - its
tests, a generator, a packaging step. *Supplied by*: named commands in
2a, run as processes with output in a panel. *Size*: S once 1h and 2a
exist.

### 3. Lua language intelligence

**3a. An index of the project.** *Why*: everything below needs to know
where each name is made and used across files. *Supplied by*:
`luaindex.lua`, already planned (`ide.md` I6), kept per file and updated
on save so a large project is never re-read whole. Search on one door
(`docs/search.md`, agreed, not built) plans an index of names and words
for the whole system; the two should share the store so there is one
index. *Size*: L. *Depends on*: 1h (indexing off the event loop).

**3b. Go to definition, find references, rename across files, hover,
signature help, completion for project modules, `self.` and fields.**
*Why*: the core of working in a big codebase. *Supplied by*: 3a.
*Size*: M on top of 3a. (`ide.md` I6.)

**3c. Checking across files.** *Why*: luacheck sees one file; in a big
project the common mistakes are a module's name misspelled, a field a
module does not export, a call with the wrong number of arguments.
*Supplied by*: 3a feeding luacheck's globals and `library_problems`
(today inside `ide.lua:1306`) with the project's own modules. *Size*: M.

**3d. Errors from any file, with the stack.** *Why*: in a big project
the error is rarely in the file that was run. Today only that file's
`path:line:` is matched (`ide.lua:1148`) and there is no traceback.
*Supplied by*: the runtime printing a traceback on an uncaught error
(it is C, so it can use `luaL_traceback` without handing the program
`debug`), and the IDE matching any project path. *Size*: S. *Depends
on*: nothing; it is the cheapest large win for Lua.

**3e. Run with every changed file.** *Why*: today only the file in
front is run from its unsaved text. *Supplied by*: saving the project
before Run (as Build does with `save_all`), or a scratch copy of every
changed file. *Size*: S.

**3f. A formatter.** *Why*: consistent code in a shared project, and
the safe base for any automatic edit. (`ide.md` I2, `luafmt.lua`.)
*Size*: M.

**3g. Refactorings beyond rename**: extract function, inline local,
move a function to a module. *Supplied by*: 3a and 3f. *Size*: M each,
later.

### 4. C language intelligence

**4a. A C index.** *Why*: go to definition, references, "go to header",
the outline of a file, and completion over the project's own functions
in other files. Today `cdoc.lua` reads included headers and the outline
is a guess. *Supplied by*: TinyCC already parses C; a kit door that
returns each file's declarations and their lines would make the index
correct, where a lexer-based one is a guess. A cheaper first version:
`clex.lua` and `cdoc.lua` over every project file, stored with 3a's
index. *Size*: M for the lexer version, L for the TinyCC one.

**4b. Problems as you type for C.** *Why*: today C is checked only on
F6. *Supplied by*: the C Kit compiling one file with no output (TinyCC
`-fsyntax-only`) in a process of its own, a moment after typing stops,
as Lua's parser is. *Size*: S to M. *Depends on*: 1h.

**4c. Formatting C.** (`ide.md` I2 plans it over `clex.lua`.) *Size*: M.

### 5. Debugging

**5a. The Lua debugger.** Planned and agreed as the Inspect Kit
(`ide.md` I7, I8): stop at an error with the stack and locals, then
breakpoints and stepping. For big projects it needs two things the plan
should state: breakpoints in any file of the project (not only the one
run), and a stack that crosses modules. *Size*: L.

**5b. C: crash reports with function names, then lines.** *Why*: a C
crash today says a fault and an address. *Supplied by*: the Debug Kit,
which already names a function from `.symtab`; check that TinyCC's
images keep one, and give the IDE the crash's address. Lines need
`.debug_line`: TinyCC writes it with `-g`, so a Debug build (2f) plus
a line reader in the Debug Kit (planned there as "later") gives file
and line for a crash. *Size*: S for names, M for lines. *Depends on*:
2f.

**5c. C stepping.** `ide.md` decided against it: it needs Nebula to let
one process stop another and read its registers. For "powerful IDE for
C" this is the one large thing missing, and it is a kernel decision
(a debug capability on a thread, handed to the IDE at start, the same
shape as `/Devices/inspect`). *Size*: L, and Diego's to decide. Until
then, 2f's `-bcheck` and 5b cover the commonest C failures.

### 6. Profiling

**6a. The profiler in the IDE** (`ide.md` I9): Lua functions from the
Inspect Kit, layers from `kernel/profile.c`. For C in a project's image,
add per-function time: Nebula's samples already carry the address, and
the Debug Kit can name it, so a C function's share needs no new kernel
work. *Size*: L for I9; S to add C names on top.

**6b. Build time per file.** *Why*: in a big C project a few files
dominate. *Supplied by*: 2c timing each compile. *Size*: S.

### 7. Version control

**7a. History of saves** (`ide.md` I13: `versions.lua`, `diff.lua`).
*Size*: M.

**7b. Git.** *Why*: a big project lives in a repository. Status in the
tree, diff in the gutter, commit, branch, pull and push. *Supplied by*:
the Git client (`roadmap.md`), designed first; zlib and SHA from the
compression and Crypto Kits; HTTPS from the TLS Kit; `diff.lua` from
7a. The IDE is a user of it. *Size*: L, and it is its own project.

### 8. UI and workflow

**8a. A terminal panel.** *Why*: a prompt in the project folder, for
`tcc`, `grep`, `find` and the project's own programs. *Supplied by*:
Terminal's view, the terminal kit (`user/kits/vt`) and the Console Kit (the console
protocol), hosted as a panel. *Size*: M.

**8b. Project-wide search and replace, with Lua patterns.** *Why*:
renaming by text across a large tree; the search today has no replace
and no patterns. *Supplied by*: `grep.lua`'s matching, a search process
(1h), and the editor's undo per file. *Size*: M.

**8c. A file list that scales.** *Why*: Find a file stops at 3,000
files and walks the tree again for each search. *Supplied by*: 3a's
index, or a cached list refreshed by pulses (1g). *Size*: S.

**8d. Keyboard shortcuts listed and changeable**, panes dragged and
remembered (`ide.md` I1, I22). *Size*: S each.

**8e. Workspaces of several folders** - a project and a library it uses
side by side. *Supplied by*: 2a listing roots. *Size*: S once 2a exists.

---

## What was not verified

- No cost above was measured. The editor's *O(k x L)* edits, the
  synchronous build and search, and the 3,000-file cut are read from
  the code; how long they take on the M700 is unknown.
- Whether a TinyCC image keeps a `.symtab` the Debug Kit can read.
- Whether TinyCC's `-MD`, `-c`, `-ar`, `-bcheck` and `-g` work through
  the C Kit's `reader` shim (`user/kits/tcc/shim.c`) without changes.
- How tab characters in a file are drawn.
- How `use()` with a relative path resolves from a nested folder of a
  project (the templates only use names in the same folder).

---

## Recommended order

Biggest value first, and each small enough to test on its own. Where an
`ide.md` step is the same work, it is named.

1. **Measure, then fix the cheap defects** (S, with `ide.md` I1).
   Measure on the M700: a key, a 1,000-line paste, replace-all, project
   search and a build of a 50-file C project, by stage. Then: `.h`
   files in `stale` and saved before Run (2e); `table.move` in
   `splice` (1a); a traceback on an uncaught error, and errors matched
   in any project file (3d); save the project before Run (3e).
2. **Nothing heavy on the IDE's event loop** (M, 1h; contains I1's
   `lint --report`). luacheck, project search and the C build each as
   a process the IDE starts and reads when it ends.
3. **The project file** (M, 2a, 2b, 2i, 8e). Sources in subfolders,
   include folders, defines, targets and tasks, read the same by the
   IDE and by `tcc` at the prompt.
4. **Incremental C builds** (M, 2c, 2d, 6b). Objects kept in `build/`,
   dependency lists from TinyCC, only changed files compiled, the time
   per file shown; then the link measured and made cheaper.
5. **The index, and what stands on it** (L, 3a-3c, 4a, 8c; this is
   `ide.md` I6 widened to C and to the whole project). Go to
   definition, references, rename, hover, cross-file checks, a Find a
   file without the 3,000 limit. Built so Search on one door can share
   the store.
6. **C crash reports with names and lines, and checked builds** (M,
   2f, 5b). `-Wall` on by default, a Debug build with `-g` and
   `-bcheck`, and the Debug Kit naming a crash's function and line in
   Problems.
7. **The Lua debugger** (L, `ide.md` I7 and I8), with breakpoints in
   any project file.
8. **A terminal panel and project-wide replace** (M, 8a, 8b), then
   history (`ide.md` I13), then Git when its client is designed.

C stepping (5c) is left out of the order on purpose: it needs a power
Nebula does not have, and that is Diego's decision. 6 and 7 give most of
what a C developer reaches for a debugger to do, without it.
