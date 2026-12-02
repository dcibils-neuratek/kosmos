<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The Log Viewer

The system log in a window that can answer a question. Diego, 2 December
2026: "the log viewer now is basically a text output / we might need to do
better / a log viewer that can filter errors, debug, info, etc / a way to
search for a specific device, program, app or error text / if i want to see
errors from cafesa3d i cant now / Lets mockup a nice log viewer".

This is the design, written before any of it is built. The window is drawn
in `docs/logview.html` and what it stands on in
`docs/logview-architecture.png`. Nothing here is agreed yet; the questions
at the end are Diego's.

---

## What a line carries today

Read from the code on 2 December 2026, so the design starts from what is
there.

- **The ring is bytes.** `kernel/console.c:129` is `static char
  logbuf[LOG_BYTES]` with a running total `logged` beside it, and
  `log_byte` (`console.c:912`) stores one character and nothing else.
  `CONSOLE_LOG_BYTES` is 262,144, a quarter of a megabyte
  (`kernel/console.h:127`). The comment above the buffer in `console.c`
  still talks about 16 KB and 64 KB; the header is the one that is right.
- **A line has a time and nothing more.** `putc_locked`
  (`console.c:1024`) calls `log_stamp` at the start of every line, which
  writes `[12.345] ` into the ring alone, from the cycle counter, seconds
  since the kernel's first line. The screen and the serial line never see
  the stamp.
- **No level.** Nothing that prints says how serious it is. Today's Log
  View guesses by shape: `colour_of` in `user/bin/apps/logview.lua:86`
  paints a line red when it starts with `PANIC` or contains `died`,
  `Error` or `could not`.
- **No process.** A process prints by sending `CON_OP_WRITE` to the
  console server (`user/servers/console.c:649`), whose `put` calls
  `kosmos_write_colour`, and the kernel's `sys_write`
  (`kernel/syscall.c:211`) puts the bytes through `kwrite_colour`. By then
  the writer is always the console server. Who asked is lost.
- **The source is a habit.** Most lines start with their writer's name
  because the writer typed it: `"bluetooth: "`, `"wifid: joined "`,
  `"e1000: on PCI: "`, `"cafesa3d: " .. tostring(why)`. Nothing checks it,
  and some lines have none.
- **The colour is dropped.** `struct con_request` has a `colour`
  (`user/include/conproto.h`), and `kwrite_colour` uses it for the screen
  only. The ring never stores it.
- **The kernel could say who.** `SYS_SENDER` (`kernel/syscall.c:342`)
  already hands a server a `struct sender_info` - id, parent, a 16-byte
  name and where it came from (`kernel/syscall.h:1726`) - noted by the
  kernel at the receive (`syscall.c:328`). The console server does not ask
  it for writes.
- **The kernel already reports an end.** `process.c:2492` prints
  `process 42 (cafesa3d) ended, code 1`, and `arch/x86_64/trap.c:502`
  prints `process died: page fault` and the registers when a process
  faults. A Lua application that stops on an error has its message
  printed by its own runner, `out(path .. ": " .. tostring(e))`
  (`user/init/init.lua`, after `if req.detach`).
- **Reading is a tail.** `SYS_LOG` (`syscall.c:1916`) copies the newest N
  bytes into the caller's buffer through `console_log`
  (`console.c:866`). It does not say where in the ring they start, so a
  reader cannot ask for only what is new. Log View reads 64 KB twice a
  second (`logview.lua:177`) and, whenever it changed, cuts all of it
  into a Lua table of rows again (`build`, `logview.lua:118`); `log` at
  the prompt reads the whole ring each time (`log.lua`).
- **A Terminal's programs are not in it.** A program started in a
  Terminal is handed the Terminal's own endpoint as `/Devices/console`
  (`terminal.lua`, opening comment), so what it prints is drawn there
  and never reaches `kputc`.

So the question "Cafesa3D's errors" cannot be answered today by any
amount of window work. The record has to carry a level and a source
first.

---

## Feature set

**Reading**
- **One row a line**, newest at the bottom: the time, a level dot, the
  source, the text. A long line is cut at the window's edge and shown
  whole in the detail below.
- **Follow or hold.** At the bottom the window follows. Scrolled up, it
  holds still and a bar says how many new lines arrived; clicking it goes
  back down. The header always says which: *Following* or *Held*.
- **A line's detail.** Clicking a row shows its full text, its level and
  who decided it (the program said so, or Kosmos guessed it from the
  words), its source with process id and kind, and its time both ways.
- **Show in context.** From a filtered row, back to the whole log with
  that row still selected, to see what happened around it.
- **Lines that were lost.** When the ring has overwritten older lines,
  the top of the list says how many.
- **Text size** from the menu, as now (`textsize.lua`).

**Filtering**
- **By level**: Errors, Warnings, Info and Debug, four toggles in the
  header, each with its count. Debug is off by default.
- **By source**: a list down the side, grouped as Nebula, Drivers,
  Servers, Applications and Programs, each source with its line count and
  its errors in red. One click picks one source, Command-click adds more.
  The list has its own filter field, for a machine with sixty processes.
- **By text**: a search field. Case does not matter, the match is
  highlighted in each row, and plain words are plain words: `[7/12]`
  finds the boot stage.
- **From now.** *Clear* hides everything before this moment without
  deleting anything, for "what happens when I press this". *Show all*
  brings it back.
- **A right click on a row**: Only this source, Hide this source, Copy,
  Show in context.

**Crashes**
- **An application that stopped is a row of its own**, an error from
  that application, whether it died on a fault or on a Lua error.
- **Report** on that row opens what is known: what stopped it, where (the
  file and line for Lua; for C the function's name, from the Debug Kit),
  how long it ran, and its last lines before the end.

**Getting it out**
- **Copy** the selected rows as text, with their time and source.
- **Save** what the window shows, or the whole log, to `/Home/Logs/` as
  a text file named by the date.

**Opening it from elsewhere**
- `wm logview cafesa3d` opens it on one source; `wm logview errors` on
  one level.
- A crash's notification and System Monitor's process menu get a *Log*
  entry that opens it filtered to that process.

**At the prompt**
- `log` takes the same words and answers from the same records:
  `log errors`, `log cafesa3d`, `log cafesa3d errors`, `log usb disk`,
  `log save`. When the desktop is the thing that is broken, this is still
  the way in.

**Left out**
- **Editing or deleting the log.** It is the machine's record.
- **Regular expressions.** Words are enough at two in the morning, and a
  question can add them later.
- **The log of a previous boot.** It needs the log written to disk as it
  happens, which is question 6.

---

## The architecture

```
  Log Viewer (logview.lua)      log (log.lua)     System Monitor, JetSki's
        |                            |            "What happened", crash
        +------------+---------------+            reports, diagnose
                     |
            the Log Kit  (C, user/kits/log/, use("/Kosmos/Kits/log"))   NEW
               a copy of the ring, an index of records, filters,
               search, the source list, text for saving
                     |  SYS_LOG_READ(from, buffer): whole records   NEW
  -------------------------------------------------------------------------
  Nebula: the ring of records (kernel/console.c)                 CHANGED
       struct log_record in kernel/syscall.h, the ABI            NEW
       written by kputs (Nebula's own) and sys_write (everyone's)
                     ^
            the console server (user/servers/console.c)          CHANGED
               passes CON_OP_WRITE's level through
                     ^
  every process: print, say(), the runner's error line           CHANGED
       con_request gains a level (user/include/conproto.h)
```

### The record

**The ring holds records.** Each line in it is a fixed header and its
text, in a shape declared once in `kernel/syscall.h`, which the kernel and
every userland image already compile against (`user/include/kosmos.h`
includes it, as it does for `struct sender_info`):

```c
struct log_record {
    uint64_t since_ns;      /* nanoseconds since the log's first line */
    uint32_t process;       /* who it is from or about; 0 is Nebula */
    uint32_t parent;        /* that process's parent, for its kind */
    uint16_t length;        /* bytes of text after this header */
    uint8_t  level;         /* LOG_ERROR .. LOG_DEBUG, or LOG_UNSAID */
    uint8_t  flags;         /* LOG_BY_NEBULA, LOG_DEVICES, LOG_CONTINUED */
    char     name[16];      /* the process's name when it was written */
    /* text follows, then padding to 8 */
};
```

Forty bytes of header. The name is copied in because a process that has
ended has no name left to look up, and the line about its crash is the
one most worth keeping.

**The source comes from the kernel and cannot be typed.** `sys_write`
takes the process from `ipc.received_from` on the console server's own
thread, which the kernel noted when the console server received the
request it is now answering (`syscall.c:328`). So a line from Cafesa3D is
Cafesa3D's because Nebula delivered the message, the same reasoning
`SYS_SENDER` was written for. The console server asks for that only on the
`CON_OP_WRITE` path, with one more argument to `sys_write`; a line of its
own is its own, and is never put on whoever it heard from last. Only the
process that owns the console can write on anyone's behalf, as only it
can write at all. The `"cafesa3d: "` prefix in the text stays
as it is; the viewer draws it dimmer when it matches the source.

**Lines Nebula writes about a process carry that process.** `process 42
(cafesa3d) ended, code 1` and `process died: page fault` are recorded
with Cafesa3D's id and `LOG_BY_NEBULA`, so they appear under Cafesa3D
and the detail can say *said by Nebula*. The rest of the kernel's lines
are process 0, Nebula.

**The level is said by the writer.** `con_request` gains a `level`
beside `colour`, zero meaning unsaid, and the console server passes it to
`sys_write` as one more argument. Then each kind of writer gets a way to
say it:

- **C**: `say_level(&line, LOG_ERROR)` before `say_send`, in
  `user/init/say.h`, so a driver's failure is an error with one more line.
- **Lua**: `print` stays info. A program says the others with
  `log.error(...)`, `log.warning(...)` and `log.debug(...)`, three
  functions in the environment every process is born with (question 2 is
  their name).
- **The runner**: an application's error at the end is `LOG_ERROR`
  without the application doing anything.
- **Nebula**: `PANIC`, a fault and a non-zero end are errors; boot
  stages are info.

**Unsaid lines are guessed, and the guess shows.** Hundreds of `print`
calls say nothing today, Cafesa3D's among them. The Log Kit gives an
unsaid line the level its words suggest - the rules in today's
`colour_of`, plus `failed`, `refused`, `not found` and `no memory` - and
marks it guessed. The window draws a guessed error as a hollow red dot,
and the detail says *guessed from the text*. As writers are changed to
say their level, the guesses go away by themselves.

**The screen and the serial line do not change.** They print what they
print today. The suites read the serial line and match on text, and a
record is for the ring only, as the stamp already is.

**Lines from several writes.** A record is one write. A write that does
not end in a newline leaves the record open for the same process, and the
next write from it adds to it; a write from anyone else closes it first
and the closed one is marked `LOG_CONTINUED`. Today two processes printing
half-lines at once interleave mid-line in the ring.

### Reading

**`SYS_LOG_READ(from, buffer, max)`** copies whole records starting at
position `from` - a byte count since boot, which only ever grows - and
writes back the position after the last one and the oldest position still
held. A reader that keeps its position asks only for what is new, and on
a quiet machine the answer is nothing. If `from` was already overwritten
the reply starts at the oldest record and the difference is how many
bytes were lost. `SYS_LOG` stays until `wm.lua`, `diagnose` and the rest
read through the kit, and then goes.

**It is a copy, by syscall.** The log is neither a message nor a stream
with a hardware clock behind it: it is read when somebody wants it, at a
rate the reader picks. A copy of only the new records is a few kilobytes
a read even when the log is busy. Mapping the ring read-only into the
reader would save that copy and expose the kernel's write position to a
race; it is not worth it at these sizes.

### The Log Kit

**C, in `user/kits/log/`, reached as `use("/Kosmos/Kits/log")`, with one
header, `log.h`.** It is a loop over bytes and over thousands of records,
which is the kind of code that belongs in C (`CLAUDE.md`, *Language
split*), and it is the one door to the log for everybody: the window,
`log` at the prompt, `diagnose`, System Monitor, JetSki's *What happened*,
the crash report. None of them parses a line.

What it does, all inside its own memory:

- **Holds a copy of the ring** in a buffer as big as the ring, and an
  array of record offsets. `pull()` asks for what is new and appends.
- **Filters into an index**: a level mask, a set of sources, a search
  string. The result is an array of record numbers in C, never a Lua
  table. A new record is tested against the filter as it arrives, so a
  busy log does not refilter the whole ring.
- **Answers a row**: `row(i)` gives the level, the time, the source, the
  text and where the match is, as a handful of Lua strings for the rows
  on screen and no others.
- **Lists the sources** with their line and error counts, and their
  kind: a driver holds device authority (`LOG_DEVICES`), a server's
  parent is init, and the rest are applications or programs by their
  file, as `user/lib/prockind.lua` already decides for Processes. The kit
  takes `prockind`'s rules rather than writing new ones; Processes and
  the log should never disagree about what `drives` is.
- **Writes text** for Copy and Save, `[412.884] cafesa3d error: ...`, one
  line a record.

### The window

**Lua, `user/bin/apps/logview.lua` rewritten, on the UI kit.** The
header with the level toggles, the search field and Follow; the source
list; the rows; the detail pane; the crash report as a sheet. The rows
are drawn the way the Terminal and today's Log View draw text, in the
monospace face at the size chosen in the menu, on the console's dark
ground. The window asks the kit for new records on its own clock and
never in a repaint.

**The crash report** asks the Debug Kit (`docs/debug.md`) for a C
function's name from the fault's instruction address, and shows the file
and line for a Lua error, which the runner's message already has. It is
drawn first with what is known and fills in the name when the kit
answers.

### What is C and what is Lua

| Piece | Language | Where |
|---|---|---|
| The ring of records, `SYS_LOG_READ` | C | `kernel/console.c`, `kernel/syscall.c` |
| `struct log_record`, the levels | C header | `kernel/syscall.h` |
| `level` in a console write | C header | `user/include/conproto.h` |
| Passing the level through | C | `user/servers/console.c` |
| `say_level` | C | `user/init/say.c` |
| `log.error` and its siblings | Lua and C | `user/init/init.lua`, `sys_user.c` |
| The Log Kit | C | `user/kits/log/` |
| The Log Viewer | Lua | `user/bin/apps/logview.lua` |
| `log` at the prompt | Lua | `user/bin/programs/log.lua` |

### The busiest path

**A log scrolling fast while the window follows it**: the window
manager's trace, about six lines a pass at sixty passes a second, 360
lines a second, or a driver in a loop at a few thousand.

1. **Writing** costs the same as today plus a header: the kernel copies
   the bytes it already copies, and fills forty bytes from the process it
   already has.
2. **The window asks** ten times a second while following and new lines
   arrived last time, twice a second otherwise. At 2,000 lines a second
   of about 90 bytes that is 18 KB a pull, copied by the kernel.
3. **The kit** appends the offsets and tests each new record against the
   filter: a level comparison, a source lookup in a small table, and a
   search with `memmem`-like code over 90 bytes. Microseconds for the
   lot.
4. **The window draws** the thirty or forty rows that fit, from thirty or
   forty `row(i)` calls. That and the glyphs are where the time goes, and
   the glyphs are already C.

What goes away is today's cost: on every change, 64 KB turned into one
Lua string and cut into a table of several hundred rows, each a table
with a string in it, twice a second. That is the allocation-on-a-deadline
pattern `CLAUDE.md` describes in the window manager's `wait_input`. The
measurement to make when it is built is `frames` on the window following
the traced desktop, before and after, and what each pass allocates.

**The ring's size** decides how far back a busy machine can see. At 256 KB
and about 130 bytes a record with its header, it holds about 2,000 lines,
which the traced desktop fills in six seconds. Question 5.

### Who else uses what is new

| New | Used by |
|---|---|
| `struct log_record` and `SYS_LOG_READ` | the Log Kit, and nothing else reads the ring |
| the Log Kit | the Log Viewer, `log`, `diagnose`, System Monitor's process menu, JetSki's *What happened*, the crash report, Telnet's `log` |
| levels on a write | every driver, server and program that reports a failure |

---

## Steps

1. **L1, the record.** `struct log_record`, the ring of records,
   `SYS_LOG_READ`, the source from `received_from`, Nebula's own lines and
   its lines about a process. `SYS_LOG` rebuilt from the records so
   nothing above it changes. A guest test writes from two processes and
   reads back two sources, and one half-line each.
2. **L2, levels.** `level` in `con_request`, `say_level`, `log.error`
   and its siblings, the runner's error, Nebula's errors. A test sends
   each level and reads it back.
3. **L3, the Log Kit.** Pull, filter, search, sources, text. Its tests
   run on the Mac against a ring built by hand, as `tools/test_debug.c`
   does for the Debug Kit.
4. **L4, `log` on the kit.** The same words as now, plus levels and
   several words at once.
5. **L5, the window.** As drawn in `docs/logview.html`.
6. **L6, crashes.** The crash row, Report, the Debug Kit's names, and the
   *Log* entry from a notification and from System Monitor.
7. **L7, writers say their level.** The drivers and servers that report
   failures first (USB, Bluetooth, Wi-Fi, the network, `diskfs`), then
   the applications, Cafesa3D among the first.

---

## Questions for Diego

**Answered on 2 December 2026**: Diego, "go with your recommendations". So
every one below is decided as recommended: the record in Nebula's ring,
`log.error`, `log.warning` and `log.debug`, a guessed level shown as
guessed, time of day with seconds since boot in the detail, a 1 MB ring,
the log kept across a restart later (after L7), a Terminal program's
errors and warnings in the log, and no debug lines on the screen.

1. **Where the record lives: in Nebula's ring, or in a log server?** A
   server would keep Nebula's ring as it is and hold the records itself.
   *Recommended*: Nebula's ring. It is there from the first line of the
   boot, it survives the console server dying, it is readable after a
   panic, and the source can only be trusted if the kernel fills it in.
   The cost is a header in the kernel and one more syscall.
2. **The name of the Lua calls.** `log.error("...")` reads well, but `log`
   is also the program at the prompt. *Recommended*: `log.error`,
   `log.warning`, `log.debug`, with `print` staying info. The program and
   the table never meet: one is a file in `/Kosmos/Programs`, the other a
   name in a process's environment.
3. **Guess the unsaid lines' level?** Without a guess, Cafesa3D's errors
   are empty until Cafesa3D is changed. *Recommended*: guess, show that
   it is a guess (a hollow dot, and a word in the detail), and remove the
   guessing once the writers say their own.
4. **Which time to show.** Seconds since boot are what the boot log has
   always shown; the time of day is what a person remembers.
   *Recommended*: the time of day when the clock is known, seconds since
   boot when it is not, both in the detail, and a menu item to switch.
5. **The ring's size.** 256 KB holds about 2,000 records. *Recommended*:
   1 MB in `.bss`, about 8,000, which holds a boot and several minutes of
   a traced desktop. Deriving it from the machine's memory would need the
   ring before `pmm` exists, at the first line of the boot.
6. **Keep the log across a restart?** That is a process writing records
   to `/Home/Logs/` as they happen, and the window opening a past boot.
   *Recommended*: later, after L7. Save covers the case of sending a log
   to the Mac today.
7. **Programs in a Terminal.** What they print stays in the Terminal and
   never reaches the log. *Recommended*: their errors and warnings go to
   the log as well, under their own name, and their info stays in the
   Terminal only.
8. **Debug lines on the screen.** A debug line goes to the serial line
   and the ring. *Recommended*: keep it off the console's screen once the
   desktop is up, where it is only noise; the suites read the serial line
   and do not notice.
