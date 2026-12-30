/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KERNEL_PROCESS_H
#define KERNEL_PROCESS_H

#include <stdbool.h>
/* For USER_VA_BASE, which the address macros below expand to. A header
 * whose macros do not compile on their own is a header that works only in
 * the order it happens to be included. */
#include "mmu.h"
#include "ipc.h"
#include "syscall.h"     /* struct process_death */
#include <stddef.h>
#include <stdint.h>

struct sharemap;
struct addrspace;
struct thread;

/*
 * A process: an address space, the threads running unprivileged in it, and
 * the capabilities it was handed.
 *
 * `design.md` §2's isolation comes from the hardware, not from the language.
 * A process runs at the unprivileged level with its own page table root,
 * and every kernel mapping is one the kernel may read and write and a
 * process cannot reach at all. Lua inside it is not sandboxed and does not
 * need to be: if it breaks its own language sandbox it breaks itself, and
 * nothing else.
 *
 * The two boards spell that privilege level differently - EL0 and EL1 on
 * AArch64, ring 3 and ring 0 on x86-64 - and this file says neither.
 * `cpu_current_el` is where the two are reconciled, and it reports the
 * kernel as 1 on both.
 *
 * It begins with one thread, and `SYS_THREAD_CREATE` - `process_thread_create`
 * below - gives it more, sharing its space and its capability table.
 */

/*
 * How many processes there can be, ever.
 *
 * Eight until M6, which was enough for init, three servers and a shell with
 * two to spare. The app server needs more than that on its own: a compositor
 * and a window manager, then a terminal, an inspector and whatever is being
 * looked at. Thirty-two leaves room to run out of something more interesting
 * than slots.
 *
 * The cost is not the slot, which is about 1.6 KB in a slab. It is what a
 * process is made of, and that is charged only as it is used - a page at
 * a time, the first time each is touched (`process_fill`):
 *
 *   image     its writable half, a copy of each page touched. The code is
 *             mapped where it lies - the system's image, the same pages in
 *             every process - or, for an image from a file, from the
 *             kernel's own copy of it.
 *   heap      at most 2 MB, because `design.md` §5.2 wants a bounded one:
 *             a small heap collects quickly and the maximum GC pause is
 *             what decides whether the system stutters.
 *   stack     at most 256 KB (`USER_STACK_PAGES`).
 *
 * Those are the most a process can hold, and until 0.11.210 they were what
 * every process held from its start: about 5.7 MB each, 3.4 of it the
 * image's `.bss` - FFmpeg's tables, in processes that decode nothing.
 *
 * **There is no number of processes any more** (`threads.md` step 1b): the
 * pool grows, a slot for every `PROCESS_RAM_EACH` of memory, and at 2.5 MB a
 * process the memory runs out before the slots - it is the machine that says
 * no. Address spaces grow with it (`mmu.c`), to the same ceiling and a few
 * over, since there must never be fewer spaces than processes.
 */
#define PROCESS_RAM_EACH    (1024u * 1024u)
#define PROCESS_BOOT_SLOTS  32u
#define ADDRSPACE_SPARE     8u      /* spaces beyond processes: the tests' */
#define PROCESS_NAME_MAX    16

/*
 * **The file a process says it runs**, as a label beside its name: the whole
 * path, `/bin/doom.lua`, so Processes can tell two of the same name apart
 * by where they came from. The kernel does not know what a file is and does
 * not read this - it keeps it, as it keeps the name, for whoever asks. 128
 * because a path is longer than a name and a longer one is cut rather than
 * refused.
 */
#define PROCESS_FROM_MAX    128

/*
 * Where a process's own memory sits. Has to agree with user/include/kosmos.h
 * and user/user.ld; they are two halves of one contract.
 *
 * The gaps between the regions are the point. A stack that grows past its
 * end, or a heap that runs off its top, lands in unmapped space and faults
 * rather than in whatever happened to be next.
 *
 * **The offsets are the invariant; the base is the board's.**
 * `USER_VA_BASE` comes from `-DKOSMOS_USER_BASE` and is 0x4000000000 on
 * AArch64 and 0x40000000 on x86-64 - so these used to carry absolute
 * addresses in their comments and half of them were wrong on the second
 * machine. What is true on both is the distance between the regions.
 */
#define USER_TEXT_VA     USER_VA_BASE                       /* base         */
/*
 * **The image has a gigabyte of its own, and everything else lives above
 * it** (`docs/webkit.md` W1, 11 November 2026). The heap started at 16 MB,
 * then 32, 40 and 42, each move made the day an image ran into it - the
 * wallpapers, Quake and ufbx, a `MEGA=1` image a page too long. JetSki's
 * image, WebKit linked whole, is several times all of them, and a line
 * moved for each image that crosses it is a line that will be crossed
 * again.
 *
 * So the line is drawn by something that does not grow: **x86-64's small
 * code model**, which needs every symbol below 2 GB, with images starting
 * at 1 GB - so no image can be larger than a gigabyte on that machine
 * whatever is placed above it. AArch64 has no such limit and is given the
 * same layout, because one layout is one thing to reason about. The space
 * an image does not use is unmapped: a guard as large as the image is
 * small. It costs addresses, not memory - the read-only half is shared and
 * the rest is copied a page at a time as it is touched.
 *
 * Above it, the regions keep the distances they always had: the heap, four
 * megabytes to the top of the stack, two more to the screen.
 */
#define USER_IMAGE_MAX   0x40000000UL                       /* 1 GB       */
#define USER_HEAP_VA     (USER_VA_BASE + USER_IMAGE_MAX)    /* base + 1 GB */
/*
 * Two megabytes, and overridable at build time.
 *
 * It is the size of a *process's* heap, which is Lua's heap and also
 * whatever C in that process allocates - and 2 MB is generous for Lua and
 * far too little for a program that brought its own allocator. Doom asks
 * for six megabytes of zone before it draws anything, and `make DOOM=1`
 * passes a larger number here.
 *
 * It does not grow in place: `runtime/libc/malloc.c` asks the kernel for
 * another arena, somewhere else, when it runs out. So the space above it
 * is a guard rather than room - 1.75 MB of nothing between its top and
 * the stack's bottom, unmapped, so a write that ran
 * off the end faults instead of landing in the stack.
 */
#ifndef USER_HEAP_PAGES
#define USER_HEAP_PAGES  512                                /* 2 MB       */
#endif
/*
 * Four megabytes above the heap's start, and not six: the screen lands at
 * six (`USER_SCREEN_VA`, below), and a stack whose top touched it would have
 * the framebuffer as its guard page. The first move of this layout put it
 * exactly there, and the kernel suite's "the page above the stack has no
 * translation" failed on x86 - which is the check doing its job.
 */
#define USER_STACK_TOP   (USER_HEAP_VA + 0x00400000UL)      /* heap + 4 MB */
/*
 * A process's stack. **Sixty-four pages, and it was sixteen.**
 *
 * 64 KB was enough for everything this system had run, and stopped being
 * enough the first time it ran somebody else's program: Lite XL's
 * `core.init()` overflowed it, and the symptom was the good one - a write
 * fault exactly at `sp`, on the guard page that exists to make this a bug
 * you can find rather than one that quietly writes into whatever is below.
 *
 * That is the guard doing its whole job, and it is why the number could be
 * raised in confidence rather than guessed at: the fault named the address.
 *
 * **The cost is the pages a process touches, not the 256 KB.** It was all
 * of it, once: a stack was mapped when the process was made, and `make
 * stress` read 117406 free pages where it had read 117999 - 48 pages each
 * across thirteen processes, exactly the increase. Since 0.11.210 a page
 * of it is given on the fault that first touches it (`process_fill`), so
 * a deep stack costs only the processes that go deep.
 */
#define USER_STACK_PAGES 64                                 /* 256 KB     */

/*
 * Where the framebuffer lands in a process that holds the screen.
 *
 * Above the stack, two megabytes clear of its top, and mapped from the same
 * physical pages the board is scanning out - not a copy, because a copy
 * would need somewhere to put it and would then need flushing, and the
 * whole point of a linear framebuffer is that there is nothing between the
 * write and the screen.
 *
 * **How much room it has is `USER_SCREEN_MAX`, and it used to be sixteen
 * megabytes by accident.** The window was whatever happened to be left
 * between this address and `USER_MAP_VA`, and this comment said "three
 * megabytes of it" - which is 1024x768. A 3440x1440 screen is 18.9, so on
 * Diego's ThinkCentre M700 the framebuffer ran *past* the window and the
 * first surface the compositor asked for was mapped over the bottom of the
 * screen: the desktop drew the top three quarters and the kernel console
 * showed through the rest, which is what it looked like.
 *
 * 250 megabytes now, which holds 7680x4320 with room over. It is address
 * space rather than memory - nothing is mapped that the screen does not
 * need - and there are four gigabytes between here and `USER_MAP_END`, so
 * the map window loses a twentieth of its addresses and nothing else.
 *
 * **And a screen that does not fit is refused** (`process_grant_screen`),
 * because the alternative is what happened: a mapping that runs into the
 * next window and a desktop that is wrong in a way nothing reports.
 */
#define USER_SCREEN_VA   (USER_HEAP_VA + 0x00600000UL)      /* heap + 6 MB */
#define USER_SCREEN_MAX  (USER_MAP_VA - USER_SCREEN_VA)     /* 250 MB */

/*
 * Where SYS_MAP puts pages a process asks for, growing upward.
 *
 * A surface does not fit in the heap and must not: the heap is 2 MB on
 * purpose, because `design.md` §5.2 wants collections short and the maximum
 * GC pause is what decides whether the system stutters. A full-screen
 * surface is 3.2 MB, and a compositor's backbuffer is full-screen by
 * definition. Putting them on the Lua heap would mean either a heap too
 * large to collect quickly or a compositor that cannot exist.
 *
 * The address is bumped and never reused, up to `USER_MAP_END`: four
 * gigabytes, not the 512 GB this said - that is the whole 39-bit space, of
 * which this window is one slice. A surface is a few megabytes, so a
 * process allocates thousands of them before it runs out of *space*, while
 * the pages themselves are returned and reused normally; and a process that
 * maps and unmaps steadily does run out. `malloc` grew a block past a
 * megabyte a page at a time, a new arena each time, and SQLite's
 * `fuzzcheck` met the end of the window in one database (`testing.md`
 * 18.784); it grows with room now. Tracking freed ranges to reuse
 * addresses would need an allocator, which is the thing this kernel does
 * not have - `roadmap.md` has the question.
 */
#define USER_MAP_VA      (USER_HEAP_VA + 0x10000000UL)      /* heap + 256 MB */

/*
 * **The screen's window holds any screen this system means to drive**, and
 * does not run into the one above it.
 *
 * Both halves, because the second is what went wrong: the window was
 * whatever was left between two addresses and nothing said so, so a 3440x1440
 * framebuffer mapped past it and the compositor's first surface landed on
 * the bottom of the screen. A number that is a gap between two other numbers
 * is a number nobody checks.
 *
 * 7680x4320 at four bytes is 126 MB, which is the largest thing anyone sells
 * and is still half the window.
 */
_Static_assert(USER_SCREEN_VA + USER_SCREEN_MAX <= USER_MAP_VA,
               "the screen's window runs into the map window");
_Static_assert(USER_SCREEN_MAX >= 7680UL * 4320UL * 4UL,
               "the screen's window does not hold a 7680x4320 display");

/*
 * **How many pages a process may have mapped at once: as many as it has
 * addresses for, and as much memory as the machine will spare.**
 *
 * There were two numbers here and both are gone (`threads.md` step 1b,
 * 19 September 2026). `USER_MAP_PAGES_MAX` was 48 MB for every process -
 * 16 MB until a maximised window at 1920x1080 went one per cent over it -
 * and `SCREEN_OWNER_SCREENS` gave whoever held the screen twelve screens
 * more, because seven full screens' worth is what a compositor holds before
 * any ordinary window and every one of them scales with the display.
 *
 * The second number is the argument against the first: a constant cannot be
 * right, because whatever it is sized for, a larger screen breaks it the way
 * 1080p broke the one before. So what bounds a mapping now is the window's
 * own size - addresses run out at `USER_MAP_END` - and `pmm_room_for_user`,
 * which lets a process take what the machine has except the reserve the
 * kernel keeps to start the process that would end a runaway.
 */

/*
 * Where a shared region lands, and deliberately not in the window above.
 *
 * The two windows differ in who owns the pages, which is the whole reason
 * they cannot be one window. A page in the SYS_MAP window was allocated by
 * this process and belongs to it, so `release_memory` walks that range on
 * the way out and hands back whatever is still mapped, and `SYS_UNMAP`
 * lets the process do the same by hand. A page in *this* window belongs to
 * a `memobj` that some other process may also have mapped, and is freed
 * only when the last capability to it is dropped.
 *
 * Sharing one window makes the exit path free pages it does not own: two
 * processes mapping one region both free its pages, and the second one
 * panics the machine with a double free. That is how this was found. The
 * quieter half of the same bug is worse - `SYS_UNMAP` would let a process
 * hand a region's pages back to the allocator while the other process is
 * still drawing into them, which is a use-after-free reachable from Lua.
 *
 * So the rule is a range and not a flag: the ranges say who frees what, and
 * the two pieces of code that free pages by walking a range are bounded by
 * the window whose pages they own. `as_destroy` still tears the page tables
 * down, which is all that has to happen here - the mapping goes, the pages
 * stay, and `memobj_unref` decides their fate.
 */
#define USER_SHARE_VA    (USER_VA_BASE + 0x100000000UL)     /* 0x180000000 */

/*
 * Where each bump pointer has to stop.
 *
 * Neither address is reused, so both walk upwards for the life of the
 * process, and a process that maps and unmaps in a loop walks a long way.
 * Without a ceiling the SYS_MAP pointer eventually reaches the shared
 * window and starts handing out addresses that belong to it - and then the
 * exit walk, bounded by `next_map`, frees a region's pages after all, which
 * is the bug this window was added to prevent, arriving by a longer road.
 *
 * 4 GB each. A surface is a few megabytes, so this is tens of thousands of
 * them before a long-lived process is told no; the 39-bit address space is
 * 512 GB, so the room costs nothing.
 */
#define USER_MAP_END     (USER_VA_BASE + 0x100000000UL)     /* 0x180000000 */
#define USER_SHARE_END   (USER_VA_BASE + 0x200000000UL)     /* 0x280000000 */

/*
 * **Where a thread's stack goes**, from 8 GB upward: past the share window,
 * in the part of the address space nothing else uses (`threads.md` step 3).
 *
 * A slot a thread, a megabyte apiece, with the stack at the top of it and
 * the rest left unmapped. So an overflow runs into three quarters of a
 * megabyte of nothing and faults, rather than into the next thread's stack -
 * the same reason the kernel's own stacks have a guard page, and cheap here
 * because address space is the one thing this machine has plenty of: the
 * window holds half a million slots before it reaches the 512 GB a process
 * may address.
 *
 * The first thread's stack is not here. It is where it always was, below
 * `USER_STACK_TOP`, because a process that never makes a thread should have
 * exactly the address space it had before threads existed.
 */
#define USER_TSTACK_VA   (USER_VA_BASE + 0x200000000UL)
#define USER_TSTACK_SLOT (1024UL * 1024UL)

/* The top of thread `index`'s stack: the top of its slot. Index 0 is the
 * first thread, whose stack is `USER_STACK_TOP`. */
#define USER_TSTACK_TOP(index) \
    (USER_TSTACK_VA + (unsigned long)(index) * USER_TSTACK_SLOT \
     + USER_TSTACK_SLOT)

/*
 * **And a page at the bottom of the slot: the thread's own block**, which
 * the thread pointer points at and whose first word is its own address
 * (`threads.md` step 2; `runtime/include/tls.h`).
 *
 * The kernel makes it rather than the program, and that is not a
 * convenience: on x86 a thread reads its block *through* the FS base, so a
 * thread whose base is zero faults reading address zero the first time it
 * touches `errno` - where AArch64, whose register it can read directly,
 * quietly says "no block". One board would work and the other would fault,
 * which is how a portability trap is built. A block every thread has from
 * its first instruction removes the question.
 */
#define USER_TBLOCK(index) \
    (USER_TSTACK_VA + (unsigned long)(index) * USER_TSTACK_SLOT)

/*
 * **The whole slot is the stack, given on touch** (15 November 2026,
 * `testing.md` 18.823). The top `USER_STACK_PAGES` are mapped when the
 * thread is made, as they always were; below them, down to this floor, a
 * page is given zeroed the first time it is touched (`process_fill`), and
 * the thread's end gives back whatever was. The page between the floor's
 * end and the block is never given: a stack that runs the whole slot
 * faults there rather than writing over its own block.
 *
 * It used to stop at the eager 256 KB while `pthread_getattr_np` said the
 * slot's megabyte less the block - and JavaScriptCore, which sets its
 * recursion limit from that, parsed The Verge's script 256 KB down and
 * faulted into the unmapped three quarters instead of throwing.
 */
#define USER_TSTACK_FLOOR (2UL * 4096UL)

/*
 * **The stacks' window ends at 64 GB, and reservations have the rest**
 * (`docs/w2.md` part 2, agreed by Diego on 11 November 2026). Until then
 * the stacks ran to the end of the address space, half a million slots;
 * now 57,344 - threads *at once*, since an index is given back when its
 * thread is collected (`process_thread_wait`), and `process_thread_create`
 * takes the lowest one free. Above them, to the end of
 * what a process may address, is `SYS_RESERVE`'s: 192 GB on AArch64, whose
 * user half is 256 GB through three levels of tables, and 447 GB on x86-64.
 */
#define USER_TSTACK_END  (USER_VA_BASE + 0x1000000000UL)    /* base + 64 GB */
#define USER_TSTACK_MAX  ((USER_TSTACK_END - USER_TSTACK_VA) / USER_TSTACK_SLOT)

#define USER_RESERVE_VA  USER_TSTACK_END
#define USER_RESERVE_END USER_VA_END

_Static_assert(USER_RESERVE_VA < USER_RESERVE_END,
               "a reservation window above the stacks");

/*
 * The image header. Sixteen bytes at the front: a magic number, then how
 * many bytes are read-only and executable. Without the second field the
 * kernel could only map an image one way, and one way that works for both
 * code and data is writable and executable, which is W^X thrown away for
 * want of a number.
 */
#define USER_IMAGE_MAGIC  0x534f4d534f4bUL
#define USER_IMAGE_HEADER 16

/*
 * **Only `exited` and `exit_code` are safe to read once a process is
 * running.** Everything else - the address space above all - is torn down by
 * process_exit, and a process runs whenever the scheduler says so. Reading
 * `space` after creating a process is reading a pointer another thread is
 * entitled to have already freed.
 *
 * That was found by a test doing exactly that and faulting on a NULL
 * address space once in five runs. The lock that would make this safe goes
 * here; until there is one, anything inspecting a live process has to mask
 * interrupts, which is what stops it being preempted mid-look.
 *
 * **Masking is a statement about one processor**, and a spread machine runs
 * the process on another while it is looked at. `exited` and `exit_code`
 * are the exception because they are published last and together, under
 * `processes_lock`, once the teardown that makes the rest unsafe is over -
 * and `in_use` is cleared under the same lock when the slot is reaped.
 */
struct process {
    bool              in_use;
    unsigned          id;
    char              name[PROCESS_NAME_MAX];
    char              from[PROCESS_FROM_MAX];   /* empty: built into the image */

    struct addrspace *space;
    struct thread    *thread;

    /*
     * Its capabilities, which every thread of it shares - `threads.md` step
     * 1. They were its thread's until 19 September.
     */
    struct captable   caps;

    /*
     * **Its threads** (`threads.md` step 3): `thread` above is the first,
     * which is the one that entered `main` and the one the process ends
     * with; the rest hang off `threads`, linked through `sibling`, in no
     * particular order. `starting` holds the ones being made, which have
     * an index and are not yet anybody's to nudge or wait for.
     *
     * **An index is given back once its thread is collected**, the lowest
     * free one first (11 November 2026, `docs/w2.md` part 2). This said
     * numbers were never reused - a thread is named by its index, and a
     * stale name must not find a stranger. That held while the stacks'
     * window was half a million slots; capped at 57,344 for reservations,
     * never reusing would bound the threads a process makes in its whole
     * life, and a browser makes and ends them all day. What is given up is
     * narrow: an index is reused only after `SYS_THREAD_WAIT` collected it,
     * so a stale name is one the program already waited on - as a
     * `pthread_t` may be reused once joined.
     */
    struct thread    *threads;
    struct thread    *starting;
    unsigned          live_threads;

    /*
     * **Its own memory, given a page at a time as it is first touched**
     * (`process_fill`): the image's writable half - `image_page_count`
     * pages from `rw_va`, each a copy of the image's page there - the heap
     * and the stack, zeroed. Nothing is behind them until then, so the
     * page tables are the only record and `touched_pages` the count.
     *
     * They were all allocated when the process was made, and a desktop of
     * forty-odd processes held about 5.7 MB each whether it used it or
     * not: 3.4 MB of an image's `.bss`, most of it FFmpeg's tables in
     * processes that never decode anything, the 2 MB heap and 256 KB of
     * stack. `fill_lock` keeps two threads of one process from filling the
     * same page twice.
     */
    uintptr_t         rw_va;
    size_t            image_page_count;
    size_t            touched_pages;
    struct spinlock   fill_lock;

    unsigned long     arg;      /* the one word it is told at entry */

    /*
     * The image this process was made from, so it can make another like
     * itself. One image exists today and the kernel could keep it in a
     * global; recording it per process is what makes a second image a
     * change to whoever loads them rather than to spawn.
     */
    const void       *image;
    size_t            image_len;

    /*
     * **Or an image from a file** (`docs/elf.md`, `SYS_SPAWN_IMAGE`): the
     * kernel's own copy of a region somebody handed it, in pages of its own
     * that no process can map writable. Held by every process made from it
     * - its children start from the same image - and its pages go back
     * when the last of them ends. NULL for the system's image, which the
     * kernel keeps in `.rodata` and never frees.
     */
    struct memobj    *image_obj;

    /* Who spawned it. A process with no parent was started by whoever is
     * playing init, or is an orphan: its parent ended first, nobody will
     * collect it, and its slot is free as soon as it ends. */
    struct process   *parent;
    bool              orphan;

    /* The threads blocked in `process_wait` for its children, linked by
     * `thread.child_next`, under `processes_lock`. */
    struct thread    *waiters;

    /*
     * **Where a child's end is told** (`SYS_CHILD_PULSE`, `docs/restart.md`
     * step 3): an endpoint this process named, pulsed with `child_code` and
     * the child's id when any of its children has ended - so a supervisor
     * that also answers requests waits in one receive, not in `wait`. NULL
     * for none. Written by its own thread, read by a dying child's under
     * `processes_lock`.
     */
    struct endpoint  *child_pulse;
    unsigned          child_generation;
    uint32_t          child_code;

    /* And the parent's id, kept at the spawn for `process_table`: the
     * pointer's slot may be somebody else's once the parent has ended. */
    uint32_t          parent_id;

    /*
     * Whether this process may touch the serial port.
     *
     * A boolean standing in for a capability, and it is written down as such
     * rather than dressed up. A device should be reached the way everything
     * else is - by name, through a capability the process was handed - and
     * that needs a capability that names a device rather than an endpoint.
     * Until then this enforces the property that matters: exactly one
     * process owns the console, and everything else has to ask it.
     *
     * Without it the console server is ceremony: any process could print, so
     * nothing would depend on going through it, and the design would be
     * demonstrated by convention rather than by the machine.
     */
    bool              owns_console;

    /*
     * The screen. A boolean like the console and temporary for the same
     * reason: a device should be named by a capability the process holds,
     * and that needs a capability that names a device rather than an
     * endpoint. Until then, whoever spawns decides, which is at least the
     * right shape - authority flows from parent to child and never sideways.
     */
    bool              owns_screen;
    bool              owns_audio;

    /* May put its threads in the audio band (`SPAWN_AUDIO_BAND`). */
    bool              owns_audio_band;

    /*
     * **In game mode** (`SCHED_PRIO_GAME`), set by its parent and by nobody
     * else: every thread it has and makes runs its normal work in the game
     * band from its next turn (`process_set_game`).
     */
    bool              game;

    /* Raw sectors. The strongest grant in the system - it is every file on
     * the machine, under every namespace - so it goes to one process. */
    bool              owns_disk;

    /* Raw frames. The same weight as the disk pointed outwards: every frame
     * that reaches the machine, and any address it cares to claim. One
     * process - the stack. */
    bool              owns_net;

    /* May end any process, not only its own children. One process holds
     * this: the task manager. */
    bool              owns_procctl;

    /* May see where every processor is (`SPAWN_PROFILE`, `profile.c`). */
    bool              owns_profile;

    /* May push keys and move the pointer without driving hardware
     * (`SPAWN_INPUT`): the Bluetooth host stack. */
    bool              owns_input;

    /* May wake the network stack for a frame in a wire's ring without
     * driving hardware (`SPAWN_WIRE`): `wifid`. */
    bool              owns_wire;
    /* The right to set the wall clock (`SPAWN_CLOCK`): `timed`. */
    bool              owns_clock;

    /*
     * **May claim a piece of hardware, and may ask where memory physically
     * is.**
     *
     * The root of the authority `docs/drivers.md` describes, and it is a
     * boolean for the one reason a boolean is ever right here: somebody has
     * to be able to mint the first capability, and in this system that is
     * init. What it is *not* is how a driver gets its device - a driver is
     * handed a capability naming one register range and cannot express any
     * other, which is the whole point of moving drivers out of the kernel.
     *
     * So this is held by init and, **for now, by every userland driver
     * init starts** - `init.lua` spawns AHCI, e1000, xHCI, the power
     * button, the backlight and the Intel GPU with `SPAWN_DEVICES` - because
     * there is no devices server yet to hold it for them and hand each the
     * capabilities for its own device. This comment said "a USB driver never
     * has it", which was that plan written down as a fact, and then "the two
     * drivers init starts" while there were six.
     * `SYS_POINTER_MOVE` is gated on it too, and moves with it once that
     * server is here.
     *
     * It is the strongest grant in the system, above `owns_disk`: every
     * byte of physical memory, and every device on the machine. That is
     * what makes a driver's own capability worth having.
     */
    bool              owns_devices;

    /*
     * **It has reported a pointing device's buttons** (`SYS_POINTER_MOVE`),
     * so whatever it holds down is the kernel's to let go of when it ends.
     *
     * Nothing else ever would. The board holds a driver's buttons until the
     * driver says they came up (`hal/pc/pointer.c`), and a driver killed or
     * faulted mid-click says nothing again: the desktop went on dragging for
     * good. `process_exit` reports no movement and no buttons for it.
     */
    bool              moved_pointer;
    bool              pushed_keys;      /* SYS_KEY_PUSH, let go at exit */

    /*
     * Pages this process asked for with SYS_MAP: where the next one goes,
     * and how many it holds. The count is both the budget and what
     * `release_memory` walks to give them back - a process that exits
     * without unmapping must not leak them.
     */
    uintptr_t         next_map;
    size_t            mapped_pages;
    struct spinlock   map_lock;     /* these two, and removing a page */

    /*
     * **Its reservations** (`reserve.c`, `docs/w2.md` part 2): the spans
     * of addresses it reserved with their access, in address order; where
     * the next reservation goes, never reused; and how many pages are
     * committed behind them, which is what it is charged with.
     */
    struct reserve_span *spans;
    uintptr_t         next_reserve;
    size_t            committed_pages;


    /*
     * And what it has mapped in the window that says the pages are not
     * this process's to free: shared regions and devices' windows, a record
     * each, in address order (`sharemap.h`). Not charged to it - a region's
     * pages are already charged to whoever created it, and charging every
     * process that maps it would mean two processes sharing one surface pay
     * for it twice. It was a bump pointer, `next_share`, and a mapping did
     * not hold its region.
     */
    struct sharemap  *shares;

    /*
     * Timer ticks this process was charged, kept here as well as on its
     * thread because the thread goes when the process exits and the number
     * does not stop being true.
     *
     * Reporting the thread's directly meant an exited process read as zero
     * ticks, and anything computing a delta against an earlier reading got
     * a negative percentage - which is how `htop` came to show -939%.
     *
     * **Every thread's, not the first one's** (`process_ticks`). It was
     * `p->thread->ticks` alone until 28 September, so a process whose work
     * is in its workers - Cafesa3D rendering on four - was charged with a
     * thread that sat waiting, and Processes, which calls whatever no
     * process was charged with the kernel's, showed the kernel at 89%.
     */
    unsigned long     ticks;

    /*
     * The ticks of workers that ended and were collected - waited for, or
     * released with their process - whose slots went back to the pool and
     * took their own counts with them. So `ticks` only rises when a worker
     * goes.
     */
    unsigned long     collected_ticks;

    int               exit_code;
    struct process_death death;     /* how it died, if by a fault */
    bool              exited;

    /*
     * Somebody has ended this process; it has not noticed yet.
     *
     * A process cannot be torn down from another thread's context -
     * `process_exit` panics if it is not the running one, and it has to,
     * because the teardown ends with the thread that calls it. So a kill
     * marks, and the process dies on its own next entry into the kernel:
     * a syscall, or the timer interrupt, whichever comes first.
     *
     * That bounds the wait at one timer period even for a process that has
     * stopped making syscalls entirely, which is exactly the case a kill is
     * for - `/bin/spin.lua` is a user-level loop that yields to nothing.
     *
     * **Every thread of it, not only the first** (`threads.md` step 6):
     * each leaves on its own way back to user level, a second thread as a
     * thread and the first by tearing the process down once the others have
     * gone. `end_code` is the code of whichever ended it first - a worker's
     * fault, a `SYS_EXIT` from any thread, a kill - and it is the process's
     * code, whoever turns off the lights. Both under `processes_lock`.
     */
    bool              killed;
    bool              ending;
    int               end_code;
};

/* Prepares the pool. Once, before any process exists. */
void process_init(void);

/*
 * Creates a process from an image: Kosmos's sixteen-byte header, then the
 * code, then the data. The code is **mapped where it lies**, read and
 * execute, the same physical pages in every process made from that image;
 * the data is copied into pages of the process's own. Returns NULL when
 * the header is not an image's, the pool is full, or there are no pages.
 * `process_create` itself is for an image the kernel holds in one run -
 * the system's, in `.rodata`.
 */
/*
 * Builds a process but does not start it. Its capabilities are granted after
 * this and before process_start, which is the only order that works: a
 * runnable process runs, and a process that runs before it has been handed
 * anything finds an empty capability table and exits.
 */
struct process *process_create(const char *name, const void *image,
                               size_t len, unsigned long arg);

/*
 * Hands this process the serial port. Called before process_start, by
 * whoever is playing init.
 *
 * Nothing stops two processes being given it, and nothing should have to:
 * whoever hands out devices decides, and that is the whole of the model. In
 * the running system exactly one process gets it, and their output would
 * interleave if two did.
 */
void process_grant_console(struct process *p);

/*
 * Hands a process the screen: marks it the owner and maps the framebuffer
 * into its address space at USER_SCREEN_VA.
 *
 * Must be called before process_start, like every other capability - a
 * process that is runnable is running, and one that starts before its
 * mappings are in place faults on the first pixel.
 *
 * False when there is no display, or when the mapping did not fit. Not a
 * panic: a machine booted without a screen is a supported way to run and the
 * caller decides what to do about it.
 */
bool process_grant_screen(struct process *p);
bool process_grant_audio(struct process *p);
void process_grant_audio_band(struct process *p);
void process_grant_profile(struct process *p);
void process_grant_input(struct process *p);
void process_grant_wire(struct process *p);
void process_grant_clock(struct process *p);

/*
 * Hands a process the disk. Like the console and unlike the screen, there is
 * nothing to map: the sectors are reached through syscalls, so this is a
 * flag and no more.
 *
 * False when there is no block device, which the caller is expected to
 * survive rather than treat as fatal.
 */
bool process_grant_disk(struct process *p);
bool process_grant_net(struct process *p);

/*
 * The machine's disk, started once at boot and kept: whether there is one,
 * and how big. `SYS_DISK_INFO` answers from it and `process_grant_disk`
 * grants it, and neither starts the controller again.
 *
 * `process_disk_start` is called once, from `kmain`, while it is the only
 * thing running - which is what lets `process_disk` read what it kept without
 * a lock. `out` may be NULL, to ask only whether there is a disk.
 */
struct blkdev;

void process_disk_start(void);
bool process_disk(struct blkdev *out);

/* The sound device wants a period: wake the one process that holds it, if
 * it is waiting. Called from the interrupt path. */
void process_wake_audio(void);

/* Wake whoever holds the network card, because a frame arrived. The same
 * shape as `process_wake_audio` and for the same reason: without it the
 * stack polls, and a stack that polls is a core. */
unsigned process_wake_net(void);   /* how many were woken */

/* Hands a process authority over every other one. Like the console, this is
 * a flag and nothing to map. Always succeeds; there is no device to be
 * absent. */
void process_grant_procctl(struct process *p);
void process_grant_devices(struct process *p);


/* Makes it runnable. Nothing may touch its address space afterwards without
 * masking interrupts: from here it can exit at any moment. */
void process_start(struct process *p);

/* The process the current thread belongs to, or NULL in a kernel thread. */
struct process *process_current(void);

/* The most processes there can ever be: the pool's ceiling. */
unsigned process_ceiling(void);

/*
 * Ends the *calling* process: unmaps and frees everything it owned, and ends
 * its thread. Never returns.
 *
 * It is only ever correct for the process the current thread is running.
 * Calling it on another one would end the caller's thread rather than the
 * target's, which is a mistake that reads as cleanup and behaves as suicide.
 * To discard a process that was built and never started, use
 * process_abandon.
 *
 * The slot itself survives, holding the exit code, until somebody reaps it.
 * Everything expensive is gone before `exited` says so - it is published
 * last, under the pool's lock, with the parent's wake - so what is left is a
 * few bytes recording how it ended. Freeing it at the same moment would mean
 * the only record of why a process died disappears at the instant it dies,
 * which is exactly when somebody wants to look.
 */
void process_exit(struct process *p, int code);

/*
 * A child of `parent`, from the same image, with `arg` as its boot word.
 * Not started: the caller grants its capabilities first, exactly as the
 * kernel does for its own.
 */
struct process *process_spawn(struct process *parent, unsigned long arg);

/*
 * A child of `parent` from a *different* image: the first `len` bytes of
 * `region`, a region the caller holds (`docs/elf.md`). The kernel copies
 * them into a region of its own first - the caller can still write
 * `region`, and code it could change under the child is code nobody should
 * run - and makes the child from the copy, whose header is checked there,
 * after the copy, so nothing written to `region` meanwhile can get past
 * it. Not started, as `process_spawn`.
 *
 * NULL when it could not be made; `*not_image` says whether that was the
 * bytes - no image's header, or longer than the region - rather than the
 * machine being out of room, so the caller can say which.
 */
struct process *process_spawn_image(struct process *parent,
                                    struct memobj *region, size_t len,
                                    unsigned long arg, bool *not_image);

/* Whether the first `len` bytes at `header` begin a Kosmos image. */
bool process_image_ok(const void *header, size_t len);

/*
 * Waits for any exited child, reaping it, so a supervisor that waits in a
 * loop does not have to remember to.
 *
 * Returns 0 with the child's id in `*id` and its exit code in `*code`; -1
 * when the caller has no children at all; and, when `nonblocking`, -2 when
 * children exist but none has exited - a shell draining the processes it
 * spawned needs to stop without being told it has none.
 *
 * **The code is never the return value.** It was, and a child's own code
 * is any number at all: one killed ends with -1, which read as "no
 * children" - and the child had been reaped already, so its end was lost,
 * id and all. The IDE's Stop found it (`roadmap.md` 6n, step 3), and the
 * Lua suite had been stepping round it for a month.
 *
 * The look and the sleep are one step under `processes_lock`, so a child
 * ending on another core cannot land its wake between them.
 */
void process_record_death(struct process *p, const struct process_death *d);

int process_wait(struct process *parent, unsigned *id, int *code,
                 struct process_death *death, bool nonblocking);

/*
 * Ends a child. Returns 0, or an error when `id` is not this process's
 * child.
 *
 * Only a parent may, which is the same authority `process_wait` already
 * implies and needs no new one: a process that started something may end it,
 * and nothing else may. It does not take effect here - see `killed`.
 */
int process_kill(struct process *parent, unsigned id);

/*
 * Where `p`'s children's ends are told (`SYS_CHILD_PULSE`): `ep` and the
 * generation its capability held, pulsed with `code`; NULL for nowhere.
 * Under the pool's lock, which the dying child reads them under.
 */
struct endpoint;
void process_set_child_pulse(struct process *p, struct endpoint *ep,
                             unsigned generation, uint32_t code);

/*
 * **Game mode for a child, given or taken by its parent** (`docs/scheduler.md`
 * G3): 0, or -1 when `parent` has no child `id`. The same authority as
 * `process_kill` - a parent acts on what it started, by the number it was
 * given for it - and the only way into the game band, so nothing promotes
 * itself. The window manager is the parent of the applications it opens,
 * and gives it to the one in front.
 */
int process_set_game(struct process *parent, unsigned id, bool on);   /* its core, or a large number for none */

/* Ends any process, for a caller the kernel has granted SPAWN_PROCCTL.
 * Refuses init: ending it ends the system. */
int process_kill_any(unsigned id);

/* Whether the running process has been killed and should now exit. Asked on
 * the way out of the kernel, which is the only safe moment. */
bool process_should_die(void);

/*
 * Whether a kill came while this thread was on its way to sleep. The caller
 * has already stored where the thread will wait. The barrier is a full one
 * because a store must be seen before a later load: either this sees the kill,
 * or `nudge` sees where the thread waits, and never neither.
 */
static inline bool process_killed_before_wait(const struct process *p)
{
    if (p == NULL) {
        return false;
    }

    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    return __atomic_load_n(&p->killed, __ATOMIC_RELAXED);
}

/*
 * **Threads of a process that is already running** (`threads.md` step 3).
 *
 * `process_thread_create` makes one at `entry` with `arg` and its own stack,
 * answering with its index in this process - homed on `cpu`, or placed as
 * every thread is when that is -1; `process_thread_ended` takes one
 * off and keeps its code for whoever waits; `process_thread_wait` is that
 * wait, and hands the slot back.
 */
int  process_thread_create(struct process *p, unsigned long entry,
                           unsigned long arg, bool audio, int cpu);
void process_thread_ended(struct process *p, struct thread *t, int code);
int  process_thread_wait(struct process *p, unsigned index);

/*
 * **A thread of `p` suspended, read and resumed** (`w2.md` part 3). And
 * `process_park_if_suspended`, which every return to user level passes
 * through: the calling thread blocks there while it is suspended, and the
 * answer is whether it did, so the caller can look again at a kill.
 */
long process_thread_suspend(struct process *p, unsigned index);
long process_thread_regs(struct process *p, unsigned index, uintptr_t out);
long process_thread_resume(struct process *p, unsigned index);
bool process_park_if_suspended(void);

/*
 * Discards a process that was created and never started.
 *
 * The counterpart to process_exit, for the caller cleaning up after
 * something that has not run: it frees the same memory without ending
 * anybody's thread.
 */
void process_abandon(struct process *p);

/* Releases an exited process's slot. Until this, `exited` and `exit_code`
 * can be read. Reaping a process that has not exited does nothing. */
void process_reap(struct process *p);

unsigned process_count(void);

/* Slots occupied, including processes that have exited and not been waited
 * for. Always at least process_count(); the difference is what has not been
 * reaped, and it is what actually runs the pool out. */
unsigned process_slots_used(void);

struct proc_info;

/* Fills `out` with up to `max` entries, one per occupied slot, and returns
 * how many. */
long process_table(const struct process *to, uintptr_t out, unsigned max);

/* One process by its id, for SYS_SENDER: 0, or -1 when there is none. */
struct sender_info;
int process_describe(unsigned id, struct sender_info *out);

/* A process says what it is. Truncated to fit and stripped of anything
 * unprintable. */
void process_set_name(struct process *p, const char *name, size_t len);
void process_set_from(struct process *p, const char *from, size_t len);

/*
 * **A page of `p`'s own memory, given on first touch**: true when `va` is
 * in its image's writable half, its heap or its stack and has a page now -
 * a translation fault there is retried, not fatal. False anywhere else,
 * the guard pages included, which is what keeps an overflow a fault.
 */
bool process_fill(struct process *p, uintptr_t va);

/*
 * Whether a process may read, or write, `len` bytes at `va`.
 *
 * Every pointer a syscall is handed has to go through this. A process that
 * passes a kernel address is not misbehaving in a way the MMU catches: the
 * kernel dereferences it privileged, where the mapping is perfectly valid,
 * and
 * the check is the only thing standing between a syscall and an arbitrary
 * read of kernel memory. `design.md` §4.3's whole argument is that a process
 * reaches exactly what it was handed.
 */
bool process_may_read(const struct process *p, uintptr_t va, size_t len);
bool process_may_write(const struct process *p, uintptr_t va, size_t len);

#endif /* KERNEL_PROCESS_H */
