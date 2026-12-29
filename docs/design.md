# Kosmos — design

The central document: what Kosmos is and **why every decision is the way it is**.

Version 0.2 — August 2026.

Companions: [ui.md](ui.md) (UI kit and window manager), [gfx.md](gfx.md) (the path pixels take), [beos.md](beos.md) (BeOS lineage), [testing.md](testing.md) (measurement and regressions), [hal.md](hal.md) (targets and HAL), [roadmap.md](roadmap.md) (milestones), [glossary.md](glossary.md) (terms), [state.md](state.md) (where you are today).

---

## 1. What Kosmos is

A microkernel desktop operating system with a Lua userland, booting on a Raspberry Pi 5.

The goal is to learn by building, and to test on real hardware a set of ideas that already exist but rarely appear together. Kosmos competes with nothing. There are no users to serve and no compatibility to maintain, and that is what makes it possible to take decisions a commercial OS cannot.

**What travels between things here is a Lua table, until the moment that is
the wrong answer — and then it is a declared struct.** That is one rule, not
a compromise between two, and the line it draws is a layer:

> The language's data model where the shape is the caller's to choose.
> A declared struct where the shape is agreed.

Inside a program, and between a program and anything whose vocabulary is
open — the window manager, application scripting, `diskfs` — a table is
exactly right. Adding a field costs nothing and nobody has to be told.

Crossing into a system server it is wrong, for two reasons that were arrived
at by building the thing and living with it rather than by reasoning:

**A server has to stay correct when its caller is wrong.** A table lets a
caller send any shape at all — an extra key, a wrong type, a nested table, a
megabyte of string — and every one is something the server must think about.
A struct means most of them cannot be expressed, so the wire refuses them and
the server never has to. This is the same argument as capabilities, one layer
up: a capability means you cannot **name** what you were not handed; a struct
means you cannot **say** what the protocol has no field for. Both replace a
server that validates with one that is correct by construction.

**A collector cannot sit where something else's timing depends on it.**
`gc_pause_max` is about 1.25 ms and arrives when the collector decides; an
audio period is 5.8 ms and a frame is 16. Not speed — structure-shaped Lua
costs about 2%, measured, which is nothing. The worst case is what decides.

Seven servers speak structs declared in `user/include/`: `/Devices/audio`,
`/Devices`, `/Kosmos/Apps` and `/Kosmos/Programs`, `/Kosmos/Libraries`, `/Running`, `/Devices/console`, `/Temporary`. Five headers, about
3,700 lines with the servers themselves. Everything above them is still Lua
tables, and that is most of the system.

**What it costs, which is not hidden**: adding a field means editing a header
and rebuilding both sides; an error is a number, with the sentence composed
by whoever shows it to a person; and hot reload is gone entirely (§10).

This section used to end *"no marshalling, no IDL, no two worlds"*. There is
marshalling, those headers are an IDL, and there are two worlds — a small one
at the boundary and a large one above it. That is the arrangement that turned
out to work, and the sentence has been changed to say so rather than kept and
apologised for.

---

## 2. Principles

Eight non-negotiable decisions. If something collides with one of them, the feature gets cut, not the principle.

**The kernel does not know what a file is.** Threads, address spaces, IPC, capabilities. Nothing else. That is the rule. The 10k-line figure that used to sit here as though it were one is a symptom of it: if the kernel grows past about that much code — comments excluded, which `make size` counts — it is worth looking for what crept in. Finding nothing means the number was the wrong thing to look at, not that something has to leave.

**What a process has not mounted does not exist.** Not permission denied — no such path. The namespace is the mechanism by which resources are reached, not a permission layer on top of them.

**One protocol for every resource.** Sensor, process, file on the SD card, window. The client code is identical.

**Share-nothing userland.** One `lua_State` per process, no shared memory. Concurrency complexity stays confined to the kernel.

**Isolation comes from the hardware.** Lua is not sandboxed and does not need to be. A process runs at EL0 with its own address space; if it breaks its language sandbox, it breaks itself.

**The system is modified while running.** ~~A server reloads its code without losing its state or its clients.~~ **Withdrawn, September 2026** - see §10. Servers are C now and there is no dynamic linking, so none of them can be reloaded. Level 2, a supervisor restarting a server that died, is unaffected and is the architectural property.

**Compatibility inside a process, never at system level.** A libc inside an app is fine and necessary. A POSIX personality in the system is forbidden. The line is drawn in section 17.

**A server answers; it does not wait on its hardware, and a window does not wait on a server to draw.** Added 2 October 2026 - Diego: "all that needs to be programmed async so it does not wait or hang waiting for network or anything". A call here blocks until it is answered, which is what makes IPC cheap and simple, and what makes a server that waits a server that stops everyone behind it - and everyone behind them. On the M700 the Intel card's driver waited for an I219 that never sent, the network stack waited on the driver, and the Deskbar, asking the stack on every repaint, drew nothing for 23 seconds (`testing.md` 18.345). So a driver hands its hardware work and collects the result when the hardware says, never inside a request; a server that must wait for something holds the caller's reply and goes on answering others; and a window draws what it has already heard, asking on its own clock rather than in a repaint or a click. The xHCI driver's bulk transfers and a call with a deadline are what is left (`roadmap.md`, *Nothing waits on hardware*).

---

## 3. Where each piece comes from

| Idea | Origin | What it solves |
|---|---|---|
| Microkernel, message passing as the only primitive | QNX / L4 | A driver blowing up does not take the system with it |
| Per-process namespaces, one protocol for resources | Plan 9 | Isolation and uniformity through the same mechanism |
| Typed attributes and live queries in the filesystem | BeOS | Structured search without an indexer on top |
| One thread per window, input at highest priority | BeOS | The feeling of fluidity |
| Live image, everything inspectable at runtime | Lisp Machines | Iteration without recompiling |
| Complexity budget as a design constraint | Oberon | Fitting in one head |
| Capabilities instead of permissions | seL4 | A process reaches exactly what you handed it |

The detail of what is inherited from BeOS, what is corrected and where Kosmos departs on purpose (including POSIX compatibility, which BeOS did have): [beos.md](beos.md).

Rejected on purpose:

- **Single-level store (AS/400).** Without CHERI-style tagged memory it is insecure. The Pi 5 is plain AArch64.
- **SOM (OS/2).** IDL hell dressed up as elegance.
- **Custom hardware (Lisp Machines).** It is what killed them.
- **Plan 9's purism of demanding you throw out everything prior.** Kosmos runs on standard hardware and uses the firmware that is already there.

---

## 4. Architecture

### 4.1 Kernel

Runs at EL1. Freestanding C11, and **no heap for kernel objects**: threads,
processes, address spaces, endpoints, shared regions, the share window's
mappings and interrupt claims live in pools. Pages are allocated - the physical page allocator is in the list
below, and always was - but no kernel object is ever `kmalloc`ed and freed,
which is what keeps a slot bounded in time, unable to fragment, and refusable
cleanly at the syscall.

This paragraph said "no dynamic allocator" for two years while the list under
it named one; the principle was always about kernel *objects*, and it now says
so.

**And the pools grow, since 19 September 2026** (`threads.md` step 1b). They
were numbers compiled in for a 512 MB QEMU guest - 48 threads, 32 processes,
96 endpoints, 256 regions, 32 capabilities a process - and several had bitten:
spawning failed at twenty-six, a game's data met a 32 MB cap on a region, a
PDF viewer ran out of capabilities mid-page. Diego: "We should be able to grow
as needed on processes and threads just like beos or Linux".

`kernel/pool.c` is the shape, written once and used by every pool: **slabs**
of objects, pages from `pmm`, made when every slot is taken and **never given
back**, up to a **ceiling derived from the machine's memory**. That keeps
everything the principle protects - a claim is a scan or one slab, so bounded;
nothing is freed, so nothing fragments; running out is still a refusal at the
syscall; and the ceiling is what stops a process consuming without bound, as
Linux computes `threads-max` from RAM at boot. On the 512 MB board: 2,048
threads, 512 processes, 8,232 endpoints, 32,784 regions. On a 16 GB machine,
65,536 threads.

**No limit is per process any more.** A region may be a gigabyte (or half of
memory), a process may map as much as the machine has, and its capability
table grows by pages past the thirty-two inside it. What stops a runaway is
**the reserve**: `pmm_room_for_user` refuses a program the last thirty-second
of memory - 8 MB to 256 MB - which the kernel keeps for a thread's stacks, a
pool's slab, page tables, and starting the process that would end the
runaway.

Responsibilities:

- Boot, MMU, page tables, physical page allocator
- Exception vector, GIC, ARM generic timer
- Scheduler and context switch
- Synchronous IPC
- Capability table and syscall validation
- Memory barriers, TLB, cache maintenance

It knows nothing about files, networking, graphics or Lua.

**Nor about ACPI's AML, though it hands it up.** A PC's firmware describes
the parts of the machine only it knows - how a laptop sets its backlight,
where its battery is read - as AML, a bytecode with an interpreter of its
own, and this kernel runs none of it (`hal/pc/acpi.h`). What it does is keep
where the DSDT and the SSDTs are, during the walk of the tables it does read,
and copy their bytes out through `SYS_FIRMWARE` - so a person reads them with
ACPICA's `iasl`, and what they say comes into Kosmos as the few register
writes it amounts to. `SYS_LOG`'s shape: bytes the kernel already has,
handed over, and not understood. Only AML, since other tables can hold what
is nobody's business - MSDM carries a Windows licence key.

### 4.1.1 One image, and what that costs

**There is one userland binary, and a process is that binary with a
different argument.** `process_spawn` copies its parent's image; there is no
loader, no ELF parser and no relocation, because each process has its own
address space and the image is linked at a fixed address with nothing to
collide with. The boot word selects a role: below the Lua interpreter for
the C servers, and inside `init.lua` for everything else.

This is not only history. It is what makes the bootstrap possible at all -
`init` spawns `binfs`, and `binfs` cannot be loaded from `binfs`. Whatever
else changes, at least one image has to be there before there is anything to
load one from.

What it costs is that **anything the image declares, every process carries**
- for as long as every process has its own copy of it, which is the part
that turned out to be avoidable.

**The read-only half is mapped where it lies.** `.text` and `.rodata` - the
code, the fonts, the icons, the Lua source of every program - are 2.8 MB
that no process can write a byte of, so there is one set of physical pages
and every address space maps it at `USER_TEXT_VA`, read-only and executable
at EL0. Only the writable half, 112 KB, is copied.

This is not a hole in the isolation and it is worth saying why, because the
comment that used to sit in `process_create` said the opposite: that the
image's pages are the kernel's, EL1-only, and giving them EL0 permissions
would give them to everything at once. That is true of the **identity map**,
which every address space shares, and this does not touch it. `USER_TEXT_VA`
is 0x80000000, an L1 slot above RAM that the kernel never uses, so the tables
built for it belong to one address space. Permissions live in the mapping,
not in the page. The alias is safe because both mappings are Normal,
inner-shareable, write-back: what the architecture forbids is mismatched
*attributes*, not different permissions.

The one thing it does require is that an image be page-aligned and that its
declared read-only half be bytes the image actually has. Copying had a moment
to zero the tail of the last page; mapping has none, so an 80-byte blob whose
header claims 4096 read-only bytes would hand the rest of that page to the
process. `process_create` refuses both, `bin2c.py` aligns what it generates,
and the test blobs in `hello.S` and `faulty.S` are padded to a whole page so
their headers tell the truth.

`el0: code shared, writable not` is the test, and it asserts the sharing
rather than tolerating it - it used to check that two processes' code was a
*different* physical page, which was the old proxy for isolation and is now
deliberately false. The invariant it checks instead is the real one: the same
code page, read-only to EL0 in both, and different pages for everything
writable.

The other half of the same lesson was `ramfs`. `static struct node
nodes[128]` is 2.1 MB, and with one image that was 2.1 MB in the window
manager, in Tracker, in the shell and in twelve other processes that will
never address a byte of it - thirty-four megabytes, of which two used.
`kosmos_map` at startup gives pages that belong to that one process. **The
rule: nothing in the shared image declares storage that only one role
needs.** A fixed pool is still right - that is 4.1 above, and it is about the
kernel besides - but a pool for a role belongs in the process that plays it.

Together those took a process from 7232 KB to **2224 KB**: a 2048 KB heap,
64 KB of stacks and 112 KB of writable image. A whole desktop with a 3D cube
turning in it holds 47 MB where it held 148.

**The heap is now 92% of what a process privately holds**, which is where to
look next. It is 2 MB up front because §5.2 wants a small heap that collects
fast - the number is a deliberate choice about the collector, not an
oversight - so the change to want is starting smaller and growing on demand,
not making it bigger.

**Separate binaries per program remain the expensive answer to the smaller
half.** They would need a spawn that names an image (the clean form is a
region the caller filled, so the kernel still knows nothing about names), a
build that decides each binary's subset - an ongoing question about which
program needs TinyGL - and the servers left in the built-in image anyway for
the bootstrap. And they would save little now: what a `tracker` binary would
drop is TinyGL and minimp3, where the 2.8 MB every Lua application really
does need is already down to one copy for the machine.

### 4.2 IPC

Synchronous, rendezvous, no buffering in the kernel. L4 style.

It is simpler to implement, faster on the hot path (a send is a direct context switch to the receiver), and it avoids the queue-and-backpressure hell that ate Mach. Asynchrony gets built on top, in userspace, with a broker, when it is needed.

The cost is that writing code over synchronous IPC normally forces you into ugly state machines. Coroutines solve that (see 4.5).

A detail that is easy to forget and ruins server restart: **when an endpoint is destroyed, the kernel has to wake everyone blocked waiting on it with an error.** Otherwise they hang forever.

**And an endpoint ends with the process that made it.** The paragraph above says what destroying one has to do, and for a long time nothing destroyed an endpoint whose process died without doing it itself - killed, faulted, or unwound by an error nothing caught. Its clients waited for ever, the pool of ninety-six was one short for good, and anybody holding a capability to it could not tell it from a live one. `process_exit` destroys every endpoint the process created, before a parent's wait can return, so the waiting are woken with an error and every other capability to it goes stale.

The *maker* rather than whoever receives on it, and that is what keeps §10's level 2 possible: every server's endpoint is made by somebody else and handed over - the console's, `/Temporary`'s, `/Devices`'s and `/bin`'s by the kernel before init exists, the rest by init - so a server that dies leaves its endpoint behind for a restarted one to take up, with every client's capability still good.

**Holding a capability to an endpoint is the right to call it, and serving it is another** (29 December 2026). Receiving on an endpoint, waiting for its callers and destroying it need `cap.served`: the maker has it, and whoever has it may pass it on, to a child at the spawn or in a message, by adding `CAP_SERVE` to the index. Without that, what arrives can only call. Until then any client could take a server's requests or end it (`testing.md` 18.1421).

A holder finds out with `SYS_CAP_CHECK`, which resolves an index and uses nothing. Nothing else could answer: calling a live endpoint to ask blocks, and receiving on one can take a message meant for its server. The `/Running` registry asks it about every capability it holds before it answers a request, so **a name lasts as long as the endpoint registered under it**, and nothing has to unregister - which matters, because the window manager stopped with Control-C does not, and a process that is killed cannot. That was a bug before it was a rule: a second `wm` was filed as `wm2`, and a lookup of `wm` handed out an endpoint that had ended.

**A sleep can watch an endpoint without receiving on it.** The window manager
sleeps in `wait_input` - which is a call to the console server, whose
`CON_OP_WAIT` is the actual sleep - and collects its applications' requests
afterwards with non-blocking receives. So a request that arrived during the
sleep waited for it to end: 11.5 ms a round trip on an idle desktop. A timed
receive could not have fixed it, because the thread asleep is the console
server and the endpoint is the window manager's. `SYS_WAIT_INPUT_OR_CALL`
therefore takes a watched endpoint: the sleep ends on input, the deadline, or a
caller joining that endpoint's queue, and nothing is received. The window
manager hands the console a copy of its endpoint capability once, with
`CON_OP_WATCH`. **One watcher per endpoint**, a second refused; the queue is
looked at under the endpoint's lock before sleeping, and `ipc_call` wakes the
watcher under the same lock, so a caller either arrives first and is seen or
arrives after and finds the watcher blocked and findable. A dying watcher and a
destroyed endpoint both clear it.

**A server may ask who sent the message it has just received** (4 October
2026, `SYS_SENDER`): the process, its parent, its name and the file it runs.
For two years no server needed to know - each answered everybody alike, and
a reply token was all it held. The notification server was the first that
must not take a caller's word: a banner says which application is speaking,
and a person turns one off by that name. The kernel delivered the message,
so the kernel says where it came from; QNX's `MsgReceive` hands a server
the same thing. It is noted at the receive, one word in the receiving
thread, and asked for afterwards - a server that does not care pays that
word and nothing else.

**And the file a process runs is said once.** A name was always a label a
process could change, and so was the file beside it - `sys.name(name,
file)` - which made it worthless as an identity. The runner says the file
before the program's first line runs, and `SYS_SETNAME` refuses a second
one. What is still open, and written down rather than claimed: a parent
builds its child's namespace, so a parent that handed its child a false
`/Kosmos/Apps` could run its own code under another file's name. The kernel
does not know files, so closing that is a question for whoever serves
programs, not for this.

### 4.3 Capabilities

Each process has a table of them. Syscalls take an index into that table, never a global identifier.

A process cannot name what you did not hand it. There is no global table to enumerate, no path to guess. It is simpler to implement than Unix permissions and gives better isolation.

**A capability names an endpoint, a region of memory or an interrupt line**, and the kind is stored rather than inferred, so one can never be read as another. Each carries the **generation** of the object it names, which is what makes a stale capability - to an endpoint that was destroyed and whose pool slot has since been taken by somebody else's - refuse rather than resolve to a stranger. A capability travelling in a message carries the generation the *sender's* slot held, so one destroyed while the message was in flight arrives already stale.

**The table belongs to the process**, since 19 September 2026 (`threads.md` step 1). It was the thread's, which was the same thing while a process had one thread and the wrong thing as soon as it had two - a capability one thread received would be a number its sibling could not use. A kernel thread, which belongs to no process, keeps a table of its own.

**Thirty-two in the table, and pages beyond them.** An ordinary process holds a handful and allocates nothing; one that needs more takes a page of capabilities at a time, to 52,224. The wall is the machine's rather than a number's: a chunk is a page like any other and the reserve refuses one to a program eating it.

**A mapping holds its region, as a capability does** (30 September 2026, `kernel/sharemap.h`). A region's pages were held by capabilities alone, so a process could map one, drop its last capability and keep reading and writing pages the kernel would give to somebody else - a capability system with a hole in it, found when the network stack did it by mistake (`testing.md` 18.297). Now each mapping in a process's share window is a record that holds a reference: a region lives while anything names it *or maps it*, `SYS_SHARE_UNMAP` must name a whole mapping, and an exit lets go of every one after the address space. The same records keep the window's holes, so an unmapped range is the next mapping's - the window had been a bump pointer lowered only newest-first, and a server that let its clients' rings go out of order ran out of addresses.

**The lock is on writers only.** Two threads of a process can reach one table at once, so filling or emptying a slot takes the table's lock. Reading does not: a slot's kind is written last when it is filled and first when it is emptied, with release, and read with acquire - so a reader sees a slot finished or empty, never half written. That matters because every message resolves a capability: with the lock on that path an IPC round trip cost ten per cent more, measured (`testing.md` 18.118).

### 4.4 Namespaces and the protocol

The namespace is the root of the system. It is a kit, run inside each process by `new_namespace`, with no endpoint and no thread of its own, and it keeps that process's mapping of paths to server capabilities. This said "the namespace server" for a long time, and it never was one (`CLAUDE.md`, *Language split*).

When a process resolves `/Devices/temp`, the namespace returns the capability to the server that serves that node. From then on it talks to the server directly.

**The client never holds a direct, permanent capability to the server.** It holds a namespace node. That is what lets a server die, come back as a new process with a new endpoint, and have clients reconnect without knowing anything happened.

The protocol is typed records, not byte streams. It began as Lua tables, as below; every system server now speaks a declared shape instead, fixed fields in a header both sides compile against (`user/include/*proto.h`, `CLAUDE.md` *Principles*), and what still takes tables is an application's own name in `/Running`. The basic operations, as they were first written:

```
list(path)              -> array of names
read(path)              -> table
write(path, table)      -> ok
getattr(path)           -> attribute table
setattr(path, attrs)    -> ok
query(path, pred, cb)   -> live query handle
```

`read` returns a table, not a string. `fs.read("/Devices/temp")` gives `{celsius = 47.2}`, not `"47200\n"` to be parsed. This is where BeOS typed attributes go inside the Plan 9 primitive, and that fusion is what makes Kosmos Kosmos rather than two ideas taped together.

### 4.4.1 Colour on the console, and why it is a field

`write` to `/Devices/console` carries a colour: `0xAARRGGBB`, with zero meaning
the console's own. It is worth writing down because two other shapes were
available and both are wrong here.

**Not a mode.** The obvious spelling is set-a-colour, then print, then set it
back - which is exactly what the kernel does internally, and the kernel can,
because the kernel is the only writer. The console server is not: it serves
every program at once, and a Terminal window serves its children while they
interleave. Set-then-write is two operations another process can get between,
so one program's colour ends up on another program's line. A colour attached
to the bytes it applies to cannot do that.

**Not an escape code.** This system had already refused in-band escapes once,
for the boot log, and `kernel/console.c` still carries the reason: colour is
kept there as a *run list* beside the text, because the alternative was "an
escape language inside a boot log". The same argument holds one layer up and
is the same argument as every other declared shape here - a server should not
have to parse its payload to discover what the payload means.

**And not a run list either, which is the part that is not obvious.** A line
in several colours looks like it needs one, and it does not: the far side
appends until a newline arrives, so several writes join into one line on
their own. The protocol can already say everything a run array would say, and
adding one would be a second way to say it. The banner `neofetch` draws is
the case that proves it - its wordmark has diagonals either side and through
it, so each of those rows goes out as five or six writes.

**Names resolve before the message leaves the program.** `ns.write` accepts
`good` or `bad` as well as a number, and turns it into one. That is not
laziness about theming: a console program has no theme - it never loads
`ui.lua` - and the console it is writing to may be the kernel's, which exists
before the desktop and has no palette to consult. What it costs is output
that does not follow a theme change, and the field is already wide enough to
carry a name instead if that ever matters more than the simplicity does.

### 4.5 Concurrency

Three layers, with different costs. Do not mix them.

**Lua coroutines.** Concurrency inside a process, no parallelism. Zero synchronization. One server serves many clients on one stack, and the conversation with each is written straight through - read the request, find the file, write the answer - with a `yield` wherever it would have waited. This is the design's main lever, and `httpd` is the first thing to use it.

It needs one thing from below, and the shape of that thing is the whole lesson. A coroutine yields because it cannot make progress; something has to know *when it can again*, and that is a wait on many things at once - which this system did without for a long time. `netproto.h`'s `NET_OP_POLL` is it for connections, and it takes **two masks rather than one**, because "ready" is not a single question: a caller waiting to read wants to hear that bytes arrived, and one waiting to write wants to hear that room appeared. A single mask has to guess which, and the version that guessed deadlocked - it called a connection writable only when there was room *and* something still queued, so a client that acknowledged the whole ring in one go left the server waiting for news that could no longer arrive.

**Threads in a process.** `SYS_THREAD_CREATE`, since September 2026 (`docs/threads.md`): threads sharing one address space and one capability table, each with its own stack and its own block for thread variables. This paragraph said "there are none yet, and there is no syscall to make one" for two months after there was, and is corrected here rather than left beside a newer one.

**What threads wait on: a futex, and two more things for JetSki** (`docs/w2.md`, agreed by Diego on 11 November 2026: "yes to all"). A futex - `SYS_FUTEX_WAIT` while a word still holds what the caller saw, `SYS_FUTEX_WAKE` *n* - private to a process, the waiter the thread itself in one of a fixed table of buckets, so there is no pool for it; every lock in a process is `kosmos_lock` on it, which enters the kernel only when contended. Then memory reserved, then protected and released, **never writable and executable at once** - a JIT writes through one mapping of a region and runs from another, executable one; and a process's own thread suspended and its registers read, for a collector that scans stacks. None of it is a POSIX personality: no signals, no descriptors, and a fault on a guard page ends the process. All of it is threads and address spaces, which is what Nebula is for. **And the JIT is required, not optional** (Diego, 14 November 2026: "JavaScript need JIT for sure so adapt nebulas premises to make JIT WORK"): JavaScriptCore's JITs run on exactly this - the code pool mapped twice, written through one mapping and run from the `MEM_MAP_RX` one, as iOS has it run (`ENABLE_SEPARATED_WX_HEAP`). The premise is kept because a JIT costs nothing for it: every write JavaScriptCore makes to code already goes through one function. Were the two mappings to fail, a region writable and executable at once for a process that asks is the fallback, and it is a change to this paragraph, decided then. **A suspended thread is held where a killed one ends**: on its way back to user level, which every entry from user level passes through - so the scheduler never learned that a thread can be suspended, and a thread blocked in a call simply finishes it in the kernel and waits there for its resume.

**They are coming, and the reason they were refused has stopped being true.** This paragraph said "that is not a gap to be filled later": a process has one `lua_State`, so two threads in it would need a lock around the whole interpreter and would take turns; what threads buy - overlapping the *waiting* - coroutines already give; and overlapping the *computing* "needs a second core rather than a second thread". That last clause was written when there was one core. There are four now, eight on the ThinkPad, and **a process is homed on exactly one of them** - so however much work one program has, it can have one core, and a video decoder, a software renderer, an audio project's mix and a planet simulation are each exactly that kind of program. Diego, 19 September 2026: "Why don't we add threading? To the kernel!", "Every modern os has multi threading as well as multi processing", "Threading will give us a lot of room for speed and super responsive ui and os".

What stays true is the first half: **one Lua interpreter cannot be shared between threads**, and locking it would buy nothing. So a thread is either C - a kit's decoder, mixer or rasteriser, which never touches Lua - or a Lua state of its own, talking to the others through channels rather than shared tables, which is LÖVE's `love.thread` and the same idea as messages between processes, inside one. Coroutines stay what a program uses to wait on many things; threads are for using more than one core. `roadmap.md` 4j has the steps, and `docs/threads.md` will be written, as `smp.md` was, before the kernel changes.

**SMP.** All seven steps in `docs/smp.md` are done, on both boards, and the kernel is SMP-aware: per-CPU state through `TPIDR_EL1` and the x86 `GS` base, a spinlock, locked pools, one runqueue per processor with its own lock, per-endpoint locking in IPC, each processor with its own exception vector, interrupt controller, timer and idle thread, and an inter-processor interrupt worth a measured 25x on a cross-core wake. x86 adds a TLB shootdown, which AArch64's broadcast invalidates make unnecessary. New threads spread across every processor that arrived by default since 0.10.22 - 100% on all four cores under load, and the ThinkPad's desktop across all eight - once the display harness passed with it on, which it did when `ipc_call` stopped losing a reply to a receiver on another core. `opt/kosmos/smp=N` narrows it, capped at the processors that arrived. `docs/smp.md` has the measurements.

Turning SMP on early kills the project. With one core the bugs are deterministic. With four you get races that appear once every thousand boots, and you are debugging over UART.

That argument shaped the whole order in which it was built, and the shape is worth keeping: each step had to be *checkable* on its own. A parked core touches no shared structure, so it proves the bring-up without introducing a race; an idle thread on a secondary proves the core is alive without letting it near a shared queue; and the locks came only when there was a second scheduling core to contend for them. The step the plan put second - "take locks with one core, uncontended" - was skipped precisely because it is the one increment nothing can check.

**This section used to promise four things "from day one, and costing nothing", and every one of them was false.** It said there were no loose mutable globals, that `TPIDR_EL1` held a per-CPU pointer from the start, that the scheduler had a per-CPU runqueue with one CPU in it, and that there was a comment at every spot a lock would go. `current` was one global in `thread.c`; `TPIDR_EL1` had never appeared in `arch/` or `kernel/`; the runqueue is `head[]` and `tail[]` at file scope in `sched_prio.c` *today*; and there were no such comments. The same claim was in `CLAUDE.md` and in `roadmap.md`, written before there was a kernel to describe and never revisited, because prose has no `make test`.

Half of it is now true because somebody wrote it, seven months later and as a piece of work with a document and a suite behind it. The list is left here as a correction rather than deleted, because **an intention written in the present tense reads as a fact**, and this one was read as one for two years.

When the rest of SMP arrives, the hot spots will be the page allocator (fixed with per-CPU caches), TLB shootdown (on AArch64 the broadcast is hardware, with `TLBI ... IS`, which saves considerable work compared to x86), and cross-core IPC. For the last one the known solution is affinity: servers live on one core and clients migrate toward the server.

None of this touches userland. A Lua server neither knows nor cares which core it runs on. That is the advantage of having chosen microkernel plus message passing, and it is the opposite of what BeOS did, which pushed threads with shared memory all the way into applications and paid for it with complexity in every one.

---

## 5. Lua

### 5.1 Why

30k lines of clean C89. You can read the entire interpreter, and in a learning project that is worth more than any feature. V8 is millions of lines.

It is designed to be embedded in a hostile environment: you provide the allocator, error handling assumes no OS, `lua_State` is a self-contained heap.

First-class coroutines, which is what makes synchronous IPC writable.

And tables as the only structured type, which is what allows the protocol to be the data model.

Vanilla Lua 5.4. **LuaJIT stays out**: it is stuck on 5.1, it is hostile on bare-metal AArch64 (it needs executable memory, W^X, i-cache invalidation) and it adds complexity exactly where you do not want it.

### 5.2 The GC

This is the real problem. The 5.4 GC is incremental, not realtime: steps are bounded in work, not in time. With a large, fragmented heap, one step can blow the frame budget.

Mitigations, in order of importance:

1. One `lua_State` per process, with a heap limit. ~2MB for servers. A small heap collects fast, and this comes for free from the design.
2. In the app server, run the GC by hand after the frame flip, with a calibrated `collectgarbage("step", n)`. Never let it decide during drawing.
3. Zero allocations in the compositing loop. Pre-allocate and reuse.
4. Test generational against incremental and measure. For the pattern of many short-lived message tables, generational usually wins.

### 5.3 Sandboxing

Lua is not isolated by default. `debug.getupvalue` and `debug.setmetatable` break any abstraction, and loading unverified bytecode gives direct arbitrary execution.

Kosmos does not depend on the language for isolation. Isolation is the EL0 address space plus capability validation in the kernel.

Still, two rules:

- **Loading precompiled bytecode is forbidden.** Source only, always.
- **The list of libraries available inside a process is part of the security model**, not a configuration detail.

### 5.4 No LuaRocks

Not out of dogma. Out of structural incompatibility.

C bindings load with `dlopen` and Kosmos has no dynamic linking, no ELF loader, no full libc. Pure-Lua libraries assume `io`, `os` and `require` with global filesystem paths, and none of those things exist here. And LuaRocks is a Unix app: it runs subprocesses, invokes `make`, speaks HTTPS.

What can be reused, by copying individual files:

- Pure Lua without stdlib: goes in as is (`dkjson`, `luaunit`, algorithms)
- Pure Lua with stdlib: goes in if you implement the functions it uses, which are sometimes three
- Small C bindings with no dependencies: recompilable. `lpeg` is 3000 lines and is well worth porting for the shell.

There is a deeper reason beyond the technical one: `io.open("/etc/passwd")` is semantically incoherent in Kosmos. A library doing that is assuming a model of the world the system rejects. Importing them would be POSIX coming in through the back door.

### 5.5 Our own packages

A package is a directory with a manifest declaring dependencies and capabilities. `require` resolves against the process's namespace, not a global path.

A free consequence: two processes can see different versions of the same library without conflict, because each has its own namespace. It is the problem npm and pip never solved well.

---

## 6. Language split

**C is what runs on behalf of another process. Lua is what runs for a
person.** The line is a layer: if something else's correctness or timing
depends on you, you do not get a garbage collector.

### C

The whole kernel (section 4.1), the drivers, and **every server**: the
audio server first, then `devices`, `appfs`, `binfs`, `libfs`, `console`,
`ramfs`, and `diskfs` last, on 29 September 2026 (`docs/diskfs.md`). The
kits, which are C a process runs inside itself: `gfx`, the PDF Kit, the
Crypto Kit and the rest, reached through `/Kosmos/Kits`. And the userland
runtime: the interpreter, the `lua_State` allocator, the syscall bindings,
the minimal freestanding libc, and the table serialiser.

### Lua

Applications, programs, and the libraries they use - the UI kit, the
namespace (a kit run in the caller's own process, never a server), the
shell, and the window manager's layout, focus, damage and event routing,
whose pixel work is C in `gfx`. `CLAUDE.md`, *Language split*, has the
measurement that kept the window manager here: about a ninth of a busy pass
is Lua, against seven eighths in pixels that are already C.

### How this section used to read

It said "C is what touches hardware or defines the isolation boundary. Lua
is everything else", and put the namespace server, the filesystem servers,
"the entire app server, including compositing", init and supervision in
Lua. That was the system's first shape, and the audio server is what broke
it: a server on the period path, in Lua, with a collector inside a 5.8 ms
deadline. The rule was a judgement about which paths are hot, and a
judgement missed the third path; a layer does not need anybody to remember
it. Every server has moved since, one at a time, and the namespace was
never a server at all.

### Where that C actually runs, which is not where people assume

**Almost none of it is in the kernel.** The interpreter, the serializer, the
libc, `gfx.c`, `stb_truetype` - all of that is compiled into the *user*
image, a different binary from the kernel, and it runs at EL0 with the
process's own page tables. A process is Lua source and the C that runs it,
in one address space:

```
   one process, EL0
   +--------------------------------------------------------+
   |  the program, and the libraries it loaded    Lua source |
   |  ui.lua, gfx.lua, kfs.lua, theme.lua         Lua source |
   |  - - - - - - - - - - - - - - - - - - - - - - - - - - -  |
   |  the Lua interpreter                                  C |
   |  gfx.c        fill, blit, blend, glyphs, discs        C |
   |  stb_truetype outlines                                C |
   |  serialize.c  a table to bytes and back               C |
   |  libc         memcpy, malloc, snprintf, setjmp        C |
   +--------------------------------------------------------+
```

So the split is **not** about privilege. A bug in `gfx.c` can corrupt the
process it is in and nothing else, which is the same blast radius as a bug
in the Lua above it. That is why the speed exceptions are allowed at all.

### Kits: C in your process, reached through the namespace

That C is reached two ways, and they are not equal. `sys` and `gfx` are
opened into every Lua state by `kosmos_lua_open`, because every process asks
the kernel for things and every process can draw. Everything else is a
**kit**: `use("/Kosmos/Kits/pdf")` asks `sys.kit`, which builds the table from the
list in `sys_user.c`, and a program that does not ask does not have it. The
caller writes the line it would write for `use("/Kosmos/Libraries/ui.lua")`, so a hot loop
moved into C changes no call site.

**A kit is never also a global.** Doom's, Quake's and the Super Nintendo's
were: `gfx.c` opened each into every Lua state, as `doom`, `quake` and
`snes`. The rule they broke was already written down, in the comment on
`use` in `init.lua` - "what you were not given, you do not have" - and every
process, the shell included, had been given three game cores. That part was
invisible. What showed was the shell: a word that already names something in
its environment goes to Lua, so that `print` stays the function and no
installed program can shadow the language. A global named after a program
hides the program. On 12 September `snes --scale 3` at the prompt printed
`table: 0x00000081002300` and ran nothing, `--scale 3` having become a Lua
comment; `doom` did the same in the default image, and `quake` in a `MEGA=1`
one. `wm snes:--scale 2` and launchers worked, because they start
`/Kosmos/Apps/snes.lua` by path, which is how it went unnoticed.

They are `/Kosmos/Kits/doom`, `/Kosmos/Kits/quake` and `/Kosmos/Kits/snes` now, in the list only
where the image compiles them, and each program asks with `pcall` and says
which build it is on when the answer is no - as `browser.lua` asks for
`/Kosmos/Kits/web`.

**The move went wrong once itself, and how is the other half of the rule.**
One `lua_setglobal` stayed behind in `snes_kosmos.c`. A kit's build function
has to leave its table on top of the stack; that call popped the table into a
global instead, so `sys.kit("snes")` returned what was underneath - its own
argument, the string `"snes"` - and `snes.lua`, seeing a string, said the
image was not built with SNES=1, in an image that was. A refusal, from the
right program: the harness phase written for this bug passed it.

So four checks hold it, and each sees something the others cannot:

- `make test` searches the C for `lua_setglobal` outside `kosmos_lua_open`.
  It reads the source, so it sees every build variant, `MEGA=1` included,
  and it is what found the leftover.
- `tools/luaglobals.py` no longer lists the three names for `/bin`, so a
  program that reads one as a global again fails the build.
- The display harness walks `/bin` against the shell's own environment and
  fails on any program hidden there, whatever it is called.
- And it asks the image for its kits, requires each to be a table, and
  refuses "not built with" from a program whose kit is listed
  (`testing.md` §18.40).

### A vendored library by its closure: the H.264 Kit

FFmpeg is a million lines and its H.264 decoder is about a hundred files of
them. **Which hundred is decided by the linker, not by reading**:
`tools/ffmpeg_vendor.py` runs FFmpeg's `configure` for this system with only
the decoder enabled, compiles everything its build would, links the kit's
entry points against the lot with the map switched on, and keeps the
archive members that were pulled in - 95 of 173 - and every header they
include, byte for byte, in `runtime/upstream/ffmpeg/`. It writes the object
list the Makefile compiles as well, so the two cannot drift. That is how
`musl-math` was chosen, and it answers "why is this file here" with a
symbol rather than an opinion.

**`configure` cannot see a Kosmos process** - its tests link a program and
there is nothing to link against - so what it concluded is corrected by
rules the script applies and prints: a maths or system function is present
exactly when `runtime/include/` declares it (FFmpeg defines a static
fallback for any it believes absent, and a static definition after a
declaration is an error, so this has to be true both ways); no system
header counts, `unistd.h` least of all; and `--disable-asm`'s "a machine of
no known shape" is told that both targets are 64-bit, little-endian and
load from any address. Nothing vendored is edited, and a new FFmpeg, or AAC
beside H.264, is the script run again.

**The kit is a conversation, not a function**, which is what separates it
from `gfx.jpeg`: a picture is built from pictures before and after it, so
samples go in in decoding order and pictures come out in showing order, a
few behind. Samples go in by address and pictures come out onto a surface,
through `gfx_draw_i420` - never a Lua string either way, the audio server's
lesson. Two of FFmpeg's defaults are wrong for a caller that does not probe
a file before playing it, and the conformance test found both
(`testing.md` 18.181): the reorder depth is taken from the standard rather
than guessed, and cropping is to the pixel rather than to an aligned column.

**The sound came through the same door**, with one decoder named in the
script and a kit beside the first: `/Kosmos/Kits/aac`, one frame in and sixteen-bit
PCM out, shaped like `/Kosmos/Kits/mp3`'s so the film's sound treats them alike.
More than two channels are mixed to two inside the decoder rather than
after, because only the decoder knows which channel is which: FFmpeg hands
them back in its own order, and a stream with a program config element
names an order of its own.

**And the film kit took the clock, not the loop.** It had said it owned
neither, and that stopped being true the day a film had sound: time is the
sound's - frames that came out of the speaker - and a picture timed by
anything else drifts from it, and only the kit hears the sound. So a film
has `play`, `pause`, `seek`, `position` and `tick`; the application still
runs its own loop, calls `tick` on each pass so the sound's ring stays
full, and asks `position` what moment to draw. A film without sound, or a
machine without a device, keeps time by the counter behind the same
methods. A film's ring is 32 periods, 186 ms, where Music's is 8 - the
choice `audio.lua` already describes for a video player, which would far
rather be late than skip.

### One scene, drawn two ways: the 3D Kit

Cafesa3D (`roadmap.md` 4l) arranges a scene in a rasterised view and judges
it in a ray-traced one, and both read the same objects - so the objects live
in C, in `/Kosmos/Kits/3d`, and the application holds their names and its own
state. **An object is its id** on the Lua side: nothing that points into the
scene crosses the boundary, because removing an object moves the ones after
it, which the kit's own test found the first time it kept a pointer.

**The Solid view is the kit's own rasteriser, not TinyGL.** The GL kit was
the first answer and was set aside for three reasons, each a fact about
this use rather than about TinyGL: picking and Blender's outline both want
the *object* on every pixel, and TinyGL has no buffer for it; TinyGL is fed
a vertex at a time, so every change to a sphere would be a thousand calls
through Lua; and the ray tracer needs the scene in C whatever draws the
Solid view. So the kit keeps a depth buffer of 1/z - linear across the
screen, cleared with a memset - and an object buffer beside the pixels, and
the outline is read from the object buffer, so it follows what can be seen
of the selection as Blender's does.

**A shape keeps its numbers.** A sphere is a radius, segments and rings, and
its triangles are a cache of them, rebuilt when they change - which is what
lets Cafesa3D keep a primitive's numbers editable where Blender shows them
once. Every triangle is anticlockwise from outside, so the back of a shape
is skipped by its winding, and the host test holds every shape to that at
several sizes.

**Every acceleration the machine has** - Diego: "Make sure we used all
available acceleration modes from simd and avx and in the future gpu
acceleration when available", and "So I expect cafesa3d uses all available
cores". The hot loops are vector code held to a scalar reference: for
`yuv.c` the reference is a scalar version in the kit, and for the ray
tracer it is the test's - a loop over every triangle in the scene, in
double precision, which the vector hierarchy must agree with ray for ray.
NEON and SSE now, AVX once the kernel saves its registers (6l). Renders use
a worker thread a core: C threads exist and every new one is placed on the
least busy core, and since `malloc` is not yet under a lock and there is no
futex (`threads.md` steps 7 and 5), the workers allocate nothing and share
out tiles through an atomic counter. And the kit's interface is a scene and
"draw it", never how, so a GPU renderer can stand behind the same calls
when Kosmos has one (7.1).

**The ray tracer is the kit's, not a kit of its own** (`k3d_trace.c`). The
roadmap once named a `/Kosmos/Kits/ray`; but a render reads the very objects the
Solid view draws, so a second kit would have been a copy of the scene
behind a second interface. It traces two ways, as `docs/cafesa3d.html`
drew: *Final* is path tracing, Cycles' method, and *Preview* is Whitted's.
What decides its shape:

- **Shapes as they are.** A box and a plane are traced as themselves, and
  so are a smooth sphere and cylinder, in the object's own space - an exact
  outline at any size. A flat-shaded sphere, or a cylinder of three sides,
  is its facets, because that is what was asked to be seen.
- **Four at a time**, and only where the time goes. The hierarchies are
  four-wide - one ray against four boxes in one pass - and a mesh's
  triangles are packed four to a packet, so the two loops a ray spends its
  life in are NEON and SSE, in the compiler's vector types as `gfx.c`'s
  blitter is. The shading is not, because it is not where the time is. On
  this Mac: 13 million rays a second on one core, 3.2 to 3.4 times that on
  four, and 76 to 116 million on ten for the three sample scenes.
- **A snapshot, and nothing shared that moves.** A render copies every
  object, mesh and material when it starts, so the workers never read what
  the application is changing; it is started again when anything changes.
  A tile's next pass waits for its last, so no two threads add into the same
  pixels, and each sample's random numbers come from where it is rather
  than who drew it - so a render is the same, bit for bit, on one thread or
  four, which the test holds it to.
- **Below every window.** The workers step down to the LOW band as they
  start (`SCHED_SET_MY_BAND`, which only goes down): the machine is the
  render's when nothing else wants it, and the window that shows it stays as
  quick to answer as it was. That is the responsiveness principle applied
  to the heaviest thing an application can do.
- **Textures are worked out, not stored** (`k3d_texture.c`). Blender's
  Brick, Checker, Noise and Wave, as functions of the point on the
  surface in the object's own metres - its space times its scale, so a
  stretched wall has more bricks rather than longer ones. Nothing is
  unwrapped, nothing costs memory, and a brick knows a wall from a path by
  which way the surface faces, as Blender's box mapping does. Each gives a
  height as well as a colour, and the tracer tilts the surface's normal by
  the height's slope: mortar is a groove with no more triangles than a
  box.
- **A mesh is a kind like the others**, its triangles given rather than
  made from numbers, and each corner's normal the faces round it within an
  angle weighed by their angle there - Blender's auto smooth. By area
  instead, a cube's corners leant towards whichever faces were split
  through them, which the kit's test caught.
- **Sparks are noise, not light.** A glossy surface that waits for a random
  bounce to find a small bright lamp makes a picture of white dots - the
  first renders had them. Each lobe samples the lamps directly instead, and
  light that has already bounced off something matte is held to a ceiling,
  as Cycles' indirect clamp does.

### Where the line really falls: structure or a loop over bytes

The rule at the top of this section answers "may this be C". It does not
answer "should it be", and the honest answer to that only arrives with a
measurement. There is now one worth writing down, because it is the
clearest example this system has produced.

The filesystem journal was written entirely in Lua, including a checksum
over every block of a transaction - FNV-1a, a byte at a time. Creating a
file went from 21 a second to 14 when the journal landed. Stubbing out only
the checksum brought it back to 20.5.

| | files a second |
|---|---|
| before the journal existed | 21.0 |
| with the journal, checksum in Lua | 14.4 |
| with the journal, checksum stubbed out | 20.5 |
| with the journal, checksum in C | 16.7 |

Read that table twice, because it says something surprising. **The journal's
own work - transactions, ordering, recovery, writing every block twice -
cost about two percent.** Hashing four kilobytes a byte at a time through
the interpreter cost the other thirty.

Nothing about the *structure* of a journal wanted to be C. One loop over
bytes did, and only a profile could have said which. Moving that loop to C
recovered about half of what was lost; the remaining gap is not explained
yet and is worth chasing before anything larger is concluded from this.

The line, then, is not "platform in C, applications in Lua". It is:

- **Decisions, dispatch, protocol, state, layout: Lua.** Measurably cheap,
  and where every advantage below lives.
- **Loops over many bytes, pixels or samples: C.** Measurably expensive,
  and no reload value - nobody hot-patches a checksum.

### Why the servers stayed in Lua, stated as costs

**They did not stay.** All seven moved between August and September 2026,
and §1 records what the experiment returned. The costs below were real and
were paid; they are kept because they are the honest price of the decision,
not an argument that was lost.

The proposal that arrives naturally at this point is: the window manager,
the filesystem, the namespace server are *platform*, nobody edits them,
write them in C and have them be fast. It is a serious proposal and these
are the things it would cost.

**Every server would have to marshal.** Today a server receives a Lua table
and returns a Lua table, and there is no marshalling code anywhere in the
system - not a line. A C server has to parse the serialised bytes into C
structures and rebuild them on the way out, or reimplement dynamically
typed tables in C, which is writing Lua again under worse conditions. That
is the IDL-and-generated-stubs work section 3 rejects SOM for, arriving
through the back door.

**Hot reload stopped at the boundary, and then stopped.** This argued that
`fs.reload` replaces a running server's code without losing its state or its
clients, and that the project's own definition of done - "Doom at 35fps next
to a prompt where you redefine the window manager while you play" - would
not survive a C userland. That was true and it is now moot: reload was
removed in September 2026 (§10), so this is no longer an argument for
keeping anything in Lua. The window manager's Lua half is still Lua, but for
the reasons below rather than this one.

**Portability, which is a stated goal.** The 26,000 lines of Lua userland
are recompiled for a new architecture exactly zero times, and cannot carry
an endian or alignment bug. The C has already produced one endian bug, in
the serializer, and every line of it is code that has to be got right again
per target.

The counts, measured rather than remembered — this paragraph said 16,000 and
11,000 for months, and both had drifted well past being round:

| | lines |
|---|---|
| Lua userland (`user/**.lua`, less tests) | 26,241 |
| the kernel side (`kernel/ arch/ hal/ boot/`) | 14,533 |
| userland C we wrote (`user/**.c`, `.h`) | 11,542 |
| — of which the seven servers and their headers | 3,715 |
| the libc and the Lua glue | 2,999 |

**The complexity budget.** Section 3 takes Oberon's constraint seriously.
26,000 lines of Lua is not 26,000 lines of C — and the seven servers are the
evidence for the exchange rate rather than against it: they cost 3,715 lines
of C and protocol headers to replace roughly 1,400 lines of Lua, which is the
price of a declared shape and no collector, paid deliberately.

**And the experiment loses its result** — which is what this said, and which
is no longer a reason not to, because the experiment has since run to
completion. §1 records what it returned: the thesis held everywhere the
shape is the caller's to choose, and failed at the boundary where a server
must stay correct against a caller that is wrong. The servers moved to C
knowing that. What remains an argument against a *wholesale* C userland is
the paragraph above this one and the two below it, not this.

### What would change this decision

Not an argument - a measurement. The costs above are real and so is the
speed, and the way to settle it is to build one hot server path both ways.

`kfs.store` is the right subject: it is self-contained, it is measured
already, and `tools/test_kfs.lua` tests the format on the host so a C
version can be held to exactly the same checks.

- If the C version is several times faster, the platform should follow it
  and this section is wrong.
- If it is fifteen or twenty percent, the cost was never the interpreter -
  it is the block I/O and the round trips, which are the same in any
  language - and the question is closed.

The prediction on record, so it can be wrong in public: **fifteen percent.**
A file create is about sixty milliseconds and roughly fifteen block
operations at three milliseconds each, none of which cares what language
asked for them.

**It was built, and the prediction was wrong.** Not as `kfs.store` alone:
the whole disk server moved to C on 29 September 2026 (`docs/diskfs.md`
step 3), held to the Lua format block for block, and was measured against
the Lua server on one disk (`testing.md` 18.283): `getattr` 350 to 235 us,
a 4 KB read 410 to 276, `setattr` 1,912 to 548, random 4 KB reads 1,796 to
3,824 IOPS - one and a half to three and a half times, not fifteen
percent. Part of that is the shape rather than the interpreter: a query
scans once rather than walking an index, and attributes are read when
asked for. The servers were C by then on other grounds (*Language split*
in `CLAUDE.md`); what stays true of this section is the argument against a
wholesale C userland, for the policy code above the servers.

### Why C and not Rust

Lua is 30k lines of C and it is the system's central piece. With a Rust kernel, that C exists anyway but inside an `unsafe extern`, with raw pointers and a raw allocator. You get all of Rust's costs and no guarantee where it matters most, because the real risk surface is the kernel↔Lua interface.

And the detail that closes it: **Lua's error handling uses `longjmp`**, which jumps up the stack without unwinding it. Rust's `Drop` implementations never run. A destructor that does not execute is exactly what Rust promises to eliminate, and here it would happen on the hot path.

Separately: this is a project for learning OS work, not for learning Rust. Fighting the borrow checker over inherently cyclic structures (every scheduler is a list of threads pointing at each other) while learning bring-up is a guarantee of dying at stage 2. And all the reference material (9P, Haiku, seL4, the Pi examples) is in C.

Rust has a place later, in userland, above the message boundary. A filesystem server in Rust speaking the protocol is perfectly reasonable at stage 8. The microkernel gives that freedom precisely because it does not force everything to share a language.

### C discipline

With no compiler looking after you, the guardrails go up from day one:

```
-std=c11 -ffreestanding -nostdlib -Wall -Wextra -Werror
-fno-common -fno-strict-aliasing
```

Plus: two functions `mmio_read32`/`mmio_write32` with the barriers inside instead of loose `volatile`; stack guard pages as soon as there is an MMU; `-fsanitize=undefined` with our own handler, which works freestanding and catches odd things; `_Static_assert` on every struct that crosses the boundary with assembly.

There will be little assembly and it comes early: entry point, exception vector, context switch, barriers. A few hundred lines of AArch64 in total.

---

## 7. Graphics

### 7.1 No GPU

The framebuffer is enough, and the numbers confirm it. 1920×1080 at 32bpp is 8.3MB per frame. At 60fps, 500 MB/s. The Pi 5 has ~17 GB/s of real LPDDR4X bandwidth. There is an order of magnitude to spare.

And in practice the whole screen is never redrawn. With damage tracking, moving a window is a couple of hundred KB.

GPU acceleration is for effects, transparency and scaling. Kosmos wants to drag windows with one frame of latency, which is a problem solved in 1997.

**That is the desktop, and it is not the whole of what Kosmos draws.** A
scene of a million triangles, a ray-traced render, a game at 4K are not
problems solved in 1997, and Diego wants them faster than a CPU makes them:
"in the future gpu acceleration when available" (25 September, for
Cafesa3D), and 4h's "real GPU rendering". So the compositor stays on the
CPU, where the argument above still holds, and the heavy renderers - the 3D
Kit first - keep interfaces that say *what* to draw and never *how*, so that
a GPU can stand behind them when there is a driver for one. What has no GPU
is the desktop, not the system.

### 7.2 The trap that does matter

**The framebuffer is usually mapped as uncached device memory.** Writing there is 10 to 50 times slower than to normal RAM. That is the mistake that kills performance, not the absence of a GPU.

Rule: **always draw into a backbuffer in cached RAM, and do a single blit of the dirty rectangle to the framebuffer at the end.** All the blending, clipping and text happens in fast memory. The only contact with slow memory is a sequential blit, which is the case where write-combining works well.

If at some point there is a cached-mapped framebuffer, a cache clean by range goes in before the display controller reads.

### 7.3 Where fluidity is won

BeOS ran on 1998 Pentiums with no useful 2D acceleration and felt better than systems do today. That came from architectural decisions, not graphics ones:

1. **Input on a highest-priority thread, always.** Non-negotiable. If an app hangs while drawing, the window keeps moving.
2. **Double buffering with damage tracking.** Never a full redraw.
3. **One message port per window, each with its own coroutine.**
4. **Synchronize with vblank.** Without it there is tearing no matter how fast you draw.
5. **Blocking in the compositor is forbidden.** If an app did not respond, compose with what it had.

Fluidity is consistent latency, not high throughput.

### 7.4 The drawing model

Two real options. Kosmos picked the second, and on 9 October 2026 changed
to the first.

**A — the app draws into its own buffer and the server composes.** What every modern compositor does: Wayland, today's macOS.

**B — the app sends drawing commands.** `{op="rect", x=10, y=10, w=100, h=50, color=0xff0000}`. Pure message passing. It is the X11 model and the BeOS app_server model.

**B was the choice for the first year**, on two grounds: shared memory between processes broke share-nothing and needed a kernel primitive, and a window of ~50 commands a frame cost little against the blit the server did anyway. Commands are data, too - they can be logged and replayed.

**A since 9 October 2026** (`docs/astra-display.md`, D1 and D2; Diego on the Kosmos Board: "Every window draws itself"). Both grounds had gone. Shared regions arrived for pixels that are produced - Paint, the 3D demo, Doom, film (`gfx.md`) - and became ordinary. And B put every window's drawing on the window manager's thread, in Lua: when the window manager is split into a window server in C and a shell in Lua (D3-D5), the commands would have had to be carried out by one of them - a drawing interpreter in C, or Lua on the frame path. So the UI kit draws a window's frame in its own process, with the same `paint.lua` the window manager used, into a region of two pictures, and commits it; the window manager composes and draws nobody's pixels. The same window drawn both ways was the same in every pixel, at 100 and 150 per cent, before the commands were retired (`testing.md` 18.501-18.507). What A costs is one more picture a window in memory.

### 7.5 Drivers

Under QEMU: ramfb, and virtio-gpu's 2D half since 29 September 2026
(`roadmap.md` 4h a) - `make GPU=virtio qemu`. About three hundred lines,
and the difference that matters: virtio-gpu shows a copy of the pixels the
host keeps, so whatever draws on the screen says what it drew
(`hal_fb_flush`).

On the Pi 5: the firmware leaves a configured framebuffer before the kernel starts. You ask for it over the mailbox and it returns physical address, width, height and pitch. That is the entire video driver; the VideoCore VII does the scanout to HDMI.

Two details that cost an afternoon each if you do not know them: **the pitch is almost never `width × 4`** (the firmware aligns it, and assuming otherwise gives the classic skewed image), and **the channel order on the Pi is usually BGRA**.

---

## 8. Filesystem

### 8.1 There is a real filesystem

One tree on the SD card, persistent, with real files:

```
/system    binaries and config
/Kosmos/Libraries       Lua libraries
/apps      installed apps
/Home      user data
```

If two processes open the same file, it is the same file. There are no copies and no divergent views.

What does not exist is every app seeing the whole tree. The shell and the file manager do see all of it, because the launcher mounts the root for them. A normal app sees the portion it declared in its manifest.

It is the same thing a container does on Linux. The difference is that there it is opt-in and complicated, and here it is the only form that exists. There is no "no namespace" mode to fall back to.

### 8.2 Attributes and live queries

Attributes live alongside the file, typed and indexed by the filesystem server. Not inside the file, not in a sidecar.

Live queries are the part of BeOS nobody replicated and that neither macOS nor Linux has today: you register a predicate over attributes and the server sends you a message when the result set changes. No polling. If another process writes a file that matches your query, your view updates on its own.

This paragraph used to say FAT32 at first, because the Pi's firmware boots from it, and an own filesystem later. The own filesystem came instead: kfs, with the attributes on disk and the index rebuilt at mount (§8.3). FAT32 has no attributes, no journal and no way to say what a file is, and Kosmos's disk is not FAT32.

**FAT32 and exFAT come back only as other machines' drives**, decided on 14 September 2026: Kosmos's own reader, read-only first, so a flash drive's files can be read in Kosmos. They are somebody else's filesystems, mounted, and nothing Kosmos stores lives in them. FAT16 is read too, since it is the same reader, and names are found without regard to case, as FAT finds them - which is the one place a path under `/Drives` does not behave like a path in kfs.

### 8.3 What is in memory and what is on disk

All of the above works today and none of it is persistent. The attributes are real, the index is real, and `watch` really does park a caller's reply until the result set changes. They live in the ramfs server's own tables.

The division M8 introduces is therefore narrower than it looks:

- **On disk**: the tree, the file contents, and the attributes. Everything a filesystem must not lose.
- **Not stored**: the index. It is derivable from the attributes, and derivable state that is also stored is state that can disagree with itself - which on a filesystem means a query returning a file that is not there. Not storing it removes both the B+tree and the class of bug where the index and the truth drift apart.

**And on the disk, since 29 September, not kept either** (`docs/diskfs.md` step 3). The disk server in Lua built its index in memory on the first query and kept it; the one in C scans what a query is asked about - the folder named and what is under it - reading each file's facts and attributes against the terms. An index kept by path meant every request had to be put in the disk's spelling first, while one existed: a second walk of every path, 38% of a random read (`testing.md` 18.273). Queries come from `find`, Tracker's search and the query suite, never from anything on a frame's path; `/Temporary` keeps its index, in the ramfs server's tables, because its `watch` answers from it.

That is a scale judgement and it is written down as one, so it can be revisited honestly: it holds while scanning a folder is cheaper than the complexity an index costs, and stops holding at a file count this system is nowhere near. `docs/diskfs.md` step 3b measured it - a folder under a millisecond, two thousand files six to fifteen - and Diego chose the scan on those numbers (`testing.md` 18.283).

**Commits are grouped, since 15 November 2026** (`docs/diskfs.md`, *Grouped commits*). The journal used to commit every operation before answering it. That made each write durable the moment it returned, and cost a stick's flush per write, which made JetSki's slowness the disk's: on the M700, 66.8 s of a 75 s page load was spent writing. An operation is now a step in an open group, and the group commits on `fsync`, at half the journal, or a second after its first step. Durability is what `fsync` asks for, as on every system with a page cache. What a power cut can cost is the last second, and never consistency, because a group is committed whole or not at all.

### 8.3a `/Home` always exists, and says which kind it is

`/Home` is the disk - what somebody has, their applications among it - and
it is the persistent one by definition. It was one of three subtrees of the
disk, beside `/system` and `/user`, until 27 September: what the system
ships is in the image, `/Kosmos`, and what somebody installs goes in
`/Home/Apps` (`roadmap.md` 6s c3), so those two held almost nothing and are
no longer mounted; a disk made before keeps them, unseen.

**On a machine with no disk it is backed by memory instead**, and that is a
decision rather than a fallback that crept in. The alternative was `/Home`
simply not existing there, and it fails on the machine this is aimed at:
`docs/thinkpad.md`'s ThinkPad has NVMe and no NVMe driver, so it is a
diskless machine for now - and Tracker makes `/Home/Desktop` when it is
missing, so no `/Home` means no desktop at all. A first boot with no
desktop is not a first boot worth having.

**The principle it has to answer is `init.lua`'s**, written about read-only
`/bin`: *a write that appeared to work would vanish at the next boot, which
is worse than being told no.* That is exactly what a volatile `/Home` does,
so it is answered rather than ignored: **the failure that principle guards
against is a silent one, and this one is announced.** The boot log, `df`,
`machine` and `neofetch` all say "in memory and will not survive" - and they
said it for a long time before it was true, which is how the gap was found.

The shape that makes this safe is that **the decision is taken once, at
boot, and inherited.** A process that worked out for itself where `/Home`
was could disagree with the process that started it, and then `ls /Home`
would answer differently depending on who asked. The shell probes for a
formatted disk, mounts accordingly, and every process it spawns is told -
including the window manager, and the Tracker the window manager starts.

When there is an NVMe driver, `/Home` becomes persistent and nothing else in
the system changes.

**The drive's own cache is part of the journal's order**, since 0.12.501. A drive
may keep writes in memory and put them on the disk in any order. So `diskfs` flushes
that cache twice for each commit: after the commit's header, before any block goes to
its place, and after those blocks, before the header that marks the commit done. The
second used to come after that header, which let it reach the disk first. A file's own
bytes, written outside the journal, are flushed with the first: a power cut before that
flush has finished can leave a new file whose bytes never arrived.

### 8.3b The journal holds the structure, and a file's bytes are written once

Decided on 24 September 2026, for the camera's recordings (`roadmap.md` 6d),
by Diego: *journal only metadata*.

kfs journalled every block a write changed, the file's own bytes included.
So every data block went to the disk twice, and no write could be larger
than the journal: 254 blocks with the file's metadata, just under a
megabyte. A recording at 640 by 480 passes that in about four seconds.

So a file's contents go straight to blocks that nothing points at yet -
newly allocated, and never one the same transaction freed - and only the
structure goes through the journal: the inode, the bitmap, the directory
entry. Before the commit the old file is whole and the new blocks are free
space; after it the new file is whole. It is ext4's default, `data=ordered`,
for the same reason.

What it keeps is the whole point of the journal: an operation happened or
did not. What it adds: a rewrite needs room for the old file and the new one
until the commit, because nothing is overwritten in place. What it moves is
the power-loss window - data landed, commit not - and `tools/test_kfs.lua`
holds that instant the way it holds the others.

**Built on 24 September (0.10.162).** `write_file` takes blocks a run at a
time, never one its transaction freed, and writes a file's bytes to them
straight away; the disk server hands `kfs` a reader over the caller's region
instead of a string it assembled, and refused past a megabyte. A 3 MB file
is written and read back in the gate, the instant between the bytes and the
commit is held on the host, and `make powertest` still passes (18.178).

### 8.3b2 A file's bytes never become a string

Built on 29 September 2026, as storage at full speed's step 3 (`roadmap.md`),
under Diego's "if you need to take the filesystem from lua to c do it".

A read went from the disk into a Lua string per disk call, `kfs` cut and
joined those into another, and the disk server copied that into the
caller's region: three copies of every byte, and 124 KB of garbage a call in
the process every file goes through. A write read the caller's region 64 KB
at a time into strings for `kfs` to hand the disk.

**`kfs` still decides which blocks; the bytes go in C.** Two calls,
`sys.disk_read_into(sector, bytes, region, at)` and `sys.disk_write_from(sector,
region, at, bytes)`, move whole blocks between the disk and a region the
server holds: on the kernel's disk the kernel's copy out of its bounce buffer
lands in the caller's pages, and on a stick the driver's region is copied to
the caller's (`sys.region_copy`). `kfs.read_range_into` walks the extents as
`read_range` does and reads each run's whole blocks that way; only a block a
window enters or leaves part way - its first and its last - comes through a
string to be cut. `write_file` takes a region as a source (`{ size, region,
at }`) and writes its whole blocks from it, the last part-block padded
through a string. Metadata - inodes, directories, the bitmap, the journal -
is structure, and stays strings and `string.unpack`.

What it cost to keep testable: the host test has regions and the two calls
as stand-ins, so the same `kfs.lua` is held on the Mac to the bytes
`read_range` gives, at every alignment and across extents, in no more disk
calls. Measured under QEMU (`testing.md` 18.270): sequential reads on the
ARM board's disk 375 to 780 MB/s, writes 277 to 367.

### 8.3d The disk server keeps its small reads

Built on 29 September 2026, the step after 8.3b2, because counting found it:
a 4 KB read of a file in `/Home` made six disk calls and one carried its
bytes. The path is walked twice while an index exists (8.3c), and each walk
read the root's inode block and its directory again, and two more blocks
for every directory deeper.

**Around the disk calls, not inside kfs.** The cache was
`user/lib/blockcache.lua` in the Lua server, wrapping `sys.disk_read`,
`sys.disk_write`, `sys.disk_write_from` and passing `sys.disk_read_into`
through; since the disk server is C (`docs/diskfs.md` steps 3 and 4) it is
`user/servers/diskcache.c`, under the same rules, wrapping the server's
`struct kfs_disk` after the stick's calls and the device's counters. Every block kfs reads or writes passes through
one of them - the journal, the bitmap, an inode, a directory, a file's bytes
- so a cache there is told of every write by the writing itself. Inside
kfs it would have had to be told by each of seven places that write, and
the eighth, added later, would have been the bug.

**Coherent because this process is the disk's only writer, and write-through
because a crash must lose nothing.** A write goes to the disk first; a kept
block is then replaced by what was written, or forgotten when the write
failed or was not whole blocks. A write from a region - a file's bytes -
forgets what it covers, and a read into one goes past, since the disk is
always current. Reads of four blocks or fewer are kept - an inode block, the
bitmap, a directory, a settings file - and larger ones are not, so a file
read in one piece does not push the metadata out. Sixty-four blocks, the
least recently used going first.

Measured under QEMU (`testing.md` 18.271): random 4 KB reads 1787 to 3215
IOPS on the ARM board's disk and 795 to 2324 on a stick's `/Home`. A read of
a file whose path is known is one disk call. While the format was `kfs.lua`,
its suite ran on the Mac a second time through the cache (`KFS_CACHE=1`),
journal, recovery and power losses included; `kfs.lua`, `blockcache.lua`
and that suite went in `diskfs.md` step 4, and `kfs.c` is held by its own.

The spelling walk 8.3c says is paid "because kfs has no block cache" costs
no disk calls now; it still costs a second walk in Lua, which is where a
random read's time is (89% of it outside the device).

**And a directory whatever its size** (16 November 2026, `testing.md`
18.849). "Four blocks or fewer" counted a directory as small, and one of
3,606 entries - WebKit's disk cache, one folder of records - is forty
blocks. Read as a large read, it went past the cache, and every path
through it read all forty from the disk again: 160 KB for each request
the browser's cache looked up or stored, and 450 MB each time a network
process started and asked about every record. So the size rule stays for
a file's bytes and stops applying to a directory: `kfs.c` marks the read
of one as a read to keep (`read_kept`, a member of `struct kfs_disk` that
a disk without a cache leaves empty), and the cache keeps it whatever its
size, up to its bound. That rule is kfs's to state because only kfs knows
what a block is; the cache still decides nothing about the format. The
cache grew from 64 blocks to 1,024, 4 MB, and finds a block by a hash of
its number rather than a walk of every slot.

### 8.3c A name is found whatever its case, and keeps the case it was given

Decided on 27 September 2026 by Diego, once the layout gave every name a capital - `/Kosmos/Libraries`, `/Home` - "it doesnet make sense to have case sensitiveness in this day and age". Kosmos had compared names exactly everywhere but the FAT reader.

**Folded to compare, kept as given.** `notes.txt` finds `Notes.txt`; a directory cannot hold both; a listing says `Notes.txt`, the spelling the file was made with; writing `NOTES.TXT` replaces it and keeps its name; renaming it to `notes.txt` is how the spelling changes. The fold is A to Z and nothing else, as FAT's is: a byte past 127 is part of a UTF-8 name and compares as itself.

**Each place that holds a name folds its own**, and nothing is folded twice: the namespace matches a mount's prefix folded and hands the rest to the server as typed; `kfs` compares a directory's entries folded; `ramfs`, `binfs`, `/Running`, the devices and the drives each find a name the same way; and `use` keeps one instance of a library however its path is spelled.

**A spelling kept by path is `ramfs`'s**: its table holds whole paths and a query hands them back, so it stores a new file under its directories' existing spelling, and `/Temporary/x` and `/Temporary/X` are one key. The disk kept one too - its index, while one existed, which turned every path into the disk's spelling as it arrived (`kfs.spelled`), a walk of its directories. Since the disk server is C (`docs/diskfs.md` step 3) there is no index to key: a query scans, and spells only the folder it starts from, once, with each answer built from the names as the directories store them.

### 8.3g A name may have spaces in it, and an argument with one is quoted

Diego, 6 October 2026, after a picture on his Mac's share would not open in Photo: "file names and directories should be able to have spaces", "we should revisit how we do that", "in kfs as well".

**The filesystems never minded.** `kfs` holds a name as bytes to 255 of them and refuses only an empty one, `.` and `..`; `/Temporary`'s store a path to 256 bytes; neither splits or trims one. `tools/test_kfs.lua` and `test_ramstore` now say so - a folder and a file with spaces, spaces at a name's ends, a comma and `diego’s Public Folder`, made, listed, read, renamed and deleted (`testing.md` 18.414). Tracker's own New Folder has always made `new folder`.

**What broke a name was the argument string.** A program is started with its arguments as one string, `args`, and every program read it by splitting at spaces - so `/Home/My Pictures/sea photo.png`, handed to Photo by Tracker, arrived as `/Home/My`. So there is a syntax, and one door each way:

- words are separated by spaces and tabs;
- a word may be put in double quotes, and then a space is part of it: `"/Home/My Pictures/sea photo.png"`;
- inside the quotes `\"` is a quote and `\\` a backslash, and any other backslash is itself;
- outside quotes nothing is special but the space and the quote, so **a word without either is typed exactly as it always was**: `cat /Home/notes.txt`, `--size 2`.

`files.quote(word)` writes one - quoting only when it has to - and `files.line(list)` several; `files.words(text)` reads them back, and `files.words(text, 1)` takes a program's name off a line and hands it the rest as written (`user/lib/files.lua`). **Every place that builds an argument string quotes through the first, and every program that reads one splits through the second** - Tracker's Open, Open with and Edit, `filetypes.how_to_open`, the Deskbar, Video, Groove's and the Super Nintendo's starting again, the prompt, the Terminal and `telnetd`. Nothing else in the tree splits an argument string by hand; the shell, which has no `use`, loads the same file.

**Stored command lines are read as they were.** A launcher's `args` attribute is an argument string a person wrote and is handed over unchanged; one written before this with a path without spaces means what it meant, and one that needed a space now can say it. The Super Nintendo took the whole rest of its line as the ROM's name so No-Intro's names would open, a rule of its own; it reads one word like everything else, and what opens a ROM quotes it.

### 8.3e A table stored in a file is text a person can read

Decided by Diego on 4 October 2026: "Nothing is stored in binary format for settings and preferences", and "I don't like binary files for settings for anything in the system". **It had been**: `fs.write` of a table to `/Home` stored the serialiser's bytes behind a mark, `\0KTV` - a type byte and a four-byte length before each value - so every file in `/Home/Preferences` was binary, its words readable in it and nothing a person could edit (the M700's `appearance`, read back the same day).

**A table is written as Lua's own table syntax** under a first line that says what the file is, `-- kosmos: table`: keys sorted, two spaces in, a short list of plain values on one line, a comment anywhere a space may go. **Read back as values only** (`user/init/tabletext.lua`, loaded before `init.lua` in every process): strings, numbers, true and false, tables of them - no name as a value, no call, no `load`. So a settings file cannot carry a program, and one broken by hand is refused with its line and the word it stopped at - "line 3: only values are read, not 'print'" - by `fs.read`, as an error the caller can show, rather than taking down what read it. Without the first line a file is text, so nothing a person writes is taken for a table by accident.

**Lua's syntax rather than `key = value` lines or JSON**: Lua is the language this system is written for a person in, settings are nested - the dock's pins are a list, the notifications' applications a table of them - and a person who has edited one Lua table has edited them all. **In Lua rather than C**, for `CLAUDE.md`'s reason: a parser of what a person typed is string handling, where an overflow lives, and a settings file is small.

**Where**: a table written to a file under `/Home`, on a disk or, without one, in memory. `/Temporary` keeps the serialiser's packing - what programs hand each other there is not a setting, and its packing is C - and attributes stay the bytes `sys.pack` makes, being a file's metadata inside the filesystem rather than a file. A file in the old form is still read, and is text the next time it is written.

**And one way to keep one** (the same day; Diego: "There should be a settings kit that allows an app to store and read settings", "So apps use that kit instead of inventing their own way"): `prefs.lua`. An application opens its settings by a name with its defaults beside them, reads a field, and sets one; the kit reads, changes and writes so another program's keys survive, writes no default, and keeps every name inside `/Home/Preferences`. `make host-check` refuses anything but the kit naming that folder, so the next application cannot invent its own way without the build saying so.

**And a document that is a table is the same** (5 October 2026, the second half of the review's second copies): Groove saved a project as Lua source and read it back by running it - `load` with nothing in its environment, which a file could still keep busy forever. A project is written as this text now and read as values; one in the old form, `return { ... }`, is still read the same way, without running it, and anything in it that is more than values is refused with its line.

### 8.3f The memory store grows, to half of the machine

`/Temporary` - and `/Home` on a machine with no disk - was 128 entries of 16 KB each, compiled into `ramfs.c` and mapped once at the start. That was the kernel's argument applied to a server: memory decided before anything runs, so a full store is a refusal at a known limit rather than a failure at an unknown one. The limit it chose was the first machine's. A PDF of five faces did not fit, a song never could, a 21 KB program could not be run from a copy there, and the refusal said "/Temporary is full" for a file in `/Home` (`roadmap.md`, *In memory, no size compiled in*).

**So it grows, and the argument is kept by a ceiling instead of by the sizes** (5 October 2026). An entry, its value and a parked watch each take memory as they are needed and give it back when they are deleted, and everything held is counted against one number - half of the pages the kernel manages, as Linux's tmpfs takes half by default - asked for once when the server starts, so a write is never taken at one moment and refused the next because the free pages moved. Past the ceiling a write is refused and changes nothing it was given, and a file it would have made is not left behind; the namespace says which file did not fit ("no room for /Home/song.flac in memory").

**The heap, not a mapping per value.** The kernel never reuses an address it mapped (`kernel/process.h`): a process's mappings walk upward through four gigabytes of addresses for as long as it lives. A value given fresh pages on every write - a status file rewritten each second - would walk the server out of its addresses in days while holding a few kilobytes. `malloc` keeps what is freed and hands it out again, so the addresses used follow the most ever held, not the number of writes. A value of a megabyte or more written again from the start gives its room back; a smaller one keeps it for the next writer, which is the status file's case and costs it no copy.

**What it is not, yet: a store whose data travels in regions.** A write is still a kilobyte a message, which is fine for what `/Temporary` holds and slow for a song. `write_from` reads the caller's region into a string in the namespace and sends it on in pieces; a region taken by the server, as the disk's is, is the next step if a measurement asks for it.

The store's logic is `user/servers/ramstore.c`, apart from the receiving and replying in `ramfs.c`, so the host holds it to all of this without a machine (`tools/test_ramstore.c`), as `kfs.c` is held.

### 8.4 A large file is mapped, not copied

`read` returning a string is right for a configuration file and wrong for a picture. A 936 KB PNG through `fs.read` gives `not enough memory`, because the string is accumulated on a 2 MB process heap.

So a large read returns a **memory capability** instead: the server puts the file's pages in a region, the capability travels in the reply, and the client maps it. The pages exist once and both processes address them. It is the same primitive shared surfaces use, and for the same reason - a message is 2048 bytes, and the answer to "how do I move a megabyte" is never "in smaller messages".

---

## 9. Applications

### 9.1 Lua, same as the system

There is no distinction between writing an app and modifying the system. An app and the window manager are the same class of thing, in the same language, reachable from the same REPL. That is the Lisp Machine property.

**An application is one folder, and everything that is it is in the folder** (decided with Diego, 27 September 2026; `docs/elf.md`): its program, the Lua file named after the folder (`Doom/doom.lua`); its own Lua files, reached as `use("menu.lua")`; an ELF with its C in it when it has C (`doom.elf`, reached as `use("doom.elf")`); what it plays or shows - Doom's WAD is part of Doom; and its settings and its saves. It stands on what Kosmos shares - kits, servers, drivers - and brings only what is its own. Copying the folder copies the application, and deleting it removes everything it brought: "i want to be able to delete an app and all that the app brought,its gone". What a person saves *through* it - a document chosen in the Save window - is theirs and stays.

This said "no compilation, no linker, no custom executable format". That held while every application was Lua. An application with C in it - a game's engine - is linked, and ELF is the format, read in userland into the image the kernel accepts; a Lua application needs none of it.

### 9.2 The manifest

**The manifest is the program's own header**, the comment its file opens with, and not a second file:

```lua
-- kosmos: application
-- kosmos: icon App_Generic
-- kosmos: section demos
-- kosmos: image doom.elf
-- kosmos: needs audio
```

Doom's, as step 5 of `elf.md` will make it: the first three lines are its header today.

`binfs` reads it to say whether a file is an application or a program and where the Deskbar lists it; the Deskbar draws the icon; the launcher runs the program in the image it names, and grants what it says it needs. One place for these facts, in the file they describe, so they cannot drift from it.

**What `needs` does is less than this section once said, and the difference is written down rather than left.** It said the launcher builds an application's namespace from its needs and the application reaches nothing else. What is true: a need is a word - `processes`, `audio`, `network`, `camera`, `midi`, `profile` - and the launcher grants that power or that device only to a program that declares it (`init.lua`, `launch`); a Deskbar replicant's files are narrowed to the paths it declares (`ui.restricted`). Everything else a program is handed whatever it declares - `/Home`, read and write, among it. Handing an application only what it declares, or only its own folder, was proposed on 27 September and set aside by Diego: "we need to use the systme first before enforcing things that limit the usage". It is per-launcher permissions' ground, for when using the system says it is time.

**A launcher holds what it hands on.** The kernel refuses a spawn that passes a child a right its parent does not hold, so the window manager declares every need an application may have - `processes screen network audio camera midi profile` - and the Terminal declares `profile`, since `profile` is typed in one. A declaration there is a conduit: the child gets a right only when its own header asks. `binproto.h` carries eight needs since the window manager's came to seven on 29 September; at six, the seventh would have been dropped without a word, as the fifth once nearly was.

**A driver process gets the one right it uses.** Two of the kernel's
powers were behind `SPAWN_DEVICES`, which also hands over interrupts and
device memory: pushing a key or moving the pointer, and waking the network
stack. The Bluetooth stack has to type a keyboard's keys and `wifid` has to
wake the stack when a frame arrives, and neither touches a device register.
So since 2 December each is a right of its own, `SPAWN_INPUT` and
`SPAWN_WIRE` (`kernel/syscall.h`). Init holds both from boot and hands
`SPAWN_INPUT` to the Bluetooth stack and `SPAWN_WIRE` to `wifid`; a spawn
that asks for either without holding it is refused, as for every other
right. A USB keyboard's driver keeps `SPAWN_DEVICES`, which still covers
both.

### 9.3 Example: Monitor

Everything it reads comes from servers exposing a namespace. None of it is a file on the SD card.

```lua
return {
  name = "Monitor",
  needs = { "ui", "/proc", "/Devices/temp", "/Devices/uptime" },
}
```

```lua
local ui = require("ui")
local fs = require("fs")

local win = ui.window{ title = "Monitor", w = 380, h = 420 }
local procs, temp, uptime = {}, 0, 0

local function refresh()
  procs = {}
  for _, name in ipairs(fs.list("/proc")) do
    procs[#procs+1] = fs.read("/proc/" .. name)
  end
  table.sort(procs, function(a, b) return a.cpu > b.cpu end)

  temp   = fs.read("/Devices/temp").celsius
  uptime = fs.read("/Devices/uptime").seconds
  win:invalidate()
end

win:on("draw", function(gc)
  gc:fill(0x1a1a1a)
  gc:text(16, 28, string.format("SoC %.1f C   up %ds", temp, uptime), 0xffffff)

  local y = 60
  for _, p in ipairs(procs) do
    gc:text(16,  y, p.name, 0xdddddd)
    gc:text(200, y, string.format("%.1f%%", p.cpu), 0x88ff88)
    gc:text(280, y, p.state, 0x888888)
    y = y + 20
  end
end)

win:every(1000, refresh)
refresh()
win:run()
```

`/proc` is not a special filesystem with its own rules. It is a Lua server that answers `list` and `read`, speaking the same protocol as the SD card server.

### 9.4 Example: Notes

A real filesystem plus attributes and live queries.

```lua
return {
  name = "Notes",
  needs = { "ui", "/Home/notes", "/Devices/clock" },
}
```

```lua
local ui = require("ui")
local fs = require("fs")

local win = ui.window{ title = "Notes", w = 640, h = 480 }
local notes, current, buffer = {}, nil, ""

local function save()
  if not current then return end
  fs.write("/Home/notes/" .. current, buffer)
  fs.setattr("/Home/notes/" .. current, {
    modified = fs.read("/Devices/clock").epoch,
    words    = select(2, buffer:gsub("%S+", "")),
  })
end

local function open(name)
  save()
  current = name
  buffer = fs.read("/Home/notes/" .. name)
  win:invalidate()
end

-- live query: the filesystem server notifies when the result changes
fs.query("/Home/notes", "words > 100", function(result)
  notes = result
  win:invalidate()
end)

win:on("key", function(k)
  if k == "\b" then buffer = buffer:sub(1, -2)
  else buffer = buffer .. k end
  win:invalidate()
end)

win:on("click", function(x, y)
  if x < 180 then
    local i = math.floor((y - 40) / 22) + 1
    if notes[i] then open(notes[i].name) end
  end
end)

win:on("draw", function(gc)
  gc:fill(0xf8f8f8)
  gc:rect(0, 0, 180, 480, 0xeeeeee)

  local y = 40
  for _, n in ipairs(notes) do
    local color = (n.name == current) and 0x0066cc or 0x333333
    gc:text(12, y, n.name, color)
    gc:text(12, y + 11, n.attrs.words .. " words", 0x999999)
    y = y + 22
  end

  gc:text(200, 40, buffer, 0x111111)
end)

win:on("close", save)
win:run()
```

### 9.5 The point that unifies

`fs.read` is the same message in both cases. In Monitor it ends up reading a SoC register; in Notes, blocks off the SD card. The app does not tell the difference.

On Linux, the same thing requires `open`/`read` for files, `sysfs` with string parsing for sensors, `/proc` with its own format for processes, `inotify` for watches, and `getxattr` for attributes. Five APIs for what is one here.

That reduction is the whole argument, and it is the reason to build this even if nobody else uses it.

### 9.6 The UI kit

The full design of the UI kit and window manager is in [ui.md](ui.md). Summary: BeOS lineage (view tree, follow modes, one message handler per window, replicants), with the locks removed because coroutines replace threads, and with `Draw()` producing commands instead of writing into a shared buffer.

The consistency rule: **an app does not draw UI primitives.** The kit lives in `/Kosmos/Libraries/ui` and is resolved by namespace, and the visual tokens are in `/system/ui/theme`. Editing `button.lua` changes every app the next time one starts - it used to say "instantly", which was written when servers reloaded and was never true of a *library* anyway: `use` caches what it loaded, and an application holds the table it was given.

### 9.7 An application is designed before it is written

Diego, 5 October 2026: "Every new app needs feature set, an HTML mockup, an
architecture document and diagram (png) before coding. This is to make sure
the app reuses kits, services and servers the most optimal and the most
performant way". It is the premise of §9.1's last paragraph made into a
step: an application stands on what Kosmos shares and brings only what is
its own, and the way to know which is which is to write it down before
there is code to defend.

So four things, in `docs/`, agreed before the first line: the **feature
set** and the **architecture** as the two parts of `docs/<app>.md`, the
**mockup** as `docs/<app>.html`, and a **diagram** as
`docs/<app>-architecture.png`, rendered from an HTML page beside it. The
architecture names, for every piece, what supplies it - an existing kit,
server or driver, or a new kit because another application could want it -
and says which data crosses in a region and which in a message, what is C
and what Lua, and where the time goes on the application's busiest path.
That last is the "most performant" half of the request: the cheapest place
to move a loop into C, or a payload into a region, is a document.

**Why not after.** Kosmos Write was drawn and then built, and its PDF
writer copied `zip.lua`'s region helpers; PDF reading and writing ended up
in three libraries over three kits. The mockup was right and the
application was wrong underneath it, because nothing written before the
code asked what already existed.

### 9.8 The first app

**The inspector.** A window that lists processes and their namespaces, and lets you open a REPL against any live server.

It is the tool you will use for the rest of development, and it is the proof that the design closes. If you can open a REPL against the app server from inside an app, redefine a function and see the change without restarting anything, the system you wanted is built.

---

## 10. Hot reload

A historical clarification first, because this gets conflated often: **BeOS was not a microkernel and did not have hot reload.** Its kernel was monolithic, drivers and BFS lived inside it, and killing the `app_server` took the desktop with it. What BeOS had was the message model (`BLooper`, `BHandler`, `BMessage`), which was a C++ library convention, not an isolation boundary.

Kosmos is more radical: servers in separate processes with separate address spaces. That is QNX. From BeOS it takes the concurrency model and the design sensibility.

### Level 1 is gone, and this is the record of removing it

**September 2026: hot reload was removed from Kosmos.** Not outranked,
removed. There is no `fs.reload`, no reload branch in `serve`, and no server
whose code can be replaced while it runs.

It happened in two steps and the second one is the honest one. The first was
a demotion: this section used to treat reload as the property the design
existed to protect, and that stopped being the order once the goal was a
system that stays responsive on a Pi 5. When the two disagreed,
responsiveness won.

The second step was that the disagreement stopped happening, because the
servers ran out. Seven of them moved to C - audio, devices, binfs, libfs,
appfs, console, ramfs - and there is no dynamic linking here, so a C server
cannot be reloaded at all. ramfs was the last one that could be, and it was
what `ROLE_RELOAD` reloaded and what `help("demos")` let you *watch* being
reloaded.

**And ramfs did not have to go.** It is 247 lines of paths and table lookups,
nothing's timing depends on it, and by this document's own rule - C is for a
server whose hot loop is small and bounded - it was the weakest candidate of
the seven. It went because the system should be one thing rather than six
servers in C and one in Lua for the sake of a feature, and that was a
deliberate trade with a known price: a milestone's permanent test deleted,
and the one demonstration of §9.1's Lisp Machine property gone with it.

What survived it for a while was the *shape*: `serve` took a factory rather
than a table of handlers, so a server's state and its behaviour stayed
separate things. `serve` itself went with the last server written in Lua -
nothing called it once `diskfs` was C, and the review before 0.11 removed it.

**Level 2 is untouched and is the architectural property anyway.** A
supervisor restarting a dead server, with clients reconnecting through the
namespace, never depended on the language a server was written in.

**What keeps anything in Lua now is not reload.** Two things do. The first is
arithmetic: code that moves almost no bytes gains a fraction of the ~2% that
structure-shaped Lua costs. The second is the shape of the bug - a Lua server
cannot have a buffer overflow. Isolation is identical either way, since both
are EL0 processes behind an address space, but one failure is a stack trace
and the other is a night with a debugger.

`diskfs` is what is left, and for neither of those reasons: its core runs on
the host as well as the guest, which is what lets `make test` check the
journal's power-loss window without booting a machine.

### Two levels

**Level 1 — reload code in a live server.** *Removed, September 2026; see above.* It was nearly free in Lua: the server kept its state in a table, received a reload message, `load()`ed the new code, and continued. The process never died and the clients never knew.

**Level 2 — restart a server that died.** A supervisor relaunches it, clients reconnect through the namespace. This is the architectural property.

### Who owns the state

The real design is here. If the app server dies, the window list went with it, no matter how clean the microkernel is.

Three ways out, in order of effort:

1. **State reconstructible from the client.** The server comes back empty and each app re-declares its window. Enough for Kosmos.
2. **State in a separate server.** You split the logic (complex, changes often, can crash) from the store (simple, stable). This is the good version.
3. **Persistent state.** That is the single-level store already rejected.

### Criticality hierarchy

As in Erlang: complexity goes far from the root, and what is near the root is so simple it cannot fail.

- **Namespace server: not restartable.** If it dies, the system died. It is kept small and boring.
- **Framebuffer and input: restartable but visible.** They come back within a couple of frames and it shows.
- **App server, filesystem, everything else: restartable.** This is where complexity lives.

**Level 2 is being built, from 2 October 2026** - Diego: "based on the fact we have a microkernel arch we can have all these serveres, drivers, etc be restarted from the command line with a tool or from a system app" (`roadmap.md`, *Servers and drivers restarted*). This said level 2 would come "once you know what state matters", and by now every server's state is known. What already holds: `init` makes each server's endpoint, and an endpoint lives as long as its maker, so a server started again on the same one is reached by everyone holding it. What did not, and comes first: a caller whose message the dying server had already taken was never answered, since its endpoint outlives it. The list above predates the namespace becoming a kit, run in each process: there is no namespace server to lose. The console and the window manager are the visible ones, and come last.

**Since 0.12.133 `init` restarts** (`docs/restart.md`): it keeps how it started every server and driver, and one marked as coming back is started again on the same endpoints when it ends other than cleanly, three times a minute at most. A server is marked only once its clients are known to survive a fresh copy - which is a property of each server, not of the mechanism - so the marking is done one server at a time, each with its check in the gate.

---

## 11. Hardware and bring-up

Targets, the HAL interface, the `arch/` vs `hal/` distinction, and the trap in each board: [hal.md](hal.md).

The essentials: development happens on QEMU `virt` and verification happens on real hardware. The Pi 5 has nearly all I/O hanging off the RP1 over PCIe, so the 3-pin JST-SH debug UART connector is the only way out. The rule for evaluating any future target: if you cannot get a character out over serial in the first two hours, it is not a target.

## 12. Milestones

The thirteen milestones, each with a definition of done, are in [roadmap.md](roadmap.md).

Summary: M0-M1 boot and foundations, M2 Lua in the kernel plus the first real hardware, M3 the microkernel, M4 Lua to userspace (the hardest), M5 namespaces and servers, M6 graphics and app server, M7 attributes and live queries, M8 own filesystem, M9 3D demo, M10 Doom, M11 drivers, M12 SSH client.

The targets and the trap in each piece of hardware are in [hal.md](hal.md).

## 13. What stays out

**A daily driver is not the goal, and chasing it kills the project.**

The reason is not features. A daily driver needs a browser, and a modern browser is 30 million lines that assume POSIX, threads, a JIT, a GPU and a full network stack. Porting Chromium is more work than the whole system, and at that point you stop building your OS to maintain somebody else's port. That was the wall Haiku hit, with 20 years and dozens of contributors.

**This section was written before the system it describes, and most of its list has since been built**: WiFi and Bluetooth, audio with low latency, GPU work. **The browser is the latest to leave it**: on 11 November 2026 Diego decided to port WebKit natively (`docs/webkit.md`; README's decision log), after its PlayStation port - curl, Skia on the processor, JavaScriptCore without a JIT. The warning above stays true and is why the choice is WebKit rather than Chromium, a tenth of the size and with a slower upstream: the port is to be a layer of its own that rebases, not a fork that is maintained. What it needs from POSIX lives inside the browser's processes and nowhere else.

Out of scope, no discussion:

- POSIX compatibility at the system level (inside a process it is allowed, §17)
- WiFi and Bluetooth (firmware blobs, an 802.11 stack)
- Audio with decent latency
- Unix-style permissions (capabilities solve it better). Multiuser left
  this list on 30 November 2026: several people on one machine is agreed
  and built *from* capabilities - each person's home handed over as
  `/Home`, nobody able to name another's files (`docs/multiuser.md`)
- GPU acceleration
- Single-level store

### The achievable goal

An OS for daily use at **one** task. A device that turns on and does one thing well, with this architecture. There the design's advantage is real and you are not competing against 30 million lines.

The closest and nicest candidate: a typewriter. A Pi with a screen and keyboard, running only the editor with live queries. Boot to editor in two seconds, nothing else.

### The criterion for every future decision

**Does this test an idea in the design, or does it just close a feature gap against Linux?**

A filesystem with attributes tests an idea. A Chromium port closes a gap. The first is why you started the project. The second is why projects get abandoned.

---

## 14. Known risks

**No types, in a system of tens of thousands of lines of Lua.** A typo in a field name is a silent `nil` three layers down. Mitigation: every message is a table with a mandatory `type` field, validation at each server's boundary, tests from early on.

**No libraries.** Everything you need you write: JSON, dates, cryptography. For a learning project that is half the point, but it has to be clear going in.

**No visual debugger for a long time.** REPL and `print` over UART. Lua has hooks in the `debug` library, so a basic debugger is buildable and is a good stage 7 project.

**Stage 4 can stall the project for months.** Getting Lua out of the kernel to EL0 touches everything at once: address spaces, syscalls, allocator, error handling.

**The temptation to push things down to C because "it is faster".** Every time you do it you lose the live image, which is why you chose this design. A window manager in Lua you redefine at runtime from the REPL; in C you recompile and reboot. That capability is worth more than the 30x.

---

## 15. The measure of success

Reaching stage 7 with a graphical desktop booting on real hardware, with working live queries. (Hot-reloadable servers were part of this and were removed in September 2026; see §10.)

That is something almost nobody builds. It not being your everyday machine takes nothing away from it.

---

## 17. The POSIX line and the libc

This section exists because "no POSIX layer ever" is too blunt and does not explain where the real limit is.

### 17.1 Why a POSIX personality is forbidden

POSIX is not a set of functions. It is four assumptions, and all four collide head-on with the design:

- **A global tree.** `open("/etc/passwd")` assumes a universal path reachable from any process. Implementing it means creating a global namespace inside Kosmos, meaning two resource models coexisting.
- **Ambient authority.** A POSIX process can open anything its credentials give it access to. It does not ask permission, it has it by existing. It is the exact opposite of capabilities.
- **`fork()`.** It duplicates the address space with copy-on-write and inherits every file descriptor. Inheriting descriptors is ambient authority by definition, and COW is not in the kernel and should not be.
- **Signals.** Asynchronous interruption at an arbitrary point. The entire Kosmos model is messages that arrive when the process is ready.

A POSIX layer that works has to bring those four things with it. It stops being a layer on top of Kosmos and becomes a second operating system sharing the kernel.

And even if it were built well isolated, it has gravity. Every subsequent design decision drags along the question "does this break the POSIX layer?", and with software running on the other side the answer will always be conservative. Then comes the predictable part: somebody ports something, it works, and suddenly the cheap path for anything new is POSIX instead of the Kosmos protocol. It is what happened to Haiku, which has queries, attributes and BMessage, and where most software runs on POSIX and ignores all of it.

The underlying argument: Kosmos exists to answer whether a system simplifies when every resource speaks one protocol and every process sees only what is mounted. A POSIX layer answers that question with "we do not know, we covered both". The experiment loses its result, which is the only thing the project produces.

### 17.2 Where the line is

**Compatibility inside a process, with the capabilities it declared. Never POSIX semantics at system level.**

A libc shim living in the app's address space, with no ambient authority and no global tree, is correct. Doom is exactly that: it thinks it has a libc, and it runs as a normal citizen with its manifest and its capabilities.

The line was crossed the moment `fork`, signals, a global `/`, or a server handing any process access to any path shows up.

### 17.3 Scope of the libc

**For Lua (M2):** `memcpy`, `memset`, `memmove`, `strlen`, `strcmp`, `strcpy`, `strchr`, `setjmp`/`longjmp`, a minimal `snprintf`, and the `math` functions Lua asks for. An afternoon of work.

**For porting apps (M10):** `malloc`/`free` over the process heap, `printf`, `abort`, `qsort`, and `fopen`/`fread`/`fwrite`/`fclose`.

**The rule that holds the line:** every libc I/O function is a call into the process's namespace and nothing else. `fopen("/Kosmos/Libraries/config")` resolves against what was mounted for it. If it does not have it, it fails. No fallback to a global tree, no special case.

**Never:** `fork`, `exec`, signals, `ioctl`, a path reachable without the process's namespace, and a descriptor that crosses from one process to another. If a port asks for one, patch the port.

**This line moved on 11 November 2026, and why is worth keeping.** It read "`fork`, `exec`, `signal`, `pipe`, `socket`, `select`, `ioctl`, and all of `unistd.h`", which forbade the *names* along with the four assumptions of §17.1. JetSki (`docs/webkit.md`, W3) is WebKit, curl, ICU, FreeType and SQLite, every one of them written against POSIX, and the choice was a patch per library carried through every upgrade or the names inside the process. Diego chose the second: "Amend the principle". None of the four comes with them. A `socket()` that is a connection through the Network Kit the process was granted, a descriptor that is an index into a table private to the process, an `open` that resolves against its own namespace and fails where nothing is mounted, `poll` over those, pthreads on the futex, `mmap` on W2's reservations: no global tree, no ambient authority, no `fork`, no signals. **`pipe` inside a process** is two descriptors over a ring, and a pipe between processes stays forbidden, because a descriptor never crosses.

**The cost is §17.1's second argument, gravity, and it is answered by where the layer lives, not by forbidding its names.** It is `runtime/posix/`, linked by ported code. Kosmos's own kits, servers and applications never include it and speak the Kosmos protocol; a Kosmos component reaching for `open` is a defect to remove, the way a second copy of a kit is (`CLAUDE.md`, *Kits supply*).

**Patching a vendored port is a build step, not an edit.** Quake's
`console.c` calls `unlink`, and its `-condebug` log calls `open`, `write` and
`close`. The tree under `runtime/upstream/quake/` is not modified, so the
patch is a header included ahead of every Quake file,
`user/installed/Quake/kosmos_quake.h`: `unlink` becomes ISO C's `remove`, and the
other three do nothing. Kosmos gained no POSIX name, and everything done to
the port can be read in one file.

The same header answers a collision that is not POSIX's at all. Doom and
Quake share id Software's vocabulary - `Z_Malloc`, `R_Init`, `deathmatch` -
and `make MEGA=1` links both into one image, with nothing to keep two
definitions of a name apart. Quake's twenty-four are renamed there with
`#define`, which reaches every place Quake defines or uses them and leaves
strings, cvar names and the layout of every structure as they were.

**Standard C that is not I/O grows as ports ask, whole and tested.**
FFmpeg (`roadmap.md` 4e) asked for the rest of `<time.h>` - `struct tm`,
`gmtime`, `localtime`, `mktime`, `strftime` - for an option parser and a
logger its decoder links and never calls, along with `strtoll`, `strtoull`,
`logf`, the eight- and sixteen-bit `PRI` macros and the errno names its
error table knows. None of it touches a namespace, so none of it is on the
wrong side of the line, and none of it is a stub: a stub that answers
something plausible is found the day it is called, by whoever is looking at
the wrong date. `runtime/libc/time.c` is held to the Mac's libc
(`testing.md` 18.183). Two answers are honest rather than complete, and say
so where they are defined: **local time is UTC**, since nothing says where
the machine is, and `clock()` answers the standard's "not available",
since a process cannot find its own processor time.

**And the compiler's own support library, on the userland's link.**
`-nostdlib` leaves out libgcc with the C library it was aimed at, and until
FFmpeg nothing needed it. On AArch64 a `long double` is a 128-bit float with
no instructions behind it, and FFmpeg's `av_sscanf` reads into one, so the
compiler emits `__addtf3` and friends, which only libgcc defines. It is
linked last, so a routine comes out of it only when a call names one; it
brings no C library with it, and the kernel's link does not have it.

**A detail that causes bugs months later:** `errno` is a global variable and with coroutines it does not work. It goes per process, in the state struct. Solve it at the start.

**References:** musl for reading clean implementations (the code is too Linux-specific to copy), PDCLib for public-domain freestanding.

### 17.4 What can be ported, then

Computational libraries with little system surface: SQLite, `stb_*`, zlib, monocypher, interpreters for other languages, old game engines.

What does not get ported: anything assuming other processes it can make, signals, or a global filesystem - meaning, still, most Unix *programs*. BSD sockets and descriptors inside a process are no longer on this list (§17.3, 11 November 2026), so a library that only opens its files and its connections - curl, WebKit - is.

**Linux programs, then, run one of two ways, and no third** (Diego, 14
November 2026: "sandboxes is the solution to run linux binaries",
"recompiling linux programs in kosmos with the posix layer is available
then"). A Linux *binary* runs in a sandbox - Alpine's kernel and userland
in a virtual machine, its screen in a Kosmos window (`docs/linux.md`,
`docs/virtualization.md`) - where `fork`, signals and a global tree are
Linux's and touch nothing of Kosmos. A Linux *program's source* is
recompiled against the POSIX layer (`runtime/posix/`, `docs/w3.md`) and
runs as a Kosmos process, which works for what this section says can be
ported. **There is no Linux-syscall personality**: an ELF made for Linux
run directly on Nebula, its syscalls translated, would bring exactly the
four assumptions §17.1 forbids, and the sandbox already runs such a binary
without them.
