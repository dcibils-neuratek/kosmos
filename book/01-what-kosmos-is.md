# 1. What Kosmos is, and who it is for

## Why I am writing this

I have wanted to build an operating system since 1990.

That is a long time to want something. In between, I built a career in IT,
and I spent most of it around other people's operating systems: reading
them, running them, arguing about them, and taking notes. Monolithic
kernels and microkernels. Hybrids. Real-time systems. QNX, Solaris, IRIX,
Windows, Linux, the BSDs, macOS, OS/2 Warp, BeOS, Haiku.

Every one of them got something right. None of them got everything right,
and the reasons were usually not technical. A company ran out of money, or
a decision made in 1988 could not be undone in 1998 without breaking the
customers who were paying for it.

So this book is the thing I have wanted to do for ages. I take the parts I
love from all of those systems, put them into one system, build it, and
write down honestly what happened: which parts fit together, which parts
fought each other, and what each decision cost.

I want to say on the first page what the real subject is: **an operating
system is a trade-off game.** No design only wins. Every choice buys you
something and charges you for something else, and most of the interesting
engineering is in knowing what you are buying and how much it costs. A book
that only lists the wins is a brochure. This one tries to show both sides
of every decision, including the ones where I got the trade wrong and had
to go back.

---

## 1.1 What you see

Turn the machine on. Twelve lines go past on the serial cable, each one
naming something that just started working (the MMU, the timer, the
interrupt controller), and then a desktop appears. There is a bar along the
bottom with the programs you can run. You open a Terminal, type `ls`, and a
list comes back. You drag a window and it moves.

None of that is unusual. What is unusual is underneath.

Almost nothing you just used is part of the kernel. The thing that listed
the files is a program. The thing that drew the window is a program. The
thing that read the keyboard is a program. If any of them crashed, the
others would keep running, and the one that crashed could be started again
without rebooting the machine.

That arrangement has a name, and the name is the first thing to explain.

---

## 1.2 Kosmos and Nebula

**Kosmos** is the operating system. The desktop, the servers, the shell,
the applications, the filesystem, the window manager. Everything you can
see.

**Nebula** is the microkernel underneath it. Threads, address spaces,
message passing, capabilities. That is the complete list. It does not know
what a file is. It has never heard of a window.

Almost every time somebody says "the kernel" they mean Nebula, and almost
every time somebody says "the system" they mean Kosmos. The difference
matters because most of this book is about which of the two a given job
belongs to, and the answer is nearly always Kosmos.

---

## 1.3 What a microkernel is

Here is how an operating system is usually drawn.

```
    A conventional system

    +-------------------------------------------------------+
    |  your programs                                        |
    +-------------------------------------------------------+
    |                                                       |
    |                      THE KERNEL                       |
    |                                                       |
    |    scheduler    memory     files      network         |
    |    drivers      terminal   graphics   sockets         |
    |                                                       |
    +-------------------------------------------------------+
    |  hardware                                             |
    +-------------------------------------------------------+
```

The kernel is the widest box. Everything that matters lives inside it, and
your programs sit on top because there is nowhere else to sit. The
filesystem is kernel code. The terminal is kernel code. Drawing on the
screen is kernel code.

That has a real consequence: all of that code runs with complete authority
over the machine. A bug in the graphics driver becomes a problem for the
whole machine, because that code can write to any address it likes.

Kosmos is drawn the other way round.

```
    Kosmos

    +---------+  +---------+  +---------+  +---------+
    |  file   |  | window  |  |  disk   |  |  your   |
    | server  |  | manager |  | server  |  | program |
    +---------+  +---------+  +---------+  +---------+

       every one of these is an ordinary process, with its own
       memory, unable to touch the others

    +-------------------------------------------------------+
    |  NEBULA                                               |
    |  threads . address spaces . messages . capabilities   |
    +-------------------------------------------------------+
    |  hardware                                             |
    +-------------------------------------------------------+
```

Now the kernel is the *narrowest* box. Almost everything the first picture
put inside it has moved out and become a process that sits beside your
program.

The filesystem is a process. The window manager is a process. The thing
that talks to the disk is a process. They are not special. They are started
the same way your program is, they can be stopped, and if one of them has a
bug it takes itself down and nothing else.

**That is the idea of a microkernel.** Everything that does not absolutely
have to be in the privileged core is pushed out of it, so that when a
mistake happens the hardware contains it.

### The cost

I said this book shows both sides, so here is the other side of that
picture straight away.

Those processes now have to talk to each other, and every conversation
crosses a boundary that used to be a plain function call. In the first
diagram, the filesystem calling the disk driver is a `call` instruction. In
the second, it is a message: a context switch out, a context switch back,
and the kernel in the middle.

That costs something, and it is the reason microkernels got a bad
reputation in the 1990s. Mach was slow enough that a lot of people thought
the argument was settled. It was not. QNX was shipping fast microkernels
the whole time, and L4 later showed the cost could be cut by more than an
order of magnitude. But the cost is real and it never goes to zero.

I measured it on this system. One crossing between Lua and C costs about
nine microseconds, which is roughly the time it takes to write two thousand
pixels. That one number ended up deciding the design of the graphics
layer, and there is a whole chapter about how. For now: **isolation is paid
for with communication cost.** Much of the rest of the book is about
whether it was worth it, and where it was not.

---

## 1.4 The userland in Lua

Microkernels are not new. QNX shipped one commercially for decades, and L4
and seL4 are the serious research lineage. If Kosmos stopped here it would
be a small QNX with fewer features.

The unusual decision is the userland. **Everything above the kernel is
written in Lua.**

That means the system itself is Lua. Lua is not a scripting layer on top
of a system written in C. The filesystem server is Lua. The window manager is Lua. So are the shell, the
compositor, the process viewer, the text editor and the games.

The C that remains does two jobs: it touches hardware, or it defines the
boundary that keeps processes apart. The test I use throughout the project
is one sentence:

> If a bug there can corrupt another process, it is C.
> If it can only kill its own process, it is Lua.

That leaves the kernel in C, the Lua interpreter itself in C, and the
handful of primitives that write pixels in a tight loop. Everything else,
which is most of the system by line count, is Lua.

**What that buys:** the system can be changed while it is running. A server
can be given new code without losing its state or its clients. That is the
Lisp Machine idea, and it is the reason for nearly every other decision in
the design.

**What it costs:** speed, in the places where speed comes from being close
to the metal, and a garbage collector living inside the system. Both of
those show up later as real problems with real numbers, and both of them
shaped the code.

---

## 1.5 Messages as Lua tables

This is the sentence the whole project is built on.

> **The protocol between servers is the data model of the userland
> language.**

In plain terms: when one process talks to another, the message it sends is
a Lua table, the ordinary thing you write in Lua every day. There is no
byte buffer that both sides agree to interpret the same way, no struct
defined in a header both sides include, and no interface definition
language generating two stubs.

```
   your program                          a server
   ------------                          --------

   { type = "read",         ------->     receives that table,
     path = "/dev/cpu" }                 looks at type and path

                                         builds a reply table
   { implementer = "ARM",   <-------     and returns it
     part = "Cortex-A72",
     cores = 1 }
```

Nothing is marshalled. There is no schema. A server is a function that
receives a table and returns a table, and both processes speak their own
language the whole time.

I have written code against IDLs and generated stubs in more than one of
the systems in my list, and the work they create is never in the
interesting part of the problem. It goes into keeping two descriptions of
the same thing in agreement. Getting rid of that is worth a great deal. It
is only possible because both ends of every conversation speak the same
language, and that is a constraint with its own price.

---

## 1.6 One protocol

On a conventional system, doing five ordinary things means learning five
different mechanisms:

| What you want | How you get it on Linux |
|---|---|
| read a file | `open` / `read` |
| read a sensor | ioctl, or a sysfs file with a made-up text format |
| list the processes | read and parse `/proc` |
| watch for changes | inotify |
| read metadata | `stat`, or xattr calls |

Five APIs. Five sets of error conventions. Five things to learn.

On Kosmos it is one. Each of those is a path you read, and each answers
with a table. These are real, and they work today:

```lua
    fs.read("/ramfs/notes.txt")   -- a file, on the actual disk
    fs.read("/dev/cpu")          -- which processor this turned out to be
    fs.read("/dev/memory")       -- how much there is, and how much is left
    fs.read("/dev/screen")       -- the display's size and layout
```

The client code is identical. It does not know or care that the first one
came off the disk through a driver and three servers, and the second was
put together on the spot from a register the processor was asked to
describe itself with.

To be straight about where things stand: the list above is not yet the
*whole* machine. Reading the process table is still a system call, and
there is no networking at all, so `/proc` and `/net` are in the design and
not in the code. They are named here because the shape is decided. You
cannot type them today. A book written alongside a system has to be
careful about that difference, and where something is planned and not
built, this one says so.

**The question this project exists to answer** is how much a system
simplifies if every resource speaks one protocol and every process sees
only what you handed it. It would obviously be nicer. The question is how
much, measured by building the thing.

---

## 1.7 Namespaces and capabilities

A second idea does as much work as the first, and it changes what security
means here.

A process on Kosmos has a **namespace**: a small list of what it can reach.
There is no big global tree with permissions on the branches, so there is
nothing for the list to be a view of. If `/ramfs` was not put into a
process's namespace, then for that process `/ramfs` does not exist. The
answer is *no such path*, and "permission denied" never comes up.

This is how it works today. There is a program in `/bin` called `hello`
whose only job is to print its own namespace, and this is what it says:

```
    Hello from a process of my own.

      what I was given:  /app  /bin  /ramfs  /dev  /dev/console  /home  /lib

    I cannot reach anything that is not on that list. There is no
    global filesystem to walk and no name to guess: a capability is an
    index into my own table, and I only have the ones I was handed.
```

Seven entries. That is the entire world that program can see. A program
started with a shorter list has a smaller world, and there is no call it
can make to widen it. The call does not fail; it does not exist.

If a game is handed `/dev/wm` so it can open a window, and nothing else, it
cannot open your files. Nothing forbids it. It simply has no way to name
them.

The mechanism underneath is **capabilities**. A process holds a small table
of handles it was given, and a system call takes an *index into its own
table*, never a global name. There is no string a process can guess its way
to something with. If it was not handed to you, you cannot ask for it.

This is why Lua does not need to be sandboxed here, which surprises people.
Lua is not a secure language and this system does not pretend it is. The
isolation comes from the hardware. Each process runs at the unprivileged
level with its own page tables. If a program breaks out of Lua completely,
it has broken out into its own address space, where there is nothing to
steal and nothing to break but itself.

**The trade:** this is stronger than file permissions, and it is more work
to set up. Somebody has to decide what every program gets, and there is no
"just give it everything" fallback, because that fallback would make the
whole mechanism pointless. Whether the inconvenience is worth the guarantee
is a fair question, and I will come back to it once there are enough
programs here to have an opinion worth having.

---

## 1.8 Where the ideas came from

Nothing here is invented. Nearly every piece of Kosmos worked somewhere
before, usually in a system that had commercial reasons not to take it
further. What is new, if anything is, is the combination.

| Idea | Where from | What it solves |
|---|---|---|
| Microkernel, messages as the only primitive | QNX, L4 | A driver failing does not take the machine down |
| Per-process namespaces, one protocol | Plan 9 | Isolation and uniformity from one mechanism |
| Typed attributes and live queries in the filesystem | BeOS | Real search without an indexer bolted on |
| One thread per window, input at top priority | BeOS | The feeling of a machine that responds |
| A live image you can inspect and change while it runs | Lisp Machines | Iterating without recompiling |
| A complexity budget as a design constraint | Oberon | Fitting the whole system in one head |
| Capabilities instead of permissions | seL4 | You reach exactly what you were handed |

That table is the short version, and it is unfair to the sources. What I
learned from each of those systems usually came from a specific moment of
using it and noticing something. IRIX felt different from Solaris in a way
it took me years to be able to name. QNX taught me that the performance
argument against microkernels was an argument about *one* microkernel.
BeOS is the one I still miss.

That is the next chapter, along with the things I looked at just as
carefully and decided to leave out. Those are as interesting as what went
in, and sometimes more.

---

## 1.9 What Kosmos is not

**It is not going to be your daily machine, and chasing that would kill
it.** A daily machine needs a browser. A modern browser is around thirty
million lines of code that assume POSIX, threads, a JIT compiler, a GPU and
a full network stack. Porting one is more work than the entire operating
system it would run on. Haiku hit that wall with twenty years and dozens of
people, and Haiku had a far easier target than this one.

**It is not a BeOS clone,** although the debt is obvious and there is a
whole chapter about it. BeOS was monolithic: drivers and the filesystem
lived inside the kernel, and nothing could be reloaded while running.
Kosmos takes its concurrency model, its live queries and its sense of
taste. The architecture is QNX's.

**It does not chase compatibility at the system level.** A library with
little system surface, such as SQLite, zlib, a font rasterizer or Doom, can
be ported with a small libc that lives inside the process and resolves its
file calls against that process's own namespace. That is fine, and it is
planned. What is refused is a POSIX personality: `fork`, signals, sockets,
a global `/`.

That is the hardest trade in the whole project, so here is what it costs.
Refusing POSIX means refusing almost every program that already exists, and
there is no shortcut back. In exchange, the namespace design keeps doing
real work. That is what Haiku lost: a system with queries, attributes and a
beautiful message system, where most software ended up running on POSIX
and ignoring all of it. I would rather have a small system where the ideas
hold than a larger one where they sit in a display case. That is a
preference and I cannot prove it, and somebody could reasonably choose the
other way.

---

## 1.10 The goal

Vague goals produce vague systems, so there is a specific one.

> **Doom, at 35 frames a second, in a window on the desktop, on a Raspberry
> Pi, next to a prompt where you can redefine the window manager while the
> game is running.**

Doom is a better operating system benchmark than it looks. It needs no GPU
and no floating point on the hot path, but it does need a framebuffer with
a fast blit, input that arrives with low latency, timing that is actually
accurate, real file reads, and memory managed by the application. If it
runs smoothly, the foundations are sound. If it stutters, something is
wrong and can be found.

The second half of that sentence is the harder half. Redefining a running
window manager, without restarting it and without the windows it manages
noticing, is the Lisp Machine idea, and it is the reason the userland is a
dynamic language in the first place.

---

## 1.11 Who this is for

**This book is for somebody who wants to understand how an operating system
works,** and who has found that reading about them is different from
watching one being built and being told why each decision went the way it
did.

You should be comfortable reading code. C and Lua both turn up, and neither
is used cleverly. If a piece of code here needs a trick to understand, that
is a bug in the code. You do not need to have written a kernel. You do not
need to know AArch64 assembly; the parts that matter are explained where
they come up.

**There is no tutorial here.** This is not "build your own OS in twelve
steps". The chapters are areas, in the manner of the Be Book: each one
readable on its own, and ordered so that front to back also works.

**What you will find is the reasoning, with both sides of it.** Every real
decision here is written down with the argument that produced it, what it
bought, what it cost, and what the alternative would have been, including
the decisions that turned out wrong. This project has changed its mind in
public several times: a rule that got demoted when it stopped being true, a
test that passed while the bug was still there, a fix that broke something
else on its way past. Those are the most useful pages in the book, and they
exist because the writing follows the building.

---

## 1.12 No users, no deadline

There are no users. There is no compatibility to maintain. There is no
deadline, and nobody is waiting for a release.

That sounds like a limitation and it is the opposite. Every system in my
list made compromises that were not engineering decisions. Solaris carried
weight for its customers. OS/2 carried weight for IBM. BeOS ran out of
money before it ran out of ideas. Those compromises were rational, and they
were still compromises.

Here, when something turns out to be wrong, I can change it, because there
is nobody to break. When something is slow I can measure it properly
instead of patching around it, because nothing is shipping on Friday. That
freedom is the one real advantage this project has over every system it
borrows from, and most of what is interesting in this book comes out of it.

The next chapter is the long version of where the ideas came from: the
systems I actually used, roughly in the order I met them, and what each one
turned out to be right about.
