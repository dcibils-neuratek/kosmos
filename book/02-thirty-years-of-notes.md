# 2. Thirty years of taking notes

## How this started

In 1990 I was writing BASIC, and at some point I asked what I think
everybody asks eventually: what is *underneath* this? Something decides
when my program runs. Something decides what happens when I ask for a
file. Something turned my keypress into a character. What is that thing,
and who wrote it?

It took me about thirty years to answer that, and there turned out to be
more than one answer. People have been arguing about it since the 1960s.
Every side is partly right, and most of the famous decisions were made for
reasons that had nothing to do with computer science.

This chapter is my notes. Which systems I used, what each one got right,
and what each one paid for it. The second part matters more to me.

**No operating system design only wins.** Every one of them bought
something with something else. So the question I ask of each is what it
cost, and whether the people who built it knew.

---

## 2.1 Monolithic, microkernel and hybrid

Almost everything in this chapter takes a position on one question: **how
much of the system runs with complete power over the machine?**

```
   MONOLITHIC                    MICROKERNEL              HYBRID
   Linux, BSD, Solaris,          QNX, L4, MINIX 3         Windows NT,
   IRIX, OS/2, BeOS                                       macOS (XNU)

   +--------------+              +--------------+         +--------------+
   | applications |              | applications |         | applications |
   +--------------+              +--+--+--+--+--+         +--------------+
   |              |              |fs|net|drv|..|          |  some servers|
   |    KERNEL    |              +--+--+--+--+--+         +--------------+
   | fs net drv   |              |   kernel     |         |    KERNEL    |
   |  sched mm    |              | sched mm ipc |         | + fs, net,   |
   +--------------+              +--------------+         |   graphics   |
   |   hardware   |              |   hardware   |         +--------------+

   one address space,            each box is its own      started as the
   one crash                     process; a crash is      middle one and
   takes everything              one box                  moved things in
                                                          for speed
```

The monolithic side says that crossing between address spaces is
expensive, so you put everything on one side of the boundary and the calls
are cheap.

The microkernel side says that a bug in the graphics driver should not be
able to overwrite the filesystem's memory. So you put a hardware boundary
between them and pay for every crossing.

Both are true, which is why people are still arguing.

---

## 2.2 The Unixes: Linux, the BSDs, Solaris, IRIX

I spent most of my working life around these. It is easy to spend a whole
book on an alternative and never say why the mainstream won, so I want to
say what they got right first.

**Unix's big idea is that a few general mechanisms beat a lot of specific
ones.** A file descriptor is the same thing whether it is a file, a pipe or
a socket. A process is a process. You can put programs you did not write
into a pipeline nobody planned. It is a deep idea, and every system in this
book comes after it, this one included.

Kosmos's "one protocol for every resource" takes that idea further than
Unix did. I will come back to it, because Unix stopped halfway, and where
it stopped teaches you something.

### Solaris

Solaris is where I learned what a mature system looks like when it has
money and twenty years behind it. Symmetric multiprocessing that was
designed in from the start. DTrace, which let you ask a running production
machine questions nobody had planned for. ZFS, which assumed the
filesystem should not trust the disk and put checksums on everything,
because disks lie and RAID controllers lie in their own ways. Zones, which
were containers before anybody called them that.

**What it cost:** all of that lives in one kernel. DTrace is powerful
because it can instrument anything in that one address space, and for the
same reason it needs total privilege to exist. The power and the risk come
from the same place.

### IRIX

IRIX felt *different*, and it took me a long time to be able to say how. It
was Unix with SGI's real-time work in it, built to get graphics and audio
out on time. A general-purpose scheduler is built to get the most total
work done. Those are two different goals.

XFS came from there too, and it was ahead of its time: extents, allocation
groups, built for large files back when large meant something smaller.

**What it taught me** is the thing this project cares about most:
**throughput and latency are different, and a system usually has to
choose.** A machine that finishes the most work per hour and a machine that
always responds within sixteen milliseconds are tuned differently. If you
do not decide which one you are building, you get the first by default,
because the first is what benchmarks measure.

BeOS made the same choice as IRIX, coming from somewhere completely
different.

### Linux and the BSDs

Linux is the best case for the monolithic design. It won, by a long way,
and partly *because* of how it is built. Loadable modules gave it enough
modularity that nobody pushed hard for more, having everything in one
address space made it fast, and the licence and the community did the
rest.

The BSDs have the same structure and a different temperament. The whole
system is developed together, instead of a kernel plus a distribution, and
you can feel how coherent they are.

**What the monolithic design costs is well known.** The attack surface and
the crash surface are as big as the kernel, and the kernel is huge. A
driver bug is a system bug. People have managed that very well for thirty
years with review, testing and eventually things like eBPF's verifier. It
is managed. It has not gone away.

---

## 2.3 OS/2 Warp

OS/2 taught me the lesson behind the most restrictive rule in Kosmos, so
this section is longer than OS/2's place in my life.

The Workplace Shell was ahead of everything else. It had *objects*, with
real inheritance, which you could subclass. A folder was an object, a
printer was an object, and dragging one onto another sent a message
between them. People who used it seriously still miss it, and I understand
why.

IBM made a decision that looked obviously correct: **OS/2 would run Windows
applications.** It had a whole Windows environment inside it. IBM sold it,
fairly, as a better way to run Windows software than Windows itself.

This is what happened.

```
   A developer in 1994, deciding what to write for:

        write for OS/2                      write for Windows
        ---------------                     -----------------
        runs on OS/2                        runs on Windows
                                            AND runs on OS/2

   The second column is strictly better. Every rational developer
   picks it. The Workplace Shell's API gets used by almost nobody,
   including by people whose software runs on OS/2 every day.
```

The compatibility layer worked, and that was the problem. It took away the
only reason anybody had to learn what made the system different. OS/2 ended
up as a very good place to run other people's software, and the ideas that
made it worth having were something enthusiasts told each other about.

Compatibility itself is fine. The lesson is narrower:

> A compatibility layer competes with the native design for the same
> developers. If the layer is good, it wins, and then the native design is
> decoration.

That is why Kosmos refuses `fork`, signals, sockets and a global `/`. It is
the hardest cost in the whole project, because it means refusing almost
every program that already exists, and chapter 1 sets out that trade. This
is where I got the conviction. I watched it happen to a better system than
mine.

Haiku, later, is the same story, told more cheerfully, with the same ending.

---

## 2.4 QNX

The usual story about microkernels is that they were tried in Mach, they
were slow, and the argument was settled in the 1990s.

QNX is how I know that story is wrong. QNX sold a microkernel for decades,
in cars, medical equipment and industrial control. In those places "the
system paused for 40 milliseconds" counts as an incident. QNX was fast, and fast in the way that mattered there:
predictably.

The whole system is built on three operations:

```
    a client                              a server
    --------                              --------

    MsgSend  ------------------------->   MsgReceive
       (blocks; the kernel switches
        directly to the server)
                                          ... does the work ...
    returns  <-------------------------   MsgReply
```

Send, receive, reply. A driver is a process. The filesystem is a process.
The network stack is a process. You can kill the network stack and start it
again on a running machine, and the machine keeps running.

**Why QNX was fast and Mach was slow** is worth understanding, because it
separates "microkernels are slow" from "that microkernel was slow". Mach's
IPC was asynchronous and buffered: messages were queued, copied and
managed. QNX's is a synchronous rendezvous. The sender blocks, the kernel
switches straight to the receiver, and nothing is queued because nothing
needs to be. Later L4 showed the same thing in research, cutting the cost
of IPC by more than an order of magnitude, and seL4 went further and
*proved* its kernel correct.

Kosmos's IPC has QNX's shape, for QNX's reasons. Nebula's messages are a
synchronous rendezvous with nothing buffered in the kernel.

**What it costs**, and chapter 1 already gave the number: every one of
those arrows is a boundary crossing. On this system a Lua-to-C crossing
costs about nine microseconds, roughly the time it takes to write two
thousand pixels. That adds up, and there is a whole chapter about the rule
that follows from it. When asynchrony is really needed, it is built on top
in userspace, which is also what QNX does.

---

## 2.5 BeOS

BeOS is where this system gets its personality.

It was built from the start so the machine would feel *immediate*.
Everything was threaded. Every window had its own thread, so a busy program
could not stop its own window from redrawing, let alone anybody else's.
Input ran at high priority, because input is what the person is doing. The
whole system was tuned for latency the way IRIX was, but for a desktop
instead of a graphics workstation.

And then there was the filesystem, which I have never really got over.

```
   The ordinary way                      The BeOS way
   ----------------                      ------------

   filesystem: names and bytes           filesystem: names, bytes,
                                         and typed attributes
        +                                
   an indexing service that              queries are answered from
   walks it all and keeps its            indices the filesystem
   own database somewhere                maintains as part of writing

   two things that can disagree          one thing
```

A file in BFS had typed attributes: real typed fields, where other systems
guessed a magic number from the contents. Attributes could be indexed.
A query against those indices was a filesystem operation, live, and fast
however many files there were.

What people remember is the email client. Every message was a *file*, with
`From`, `Subject` and `When` as attributes, and your inbox was a query.
There was no mail database. The filesystem was the database, and any
program could use it without asking anybody's permission.

**What it cost.** Two things.

First, BeOS was monolithic. Drivers and the filesystem lived in the kernel,
and nothing could be replaced while the system ran. The responsiveness came
from good engineering inside one address space. Isolation had nothing to do
with it.

Second, and this one is more interesting: **they tried the ambitious
version first and pulled it.** Early BeOS had a real relational database
under the filesystem. It was taken out before release because it was
hideously complex to maintain and cost too much performance. In its place
came a filesystem *shaped like* a database: attributes and indices, and no
general query engine. Hardly anybody missed what was lost.

Kosmos takes that warning directly. Build the specific thing that solves
the case you have. Leave the general machine for cases nobody has yet.

---

## 2.6 Haiku

Haiku is an impressive piece of work. It is an open-source reimplementation
of BeOS that actually runs, with the queries, the attributes and the
message-passing API intact.

It also has a POSIX layer, because without one there would be almost no
software for it.

So most software on Haiku is POSIX software. It ignores the attributes, the
queries and the message system. The good ideas are still in there, and
almost nothing is built on them.

It is OS/2's lesson again, on a system I like a lot, and it is the second
reason chapter 1's refusal is written the way it is.

Haiku also taught me about scope. Twenty years, dozens of contributors, and
the hardest single problem is the web browser. A modern browser is thirty
million lines that assume a POSIX system, threads, a JIT, a GPU and a full
network stack. **Any project that wants to be somebody's daily machine has
signed up for that**, and this one has not.

---

## 2.7 Windows NT and macOS

Both of these are designs influenced by microkernels that moved things back
into the kernel for speed. That sounds like an accusation. It is a
trade-off made on purpose, and how it turned out is worth studying.

**Windows NT** was designed as a small executive with subsystems around it,
and the graphics and windowing system lived in userspace. In NT 4 it moved
into the kernel, because the crossings cost too much and the UI felt slow.

It worked. For years afterwards it was also one of the biggest sources of
crashes and privilege-escalation bugs in the system, because a font parser
and a window manager now ran with full power over the machine.

**This is the precedent that matters most for this project.** Kosmos has
put its window manager in userspace, written it in Lua, and said it will
stay there. NT tried that and went back, on hardware where crossing was
more expensive than it is now, and with a workload that had no other
choice. If Kosmos's compositor turns out too slow, nobody should be
surprised. That is what happened to the attempt with the most money and
people behind it.

**macOS's XNU** is Mach and BSD in one address space. Mach gives it the
structure, BSD gives it the Unix system, and keeping them in one address
space means nobody pays for a boundary between them. Apple made the
practical choice and shipped the most successful desktop Unix there has
ever been.

Neither of these was a loss of nerve. Engineers measured a cost and decided
it was too high. The right response is to measure it yourself, on your own
hardware, and be ready to find out they were right.

---

## 2.8 Systems I only read about

Three systems shaped Kosmos that I never used for real work, and I want to
be clear about that.

**Plan 9** asked what Unix would look like if it finished the job. Unix says
everything is a file and then makes exceptions; `ioctl` is the admission
that some things are not. Plan 9 removed the exceptions and added the idea
Kosmos leans on hardest: **the namespace is per process.** There is no
single tree with permissions on the branches. Each process gets a private
view, put together from what it was given. That is where chapter 1's "what
you did not mount does not exist" comes from.

**The Lisp Machines** were systems where the running image was the system.
You could inspect it and change it while it ran, and there was no
difference between the thing you were building and the thing you were
using. That is the one reason Kosmos's whole userland is in a dynamic
language. The Lisp Machines also died, because they needed custom hardware
to be fast, and that is why this runs on boards you can buy.

**Oberon** treated the *total complexity of the system* as a hard
constraint, on the grounds that a system should fit in one person's head.
That is why this project keeps an eye on its own size, and why the kernel
refuses to learn what a file is.

---

## 2.9 What Kosmos takes from each

Everything above, as a table. The left column is what I took and the right
column is what taking it costs. A list of features without the bill is a
brochure.

| From | What Kosmos takes | What it costs |
|---|---|---|
| QNX, L4 | Microkernel; synchronous rendezvous IPC as the only primitive | Every service call is a boundary crossing |
| seL4 | Capabilities: you reach what you were handed, by index | Somebody must decide what each program gets |
| Plan 9 | Per-process namespaces; one protocol for every resource | No global tree means no familiar paths |
| BeOS | Typed attributes, indexed queries, latency as the goal | Indices must be maintained on every write |
| BeOS (DR8) | *Not* building the general database first | Some queries stay impossible for now |
| IRIX | Latency and throughput are different goals | Choosing latency costs total throughput |
| Lisp Machines | A live image, changed while it runs | A dynamic language in the system's hot paths |
| Oberon | Complexity as a constraint | Features get refused for being features |
| OS/2, Haiku | Refuse a system-level compatibility layer | Almost no existing software will run |
| Solaris | Take observability seriously | Everything must be inspectable by design |

---

## 2.10 What Kosmos left out

Four things, with the reasons. What I turned down says as much as what I
took.

**A single-level store, as the AS/400 had it.** One address space for
everything, where persistence is a property of memory and you never save
anything to a file. It is beautiful, and it needs tagged memory in hardware
to be safe. The AS/400 had that. A Raspberry Pi does not.

**SOM, OS/2's object model.** Interface definitions, generated stubs, and
two descriptions of every interface to keep in agreement. The work it
creates is never in the interesting part of the problem. In Kosmos both
ends of every conversation speak the same language, so there is nothing to
describe twice.

**Custom hardware.** It killed the Lisp Machines, and most of the
interesting systems of that era. Whatever Kosmos is, it runs on boards
anybody can buy.

**Plan 9's insistence on starting over.** Plan 9 was right about nearly
everything and asked you to throw away everything you had. Kosmos uses the
firmware already on the board, boots the way the board boots, and takes the
hardware as it finds it.

---

## 2.11 How the pieces fit

Reading that table back, the obvious objection is that it is a shopping
list: the good bits of eight systems. Everybody thinks they are building
that, right up until the parts refuse to fit.

What holds them together is the sentence from chapter 1:

> The protocol between servers is the data model of the userland language.

Look at what that one decision does to the list. QNX's message passing
needs a message format, and the format is a Lua table, so there is nothing
to marshal. Plan 9's one protocol for everything needs a universal way to
represent a resource, and a Lua table is one. BeOS's typed attributes need
somewhere to keep types, and a table has them. The Lisp Machine's live
image needs code that can be replaced at runtime, which is what a dynamic
language does.

They fit because each of them comes back to that same decision. That is the
bet the project is making, and the rest of this book is about whether it
comes off.

The next chapter is about how the work is done: the method, the tests, and
why the writing follows the building.
