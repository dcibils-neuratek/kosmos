/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KERNEL_THREAD_H
#define KERNEL_THREAD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "context.h"
#include "ipc.h"
#include "percpu.h"

/*
 * Threads and the scheduler.
 *
 * A pool rather than a heap, per CLAUDE.md: it grows a slab at a time up to
 * a ceiling derived from the machine's memory, and never gives a slab back.
 * Running out of threads is a `NULL` from `thread_create`.
 *
 * Scheduling is preemptive. A thread yields, blocks, or is taken off the CPU
 * by the timer when the policy says its turn is over. Blocking is what IPC
 * does and is what drives most switches once there are servers; preemption is
 * what stops a thread that does neither from owning the machine.
 *
 * *Which* thread runs next is not decided here. That is the policy, and it
 * lives behind `struct scheduler` in `sched.h`, so a different algorithm is
 * a new file rather than an edit to this one.
 */

/*
 * How many threads there can be.
 *
 * A pool and not an allocator, because `CLAUDE.md` keeps kernel objects out
 * of a heap, and the reason is visible here: running out is an error at a
 * known limit, reported at the one call that asks for a thread, rather than a
 * failure at an unknown one somewhere later. There is no fragmentation,
 * nothing to audit, and no path where the kernel is halfway through
 * something when memory runs out. **A pool that grows keeps all of that**, as
 * long as it grows in slabs that are never given back and stops at a ceiling.
 *
 * Sixteen until M6, which was a number and not a derivation: chosen at M3
 * when the system had three threads and never revisited. Then forty-eight;
 * then, on 19 September 2026, no number at all.
 *
 * What a slot costs:
 *
 *   struct thread   about 4.3 KB a slot, used or not: the 2 KB `struct
 *                   message` embedded below - a thread's message in flight
 *                   lives on the thread, so the kernel never has to allocate
 *                   one - and a capability table of its own, for when it is
 *                   a kernel thread (`own_caps`).
 *   its stacks      40 KB of RAM per *live* thread - two stacks of four
 *                   pages, each with a guard page allocated and then
 *                   unmapped - taken from the page allocator at creation
 *                   and given back when the thread dies.
 *
 * **There is no number of threads any more.** It was forty-eight - the boot
 * thread, one per process, and sixteen over - and threads in a process would
 * have used that up at once. The pool grows in slabs up to a ceiling derived
 * from the machine's memory (`thread.c`, `threads.md` step 1b):
 * `thread_slots_made` is how many slots exist, `thread_ceiling` how many
 * could.
 */
struct memobj;
struct irq_line;

#define THREAD_NAME_MAX     16

/* 16 KB each, matching the boot stack, plus a guard page below each. */
#define THREAD_STACK_PAGES  4

enum thread_state {
    THREAD_UNUSED = 0,
    THREAD_READY,       /* on the runqueue, waiting for a turn */
    THREAD_RUNNING,     /* the one executing right now */
    THREAD_BLOCKED,     /* waiting on something; not on the runqueue */
    THREAD_DEAD,        /* returned from its entry function */

    /*
     * Taken out of the pool and not yet a thread.
     *
     * **It exists to be neither of the two states the allocator looks
     * for.** `alloc_thread` scans for `THREAD_UNUSED` and then for
     * `THREAD_DEAD`, and used to hand the slot back with its state
     * untouched - so between being chosen and being filled in, the slot was
     * still whatever the scan had matched, and a second core scanning in
     * that window was handed the same one. Nothing faults when that
     * happens: the second caller simply overwrites the first's thread, and
     * there is one thread where there were two.
     *
     * The window was invisible on one core, because there was no second
     * scanner. It is the smallest possible change that closes it: claim
     * inside the lock, and let the state say so.
     */
    THREAD_CLAIMED
};

struct process;
struct addrspace;

/*
 * **How many endpoints one wait can watch**: two, for a driver whose clients
 * come in on two - the xHCI driver's write endpoint and `/Devices/blocks`
 * (`irq_wait_any`). `ipc.watching` has a slot for each, so a thread that dies
 * watching both is taken off both.
 */
/*
 * How many endpoints one thread can have a wait watching at once.
 *
 * Two until 22 September, which was what the xHCI driver needed then: the
 * disk server's writes and `/Devices/blocks`. A USB Ethernet adapter adds the
 * network stack's frames, and an endpoint that is not watched waits out the
 * driver's whole watch interval - which is the fault that made this two
 * rather than one (`usb.md` 7d). And four since 24 September: `/Devices/camera`
 * is the same driver's fourth (`usb.md` §11 8d), eight bytes a thread.
 * Eight since 28 September: `/Devices/midi` is its fifth (`usb.md` §12), and
 * room for the next three rather than one more step of one.
 */
#define IPC_WATCH_MAX 8u

struct thread {
    /* First, because switch.S reaches it through the thread pointer and a
     * zero offset is one instruction cheaper to think about. */
    struct context ctx;

    enum thread_state state;
    unsigned id;

    /*
     * Which slot of the pool this is, set when the slot is claimed: what a
     * reply token names (`thread_reply_token`), so the kernel finds the
     * thread a reply is for by looking in its own pool - never by trusting
     * an address a process handed it.
     */
    unsigned slot;

    char name[THREAD_NAME_MAX];

    /* Timer ticks charged to this thread. Only rises; a percentage is the
     * difference between two readings, for the same reason the machine-wide
     * figure is. */
    unsigned long ticks;

    /*
     * Scheduler-private. The installed policy owns every field here and
     * nothing else may read or write them.
     *
     * They are embedded rather than reached through a pointer because there
     * is no allocator to hand a policy its own storage, and they are named
     * generally rather than for round robin so a different policy is a new
     * file and not a change to this struct. Between them they cover the
     * shapes the usual algorithms need: a link for any queue, a priority for
     * the priority-ordered ones, a key for anything sorted by virtual time
     * or deadline, and a quantum for the preemptive ones.
     */
    struct {
        struct thread *next;
        /*
         * Which band this thread runs in: `SCHED_PRIO_*` in sched.h.
         * Set to NORMAL at creation, because zero is the idle band and a
         * zeroed struct would put everything there.
         *
         * This is the band it was *given*. What it actually runs at is
         * `thread_effective_priority`, which is this or a band borrowed
         * from whoever is waiting on it, whichever is higher.
         */
        unsigned       priority;

        /*
         * A band borrowed from a caller, or zero.
         *
         * Priority inheritance, and the reason it exists here: a server
         * runs at the priority of whoever is blocked waiting for it. Without
         * it, the console server cannot be given the input band - it is also
         * the path every `print` takes, so at the top band it outranks
         * everything it serves and starves the machine, which is exactly
         * what happened when that promotion was tried.
         *
         * With it the question does not arise. The server sits at NORMAL and
         * *becomes* urgent for exactly as long as something urgent is
         * waiting on it, which is the honest answer to "how important is
         * this server" - it depends entirely on who is asking.
         *
         * This is QNX's mechanism and it fits a synchronous rendezvous
         * exactly: the kernel already knows who is blocked on whom, because
         * that is what `ipc_call` is.
         */
        unsigned       inherited;

        /*
         * The highest band among callers that queued because this thread was
         * not waiting for them (`thread_lend`), 0 for none, and the endpoint
         * they queued at, NULL for more than one. Given back once nobody is
         * queued there (`thread_repay`).
         */
        unsigned       lent;
        const void    *lent_at;

        /*
         * The band this thread is actually queued at: the largest of the three
         * above, kept rather than computed.
         *
         * It is a field because the scheduler asks for it on every enqueue
         * and every pick, and asking meant a call out of `sched_prio.c` into
         * `thread.c` - which nothing inlines across translation units. That
         * call cost 9% of a context switch and 13.7% of an IPC round trip,
         * measured, for a comparison of two integers.
         *
         * Maintained by `refresh_effective` at the four places the inputs
         * change, and nowhere else. A fifth writer that forgets is a thread
         * queued in the wrong band, which is silent - so if one appears, it
         * calls that function or it is a bug.
         */
        unsigned       effective;
        unsigned long  quantum;

        /*
         * `computing`: a tick landed on it since it last blocked. `ahead`:
         * it was woken with some of its turn left, and waits in front of
         * the peers that were not (`sched_prio.c`).
         */
        bool           computing;
        bool           ahead;

        /*
         * **The audio band, asked for** (`sched.h`, `SCHED_PRIO_AUDIO`):
         * whether this thread asked for it, the band it had before and
         * drops back to when it overruns, the ticks it has run since it was
         * last woken, and how many times it has overrun. Written by this
         * thread's own syscall, by its core's tick while it runs, and by
         * its waker under its queue's lock while it is blocked - never two
         * at once.
         */
        bool           audio;
        unsigned       audio_fallback;
        unsigned       audio_run_ticks;
        unsigned long  audio_overruns;

        /*
         * **A move to another home core** (`thread_move`, game mode's core
         * of its own, `docs/scheduler.md` G4): the core to take up, plus
         * one, 0 for none - taken up by the thread itself the next time it
         * blocks, on its own core, where its FP registers can be saved. A
         * thread made for a given core (`thread_create_on`) is `pinned` and
         * never moved.
         */
        unsigned       move_to;
        bool           pinned;

        /*
         * **Game mode for its process** (`SCHED_PRIO_GAME`): a normal thread
         * runs in the game band while `game` is set - by its process, for
         * every thread it has and makes - unless it has spent its budget,
         * `game_run_ticks` past `SCHED_GAME_BUDGET_TICKS` without sleeping,
         * and then `game_spent` holds it at normal until it sleeps.
         */
        bool           game;
        bool           game_spent;
        unsigned       game_run_ticks;

        /*
         * Which processor's runqueue this thread belongs to.
         *
         * **A thread has a home, and it does not move.** That is the
         * decision, and it is worth stating as one because the alternative -
         * a single queue every core pulls from - looks simpler and is the
         * thing that cannot be retrofitted.
         *
         * A shared queue makes every scheduling decision a contended write
         * to one list, and it cannot express placement at all: there is
         * nowhere to say "this thread belongs on a performance core", which
         * is the first thing a machine with big and little cores will ask
         * for. `docs/targets.md` names one such laptop. Migration is the
         * expensive answer to a problem that per-core queues do not have.
         *
         * The cost of a home is the obvious one: a core can be idle while
         * another has two runnable threads. Work stealing is the usual fix
         * and it is deliberately not here - it needs a lock ordering between
         * two cores' queues, which is the one place a deadlock could come
         * from, and no measurement yet says it is needed.
         *
         * Assigned once, when the thread is created, and read on every
         * enqueue. `docs/smp.md` step five.
         */
        unsigned       cpu;
    } sched;

    /*
     * When this thread asked to be woken, in counter ticks, or zero.
     *
     * A thread that has nothing to do should not be running, and until now
     * there was no way for it to say so: everything here polled. The window
     * manager cannot block on a message, because the thing it is mostly
     * waiting for is a key, and a key is not a message - so it looped, and
     * one thread that never stops being runnable is enough to keep a core
     * at a hundred per cent for ever.
     *
     * **A counter value, not a tick count**, and the difference is the
     * whole of what `thread_deadline_in` exists for.
     *
     * It was `hal_ticks()` plus a number of scheduler ticks, which is a
     * count of interrupts *actually taken* - and `hal_ticks_missed` exists
     * because they are not always taken. A machine under load that misses
     * ticks runs every sleep long by however many it missed, which is a
     * clock that stretches exactly when something is already going wrong.
     * The counter does not stretch.
     *
     * Still *checked* on the timer tick, so a wakeup is still no finer than
     * a tick today. That is what a one-shot timer fixes, and expressing the
     * deadline in the counter is the half of it that has to come first: you
     * cannot program a comparator with a number of interrupts.
     */
    uint64_t          wake_at;

    /*
     * Whether input is what this thread is waiting *for*.
     *
     * **A deadline is not a reason.** `wake_at` says when a thread would
     * like to be woken; it says nothing about what it is waiting on, and
     * `thread_wake_sleepers_now` used to treat every thread that had one as
     * a thread waiting for a keystroke. So an interrupt from the keyboard
     * woke a process that had asked to sleep for a second, and on x86 -
     * where `input_arrived` latches true and is cleared only by
     * `SYS_WAIT_INPUT`, which nothing calls at a bare prompt - *every timer
     * tick* woke *every* sleeper. `sys.sleep(250)` returned in under four
     * milliseconds, and so did every server timeout in the system.
     *
     * AArch64 never showed it, and not because anything there is better:
     * the flag simply never got set, so the path never ran. Measured at an
     * idle prompt, `thread_wake_sleepers_now` fired 0 times in five seconds
     * on one board and 1200 on the other.
     *
     * Set only by `thread_wait_input_until`, which is `SYS_WAIT_INPUT` and
     * nothing else. A plain sleep and an IPC receive with a timeout both
     * carry a deadline and neither is waiting for a key.
     */
    bool              wake_on_input;

    /*
     * IPC state.
     *
     * `next` here is a separate link from `sched.next` and must stay
     * separate. A thread blocked on an endpoint is in that endpoint's queue
     * and *not* in the scheduler's, so one field could not hold both; using
     * one would corrupt whichever queue was touched second, and it would do
     * it silently.
     */
    struct {
        struct message  msg;        /* the message in flight, either way */
        struct thread  *next;       /* link in an endpoint's wait queue */
        struct thread  *peer;       /* who sent to us, or who we sent to */
        struct endpoint *waiting_on;/* so destroying an endpoint can find us */
        struct endpoint *watching[IPC_WATCH_MAX]; /* whose callers end its sleep */
        int             status;     /* the result handed over on waking */
        uint32_t        received_from; /* the process the last message
                                          received came from, 0 the kernel:
                                          what SYS_SENDER answers about */
        uint32_t        call;       /* calls made from this slot: which
                                       call a reply token answers */
        const struct process *replier; /* the process that took the call's
                                          message - the one that may answer */
    } ipc;

    /*
     * **A futex wait** (`futex.c`). A link of its own, for the reason the
     * IPC one above has: a thread waiting on a futex is in a bucket's list
     * and in no other. `bucket` is non-NULL exactly while it is listed,
     * which is how a timer or a kill tells a futex waiter from any other.
     */
    struct {
        struct thread          *next;
        struct futex_bucket    *bucket;
        const struct addrspace *as;
        uintptr_t               va;
        long                    result;
    } futex;

    /*
     * **Suspended by its own process** (`SYS_THREAD_SUSPEND`, `w2.md`
     * part 3). `count` is the suspends not yet resumed; a thread with one
     * outstanding parks on its way back to user level and is `parked` while
     * it waits there. Both under `process.c`'s `suspend_lock`; `count` is
     * also read without it, once per return to user level, which a stale
     * zero costs only one more tick.
     */
    struct {
        unsigned count;
        bool     parked;
    } suspend;

    /* The next thread waiting for a child of the same process
     * (`process.waiters`). */
    struct thread *child_next;

    /*
     * Where its last entry from user level left the process's registers,
     * and in which of the architecture's shapes (`USER_FRAME_*`, `trap.h`):
     * NULL until it first enters the kernel. Read by `SYS_THREAD_REGS`
     * only while the thread is suspended, when nothing writes it.
     */
    void          *user_frame;
    unsigned char  user_frame_kind;

    /*
     * Capabilities, by index. A thread cannot name what it was not handed:
     * there is no global table and no identifier to guess.
     *
     * `caps` is the table this thread's indices are read in: its process's,
     * shared by every thread of the process (`ipc.h`, `threads.md` step 1),
     * or - for a kernel thread, which has no process - `own_caps`. Every
     * thread carries one of its own so that a kernel thread has somewhere to
     * keep capabilities without a pool of tables to run out of; a process's
     * threads leave theirs empty.
     */
    struct captable *caps;
    struct captable  own_caps;

    /*
     * **The thread's own pointer**, `TPIDR_EL0` on AArch64 and the FS base
     * on x86: where a thread's own data lives, and the first thing in it is
     * `errno` (`threads.md` step 2). Zero until `SYS_SET_TLS` says
     * otherwise, which is what a kernel thread stays at.
     *
     * A switch loads it when the two threads' values differ and never saves
     * it: this record is the only one (`thread.c`).
     */
    unsigned long tls;

    /*
     * **Its place among its process's threads** (`threads.md` step 3).
     *
     * `index` is what `SYS_THREAD_WAIT` names it by and where its stack is
     * (`USER_TSTACK_TOP`); `sibling` links the process's list; `exit_code`
     * is what it said on the way out and `joiner` is whoever is waiting to
     * hear it. `user_entry` and `user_arg` are where it begins, read by the
     * thread itself as it starts rather than passed in, because the thread
     * does not exist yet when the syscall is deciding them.
     */
    struct thread   *sibling;
    unsigned         index;
    int              exit_code;
    struct thread   *joiner;
    unsigned long    user_entry;
    unsigned long    user_arg;
    void            *user_stack_pages;
    void            *tls_page;

    /*
     * **Ended and not yet waited for**, which is a process's zombie one
     * layer down: the slot keeps the code until a sibling asks for it, so
     * `SYS_THREAD_WAIT` can be called after the thread has finished, which
     * is the usual way round. `alloc_thread` steps over such a slot; the
     * process gives them all back when it ends.
     */
    bool             ended;

    /*
     * The process this thread is running, or NULL in a kernel thread.
     *
     * Per thread and not a global, which was found the hard way. With one
     * process a global was indistinguishable from correct; with two, whichever
     * ran last owned it, so a syscall checked one process's pointers against
     * the other's address space, and an exception from user level arrived
     * with no process at all.
     */
    struct process *process;

    /*
     * The address space this thread runs in, or NULL for the kernel's.
     *
     * Switched by switch_to, because it has to follow the thread. Setting
     * the page table root once when a process starts leaves whichever
     * process ran last
     * owning the page tables, and the next one to be scheduled runs with
     * somebody else's memory underneath it: its own code reads another
     * process's data, and its own instructions are fetched from addresses
     * that mean something different.
     *
     * Kept here rather than reached through `process` so thread.c does not
     * have to know what a process is.
     */
    struct addrspace *space;

    /* Kept so the stacks can be handed back, and so a fault inside a thread
     * can name which one it was. */
    void *stack;
    void *exception_stack;

    unsigned long switches;     /* how many times this thread was resumed */

    /*
     * **On a processor**: from the moment it is switched in until the next
     * thread on that processor has finished switching away from it. A
     * thread that moved cores may be woken on its new one while its old one
     * is still leaving its stack; the new one waits for this to clear before
     * running it (`switch_into`) - Linux's `on_cpu`, for the same reason.
     */
    bool          on_cpu;

    /*
     * The counter when it was last woken, until it runs: the wait the
     * Scheduler shows for each band (`sched_lane`), 0 when it is not waiting.
     */
    uint64_t      woken_at;
};

/* Installs the strict-priority policy unless `sched_use` already chose
 * another, then turns the code currently executing into the first thread.
 * Everything that ran before this becomes thread 0, which is the one that
 * boots the system and, once there is nothing left to start, becomes the
 * idle thread. */
void thread_init(void);

/* A new thread, ready to run. NULL when the pool is full or there are not
 * enough pages for its stacks. */
struct thread *thread_create(const char *name, void (*entry)(void *), void *arg);

/*
 * The same, on a processor of the caller's choosing.
 *
 * Returns NULL for a processor that has not come up. Every other thread is
 * placed by `thread_create_suspended`; `thread.c` says who needs this.
 */
struct thread *thread_create_on(unsigned cpu, const char *name,
                                void (*entry)(void *), void *arg);

/*
 * The same, but not yet runnable. `thread_wake` starts it.
 *
 * For anything that is not fully built by the time thread_create returns. A
 * thread is schedulable the instant it is created, and with preemption that
 * instant is real: a process whose capabilities were granted on the next
 * line had already run, found an empty table, and exited.
 */
struct thread *thread_create_suspended(const char *name,
                                       void (*entry)(void *), void *arg);

/* Gives up the CPU to the next runnable thread. Returns when this thread is
 * scheduled again. With nothing else runnable it returns immediately. */
void thread_yield(void);

/* Whether any thread other than the running one is waiting for a turn.
 * For the idle loop, which must not sleep while one is. */
bool thread_any_ready(void);

/* Takes the current thread off the runqueue and switches away. It will not
 * run again until something calls thread_wake on it. */
void thread_block(void);

/*
 * Block and release `lock` at the moment this thread becomes both findable
 * and blocked. `thread.c` explains why that moment cannot be at the call
 * site, and why releasing before the switch is safe here when it would not
 * be in a kernel whose threads migrate.
 *
 * `flags` is what `spin_lock` returned for that lock.
 */
struct spinlock;
void thread_block_and_release(struct spinlock *lock, unsigned long flags);

/*
 * Blocks until `deadline` (a counter value, from `thread_deadline_in`) or
 * until something else
 * wakes this thread, whichever comes first. A deadline already past
 * returns at once.
 */
void thread_sleep_until(uint64_t deadline);

/*
 * The same, for a thread whose deadline is a *timeout* on waiting for
 * input rather than the point of the wait.
 *
 * The only caller is `SYS_WAIT_INPUT`. It is a separate entry point rather
 * than a flag argument so that the ordinary sleep cannot acquire the
 * behaviour by accident, which is how it had it.
 */
void thread_wait_input_until(uint64_t deadline);

/*
 * A deadline, `ticks` scheduler ticks from now, as a counter value.
 *
 * **The one place the two clocks meet.** Every syscall that takes a timeout
 * takes it in scheduler ticks - `TICK_HZ` of them a second, which is what
 * `sys.sleep` and `fs.wait_input` have always counted in - and every
 * deadline inside the kernel is now a counter value. This converts, once,
 * and nothing else in the kernel does the arithmetic.
 *
 * That is the shape the two units bugs argue for. `wmproto.lua` has the
 * first: a field meaning scheduler ticks in eight call sites and counter
 * ticks in the one that read them, a factor of a quarter of a million, and
 * every animating window asking to be woken in sixteen nanoseconds.
 * `netproto.h` has the second, in a different subsystem, after the first
 * was fixed. Three call sites converting correctly and a fourth forgetting
 * is not a thing a convention prevents; one function is.
 */
uint64_t thread_deadline_in(unsigned long ticks);

/* The counter's ticks a second, as the deadlines above use it. */
uint64_t thread_counter_hz(void);

/* Wakes every sleeper whose deadline has arrived. Called from the tick. */
void thread_wake_sleepers(void);

/*
 * Wakes the threads that were waiting *for input*, regardless of deadline,
 * because the interrupt that just arrived is the thing they were waiting
 * for.
 *
 * Not every thread with a deadline - see `wake_on_input`. That distinction
 * is the difference between a sleep that lasts and one that returns on the
 * next tick.
 */
void thread_wake_sleepers_now(void);

/* Puts a blocked thread back on the runqueue. Safe to call on a thread that
 * is already runnable. */
void thread_wake(struct thread *t);

/*
 * One timer tick has elapsed. Asks the policy whether the running thread
 * should be replaced and records the answer; it does not switch.
 *
 * Called from the interrupt handler, where switching is not allowed: the
 * switch has to happen in the vector's epilogue, on a frame that belongs to
 * whichever thread is about to be resumed.
 */
void thread_tick(void);

/*
 * **The crossings between a thread's own code and the kernel**, which is
 * where this core's busy time is split into user and kernel (`percpu.h`).
 *
 * `thread_time_enter` is called by an architecture's trap on the way in
 * from EL0 or ring 3, before anything else; `thread_time_return` on the way
 * out of every trap, told whether the frame it is about to resume is a
 * thread's own code - after a switch that is the incoming thread's, which is
 * why the trap asks the frame rather than remembering. A switch into or out
 * of the idle thread is a crossing too, and `thread.c` makes it itself.
 */
void thread_time_enter(void);
void thread_time_return(unsigned long to_user);

/*
 * This processor adopts the idle thread core zero reserved for it.
 *
 * Called once by each secondary in `secondary_main`, after it has its own
 * vector table, interrupt controller and timer. Until it runs, `current` is
 * NULL on that core and `thread_tick` has nothing to charge time to.
 */
void thread_adopt_idle_here(void);

/*
 * Names the thread that runs when there is nothing to do, so that the tick
 * can tell working from waiting. Called once, by kmain, about itself.
 */
void thread_set_idle(struct thread *t);

/*
 * Which band a thread runs in. Takes effect at its next turn: a thread
 * already on a queue stays where it was enqueued, which is one quantum of
 * imprecision and not worth a requeue to remove.
 */
/*
 * **Moving threads between cores, for game mode's core of its own**
 * (`docs/scheduler.md` G4). `thread_move` asks a thread to take up another
 * home the next time it blocks (false for one that may not move);
 * `thread_reserve_core` keeps a core from new threads, -1 for none;
 * `thread_give_core` reserves the least busy core but zero, asks `main` to
 * move there and every other movable thread to leave it, and says which
 * core, or -1 on a machine of fewer than three.
 */
bool thread_move(struct thread *t, unsigned to);
void thread_reserve_core(int cpu);
int  thread_reserved_core(void);
int  thread_give_core(struct thread *main);

void thread_set_priority(struct thread *t, unsigned priority);
void thread_enter_audio_band(struct thread *t);

/*
 * What a thread actually runs at: its own band, or one borrowed from a
 * caller, whichever is higher. Everything that schedules asks this rather
 * than reading `priority`.
 */
unsigned thread_effective_priority(const struct thread *t);

/*
 * `to` is about to work on `from`'s behalf, so it runs at `from`'s band
 * until it replies. Chains: a server that calls another server passes on
 * whatever it is carrying, because this reads the effective band.
 */
void thread_inherit(struct thread *to, const struct thread *from);

/* Whether `from`'s band would raise `to`'s own, or one it already carries. */
static inline bool thread_lifts(const struct thread *from, const struct thread *to)
{
    return from->sched.effective > to->sched.inherited
        && from->sched.effective > to->sched.priority;
}

/* Finished on somebody's behalf; back to its own band. */
void thread_disinherit(struct thread *t);

/*
 * Lends `band` to `t`, a server with a caller queued, wherever it is: a
 * ready thread moves up its queue, and a blocked one wakes at the new band.
 * `id` is the thread the caller meant; a slot since reused is left alone.
 * `at` is the endpoint. Returns whether it raised the band `t` runs at.
 */
bool thread_lend(struct thread *t, unsigned id, unsigned band, const void *at);

/* The calling thread gives back what was lent at the endpoint `at`, where
 * nobody is queued now; NULL for whatever was lent, wherever. */
void thread_repay(const void *at);

/*
 * Ticks spent idle and ticks spent working, since boot. Both only rise: a
 * percentage is the difference between two readings, which is the only kind
 * that can mean "recently".
 */
void thread_load(unsigned long *idle, unsigned long *busy);

/* How many processors new threads are placed across: every one that
 * arrived, unless `opt/kosmos/smp` asks for fewer. */
unsigned thread_cpu_count(void);

/*
 * How many processors `thread_create` spreads new threads across.
 *
 * Defaults to every processor that came up. The test image sets it to one,
 * because a dozen of its checks are questions about *this* processor's
 * scheduler and only mean anything if the threads they create are here.
 */
void thread_place_across(unsigned cores);

/*
 * The same two counters, for one processor.
 *
 * `thread_load` sums these, and the sum is what four programs want. This is
 * what a machine with more than one core needs instead: one pinned and
 * three asleep sums to the same number as four at a quarter each, and those
 * are opposite situations.
 */
void thread_load_cpu(unsigned index, unsigned long *idle, unsigned long *busy);

/* One processor's busy time split in two, in counter units (`percpu.h`). */
void thread_time_cpu(unsigned index, uint64_t *user, uint64_t *kernel);

/* A processor's own speed counters as it last read them (`percpu.h`). */
void thread_clock_cpu(unsigned index, uint64_t *actual, uint64_t *reference);

/* Every core asked to choose its own speed, leaning 0 (speed) to 255
 * (saving power), applied on each core's next tick; and what one core
 * applied, -1 when it has not or its processor cannot. */
void thread_set_speed(unsigned leaning);
int  thread_speed_cpu(unsigned index);

/* How hot a core is, in Celsius, or CPU_HEAT_NONE; and the package's heat,
 * limits and energy since boot in microjoules - false where none is kept
 * (`cpu_package_heat`). */
struct cpu_heat;
int  thread_temp_cpu(unsigned index);
bool thread_heat(struct cpu_heat *out, uint64_t *energy_uj, uint32_t *gpu_energy_uj);

/* One tick in the counter's units, once the clock has one (`main.c`), and
 * how long a processor's ticks were held off past it (`percpu.h`). */
void thread_set_tick_interval(uint64_t counts);
uint64_t thread_held_off_cpu(unsigned index);

/* This thread's own pointer, kept and loaded (`SYS_SET_TLS`). */
void thread_set_tls(unsigned long address);

/* Slots in the pool now, and the most it may grow to (`thread.c`). */
unsigned thread_slots_made(void);
unsigned thread_ceiling(void);


/*
 * Performs the switch thread_tick asked for, if it asked for one.
 *
 * Called only from the vector epilogue in vectors.S. Calling it from C would
 * move the stack out from under whatever frame the caller is standing on.
 */
void thread_preempt_if_needed(void);

/*
 * Releases a thread that was created suspended and never started.
 *
 * Not thread_exit: that ends the *calling* thread, which is the right thing
 * when a thread finishes and precisely the wrong thing when somebody is
 * cleaning up after a thread that never ran. The slot and its stacks go back
 * to the pool the same way an exited thread's do.
 */
void thread_abandon(struct thread *t);

/* Ends the calling thread. Never returns. Reached automatically when a
 * thread's entry function returns. */
void thread_exit(void) __attribute__((noreturn));

/*
 * The switch that brought the calling thread here is over.
 *
 * Called first thing from `switch_into` and from each architecture's
 * `thread_entry`, and from nowhere else. It is what lets a thread that exited
 * in that switch be reused; see `leaving` in percpu.h.
 */
void thread_switch_finished(void);

static inline struct thread *thread_current(void)
{
    /* Inline (`testing.md` 18.343): one register read and one load, where
     * it was a call from every file but `thread.c`. */
    return this_cpu()->current;
}

/*
 * The thread in slot `i`, or NULL when nothing there could still run.
 *
 * A dead thread is skipped, for the same reason `thread_count` does not
 * count one: its slot is reusable, so listing it would be reporting a
 * recyclable slot as an inhabitant. The two views have to agree, or a caller
 * that uses both sees a system that contradicts itself.
 *
 * For inspection only - `tests/tests.c` walks the pool with it - and
 * nothing may hold the pointer across a yield.
 */
const struct thread *thread_by_index(unsigned i);

/*
 * **A reply token** (`SYS_RECEIVE`, `SYS_REPLY`): which thread is waiting
 * for an answer and which of its calls it is waiting in - the slot and the
 * slot's count of calls, never an address. A process could forge an address
 * and have the kernel use whatever it pointed at; it can forge a token too,
 * and the kernel looks the slot up in its own pool and refuses a call that
 * is not the one waiting.
 */
uint64_t thread_reply_token(const struct thread *t);

/* The thread a token names - a slot of the pool, or NULL past its end - and
 * the call it names, in `*call`. */
struct thread *thread_of_reply_token(uint64_t token, uint32_t *call);
unsigned thread_count(void);

#endif /* KERNEL_THREAD_H */
