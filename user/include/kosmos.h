/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_H
#define KOSMOS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "syscall.h"

/*
 * What a process can reach.
 *
 * Every one of these is one syscall instruction and there is nothing else:
 * no shared memory, no global tree, no ambient authority. A process reaches exactly
 * what it was handed, which is `design.md` §4.3's argument made concrete by
 * the fact that there is no other door.
 *
 * The stubs are inline assembly rather than a library call because a syscall
 * is not a function call: the arguments are already where the ABI wants them
 * and the only work is naming the number and issuing the instruction.
 *
 * **They are the only thing in this header that knows which machine it is
 * on**, and the one `#if` below is the only one in the whole userland: the
 * fifty thousand lines above this layer reach the kernel through `sys0` to
 * `sys5` and through nothing else, which is why moving them to a second
 * architecture is a header rather than a project.
 */

#if defined(__x86_64__)
#include "syscall-x86_64.h"
#else
#include "syscall-aarch64.h"
#endif


__attribute__((noreturn))
static inline void kosmos_exit(int code)
{
    (void)sys1(SYS_EXIT, code);

    /* SYS_EXIT does not return. Spinning is better than running off the end
     * of whatever called this. */
    for (;;) { }
}

/*
 * A run of text on the console, in a colour.
 *
 * `colour` is 0xAARRGGBB and zero means the console's own default, so
 * `kosmos_write` below is this with no opinion. The colour travels with the
 * bytes rather than being a mode: the console has several writers and a
 * set-print-restore pair from two of them at once puts one's colour on the
 * other's line. `kernel/console.h` has the argument in full.
 *
 * `sys3` and not `sys2`, even for the plain form, because the kernel now
 * reads a third register and an unset one holds whatever was left in it.
 */
static inline long kosmos_write_colour(const char *s, size_t len,
                                       unsigned long colour)
{
    return sys3(SYS_WRITE, (long)(uintptr_t)s, (long)len, (long)colour);
}

static inline long kosmos_write(const char *s, size_t len)
{
    return kosmos_write_colour(s, len, 0);
}

/* One byte from the console, or negative when nothing is waiting. Only the
 * process that owns the console may ask; everything else is refused. */
static inline long kosmos_getchar(void)
{
    return sys0(SYS_GETCHAR);
}

/*
 * One period of PCM: 44100 Hz, stereo, signed sixteen-bit little-endian.
 *
 * 0 when it was taken, SYS_NO_INPUT when the queue is full - which is a
 * fact rather than a failure. See SYS_SND_WRITE.
 */
static inline long kosmos_snd_write(const void *pcm, unsigned long bytes)
{
    return sys2(SYS_SND_WRITE, (long)(uintptr_t)pcm, (long)bytes);
}

/*
 * The network card: what it is, and frames both ways.
 *
 * Only the process holding the card may call these - `SPAWN_NET` - and what
 * crosses is an Ethernet frame with its header on it, exactly as it goes on
 * the wire. `SYS_NET_RECV` answers `SYS_NO_INPUT` when nothing is waiting,
 * which is not an error and is the usual answer.
 */
static inline long kosmos_net_info(struct netinfo *out)
{
    return sys1(SYS_NET_INFO, (long)(uintptr_t)out);
}

static inline long kosmos_net_send(const void *frame, unsigned long bytes)
{
    return sys2(SYS_NET_SEND, (long)(uintptr_t)frame, (long)bytes);
}

static inline long kosmos_net_recv(void *frame, unsigned long max)
{
    return sys2(SYS_NET_RECV, (long)(uintptr_t)frame, (long)max);
}

/* Periods the device has not finished with: the refill deadline, measured. */
static inline long kosmos_snd_queued(void)
{
    return sys0(SYS_SND_QUEUED);
}

/*
 * Stop the machine (0) or start it again (1). Does not return when it
 * works, so a return is a refusal - see SYS_POWER.
 */
static inline long kosmos_power(unsigned long what)
{
    return sys1(SYS_POWER, (long)what);
}

/*
 * The next key transition, or SYS_NO_INPUT when there is none.
 *
 * The companion to `kosmos_getchar`, and gated the same way: only the
 * process that owns the console may ask, because a process that can watch
 * every key is a keylogger. Everything else asks the console server.
 */
static inline long kosmos_key_event(unsigned *code, unsigned *down)
{
    return sys2(SYS_KEY_EVENT, (long)(uintptr_t)code, (long)(uintptr_t)down);
}

/*
 * Makes another process from this one's image.
 *
 * `caps` are indices in *this* process's table; the child gets its own, in
 * the same order. A parent cannot pass what it does not hold. Returns the
 * child's id, or negative.
 */
static inline long kosmos_spawn(unsigned long arg, const int *caps,
                                unsigned long ncaps, unsigned long flags)
{
    /*
     * `sys4`, which is what this was spelled out as - the same five
     * registers and the same instruction, written again. It was the only
     * hand-written stub left in this header and the only line above the
     * syscall layer that named a register, which is how the second
     * architecture found it: everything else in fifty thousand lines
     * compiled for x86-64 unchanged and this did not.
     */
    return sys4(SYS_SPAWN, (long)arg, (long)(uintptr_t)caps,
                (long)ncaps, (long)flags);
}

/*
 * A child from an image that is not this process's own: the first
 * `req->length` bytes of a region this process holds (`docs/elf.md`). The
 * child's id, or negative - `SYS_ERR_NOT_IMAGE` when the bytes are not an
 * image, which is the file's fault rather than the machine's.
 */
static inline long kosmos_spawn_image(const struct spawn_image *req)
{
    return sys1(SYS_SPAWN_IMAGE, (long)(uintptr_t)req);
}

/*
 * Blocks until any child ends, and puts its id and exit code into `out` and
 * answers 0 - or `SYS_ERR_NO_CHILD` when there are no children left to wait
 * for. See `struct wait_result`.
 *
 * `nonblocking` returns SYS_NO_CHILD_READY instead of waiting when children
 * exist but none has exited - which is what draining them looks like.
 */
static inline long kosmos_wait(struct wait_result *out, int nonblocking)
{
    return sys2(SYS_WAIT, (long)(uintptr_t)out, nonblocking ? 1 : 0);
}

static inline void kosmos_yield(void)
{
    (void)sys0(SYS_YIELD);
}

/*
 * Stop running for `ticks` scheduler ticks - TICK_HZ of them a second, which
 * is 250 today; `sysinfo`'s `tick_hz` says so at run time. This said "a
 * hundredth of a second each" long after it stopped being true, and the
 * xHCI driver's timeouts were written from it.
 *
 * The difference from `kosmos_yield` is the whole point: yielding goes to
 * the back of the band and comes straight back, so a loop around it is a
 * spin and the thread never stops being runnable. This one leaves the
 * runqueue entirely until the timer puts it back.
 */
static inline void kosmos_sleep(unsigned long ticks)
{
    (void)sys1(SYS_SLEEP, (long)ticks);
}

/*
 * The monotonic counter, in CNTFRQ_EL0 ticks.
 *
 * Not a date. It counts from whenever the machine started and is only good
 * for measuring how long something took; `design.md` §4.4's `/Devices/clock` is
 * where a date comes from, and it is a capability rather than this.
 */
static inline unsigned long kosmos_ticks(void)
{
    return (unsigned long)sys0(SYS_TICKS);
}

/*
 * Where the screen is in this process, and how big.
 *
 * `struct screen_info` comes from kernel/syscall.h, which this header
 * already includes for the numbers: it is the ABI, so it belongs to both
 * sides by definition and is written once rather than twice.
 *
 * Negative when this process was not handed the screen, which is the normal
 * answer for every process but one.
 */
static inline long kosmos_screen(struct screen_info *out)
{
    return sys1(SYS_SCREEN, (long)(uintptr_t)out);
}

/*
 * The machine, and how much of it is in use. See `struct sysinfo` in
 * kernel/syscall.h: raw ID registers plus pool counts, decoded by whoever
 * asked rather than by the kernel.
 */
static inline long kosmos_sysinfo(struct sysinfo *out)
{
    return sys1(SYS_SYSINFO, (long)(uintptr_t)out);
}

/*
 * **A driver's four calls**, and every one of them is refused to a process
 * that was not handed device authority - except the two that take a
 * capability, where holding the capability is the authority.
 *
 * `kosmos_dev_find` is where a driver learns an address: the board knows it,
 * the kernel passes it on, and it appears here only as a value the driver
 * was handed - never as a constant in the driver's source. `index` is which
 * one of that kind, from zero.
 */
static inline long kosmos_dev_find(unsigned long kind, unsigned long index,
                                   struct dev_info *out)
{
    return sys3(SYS_DEV_FIND, (long)kind, (long)index, (long)(uintptr_t)out);
}

/* One word of a found device's PCI configuration space, read only: the word,
 * or an error (`SYS_DEV_CONFIG`). */
static inline long kosmos_dev_config(unsigned long kind, unsigned long index,
                                     unsigned long offset)
{
    return sys3(SYS_DEV_CONFIG, (long)kind, (long)index, (long)offset);
}

/*
 * Lets the device read and write memory. A driver calls this once it has reset
 * the device, because the kernel takes that access away when a driver ends.
 */
static inline long kosmos_dev_reach(unsigned long kind, unsigned long index)
{
    long command = kosmos_dev_config(kind, index, 0x04);

    if (command < 0) {
        return command;
    }

    /* Memory decoding and bus mastering on, I/O off, no status bit cleared. */
    return sys4(SYS_DEV_CONFIG_SET, (long)kind, (long)index, 0x04,
                (command & 0xFFFE) | 0x6);
}

/* 0 while the server of `cap` waits for a message, else how many times it was
 * asked since it last collected one (`SYS_SERVER_ASKED`). */
static inline long kosmos_server_asked(long cap)
{
    return sys1(SYS_SERVER_ASKED, cap);
}

/* Calls to `cap` refused while its server is not to come back, or queued
 * again (`SYS_SERVER_LEFT`). */
static inline long kosmos_server_left(long cap, int left)
{
    return sys2(SYS_SERVER_LEFT, cap, left);
}

/* The registers, mapped uncached. RAM is refused. */
static inline long kosmos_dev_map(unsigned long phys, unsigned long pages)
{
    return sys2(SYS_DEV_MAP, (long)phys, (long)pages);
}

/* An interrupt line, as a capability. */
static inline long kosmos_irq_claim(unsigned long intid)
{
    return sys1(SYS_IRQ_CLAIM, (long)intid);
}

/* Until one arrives, or at once if one arrived while this was busy. */
static inline long kosmos_irq_wait(long cap)
{
    return sys2(SYS_IRQ_WAIT, cap, 0);
}

/*
 * The same, for no longer than `ticks` scheduler ticks, and
 * `SYS_NO_INTERRUPT` when none came: what a driver on real hardware waits
 * with, where a device that never interrupts has to be reported rather than
 * waited on for ever.
 */
static inline long kosmos_irq_wait_for(long cap, unsigned long ticks)
{
    return sys2(SYS_IRQ_WAIT, cap, (long)ticks);
}

/* Unmask, once the device has been quietened. A no-op on an MSI. */
static inline long kosmos_irq_ack(long cap)
{
    return sys1(SYS_IRQ_ACK, cap);
}

/*
 * The same wait on up to `IRQ_WAIT_ANY_MAX` lines at once, and on `ends`
 * endpoints - up to `IRQ_WAIT_ENDPOINTS_MAX`, each watched when it is not
 * negative. It answers with which of `caps` had an interrupt, as its place
 * in the array; `IRQ_WAIT_CALLER + n` when a caller is waiting on
 * `endpoints[n]` instead, for a receive that does not block; or
 * `SYS_NO_INTERRUPT` when `ticks` ran out. What a driver with several
 * devices, one thread and clients of its own waits with, rather than on each
 * in turn.
 *
 * **The endpoints are an array**, which they became on 22 September when the
 * xHCI driver needed a third - the network stack's frames beside the disk
 * server's writes and `/Devices/blocks`. A syscall has five arguments and all
 * five were spoken for (`usb.md` 7d).
 */
static inline long kosmos_irq_wait_any(const long *caps, unsigned long count,
                                       unsigned long ticks,
                                       const long *endpoints,
                                       unsigned long ends)
{
    return sys5(SYS_IRQ_WAIT_ANY, (long)(uintptr_t)caps, (long)count,
                (long)ticks, (long)(uintptr_t)endpoints, (long)ends);
}

/*
 * Pages of this process's own, for the things that do not belong on its heap.
 *
 * The heap starts at 2 MB and grows an arena at a time (`USER_HEAP_PAGES`
 * below, `runtime/libc/malloc.c`), but a surface is megabytes of pixels that
 * want pages of their own rather than a share of an arena. These come
 * straight from the kernel, zeroed, mapped only here, and are returned when
 * this process exits whether or not it remembers to unmap them. Negative on
 * refusal: what bounds a mapping is the process's window of addresses and
 * what the machine can spare (`kernel/process.h`), not a number per process.
 */
static inline long kosmos_map(unsigned long pages)
{
    return sys1(SYS_MAP, (long)pages);
}

static inline long kosmos_unmap(unsigned long address, unsigned long pages)
{
    return sys2(SYS_UNMAP, (long)address, (long)pages);
}

/* A process says what it is. The kernel names nothing: a spawned child
 * inherits its parent's name, so without this every process is "init".
 * Four arguments with the file's two zero, which leaves the file as it was:
 * the call is SYS_SETNAME's whole shape, and registers the kernel reads are
 * never left holding whatever was in them. */
static inline long kosmos_setname(const char *name, unsigned long len)
{
    return sys4(SYS_SETNAME, (long)(uintptr_t)name, (long)len, 0, 0);
}

/* And the file it runs, whole (`struct proc_info.from`). */
static inline long kosmos_setname_from(const char *name, unsigned long len,
                                       const char *from, unsigned long from_len)
{
    return sys4(SYS_SETNAME, (long)(uintptr_t)name, (long)len,
                (long)(uintptr_t)from, (long)from_len);
}

/*
 * **A driver saying a frame arrived**, for the process that holds the wire.
 *
 * The kernel's virtio driver wakes the stack from its own interrupt handler;
 * a USB adapter is driven by a process, so this is the same wake reached
 * from EL0. Refused to a process that does not drive devices.
 */
static inline long kosmos_net_wake(void)
{
    return sys0(SYS_NET_WAKE);
}

/*
 * **Where this thread's own data is**, which the hardware hands back at
 * `%fs:0` on x86 and in `TPIDR_EL0` on AArch64 (`threads.md` step 2). The
 * kernel makes a block and points the register at it before a thread runs
 * (`USER_TBLOCK` in `process.h`), so nothing has to call this; it is for a
 * program that wants a larger block of its own. The first thing in the
 * block is `errno`.
 */
static inline long kosmos_set_tls(void *block)
{
    return sys1(SYS_SET_TLS, (long)(uintptr_t)block);
}

/*
 * And back, read from the register rather than from the kernel: one
 * instruction, which is what makes `errno` cost nothing.
 */
static inline void *kosmos_tls(void)
{
    unsigned long value;

#if defined(__aarch64__)
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(value));
#else
    __asm__ volatile("movq %%fs:0, %0" : "=r"(value));
#endif

    return (void *)(uintptr_t)value;
}

/*
 * **Threads in this process** (`threads.md` step 3).
 *
 * `kosmos_thread_start` begins one at `entry` with one word, and answers
 * with its index in this process - a number that means nothing outside it,
 * as a capability's does. The kernel makes its stack. `kosmos_thread_exit`
 * ends the calling thread, and `kosmos_thread_wait` answers with the code a
 * thread gave, whether or not it has already finished.
 *
 * A thread that returns from `entry` does not fall off the end: the kit that
 * wraps this calls `kosmos_thread_exit` for it.
 */
/* Whether this process has ever started a second thread (`malloc.c`). */
extern bool kosmos_threaded;

static inline long kosmos_thread_start(void (*entry)(unsigned long),
                                       unsigned long arg)
{
    kosmos_threaded = true;
    return sys3(SYS_THREAD_CREATE, (long)(uintptr_t)entry, (long)arg, 0);
}

/* The same, born in the audio band (`THREAD_START_AUDIO`): refused unless
 * this process declared `kosmos: needs audio`. */
static inline long kosmos_thread_start_audio(void (*entry)(unsigned long),
                                             unsigned long arg)
{
    kosmos_threaded = true;
    return sys3(SYS_THREAD_CREATE, (long)(uintptr_t)entry, (long)arg,
                (long)THREAD_START_AUDIO);
}

/* The same, on core `core` (`THREAD_START_ON`): from 0 to one less than
 * `sysinfo.cpus`, and `SYS_ERR_NO_DEVICE` past it. For a set of workers a
 * core, which placement alone can land two to a core. */
static inline long kosmos_thread_start_on(void (*entry)(unsigned long),
                                          unsigned long arg, unsigned core)
{
    kosmos_threaded = true;
    return sys3(SYS_THREAD_CREATE, (long)(uintptr_t)entry, (long)arg,
                (long)(THREAD_START_ON | THREAD_START_CORE(core)));
}

static inline void kosmos_thread_exit(int code)
{
    (void)sys1(SYS_THREAD_EXIT, (long)code);
}

static inline long kosmos_thread_wait(unsigned long index)
{
    return sys1(SYS_THREAD_WAIT, (long)index);
}

/*
 * **One of this process's threads stopped, read and let go**
 * (`docs/w2.md` part 3), for a collector that scans every thread's
 * registers and stack. `kosmos_thread_suspend` returns once the thread
 * runs none of this process's code; suspends count.
 */
static inline long kosmos_thread_suspend(unsigned long index)
{
    return sys1(SYS_THREAD_SUSPEND, (long)index);
}

static inline long kosmos_thread_regs(unsigned long index, struct kosmos_regs *out)
{
    return sys2(SYS_THREAD_REGS, (long)index, (long)(uintptr_t)out);
}

static inline long kosmos_thread_resume(unsigned long index)
{
    return sys1(SYS_THREAD_RESUME, (long)index);
}

/*
 * **A futex** (`docs/w2.md` part 1). `kosmos_futex_wait` sleeps while the
 * word at `word` still holds `expected` - 0 when woken, SYS_NO_CHANGE at
 * once if it already differs, SYS_TIMED_OUT after `wait_ticks` (0: never).
 * `kosmos_futex_wake` wakes up to `count` threads waiting on it and says
 * how many. Both are rarely called directly: `kosmos_lock` is the door.
 */
static inline long kosmos_futex_wait(const volatile uint32_t *word,
                                     uint32_t expected, unsigned long wait_ticks)
{
    return sys3(SYS_FUTEX_WAIT, (long)(uintptr_t)word, (long)expected,
                (long)wait_ticks);
}

static inline long kosmos_futex_wake(const volatile uint32_t *word,
                                     unsigned long count)
{
    return sys2(SYS_FUTEX_WAKE, (long)(uintptr_t)word, (long)count);
}

/*
 * **Addresses reserved, then protected and released** (`docs/w2.md` part
 * 2): `kosmos_reserve` gives `pages` of addresses with nothing behind them
 * and no access, `kosmos_protect` gives a run of them RESERVE_NONE,
 * RESERVE_READ, RESERVE_RW or RESERVE_RX - never writable and executable
 * at once - or RESERVE_DISCARD, which gives their pages back and keeps
 * their access (`madvise(MADV_DONTNEED)`, `docs/w3.md` W3b); and
 * `kosmos_release` gives them back. A page made RW is a
 * zeroed page on its first touch; code written into one and made RX runs
 * after `__builtin___clear_cache` over it.
 */
static inline long kosmos_reserve(unsigned long pages)
{
    return sys1(SYS_RESERVE, (long)pages);
}

static inline long kosmos_protect(void *at, unsigned long pages, unsigned access)
{
    return sys3(SYS_PROTECT, (long)(uintptr_t)at, (long)pages, (long)access);
}

static inline long kosmos_release(void *at, unsigned long pages)
{
    return sys2(SYS_RELEASE, (long)(uintptr_t)at, (long)pages);
}

/*
 * **A lock over a word, which sleeps only when it must** - the one every
 * lock in a process is: malloc's, and W3's `pthread_mutex_t`. Three states,
 * as Drepper's "Futexes are tricky" has them: 0 free, 1 held, 2 held with
 * somebody waiting. Taking a free lock and letting go of an uncontended
 * one never enter the kernel; a thread that finds it held marks it 2 and
 * sleeps on the futex, and the holder wakes one waiter only when it lets go
 * of a 2. A waiter in the audio band sleeps rather than spins, so a holder
 * in a lower band on the same core gets to run and let go.
 */
typedef struct { volatile uint32_t word; } kosmos_lock_t;

#define KOSMOS_LOCK_INIT { 0 }

static inline void kosmos_lock(kosmos_lock_t *l)
{
    uint32_t c = 0;

    if (__atomic_compare_exchange_n(&l->word, &c, 1, false,
                                    __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        return;
    }

    if (c != 2) {
        c = __atomic_exchange_n(&l->word, 2, __ATOMIC_ACQUIRE);
    }

    while (c != 0) {
        (void)kosmos_futex_wait(&l->word, 2, 0);
        c = __atomic_exchange_n(&l->word, 2, __ATOMIC_ACQUIRE);
    }
}

static inline void kosmos_unlock(kosmos_lock_t *l)
{
    if (__atomic_exchange_n(&l->word, 0, __ATOMIC_RELEASE) != 1) {
        (void)kosmos_futex_wake(&l->word, 1);
    }
}

/* Every process, into `out`. Returns how many were written. */
static inline long kosmos_proctable(struct proc_info *out, unsigned long max)
{
    return sys2(SYS_PROCTABLE, (long)(uintptr_t)out, (long)max);
}

/* Who sent the message this thread last received: 0, `SYS_ERR_GONE` once
 * it has ended, or `SYS_ERR_NO_CHILD` before anything has come. */
static inline long kosmos_sender(struct sender_info *out)
{
    return sys1(SYS_SENDER, (long)(uintptr_t)out);
}

/* A profile: `PROFILE_START`, `_READ` up to `max` samples into `out`,
 * `_SYSCALLS` up to `max` syscalls' costs into it, `_LOST` or `_STOP`
 * (`kernel/profile.c`). Only with `SPAWN_PROFILE`. */
static inline long kosmos_profile(unsigned long op, void *out, unsigned long max)
{
    return sys3(SYS_PROFILE, (long)op, (long)(uintptr_t)out, (long)max);
}

/* This process's id, as the process table shows it (`SYS_SELF`). */
static inline long kosmos_self(void)
{
    return sys0(SYS_SELF);
}

/* The hardware's randomness, `len` bytes of it up to `ENTROPY_MAX` (256),
 * held to the kernel's health test first (`kernel/entropy.c`). Returns `len`
 * or an error. A program wants `crypto.random`, seeded from this. */
static inline long kosmos_entropy(void *out, unsigned long len)
{
    return sys2(SYS_ENTROPY, (long)(uintptr_t)out, (long)len);
}

/* The granule those come in. Has to match PAGE_SIZE in the kernel; it is the
 * unit the syscall counts in. */
#define KOSMOS_PAGE_SIZE    4096UL

/*
 * `kosmos_map` for `bytes` rather than pages: rounded up and at least one,
 * with how many through `pages_out` for the unmap that hands them back. NULL
 * rather than an error on refusal, since a caller usually has other things
 * mapped to give back first. The one copy: five kits had one each.
 */
static inline void *kosmos_map_bytes(size_t bytes, size_t *pages_out)
{
    size_t pages = (bytes + KOSMOS_PAGE_SIZE - 1) / KOSMOS_PAGE_SIZE;
    long mapped;

    if (pages == 0) {
        pages = 1;
    }

    mapped = kosmos_map(pages);

    if (mapped < 0) {
        return NULL;
    }

    *pages_out = pages;
    return (void *)(uintptr_t)mapped;
}

/*
 * The message the kernel moves.
 *
 * Has to match kernel/ipc.h byte for byte: the syscall copies
 * sizeof(struct message) in each direction, and a disagreement about the
 * layout would be read as a disagreement about the contents. The two are one
 * definition written twice, which is the sort of thing that should be
 * checked rather than trusted - there is a _Static_assert on the size in
 * user/init/sys_user.c.
 */
#define MSG_BYTES   2048

struct message {
    uint64_t tag;
    uint64_t badge;             /* of the capability a request came through */
    uint32_t cap_plus_one;      /* a capability travelling with it, +1 */
    uint32_t length;
    uint8_t  data[MSG_BYTES];
};

/* A second capability to an endpoint, without the right to serve, whose
 * requests arrive with `badge`, which is not 0 (`SYS_CAP_BADGE`). */
static inline long kosmos_cap_badge(long cap, uint64_t badge)
{
    return sys2(SYS_CAP_BADGE, cap, (long)badge);
}

static inline long kosmos_endpoint(void)
{
    return sys0(SYS_ENDPOINT);
}

/*
 * Destroys an endpoint and wakes everything blocked on it with an error.
 * Only one this process holds: the index is resolved against its own table.
 */
static inline long kosmos_endpoint_destroy(long cap)
{
    return sys1(SYS_ENDPOINT_DESTROY, cap);
}

/* How the machine is scheduled, and changing it. */
static inline long kosmos_sched_info(void *out)
{
    return sys1(SYS_SCHED_INFO, (long)(uintptr_t)out);
}

/* What processor `cpu` ran (`struct sched_lane`): the Scheduler's lanes. */
static inline long kosmos_sched_lane(long cpu, void *out)
{
    return sys2(SYS_SCHED_LANE, cpu, (long)(uintptr_t)out);
}

static inline long kosmos_sched_set(long what, long value)
{
    return sys2(SYS_SCHED_SET, what, value);
}

/*
 * A capability back. The region's pages survive while anyone else holds one,
 * so a server may drop what it was handed the moment it has finished.
 *
 * **And whatever this process remembered about it is forgotten first**,
 * through `kosmos_cap_dropping` where the process has one - the Lua runtime
 * (`sys_user.c`), which keeps each region it maps by capability *number*.
 * The number is reused by the next region to arrive, so a record that
 * outlives its capability hands that region somebody else's pages. Only
 * `sys.release` forgot until 7 October 2026; the C Kit dropped its image's
 * capability here, after `sys.region_read` had mapped it, and the next
 * build read `libgcc.a` out of the old image (`testing.md` 18.431). So the
 * one door every drop goes through is where the forgetting is, rather
 * than each caller remembering to.
 */
extern void kosmos_cap_dropping(long cap) __attribute__((weak));

static inline long kosmos_cap_drop(long cap)
{
    if (kosmos_cap_dropping != 0) {
        kosmos_cap_dropping(cap);
    }

    return sys1(SYS_CAP_DROP, cap);
}

/*
 * 0 while the capability names an endpoint or a region, negative once what
 * it named has gone - and an endpoint goes with the process that made it.
 * Asked without using it: nothing is sent, received or dropped.
 */
static inline long kosmos_cap_check(long cap)
{
    return sys1(SYS_CAP_CHECK, cap);
}

/*
 * Lets go of a capability that came with a message whose receiver has no
 * use for one. A server that skips this keeps whatever its callers send.
 */
static inline void kosmos_cap_refuse(struct message *msg)
{
    if (msg->cap_plus_one != 0) {
        (void)kosmos_cap_drop((long)msg->cap_plus_one - 1);
        msg->cap_plus_one = 0;
    }
}

/*
 * A shared region out of the share window. The pages are the region's and
 * are not freed here; this is losing sight of them, not disposing of them.
 */
static inline long kosmos_share_unmap(unsigned long address,
                                      unsigned long pages)
{
    return sys2(SYS_SHARE_UNMAP, (long)address, (long)pages);
}

static inline long kosmos_call(long cap, const struct message *msg,
                               struct message *reply)
{
    return sys3(SYS_CALL, cap, (long)(uintptr_t)msg, (long)(uintptr_t)reply);
}

/* `nonblocking` returns -7 - the kernel's `IPC_NO_MESSAGE`, as it is - rather
 * than parking when nobody is waiting, for a server that has something else
 * to be getting on with. */
/*
 * `timeout` is in scheduler ticks: 0 waits for ever, anything else gives up
 * and returns -7 when nothing has arrived by then. **Not `SYS_NO_MESSAGE`
 * (-107)**, which this said until 5 October 2026: nothing returns that, and
 * `smbfs`, comparing against it, stopped serving at its first deadline.
 *
 * The combination is what a server loop actually wants - answer whoever
 * calls, but be back by the next deadline whether or not anybody did. A
 * server that sleeps on a timer instead cannot answer while it sleeps, and
 * every one of its callers pays a tick.
 */
static inline long kosmos_receive(long cap, struct message *msg,
                                  uint64_t *sender, int nonblocking,
                                  unsigned long timeout)
{
    return sys5(SYS_RECEIVE, cap, (long)(uintptr_t)msg,
                (long)(uintptr_t)sender, nonblocking ? 1 : 0, (long)timeout);
}

/*
 * A region of memory two processes can share, named by a capability.
 *
 * Create, then send the capability in a message; the far side maps it. The
 * kernel translates the index exactly as it does for an endpoint, so what
 * arrives is the receiver's own name for the same pages and nobody else can
 * refer to them.
 */
static inline long kosmos_mem_create(unsigned long pages)
{
    /*
     * **The zero is passed, not left out.** The kernel reads a second
     * argument as flags, and both architectures hand it whatever the register
     * held when it was not loaded - so this was `sys1`, and a leftover value
     * with bit 0 set asked for one physical run, which a large region on a
     * fragmented machine can be refused. `tools/test_syscall_args.lua` now
     * fails any wrapper that passes fewer arguments than its case reads.
     */
    return sys2(SYS_MEM_CREATE, (long)pages, 0);
}

/* The zero is passed, not left out, for the reason `kosmos_mem_create`
 * gives: the kernel reads a second argument as flags. */
static inline long kosmos_mem_map(long cap)
{
    return sys2(SYS_MEM_MAP, cap, 0);
}

/* The same region, read and execute (MEM_MAP_RX): a JIT's second mapping
 * of what it writes through the first. */
static inline long kosmos_mem_map_rx(long cap)
{
    return sys2(SYS_MEM_MAP, cap, (long)MEM_MAP_RX);
}

/* A second capability to the same region, which may only read it
 * (`SYS_MEM_READONLY`): mapped without write access, never executable,
 * and still so wherever it is sent. */
static inline long kosmos_mem_readonly(long cap)
{
    return sys1(SYS_MEM_READONLY, cap);
}

static inline long kosmos_mem_size(long cap)
{
    return sys2(SYS_MEM_SIZE, cap, 0);
}

/* The pages behind a region: for one given on touch (`MEM_ON_TOUCH`), the
 * pages touched so far; for any other, all of them. */
static inline long kosmos_mem_touched(long cap)
{
    return sys2(SYS_MEM_SIZE, cap, 1);
}

/*
 * **For a driver**: a region that is one physical run (`MEM_CONTIGUOUS`), and
 * where that run begins in the bus's addresses, which is what hardware is
 * told. The address is refused for a scattered region, and to a process
 * without device authority.
 */
static inline long kosmos_mem_create_flags(unsigned long pages,
                                           unsigned long flags)
{
    return sys2(SYS_MEM_CREATE, (long)pages, (long)flags);
}

static inline long kosmos_mem_phys(long cap)
{
    return sys2(SYS_MEM_PHYS, cap, 0);      /* the nought passed: the kernel reads arg[1] */
}

/* Where page `index` of a region is in physical memory, contiguous or not -
 * for a GPU's table, which maps a page at a time. Device authority only. */
static inline long kosmos_mem_page_phys(long cap, unsigned long index)
{
    return sys2(SYS_MEM_PHYS, cap, (long)(index + 1u));
}

/*
 * **Guests and their vCPUs** (`kernel/vm.h`, `docs/virtualization.md` V2).
 * A guest made empty, a region mapped into it at a guest physical address,
 * a vCPU made in it and run - once, back with why, as `SYS_VCPU_RUN` says:
 * `VCPU_EXIT_HOST` means the host's own interrupt, and to run it again.
 */
static inline long kosmos_guest_create(void)
{
    return sys0(SYS_GUEST_CREATE);
}

static inline long kosmos_guest_map(long guest, long region, unsigned long ipa)
{
    return sys3(SYS_GUEST_MAP, guest, region, (long)ipa);
}

static inline long kosmos_vcpu_create(long guest)
{
    return sys1(SYS_VCPU_CREATE, guest);
}

static inline long kosmos_vcpu_run(long vcpu, struct vcpu_regs *regs)
{
    return sys2(SYS_VCPU_RUN, vcpu, (long)(uintptr_t)regs);
}

/* Sets the wall clock to `seconds` since 1970 and `ns` past them
 * (`SYS_CLOCK_SET`). 0, or an error. */
static inline long kosmos_clock_set(unsigned long seconds, unsigned long ns)
{
    return sys2(SYS_CLOCK_SET, (long)seconds, (long)ns);
}

/* Brings a vCPU out of its guest now, if it is in it (`SYS_VCPU_KICK`). */
static inline long kosmos_vcpu_kick(long vcpu)
{
    return sys1(SYS_VCPU_KICK, vcpu);
}

/*
 * The disk, in sectors.
 *
 * `kosmos_disk_info` is readable by anybody: it says whether there is a
 * device and how big, which is not authority over it. The other two need
 * the grant, and exactly one process has it.
 */
static inline long kosmos_disk_info(struct diskinfo *out)
{
    return sys1(SYS_DISK_INFO, (unsigned long)(uintptr_t)out);
}

static inline long kosmos_disk_read(unsigned long sector, void *buf,
                                    unsigned long bytes)
{
    return sys3(SYS_DISK_READ, sector, (unsigned long)(uintptr_t)buf, bytes);
}

static inline long kosmos_disk_write(unsigned long sector, const void *buf,
                                     unsigned long bytes)
{
    return sys3(SYS_DISK_WRITE, sector, (unsigned long)(uintptr_t)buf, bytes);
}

/* Returns 0 once everything written so far would survive a power cut. */
static inline long kosmos_disk_flush(void)
{
    return sys0(SYS_DISK_FLUSH);
}

/* What the machine was started with, from the firmware. Zero when there is
 * no such option, which is the ordinary case. */
static inline long kosmos_boot_option(const char *name, char *out,
                                      unsigned long max)
{
    return sys3(SYS_BOOT_OPT, (unsigned long)(uintptr_t)name,
                (unsigned long)(uintptr_t)out, max);
}

/* The most recent bytes this machine printed, kernel and processes alike. */
static inline long kosmos_log(char *out, unsigned long max)
{
    return sys2(SYS_LOG, (long)(uintptr_t)out, (long)max);
}

/* Up to `max` bytes of the firmware's AML table `index`, from `offset`. */
static inline long kosmos_firmware(unsigned long index, unsigned long offset,
                                   char *out, unsigned long max)
{
    return sys4(SYS_FIRMWARE, (long)index, (long)offset,
                (long)(uintptr_t)out, (long)max);
}

/*
 * Sleeps until input arrives or `ticks` scheduler ticks have passed.
 *
 * Scheduler ticks, at TICK_HZ, and not the counter `kosmos_ticks` returns -
 * the two differ by a factor of six hundred thousand on this machine, and
 * the wrong one is a sleep of several hours that reads as a hang.
 */
static inline long kosmos_wait_input(unsigned long ticks)
{
    return sys1(SYS_WAIT_INPUT, (long)ticks);
}

/*
 * The same, and a caller arriving on the endpoint `cap` names ends it too.
 * For the console server, watching the window manager: kernel/syscall.h.
 */
static inline long kosmos_wait_input_or_call(unsigned long ticks, long cap)
{
    return sys2(SYS_WAIT_INPUT_OR_CALL, (long)ticks, cap);
}

/* Ends a child. Takes effect at that process's next entry into the kernel,
 * which is at most one timer period away. */
static inline long kosmos_kill(unsigned long id)
{
    return sys1(SYS_KILL, (long)id);
}

/* Takes the screen from the kernel console, or gives it back. */
static inline long kosmos_screen_take(int take)
{
    return sys1(SYS_SCREEN_TAKE, take ? 1 : 0);
}

/* What was drawn on the screen in that rectangle, to it (`SYS_SCREEN_FLUSH`). */
static inline long kosmos_screen_flush(unsigned x, unsigned y, unsigned w,
                                       unsigned h)
{
    return sys4(SYS_SCREEN_FLUSH, (long)x, (long)y, (long)w, (long)h);
}

/*
 * The pointer drawn by the display (`SYS_SCREEN_CURSOR`, `roadmap.md` 4h b):
 * a 64 by 64 picture of 0xAARRGGBB words and its hot spot, where it is, and
 * then places. `SYS_ERR_NO_DEVICE` from a display with no pointer of its own.
 */
static inline long kosmos_cursor_set(const uint32_t *argb, unsigned hot_x,
                                     unsigned hot_y, unsigned x, unsigned y)
{
    return sys5(SYS_SCREEN_CURSOR, (long)CURSOR_SET, (long)(uintptr_t)argb,
                (long)((hot_x & 0xffffu) | (hot_y & 0xffffu) << 16), (long)x,
                (long)y);
}

static inline long kosmos_cursor_move(unsigned x, unsigned y)
{
    return sys5(SYS_SCREEN_CURSOR, (long)CURSOR_MOVE, (long)x, (long)y, 0, 0);
}

static inline long kosmos_cursor_hide(void)
{
    return sys5(SYS_SCREEN_CURSOR, (long)CURSOR_HIDE, 0, 0, 0, 0);
}

static inline long kosmos_pointer(struct pointer_info *out)
{
    return sys1(SYS_POINTER, (long)(uintptr_t)out);
}

/* Read (0) or set how far the pointer moves per count. Answers the speed
 * in force, or zero on a board whose pointer is absolute. */
static inline long kosmos_pointer_speed(unsigned units)
{
    return sys1(SYS_PTR_SPEED, (long)units);
}

/*
 * A pointing device's movement and buttons, from the driver that reads it:
 * counts right and down, bit 0 left and bit 1 right. Device authority only;
 * `SYS_ERR_NO_DEVICE` on a board whose pointer is absolute.
 */
static inline long kosmos_pointer_move(long dx, long dy,
                                       unsigned long buttons, long wheel)
{
    return sys4(SYS_POINTER_MOVE, dx, dy, (long)buttons, wheel);
}

/*
 * A key pressed or let go by the driver that reads it - a game controller's
 * button, as evdev numbers it. Device authority only.
 */
static inline long kosmos_key_push(unsigned code, int down)
{
    return sys2(SYS_KEY_PUSH, (long)code, down ? 1L : 0L);
}

static inline long kosmos_reply(uint64_t sender, const struct message *msg)
{
    return sys2(SYS_REPLY, (long)sender, (long)(uintptr_t)msg);
}

/*
 * **A pulse: news sent without waiting** (`docs/pulses.md`). Returns at once
 * - 0, -8 when its code is new and the endpoint's ring of 32 is full, or -1
 * for a capability that names nothing. A receiver gets it from
 * `kosmos_receive` as a message tagged `KOSMOS_PULSE_TAG`, its data a
 * `struct kosmos_pulse`, with sender 0: there is nobody to answer. The same
 * shape as the kernel's `struct pulse` (`kernel/ipc.h`), checked in
 * `user/init/sys_user.c`.
 */
#define KOSMOS_PULSE_TAG 0x50554c5345000000ull
#define KOSMOS_PULSE_FULL (-8)

struct kosmos_pulse {
    uint32_t code;
    uint32_t count;
    uint64_t value;
};

static inline long kosmos_pulse(long cap, uint32_t code, uint64_t value)
{
    return sys3(SYS_PULSE, cap, (long)code, (long)value);
}

/*
 * **Every child's end pulsed to `cap`** with `code` and the child's id
 * (`SYS_CHILD_PULSE`); a negative `cap` stops it.
 */
static inline long kosmos_child_pulse(long cap, uint32_t code)
{
    return sys2(SYS_CHILD_PULSE, cap, (long)code);
}

/*
 * The address space a process is given. Fixed rather than negotiated,
 * because there is nothing yet to negotiate with; `design.md` §9.2's
 * manifest is what decides this at M5, and it will decide it per process.
 */
/*
 * The image header the kernel reads before mapping. Sixteen bytes: a magic
 * number, then how much of the image is read-only and executable.
 */
#define USER_IMAGE_MAGIC    0x534f4d534f4bUL
#define USER_IMAGE_HEADER   16

/*
 * Where the image, the heap and the stack are, and **the base comes from
 * the build** rather than being written here a third time.
 *
 * It was `0x80000000` on this line, matching `USER_VA_BASE` in the kernel's
 * `arch/<name>/mmu.h` and `. = 0x80000000` in `user/user.ld` - three copies
 * of one number, agreeing because nobody had changed one. The comment
 * below already records what that shape cost once, with the heap size. The
 * second architecture is what changed one: x86-64 puts a process at 1 GB,
 * because 0x80000000 is exactly the first address its default code model
 * cannot reach.
 *
 * What that looked like: every one of the twelve boot stages passed, init
 * started at ring 3, and the first thing it touched was `0x81000018` - the
 * old base plus the heap offset - in an address space where the heap is at
 * `0x41000000`.
 *
 * So the Makefile computes it once and hands it to the compiler and the
 * linker both. Two places still know the number, and they are the
 * irreducible two: a linker script cannot read a C header. An `#error`
 * rather than a default, because a default is what silently produced the
 * fault above.
 */
#ifndef KOSMOS_USER_BASE
#error "the build must say where a process is mapped: -DKOSMOS_USER_BASE"
#endif

#define USER_TEXT       ((unsigned long)KOSMOS_USER_BASE)
#define USER_HEAP       (USER_TEXT + 0x40000000UL)   /* USER_IMAGE_MAX, kernel/process.h */
/*
 * The heap's size, and it must be the same number the *kernel* used.
 *
 * `kernel/process.h` maps `USER_HEAP_PAGES` pages at this address, and
 * `heap_init` here is told how much of it to manage. These were two
 * independent constants - 512 pages there and a literal 2 MB here - and
 * they agreed only because nobody had ever changed one.
 *
 * Changing one is exactly what `make DOOM=1` used to do, and what that
 * looked like was Doom saying "Unable to allocate 5 MiB of RAM for zone" on
 * a process whose kernel-side mapping was twelve megabytes: the pages were
 * there and the allocator had been told they were not. The other direction
 * is worse and is what x86-64 shipped for a day - the userland told it had
 * twelve megabytes of which the kernel mapped two, so `malloc` handed out
 * addresses inside its own arena that were not mapped, and never called
 * `grow()` because it believed it still had room.
 *
 * **Nothing overrides it any more.** `runtime/libc/malloc.c` grows the heap
 * by asking the kernel for another arena, so the size here is where a
 * process *starts* rather than what it is limited to, and the default is
 * what every process gets. Kept as a `#ifndef` rather than including
 * `kernel/process.h`, because that header is the kernel's own structures
 * and userland has no business seeing them - the shared fact is one number,
 * so one number is what is shared.
 */
#ifndef USER_HEAP_PAGES
#define USER_HEAP_PAGES 512                     /* design.md 5.2: ~2 MB */
#endif

#define USER_HEAP_SIZE  ((unsigned long)USER_HEAP_PAGES * 4096UL)

/*
 * **Where threads' stacks are**, for a thread that has to say where its own
 * is - `pthread_getattr_np`, which JavaScriptCore asks before it scans a
 * stack (`docs/w3.md` W3a). The same numbers as `kernel/process.h`'s
 * `USER_STACK_TOP`, `USER_STACK_PAGES`, `USER_TSTACK_VA` and
 * `USER_TSTACK_SLOT`, shared one number at a time as the heap's are;
 * `posixtest.elf`'s stack check (`x86-loader`, `arm-loader`) holds them to
 * the kernel's by asking whether a thread's own locals are inside the
 * range these give.
 *
 * The first thread's stack ends four megabytes above the heap and is
 * sixty-four pages; thread `index`'s slot is a megabyte from eight
 * gigabytes above the image, its first page the thread's own block
 * (`USER_TBLOCK`) and the rest its stack.
 */
#define USER_MAIN_STACK_TOP   (USER_HEAP + 0x00400000UL)
#define USER_MAIN_STACK_PAGES 64UL
#define USER_THREAD_SLOTS     (USER_TEXT + 0x200000000UL)
#define USER_THREAD_SLOT      (1024UL * 1024UL)
/* The block, then a guard page never given, then the stack to the slot's
 * top - its lower pages given on first touch (`kernel/process.h`,
 * `USER_TSTACK_FLOOR`). What a thread is told its stack is. */
#define USER_THREAD_STACK_FLOOR (2UL * 4096UL)
#define USER_THREAD_STACK       (USER_THREAD_SLOT - USER_THREAD_STACK_FLOOR)

/*
 * **The spill ring** (`runtime/libc/stdio.c`): where C output goes when
 * `SYS_WRITE` refuses it, as it does every process that does not own the
 * console, and where something that can reach a console - the Lua side,
 * which has the namespace - collects it. `kosmos_spill` adds to it - the
 * C library's `printf` and `puts` do, and the POSIX layer's `stdout`
 * (`write(1, ...)`) - and `kosmos_spill_drain` takes up to `max` bytes of
 * it out, oldest first.
 */
void   kosmos_spill(const char *s, size_t n);
size_t kosmos_spill_drain(char *out, size_t max);

#endif /* KOSMOS_H */
