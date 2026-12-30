/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Priorities, with round robin inside each one.
 *
 * Round robin alone is fair and that is all it is. Fairness is the wrong
 * goal for the thing this system is actually trying to be: `design.md` and
 * `ui.md` have both said since the beginning that input runs at the highest
 * priority and called it non-negotiable, and for a year neither was true,
 * because `sched_rr.c` had nothing to prioritise with and said so in its
 * own first comment. This is that sentence made real.
 *
 * **What is borrowed from QNX, and what is not.** QNX is a microkernel with
 * the same shape as this one - threads, address spaces, synchronous
 * messages, everything else in userland - and it is a real-time system,
 * which does not mean fast. It means *bounded*: the highest-priority ready
 * thread starts running within a known worst case, every time. Two of the
 * things that buy that are worth having here and cost almost nothing:
 *
 *   * **strict priority with immediate preemption.** A thread that becomes
 *     ready and outranks the running one does not wait for a quantum to
 *     expire. That is `preempts` below, and it is the whole latency story:
 *     the quantum decides how long a *peer* waits, and preemption decides
 *     how long a superior waits. Ours waited up to a hundred milliseconds.
 *
 *   * **a quantum that can be changed and measured**, rather than a number
 *     compiled in and never questioned.
 *
 * What is deliberately not borrowed: two hundred and fifty six levels,
 * where seven say everything this system has to say (`SCHED_PRIORITIES` is
 * eight, `sched.h` names seven); and hard guarantees,
 * which would mean bounding every kernel operation and is a promise nothing
 * here needs. Kosmos wants a desktop that feels alive, not an airbag that
 * fires in time.
 *
 * **Starvation is real and is accepted, with eyes open.** Strict priority
 * means a busy high thread can hold the CPU forever and the levels below it
 * never run. QNX answers with adaptive partitioning. The answer here is a
 * different one for each band above `SCHED_PRIO_NORMAL`, and `sched.h` has
 * them:
 *
 *   * **GAME and AUDIO are held to a budget.** A thread in either that runs
 *     longer than its budget without sleeping - a second for a game,
 *     longer than a whole ring takes to play for sound - drops back until
 *     it next sleeps (`thread_tick`). A game in game mode can also be given
 *     a core of its own (`thread_reserve_core`), so what it holds off is
 *     only what chose to share that core.
 *
 *   * **DISPLAY is held by blocking alone**: whatever was handed the screen,
 *     and the userland drivers (`process_grant_devices`), which wait on
 *     their hardware or their clients almost at once. Nothing enforces that
 *     they do, which is why neither is put higher.
 *
 *   * **INPUT is granted to nothing** in the running system - only the
 *     guest tests put a thread there - because the console owner was tried
 *     there and starved the machine (`process_grant_console` has why).
 *
 * If a thread in one of those bands stops blocking and has no budget, this
 * comment is where to start.
 */

#include <stddef.h>

#include "kernel.h"
#include "percpu.h"
#include "sched.h"
#include "thread.h"
#include "panic.h"

/*
 * How many ticks a thread gets before its turn is over.
 *
 * Eight milliseconds. A thread that is woken waits for the turn of a busy
 * one of its own band to end, so a long turn is a long wait. Derived from
 * `TICK_HZ`, so that the tick can change without changing this.
 */
static unsigned quantum_ticks = TICK_HZ / 125;

/*
 * One queue per level, per processor.
 *
 * **The second dimension is what `docs/smp.md` step five added**, and the
 * reasoning is in `struct thread`'s `sched.cpu`: a thread has a home core
 * and does not migrate, so each core has its own set of levels and its own
 * occupancy mask. Two cores scheduling touch two different sets of pointers
 * and contend for nothing.
 *
 * The alternative - one queue that every core pulls from - is the shape that
 * looks simpler and cannot be undone later. It makes every scheduling
 * decision a contended write to one list, and it has nowhere to express
 * placement, which is the first thing a machine with unequal cores asks for.
 *
 * The lock belongs to the caller, not to this file: `kernel/thread.c` holds
 * the queue's lock across both halves of a yield, and a policy that locked
 * internally would expose a moment with neither thread in the queue.
 */
/*
 * **A core's heads and tails together, 256 bytes, a power of two**
 * (`testing.md` 18.913). Sized for `CPU_MAX` as separate arrays they sat
 * kilobytes apart, past what one base register and an immediate offset
 * reach, and every pick and enqueue paid an extra address for it. With the
 * bits inside as well the stride was 136, and a multiply; the bits are an
 * array of their own, as they were.
 */
#define SLOTS  (2u * SCHED_PRIORITIES)

static struct prio_core {
    struct thread *head[SLOTS];
    struct thread *tail[SLOTS];
} queue[CPU_MAX];
_Static_assert(sizeof(struct prio_core) == 256, "a shift, not a multiply");

static unsigned occupied[CPU_MAX];

/*
 * Which levels have anybody in them, one bit each.
 *
 * The obvious implementation walks the levels from the top until it finds a
 * queue that is not empty, and the obvious implementation cost 43% of a
 * context switch and 32% of an IPC round trip - because almost everything
 * runs at NORMAL, so almost every pick scanned the five empty bands above
 * it first. The benchmarks caught it immediately, which is the argument for
 * having had them since M3.
 *
 * A bitmask makes the same question one instruction: the highest set bit is
 * the highest occupied level, and `__builtin_clz` compiles to `clz`. Both
 * QNX and Linux keep exactly this, for exactly this reason.
 */

/*
 * A thread's level. Read, not validated.
 *
 * The only two ways the field is ever written are thread creation, which
 * sets NORMAL, and `thread_set_priority`, which clamps - so it is in range
 * by construction and the clamp that used to be here was paid on every
 * enqueue for a case that cannot happen. That cost showed up as a whole
 * tick on `context_switch`, which is what benchmarking a scheduler change
 * is for.
 *
 * If a third writer ever appears, it clamps too, or this becomes an index
 * off the end of two arrays.
 */
static inline unsigned level_of(const struct thread *t)
{
    /*
     * The effective band, not the given one: a server carrying a caller's
     * priority has to be *queued* at it, or inheritance would change a
     * number nobody reads.
     *
     * Read straight from the thread rather than asked for. This runs on
     * every enqueue and every pick, and a call into `thread.c` for it - which
     * nothing inlines across files - cost 9% of a context switch and 13.7%
     * of an IPC round trip.
     */
    return t->sched.effective;
}

/*
 * Each level has two queues. The upper one holds the threads woken with
 * some of their turn left, which run before their peers. A turn is counted
 * across the times a thread blocks and a new one starts only once it has
 * run out, so going first never gives a thread more than its share.
 */
static inline unsigned slot_of(const struct thread *t)
{
    return 2u * level_of(t) + (t->sched.ahead ? 1u : 0u);
}

/* One core's queues emptied, as it takes this policy up (`sched.h`). */
static void prio_reset(unsigned cpu)
{
    unsigned i;

    for (i = 0; i < SLOTS; i++) {
        queue[cpu].head[i] = NULL;
        queue[cpu].tail[i] = NULL;
    }

    occupied[cpu] = 0;
}

static void prio_init(void)
{
    unsigned c;

    for (c = 0; c < CPU_MAX; c++) {
        prio_reset(c);
    }
}

/* The highest slot with anybody in it on `cpu`, or SLOTS when that core's
 * queue is empty. */
static unsigned highest(unsigned cpu)
{
    if (occupied[cpu] == 0) {
        return SLOTS;
    }

    return 31u - (unsigned)__builtin_clz(occupied[cpu]);
}

static void prio_enqueue(unsigned cpu, struct thread *t)
{
    unsigned level = slot_of(t);

    t->sched.next = NULL;
    occupied[cpu] |= 1u << level;

    if (queue[cpu].tail[level] == NULL) {
        queue[cpu].head[level] = t;
        queue[cpu].tail[level] = t;
        return;
    }

    queue[cpu].tail[level]->sched.next = t;
    queue[cpu].tail[level] = t;
}

/* A thread that blocked. With some of its turn left it goes ahead. */
static void prio_woken(unsigned cpu, struct thread *t)
{
    t->sched.computing = false;
    t->sched.ahead = t->sched.quantum > 0;
    prio_enqueue(cpu, t);
}

/* A thread that was running. It keeps its place at the front of its level
 * while it has some of its turn left. */
static void prio_preempted(unsigned cpu, struct thread *t)
{
    unsigned slot = slot_of(t);

    if (t->sched.quantum == 0 || queue[cpu].head[slot] == NULL) {
        prio_enqueue(cpu, t);
        return;
    }

    t->sched.next = queue[cpu].head[slot];
    queue[cpu].head[slot] = t;
}

/* Takes `t` out of whichever slot holds it, and enqueues it at its own. */
static void prio_requeue(unsigned cpu, struct thread *t)
{
    for (unsigned level = 0; level < SLOTS; level++) {
        struct thread *before = NULL;
        struct thread *at = queue[cpu].head[level];

        while (at != NULL && at != t) {
            before = at;
            at = at->sched.next;
        }

        if (at == NULL) {
            continue;
        }

        if (before != NULL) {
            before->sched.next = t->sched.next;
        } else {
            queue[cpu].head[level] = t->sched.next;
        }

        if (queue[cpu].tail[level] == t) {
            queue[cpu].tail[level] = before;
        }

        if (queue[cpu].head[level] == NULL) {
            occupied[cpu] &= ~(1u << level);
        }

        prio_enqueue(cpu, t);
        return;
    }
}

static struct thread *prio_pick_next(unsigned cpu)
{
    unsigned level = highest(cpu);
    struct thread *t;

    if (level >= SLOTS) {
        return NULL;
    }

    t = queue[cpu].head[level];

    queue[cpu].head[level] = t->sched.next;

    if (queue[cpu].head[level] == NULL) {
        queue[cpu].tail[level] = NULL;
        occupied[cpu] &= ~(1u << level);
    }

    t->sched.next = NULL;

    /* A turn that ran out starts again here, after waiting behind its
     * peers. */
    if (t->sched.quantum == 0) {
        t->sched.quantum = quantum_ticks;
    }

    t->sched.ahead = false;

    return t;
}

static bool prio_ready(unsigned cpu)
{
    return occupied[cpu] != 0;
}

static bool prio_tick(struct thread *running)
{
    running->sched.computing = true;

    if (running->sched.quantum > 0) {
        running->sched.quantum--;
        return false;
    }

    return true;
}

/*
 * Should `woken` take the CPU from `running` now, rather than when its
 * quantum runs out?
 *
 * A superior always does. A peer does when it has some of its turn left and
 * `running` has been computing. A thread that only answers messages is left
 * to finish, because it is about to block.
 */
static bool prio_preempts(const struct thread *running,
                          const struct thread *woken)
{
    unsigned w = level_of(woken), r = level_of(running);

    return w > r || (w == r && woken->sched.ahead && running->sched.computing);
}

static bool prio_outranked(unsigned cpu, const struct thread *running)
{
    return occupied[cpu] != 0 && highest(cpu) / 2u > level_of(running);
}

void sched_set_quantum(unsigned ticks)
{
    if (ticks == 0) {
        ticks = 1;
    } else if (ticks > SCHED_QUANTUM_MAX) {
        ticks = SCHED_QUANTUM_MAX;
    }

    quantum_ticks = ticks;
}

unsigned sched_get_quantum(void)
{
    return quantum_ticks;
}

const struct scheduler sched_priority = {
    .name      = "priority",
    .init      = prio_init,
    .reset     = prio_reset,
    .enqueue   = prio_enqueue,
    .pick_next = prio_pick_next,
    .ready     = prio_ready,
    .tick      = prio_tick,
    .preempts  = prio_preempts,
    .requeue   = prio_requeue,
    .woken     = prio_woken,
    .preempted = prio_preempted,
    .outranked = prio_outranked,
};
