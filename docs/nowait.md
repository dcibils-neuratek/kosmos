<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Windows that never wait

Written on 2 December 2026 and **agreed the same day**: Diego, "go ahead
with your recommendations", which takes all three decisions at the end as
recommended.
He asked, after Tracker sat blank for twenty seconds on the M700: "why is
anything slow in kosmos? we are creating the fastest operating system
ever", and then "if the window asks the server for the files list, why
isnt that running on another thread?"

## What happened

Diego clicked the Drive icon on the M700's desktop. Tracker opened a window
with nothing in it, and the files came twenty seconds later. The log:

```
[2189.505] tracker: sidebar Home, Desktop, Documents, ...
[2189.989] wm: Tracker shown before it had drawn, after half a second
[2191.492] wm: Tracker is not collecting its events; dropped a mouse move
[2210.317] tracker: columns for /: ...
```

Tracker lists the folder before its loop starts, and `files.entries` asks
each name under `/` for its attributes, one call after another. One of
those calls took about twenty seconds, and nothing logged which. Opened
again a few minutes later, the same window took 99 ms, and every name
under `/` answered in 2 ms or less.

## Why it can happen at all

`CLAUDE.md` has the rule: **nothing on the desktop waits on a server**.
It was written on 2 October, when the Deskbar drew nothing for 23 seconds
waiting on a network driver. It is a rule nothing enforces, and the way
an application asks the system makes breaking it the easy thing to do:

- **Every request waits for its answer.** `fs.list`, `fs.getattr`,
  `fs.read`, `fs.send` are Nebula's `SYS_CALL`: the message goes out and the
  caller sleeps until the reply comes back. There is no way to send now and
  collect the reply later.
- **An application is one thread.** A Lua application is one `lua_State`,
  and one state can only be run by one thread. Nebula has threads in a
  process (`threads.md` steps 0 to 3), but nothing in Lua can start one.

So when a window asks, the window stops. Almost always the answer comes in
a millisecond and nobody sees it. When a server is slow - a share whose
computer is away, a USB stick waking up, a driver that is busy - the
window is stuck for as long as that server is, and it is the window that
looks slow.

## What other systems did

**BeOS** gave every window a thread of its own, so the application could
wait and the window still drew and took events. It was also why BeOS was
hard to program: two threads per window, in C++, and locks between them.

**`threads.md` already chose the answer for Kosmos** (*Threads where they
make sense*): the window's thread draws and answers input and nothing
else, work goes to workers, and a worker's answer arrives in the window's
loop as an event, as a click does. In Lua a worker is a state of its own
on its own thread, and values cross between them copied, so no table is
shared and no lock is needed. That is step 8 of `threads.md`, agreed and
not built.

## The design

### A worker, for anything that can wait

Step 8 of `threads.md`, built for this first use:

- `use("/Kosmos/Kits/thread")` starts a Lua state on a new thread, running
  a file of its own. It gets the process's namespace (the mounts are
  copied into it; the capabilities are the process's and valid on any of
  its threads).
- **Channels** between the two, one each way, single producer and single
  consumer. A value sent is serialised by the serialiser the runtime
  already has, so a table crosses as a copy.
- **A worker's answer is a pulse** on the window's endpoint, which
  `pulses.md` P1 to P4 already deliver into a window's loop. The loop takes
  the value off the channel and calls the function that was waiting for it.

### `window:ask`, the one door for a window

```lua
win:ask([[ local path = ...
           return use("/Kosmos/Libraries/files.lua").entries(path) ]],   -- on the worker
        path,                                                            -- its `...`
        function(listed, why) show_listing(listed) end)                  -- in the loop
```

**The work is source text, and this page's first example was a function.**
A function cannot cross to another state honestly: `string.dump` is
bytecode, which Kosmos never loads, and Lua hands a function's source back
only through the debug library, which no process has. So `ask` takes the
chunk as text and one value as its `...`, and returns what the chunk
returns, `answer, why`; an error in it arrives as `done(nil, error)`.
`win:ask_with(path, name, args, done)` is the same for a function in a
library file: the worker `use`s the library and calls `name` with `args`.

Every window gets one worker, made the first time it asks and kept while
the window is open. The first function runs there, where waiting costs the
window nothing; the second runs in the window's loop when the answer is
back. A second `ask` before the first is answered queues behind it. A
window that closes takes its worker with it.

The function that runs on the worker is sent as source. Nothing in it can
reach the window's tables; it gets only what it is given, which keeps the
rule about a Lua state's data being its own.

### What a window shows while it waits

What it already knows, drawn at once (`instant feedback`): the sidebar, the
trail, the folder's name. Where the answer is not there after half a
second, the place it will go says so ("Opening…", a spinner where a row
will be). A window is never blank.

### The gate holds every window to it

The window manager already notices both faults and says so:

- `wm: X shown before it had drawn, after half a second`
- `wm: X is not collecting its events; dropped a mouse move`

From now, **either line in a display suite's guest output fails the
suite**, naming the window. A window that waits cannot get through the
gate any more. Suites that make a window wait on purpose - a hung-window
test - say so, and only that window is let off.

### The audit

Every application read for requests made where a window cannot wait: in
its start before `run`, in a paint, in a click or a key. Each moved to
`win:ask`, or to the window's own clock where it is a periodic question.
Tracker is first; a list in `roadmap.md` keeps the rest, ticked as each is
done.

### Saying what was slow

Anything over a second is logged with what it waited on (0.12.204 does this
for Tracker's listing: `tracker: slow - getattr /Network took N ms`). On a
worker the same timing comes for free, and a slow answer is logged with the
request that was slow.

## What is C and what is Lua

- **C**: the thread kit (start, a state, channels, the pulse), on
  `SYS_THREAD_*` and the futex. A channel is bytes in a region.
- **Lua**: `window:ask` in `ui.lua`, the worker's loop, each application's
  calls moved onto it.
- **Nebula does not change.** Threads, endpoints, pulses and the futex are
  there.

## The busiest path

Tracker opening a folder of a thousand files on a slow share. The window
draws in one frame, as it does today when the share is fast. The listing
takes as long as the share takes, on the worker. The answer crosses as one
serialised table, about 100 KB for a thousand names, copied once: well
under a millisecond. The cost a window pays for never waiting is that copy,
and a worker's Lua state, about 200 KB, made once per window.

## Steps

- **N0. Tracker draws first** (0.12.204): the first listing on the window's
  first pass, "Opening…" until it is there, slow calls logged.
- **N1. The gate fails a window that waits**: the two lines above fail any
  display suite. The suites that trip are fixed or listed, before N2.
  **Measured on 2 December 2026** (`testing.md` 18.1116): in a whole gate,
  55 suites tripped it and all on one line, "shown before it had drawn" -
  nearly every window, Tracker, the Deskbar, Log, System Monitor, JetSki,
  Flight, Cafesa3D, Maps, the IDE and the Terminal among them, under the
  load of 200 suites on emulated cores. One cause and not sixty: the window
  manager's half second measured on a loaded TCG machine, or the kit
  showing a window before its first frame. So `gate.py` says them as a
  NOTE for now, and N1 fails again once that is found and fixed.
- **N2. Lua threads** (`threads.md` step 8): the thread kit, a state each,
  channels, the answer as a pulse. Host test for the channel; a guest
  suite with a worker that sleeps while its window keeps answering.
  **Written on 2 December 2026, for its first gate**: `user/kits/thread/` -
  `threadchan.c`, the ring and a value in and out of a heap block, held by
  `tools/test_threadchan.c` (41 checks, two threads passing a hundred
  thousand values among them); `thread_kosmos.c`, the kit. A worker is a
  state from `kosmos_lua_new` (`lua_glue.c`: a program's libraries less
  `gfx`, and never `kosmos_lua_state`) running `init.lua` in its role
  `"worker"`, which rebuilds the namespace from `fs.for_worker()` - every
  mount and door - and hands the worker the runner's own `use`, taken out
  into `program_use` so there is one. The runtime's table of mapped regions
  is under a lock now, since two states in a process can map at once.
- **N3. `window:ask`** on N2, and Tracker's listings on it: a share that
  does not answer leaves Tracker drawing and taking events.
  **Written on 2 December 2026, for its first gate**: `window:ask` and
  `window:ask_with` in `ui.lua`, one worker a window on the window
  manager's code (`watch_code`), asks in order one at a time, the worker let
  go with the window. Tracker's `show` asks for the listing and draws it in
  `done`; Back's history and the file chosen again after a change happen
  then (`show(path, after)`), and an answer for a folder a later click
  replaced is dropped. `tools/run_ask.py` holds it: a worker asleep three
  seconds while its window ticks and takes clicks, the answer in `done`, an
  error and an answer that cannot cross both coming back, and a window
  closed with its worker busy leaving no thread behind.
  **Who collects a thread**: an ended thread is kept until a sibling waits
  for it. The window's side does when it sees the end; a worker that ends
  after its window let go leaves its number for the next use of the kit
  (`collect`), and the process's end takes the rest.
- **N4. The audit**, application by application, one revision for each
  handful.
- **N5. The rule in `CLAUDE.md` made true**: *nothing on the desktop waits
  on a server*, with the gate and `window:ask` named as what holds it.

## Decisions that are Diego's

All three taken as recommended, 2 December 2026.

1. **A worker per window, made on first use** (recommended), or one worker
   per application shared by its windows. One per window is simpler to
   reason about and costs about 200 KB a window that asks.
2. **N1 before N2** (recommended): the gate first, so we see how many
   windows wait today before deciding the order of the audit.
3. **The clipboard waits** until N3 is done (recommended). It was next in
   `state.md`; this comes before it because it is the first of the four
   things Kosmos aims at.
