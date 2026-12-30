/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "cpu.h"
#include "kernel.h"
#include "percpu.h"
#include "smp.h"
#include "spinlock.h"
#include "thread.h"
#include "pmm.h"
#include "page.h"
#include "panic.h"
#include "hal.h"
#include "console.h"
#include "ipc.h"
#include "futex.h"
#include "mmu.h"
#include "sched.h"
#include "syscall.h"
#include "pool.h"
#include "process.h"

/*
 * **The pool, which grows** (`kernel/pool.h`, `threads.md` step 1b).
 *
 * It was forty-eight slots in `.bss`, statically declared and never grown -
 * one a process and sixteen over, which threads in a process would have used
 * up at once. Diego, 19 September 2026: "We should be able to grow as needed
 * on processes and threads just like beos or Linux". Slabs of sixteen now,
 * never given back, so a thread pointer is still valid for as long as the
 * kernel is.
 *
 * The ceiling is a thread for every `THREAD_RAM_EACH` of memory. A live
 * thread is about 44 KB - its 4.2 KB slot and two 16 KB stacks, each with its
 * guard page (`thread.h`) - so at the ceiling threads hold about a sixth of
 * the machine: 2,048 of them in 512 MB, 65,536 in 16 GB. Sixty-four are made
 * at boot, a desktop's worth, so an ordinary session never grows at all.
 */
#define THREAD_BOOT_SLOTS 64u
#define THREAD_RAM_EACH   (256u * 1024u)

static struct pool threads;

static unsigned slots_made(void)
{
    return pool_slots(&threads);
}

static struct thread *slot(unsigned i)
{
    return pool_at(&threads, i);
}

unsigned thread_slots_made(void)
{
    return slots_made();
}

unsigned thread_ceiling(void)
{
    return pool_ceiling(&threads);
}

/*
 * Each processor's own state, a slot per core.
 *
 * `percpu_init` claims entry zero at boot and each secondary claims its own
 * as it arrives. Everything that was a file-scope global here and is really
 * a property of *a core* lives in it now - `kernel/percpu.h` says which and
 * why, and says what it costs to have had them here.
 *
 * **Core zero's is a static slot and the others' are pages**, because core
 * zero claims its slot before there is a page allocator to ask
 * (`kernel/main.c`): `boot_cpu` is that one, and `percpu_count` makes the
 * rest once the machine has said how many there are. Neither ever moves,
 * so a pointer to a slot stays good.
 */
unsigned nr_cpus = 1;

static struct percpu  boot_cpu;

/* Where each slot is, for `percpu_at` - one load, inline, on the wake path.
 * NULL past `nr_cpus`. */
struct percpu *percpu_slots[CPU_MAX] = { &boot_cpu };

void percpu_init(unsigned index)
{
    struct percpu *p = percpu_at(index);

    p->index = index;
    cpu_set_self(index, p);
}

void *percpu_alloc(size_t each)
{
    size_t bytes = each * nr_cpus;
    size_t pages = (bytes + PAGE_SIZE - 1) / PAGE_SIZE;
    void *at;

    if (pages == 0) {
        return NULL;
    }

    at = pmm_alloc_kernel_contiguous(pages);

    if (at == NULL) {
        panic("no pages for a table a processor");
    }

    memset(at, 0, pages * PAGE_SIZE);
    return at;
}

void percpu_count(void)
{
    unsigned present = hal_cpu_count();

    nr_cpus = (present == 0) ? 1 : (present > CPU_MAX ? CPU_MAX : present);

    if (nr_cpus > 1) {
        size_t bytes = sizeof(struct percpu) * (nr_cpus - 1);
        size_t pages = (bytes + PAGE_SIZE - 1) / PAGE_SIZE;
        struct percpu *others = pmm_alloc_kernel_contiguous(pages);
        unsigned i;

        if (others == NULL) {
            panic("no pages for the processors' slots");
        }

        memset(others, 0, pages * PAGE_SIZE);

        for (i = 1; i < nr_cpus; i++) {
            percpu_slots[i] = &others[i - 1];
        }
    }
}

/*
 * The thread running on a given processor, which is not always this one.
 *
 * **It exists because `current` below is a macro**, expanding to
 * `this_cpu()->current` - so writing `p->current` for another core's slot
 * expands into nonsense that does not compile, which is the good outcome.
 * This function is deliberately placed *above* that definition, where the
 * field can still be named.
 *
 * One caller: `thread_wake`, deciding whether a thread it has just made
 * runnable outranks whatever is running on the core it will run on. That
 * decision used to read `current` and was therefore about the wrong
 * processor entirely.
 */
struct thread *percpu_running(struct percpu *p)
{
    return (p != NULL) ? p->current : NULL;
}

/*
 * The same field, to read and write, for code that has read its own core's
 * slot once (`switch_into`, `testing.md` 18.343): `current` below is a
 * macro, so the field cannot be named through a slot pointer.
 */
static inline struct thread **running_slot(struct percpu *p)
{
    return &p->current;
}

/*
 * The thread executing right now. Never NULL after thread_init.
 *
 * **A macro over the field, rather than twenty-nine edited call sites.**
 * They were correct and they say what they mean; rewriting every one to
 * `this_cpu()->current` would be a large diff whose entire content is a
 * change of spelling, and a large diff is where a real change hides. Linux
 * spells it the same way for the same reason.
 */
#define current     (this_cpu()->current)

/*
 * The installed policy. One of them, for every CPU: the queues it keeps are
 * indexed by core - a queue a band, a core - so the vtable takes
 * a `cpu` and the policy is shared while its state is not.
 *
 * This comment used to say "one of them, for one CPU ... when SMP arrives
 * at M6 it becomes one instance per core", which was the intention before
 * `docs/smp.md` step five did it. It did not become one instance per core;
 * it became one instance with per-core state, which is the cheaper shape
 * and the one the vtable already allowed.
 */
static const struct scheduler *policy;

/*
 * **And the policy each core is running now**, which is the one above once
 * that core has changed over (`sched_switch_to`, 13 October 2026). A core's
 * entry changes only under its own queue lock, and everything that touches
 * a core's queue holds that lock - so a thread is always queued in the
 * structure its core's policy reads, whichever policy that is.
 */
/*
 * Kept together, one core to a struct, because `thread_yield` and the
 * other switch paths take a core's lock and read its policy at once: as
 * arrays of `CPU_MAX` each they sat kilobytes apart and every switch paid
 * a second base address and a spill for it (`testing.md` 18.913). 256
 * bytes a core, so an index is a shift and no two cores share a line.
 * Static, at 64 KB, rather than made for the cores there are: behind a
 * pointer the compiler loads it again after every call into the policy,
 * and a switch cost 1.7% more for it where this costs 0.4%.
 * `ticks`, `switches` and `wait` are the lane's (below), and
 * `lane_waited` runs on every switch too.
 */
static struct core_sched {
    uint64_t                 wait[2][SCHED_PRIORITIES];
    uint64_t                 ticks;
    uint64_t                 switches;
    const struct scheduler  *policy;
    struct spinlock          lock;      /* the queue's: see above `here()` */
} __attribute__((aligned(256))) cores[CPU_MAX];
_Static_assert(sizeof(struct core_sched) == 256, "a shift, not a multiply");

/*
 * **What each core ran, kept for whoever wants to see it** (the Scheduler's
 * "who ran", `docs/scheduler.md` G2): the band of the thread running at each
 * of a core's last `SCHED_LANE_TICKS` ticks, `SCHED_LANE_IDLE` for idle;
 * how many times it switched; and, for each band, the longest a thread
 * waited from being woken to running, over the current second and the one
 * before. Each core writes only its own, and a reader gets a snapshot that
 * may be a tick old - which is what a picture of the last two seconds is.
 *
 * The band is 512 bytes a core, so it is made for the cores there are
 * (`lanes_make`, from `thread_init`); the rest is in `cores` above.
 */
_Static_assert(sizeof(((struct sched_lane *)0)->wait_counter_max) / sizeof(uint64_t)
               == SCHED_PRIORITIES, "a wait a band");

static uint8_t  (*lane_band)[SCHED_LANE_TICKS];

static void lanes_make(void)
{
    lane_band = percpu_alloc(sizeof(*lane_band));
}

/* A wait from wake to run, kept for its band in the current second. */
static inline void lane_waited(unsigned cpu, unsigned band, uint64_t counter_ticks)
{
    uint64_t *longest = &cores[cpu].wait[0][band];

    if (counter_ticks > *longest) {
        *longest = counter_ticks;
    }
}

/* Counts a tick. As a second ends, its waits become the last second's. */
static void lane_ticked(unsigned cpu)
{
    unsigned i;

    if (++cores[cpu].ticks % TICK_HZ != 0) {
        return;
    }

    for (i = 0; i < SCHED_PRIORITIES; i++) {
        cores[cpu].wait[1][i] = cores[cpu].wait[0][i];
        cores[cpu].wait[0][i] = 0;
    }
}

bool sched_lane(unsigned cpu, struct sched_lane *out)
{
    unsigned i;

    if (cpu >= nr_cpus || cpu >= smp_online()) {
        return false;
    }

    out->ticks = cores[cpu].ticks;
    out->switches = cores[cpu].switches;

    /* This second's and the one before's, and nothing older. */
    for (i = 0; i < SCHED_PRIORITIES; i++) {
        uint64_t now = cores[cpu].wait[0][i], before = cores[cpu].wait[1][i];

        out->wait_counter_max[i] = now > before ? now : before;
    }

    for (i = 0; i < SCHED_LANE_TICKS; i++) {
        out->band[i] = lane_band[cpu][i];
    }

    return true;
}

static unsigned next_id = 1;

/* Which processor the next thread created will call home. See where it is
 * used for what this is and is not. */
static unsigned next_cpu;

/*
 * **A core kept for one game** (`docs/scheduler.md` G4): no new thread is
 * placed on it while it is reserved, -1 when none is. Only on a machine of
 * three cores or more, where keeping one still leaves the rest two.
 */
static int reserved_core = -1;

/* A thread taking up a move (`move_to`) as it blocks, on its own core, under
 * its core's queue lock: its FP registers given back from this core's (they
 * are saved lazily on AArch64) and its home changed - so its next wake puts
 * it on the new core, which waits for this one to be off its stack
 * (`on_cpu`) before running it. */
void fp_hand_back(struct thread *t);

static void take_up_move(struct thread *t)
{
    unsigned to;

    if (t == NULL || t->sched.move_to == 0) {
        return;
    }

    to = t->sched.move_to - 1;
    t->sched.move_to = 0;

    if (to == t->sched.cpu || to >= smp_online()) {
        return;
    }

    fp_hand_back(t);
    __atomic_store_n(&t->sched.cpu, to, __ATOMIC_RELEASE);
}

/*
 * Which processor a new thread should live on.
 *
 * **Least loaded, with a rotating tie-break**, and both halves are needed.
 *
 * This was `next_cpu % thread_cpu_count()` - round robin over creations -
 * and that is a fair way to deal out *creation events* rather than work. It
 * counts every thread the machine has ever made, including the twenty-odd
 * servers started at boot and every short-lived helper since, so where the
 * fifth application lands depends on how many processes have been made
 * before it and not at all on what any processor is doing.
 *
 * What that looks like on a desktop, measured: four 3D demos, and round
 * robin put two of them on core 3 and two on core 1, leaving cores 0 and 2
 * holding nothing but blocked servers. One core at 91%, two under 3%, and
 * a machine 27% busy that felt like a machine with one processor - because
 * for the things doing the work, it was.
 *
 * So: count what is actually competing on each core, and take the smallest.
 * `THREAD_READY` and `THREAD_RUNNING` are the threads that want the CPU; a
 * server blocked on an endpoint wants nothing and should not make a core
 * look busy, which is most of what is in the table at any moment.
 *
 * **The scan is not locked, and that is a decision rather than an
 * oversight.** It reads `state` and `sched.cpu` for threads owned by other
 * cores while they are running. Both are aligned words, so a read is torn
 * by nothing on either architecture; and the value is *advisory* - a count
 * that is one out of date produces a slightly worse placement and never an
 * incorrect one, because the only thing done with it is choosing an index.
 * Taking four runqueue locks to place one thread would be a real cost for
 * an answer that is stale the instant it is returned anyway.
 *
 * **The rotation is what keeps an idle machine spreading out.** With every
 * core equally empty - which is the whole of boot, and any quiet moment -
 * a plain "lowest index wins" would put everything on core zero. Starting
 * the scan at a moving point and only replacing on a *strictly* smaller
 * count means an idle machine deals round robin exactly as before, and a
 * busy one stops.
 *
 * What this is not: balancing. Nothing moves once placed - `sched.cpu` is
 * fixed for the life of the thread, and `thread_block_and_release` depends
 * on that for its correctness. This only chooses better at the one moment
 * the choice is free. Two heavy threads that both land on core 1 and then
 * turn heavy stay there, and the answer to that is migration, which costs
 * the single-runqueue-lock property and wants its own evidence first.
 */
static unsigned place_new_thread(void)
{
    unsigned cores = thread_cpu_count();
    unsigned start = next_cpu++;
    unsigned best  = start % cores;
    /* Larger than any possible count: `load` and `live` are bounded by the
     * size of the pool, so this is the natural "nothing examined yet"
     * without dragging <limits.h> into a freestanding kernel. */
    unsigned best_load = ~0u;
    unsigned best_live = ~0u;
    unsigned made = slots_made();
    unsigned n;

    if (cores <= 1) {
        return 0;
    }

    for (n = 0; n < cores; n++) {
        unsigned c = (start + n) % cores;
        struct percpu *pc = percpu_at(c);
        unsigned i, load = 0, live = 0;

        /* A core kept for a game (`thread_reserve_core`) takes nobody new. */
        if ((int)c == reserved_core && cores > 2) {
            continue;
        }

        for (i = 0; i < made; i++) {
            const struct thread *t = slot(i);

            if (t->state == THREAD_UNUSED || t->state == THREAD_DEAD
                || t->sched.cpu != c) {
                continue;
            }

            /* The idle thread is on every core and is what "nothing to do"
             * looks like; counting it would make every core equal again. */
            if (pc != NULL && (const struct thread *)pc->idle_thread == t) {
                continue;
            }

            live++;

            if (t->state == THREAD_READY || t->state == THREAD_RUNNING) {
                load++;
            }
        }

        if (load < best_load || (load == best_load && live < best_live)) {
            best      = c;
            best_load = load;
            best_live = live;
        }
    }

    return best;
}

/* The effective band, worked out in one place; see below. */
static void refresh_effective(struct thread *t);

void sched_use(const struct scheduler *p)
{
    unsigned c;

    policy = p;

    for (c = 0; c < nr_cpus; c++) {
        cores[c].policy = p;
    }

    policy->init();
}

/*
 * Every policy this machine has, in the order a chooser shows them.
 *
 * A list rather than a compile-time choice because the whole point of
 * having the seam is being able to feel the difference, and a difference
 * you have to rebuild to see is one nobody looks at.
 */
static const struct scheduler *const policies[] = {
    &sched_priority,
    &sched_round_robin,
};

unsigned sched_policy_count(void)
{
    return (unsigned)(sizeof(policies) / sizeof(policies[0]));
}

const char *sched_policy_name(unsigned index)
{
    return index < sched_policy_count() ? policies[index]->name : NULL;
}

unsigned sched_policy_index(void)
{
    unsigned i;

    for (i = 0; i < sched_policy_count(); i++) {
        if (policies[i] == policy) {
            return i;
        }
    }

    return 0;
}

/*
 * One lock per processor's runqueue.
 *
 * **Held by the caller and never by the policy**, and never across
 * `context_switch`. Both halves of that matter.
 *
 * The caller holds it because a yield is two operations that must look like
 * one: pick a successor, then put the current thread back. A policy that
 * locked inside each call would expose an instant with neither thread in the
 * queue, and another core picking then would find it empty and idle while
 * two threads were runnable.
 *
 * It is not held across the switch because `context_switch` returns *on a
 * different stack* - the lock would be taken by one thread and released by
 * another, which is not a lock. So: take it, decide, let go, then switch.
 * That is an ordering constraint disguised as an architecture detail, and it
 * is the reason every site below looks the shape it does.
 *
 * Named the same on every core; the panic prints the holder's index, which
 * is what identifies which one. Initialised in `thread_init` rather than
 * statically because C11 has no way to write "this initialiser, N times"
 * without a GNU extension.
 */
/* `cores[cpu].lock`, beside the policy that reads that queue. */

/* This core's queue, which is what almost every caller wants. */
static inline unsigned here(void)
{
    return this_cpu()->index;
}

/*
 * **This core takes up the policy asked for**, if it has not: what is queued
 * here drained out of the policy it runs and given to the new one, after the
 * new one has emptied this core's queues (`reset`). The caller holds this
 * core's queue lock, which is what makes the change one step to everybody
 * else - a wake onto this core waits for the lock, and finds the new policy.
 */
static void change_over(unsigned cpu)
{
    const struct scheduler *want = __atomic_load_n(&policy, __ATOMIC_ACQUIRE);
    const struct scheduler *was = cores[cpu].policy;
    struct thread *drained = NULL;
    struct thread **tail = &drained;

    if (was == want) {
        return;
    }

    for (;;) {
        struct thread *t = was->pick_next(cpu);

        if (t == NULL) {
            break;
        }

        t->sched.next = NULL;
        *tail = t;
        tail = &t->sched.next;
    }

    want->reset(cpu);
    cores[cpu].policy = want;

    while (drained != NULL) {
        struct thread *t = drained;

        drained = t->sched.next;
        t->sched.next = NULL;
        want->enqueue(cpu, t);
    }
}

/*
 * Change policy with threads already queued in the old one.
 *
 * `sched_use` calls `init`, which empties the queues - correct at boot,
 * where nothing is in them, and a way to lose every runnable thread on the
 * machine at any other time. The threads are not in a list the kernel keeps;
 * they are in whatever structure the policy chose, and the only handle on
 * them is `pick_next` - so each core drains its own out of the old policy
 * and hands them to the new (`change_over`).
 */
bool sched_switch_to(unsigned index)
{
    const struct scheduler *next;
    unsigned long irqstate;

    if (index >= sched_policy_count()) {
        return false;
    }

    next = policies[index];

    if (next == policy) {
        return true;
    }

    /*
     * **A core at a time, each its own queue** (13 October 2026; Diego: "I
     * cant change the scheduler policy any more"). It was refused once more
     * than one processor scheduled - since 0.10.22, every machine - because
     * swapping meant draining every core's queue at once, which needs one
     * core holding every core's lock and the others stopped.
     *
     * It does not need that, because a thread never leaves its home core: a
     * core's queue holds only its own threads, so each core can change over
     * by itself, under its own lock, while the others still run the policy
     * before. The one asking changes now; every other core at its next tick
     * (`thread_tick`). In between, a thread woken onto a core is queued in
     * whatever that core runs, under that core's lock, and moves over with
     * the rest of its queue - so none is stranded. `docs/scheduler.md` had
     * this written down "in case it is ever wanted"; a setting applied at
     * start could not avoid it either, since `/Home` is read through servers
     * already running on every core.
     */
    __atomic_store_n(&policy, next, __ATOMIC_RELEASE);

    irqstate = spin_lock(&cores[here()].lock);
    change_over(here());
    spin_unlock(&cores[here()].lock, irqstate);

    return true;
}

/*
 * **A thread to another home** (`docs/scheduler.md` G4; Diego, 11 October:
 * yes to "allow Nebula to move a sleeping thread to another home, once,
 * when game mode starts"). Asked, never forced: the thread takes it up the
 * next time it blocks, on its own core (`take_up_move`). Not a thread made
 * for a core, not an idle thread, not to a core that is not there.
 */
bool thread_move(struct thread *t, unsigned to)
{
    if (t == NULL || t->sched.pinned || to >= smp_online()
        || t == percpu_at(t->sched.cpu)->idle_thread) {
        return false;
    }

    __atomic_store_n(&t->sched.move_to, t->sched.cpu == to ? 0 : to + 1, __ATOMIC_RELEASE);
    return true;
}

/* The core kept for a game, or -1 to keep none (`reserved_core`). */
void thread_reserve_core(int cpu)
{
    reserved_core = (cpu >= 0 && (unsigned)cpu < smp_online() && smp_online() > 2) ? cpu : -1;
}

int thread_reserved_core(void)
{
    return reserved_core;
}

/* The least busy core but `skip` and core zero, by runnable threads homed
 * there; -1 on a machine with fewer than three. */
static int least_busy_except(int skip)
{
    unsigned c, best_load = ~0u;
    int best = -1;

    for (c = 1; c < smp_online() && c < nr_cpus; c++) {
        unsigned i, load = 0;

        if ((int)c == skip) {
            continue;
        }

        for (i = 0; i < slots_made(); i++) {
            const struct thread *t = slot(i);

            if (t->sched.cpu == c && (t->state == THREAD_READY || t->state == THREAD_RUNNING)) {
                load++;
            }
        }

        if (load < best_load) {
            best_load = load;
            best = (int)c;
        }
    }

    return best;
}

/*
 * **A core made a game's** (`docs/scheduler.md` G4): the least busy core
 * other than zero - which wakes the machine's sleepers and reads its input -
 * reserved, the game's busiest thread `main` asked to move there, and every
 * other thread that may move, not the game's, asked to leave it for the
 * least busy of the rest. The game's other threads stay where they are, so
 * its workers are not crowded onto one core. -1 when the machine has too
 * few cores to keep one.
 */
int thread_give_core(struct thread *main)
{
    const void *keep = main != NULL ? (const void *)main->process : NULL;
    int core = least_busy_except(-1);
    unsigned i;

    if (core < 0) {
        return -1;
    }

    thread_reserve_core(core);

    for (i = 0; i < slots_made(); i++) {
        struct thread *t = slot(i);

        if (t->state == THREAD_UNUSED || t->state == THREAD_DEAD) {
            continue;
        }

        if (t == main) {
            (void)thread_move(t, (unsigned)core);
        } else if (t->sched.cpu == (unsigned)core
                   && (keep == NULL || (const void *)t->process != keep)) {
            int to = least_busy_except(core);

            if (to >= 0) {
                (void)thread_move(t, (unsigned)to);
            }
        }
    }

    return core;
}

const struct scheduler *sched_policy_on(unsigned cpu)
{
    return cpu < nr_cpus ? cores[cpu].policy : NULL;
}

const struct scheduler *sched_current(void)
{
    return policy;
}

/*
 * This thread's own pointer, kept with it and loaded now (`SYS_SET_TLS`).
 * Masked, because a switch between the two writes would leave the register
 * and the record disagreeing.
 */
void thread_set_tls(unsigned long address)
{
    unsigned long flags = cpu_interrupts_save();

    current->tls = address;
    cpu_set_thread_pointer(address);
    cpu_interrupts_restore(flags);
}

const struct thread *thread_by_index(unsigned i)
{
    if (i >= slots_made()
        || slot(i)->state == THREAD_UNUSED
        || slot(i)->state == THREAD_DEAD) {
        return NULL;
    }

    return slot(i);
}

/*
 * A reply token: the slot, one up so that nought is never a token, over the
 * slot's count of calls. The count is the slot's and is never reset, so a
 * token from a call a slot's last thread made never matches one its next
 * thread makes.
 */
uint64_t thread_reply_token(const struct thread *t)
{
    return ((uint64_t)(t->slot + 1u) << 32) | t->ipc.call;
}

struct thread *thread_of_reply_token(uint64_t token, uint32_t *call)
{
    uint64_t at = token >> 32;

    if (at == 0 || at > slots_made()) {
        return NULL;
    }

    *call = (uint32_t)token;
    return slot((unsigned)(at - 1u));
}

/* Threads that could still run. A dead one is not counted: its slot is
 * reusable and counting it would make the number mean "slots touched"
 * rather than "threads alive". */
unsigned thread_count(void)
{
    unsigned n = 0;
    unsigned i;

    unsigned made = slots_made();

    for (i = 0; i < made; i++) {
        if (slot(i)->state != THREAD_UNUSED
            && slot(i)->state != THREAD_DEAD) {
            n++;
        }
    }

    return n;
}

/* strncpy with the truncation made explicit and the terminator guaranteed,
 * which is the part strncpy famously does not give you. */
static void copy_name(char *dst, const char *src)
{
    size_t i;

    for (i = 0; i + 1 < THREAD_NAME_MAX && src[i] != '\0'; i++) {
        dst[i] = src[i];
    }

    dst[i] = '\0';
}

/*
 * A free slot: never used, or used by a thread that has since exited.
 *
 * Recycling a dead thread's slot also recycles its stacks, and that is the
 * point rather than a shortcut. They are already allocated with their guard
 * pages already unmapped, which is exactly the state a new thread wants;
 * handing them back to the page allocator would mean re-mapping those guards
 * only to unmap them again.
 *
 * **A dead thread's slot is free once the thread has left it, which is later
 * than when it died.** `thread_exit` marks it dead and then switches away,
 * and for the length of that switch it is still standing on the stacks this
 * would hand out. This paragraph used to say it "stopped the moment
 * thread_exit switched away", which was true while nothing could run between
 * the mark and the switch, and stopped being true when a second processor
 * could; `leaving` in `percpu.h` has the rest.
 *
 * Untouched slots are preferred so that reuse only starts once the pool is
 * genuinely full, which keeps a use-after-exit bug visible for as long as
 * possible rather than being masked by an immediate recycle.
 */
/*
 * The thread pool's lock.
 *
 * **It covers the scan and the claim together, and it has to.** `alloc_thread`
 * used to return a slot and leave the caller to fill it in, which is a
 * window: two cores scanning at once both see the same `THREAD_UNUSED` slot,
 * both are handed it, and the second quietly overwrites the first's thread -
 * its stacks, its capability table, its id. Nothing faults. There is simply
 * one thread where there were two, and the one that vanished was in the
 * middle of something.
 *
 * So the claim happens *inside* this function, under the lock, before it
 * returns. The state it writes is `THREAD_CLAIMED`, which exists only to be
 * neither of the two states the scan looks for.
 */
static struct spinlock threads_lock = SPINLOCK("threads");

/*
 * Whether some processor has not finished switching away from `t`.
 *
 * `thread_exit` names a thread in `leaving` while holding this lock, before
 * marking it dead. So a scan that holds the lock and finds a slot dead finds
 * it named too, until the thread's successor has arrived - and it is the
 * lock, not the order of two stores, that makes that visible from another
 * processor.
 */
static bool still_leaving(const struct thread *t)
{
    unsigned c;

    for (c = 0; c < nr_cpus; c++) {
        if (percpu_at(c)->leaving == t) {
            return true;
        }
    }

    return false;
}

/*
 * A slot: one never used, then one whose thread has died and left - and only
 * when there is neither, a new slab. Reuse before growth, so the pool is as
 * large as the most threads that were ever alive at once and no larger.
 */
static struct thread *alloc_thread(void)
{
    for (;;) {
        unsigned long flags = spin_lock(&threads_lock);
        unsigned made = slots_made();
        unsigned i;

        for (i = 0; i < made; i++) {
            if (slot(i)->state == THREAD_UNUSED) {
                slot(i)->state = THREAD_CLAIMED;
                slot(i)->slot = i;
                spin_unlock(&threads_lock, flags);
                return slot(i);
            }
        }

        for (i = 0; i < made; i++) {
            /* Not one its process is still holding the exit code of. */
            if (slot(i)->state == THREAD_DEAD && !slot(i)->ended
                && !still_leaving(slot(i))) {
                slot(i)->state = THREAD_CLAIMED;
                slot(i)->slot = i;
                spin_unlock(&threads_lock, flags);
                return slot(i);
            }
        }

        spin_unlock(&threads_lock, flags);

        if (!pool_grow(&threads)) {
            return NULL;
        }
    }
}

/*
 * A slot claimed and then not wanted, given back.
 *
 * `thread_create_suspended` can fail after `alloc_thread` succeeds - it runs
 * out of stacks - and a claimed slot that is never filled in is a slot lost
 * for the life of the machine. It was not a leak before this change only
 * because nothing marked the slot at all.
 */
static void release_thread(struct thread *t)
{
    unsigned long flags = spin_lock(&threads_lock);

    t->state = THREAD_DEAD;     /* not UNUSED: its stacks may exist */
    spin_unlock(&threads_lock, flags);
}

/*
 * A stack, with an unmapped page underneath it.
 *
 * The guard is why this asks the allocator for one page more than it needs
 * and then removes that page from the map. Without it a thread that
 * overflows quietly writes into whatever the page allocator handed out
 * before it, which is another thread's stack about as often as not.
 *
 * Returns the top, which is what a stack pointer wants.
 */
/* The top of a stack allocated by alloc_stack, from its base. */
static void *stack_top_of(void *base)
{
    return (char *)base + (THREAD_STACK_PAGES + 1) * PAGE_SIZE;
}

static void *alloc_stack(void **base_out)
{
    void *base = pmm_alloc_kernel_contiguous(THREAD_STACK_PAGES + 1);

    if (base == NULL) {
        return NULL;
    }

    /* The lowest page becomes the guard. Growing down, a thread reaches it
     * before it reaches anything belonging to somebody else. */
    mmu_unmap_page((uintptr_t)base);

    *base_out = base;
    return stack_top_of(base);
}

void thread_init(void)
{
    struct thread *t;
    unsigned c;

    lanes_make();

    for (c = 0; c < nr_cpus; c++) {
        cores[c].lock.locked = 0;
        cores[c].lock.holder = SPIN_NOBODY;
        cores[c].lock.name   = "runqueue";
    }

    /* The first slabs, before the boot thread can be adopted into slot zero
     * - and at least one for every processor's idle thread, reserved below. */
    pool_init(&threads, "threads", sizeof(struct thread),
              pool_ceiling_for(THREAD_RAM_EACH, THREAD_BOOT_SLOTS),
              nr_cpus > THREAD_BOOT_SLOTS ? nr_cpus : THREAD_BOOT_SLOTS, NULL);
    t = slot(0);

    /* Strict priority, unless a test or a boot option already chose another. */
    if (policy == NULL) {
        sched_use(&sched_priority);
    }

    /*
     * Thread zero is not created, it is adopted: the code running right now
     * becomes it. Its context is filled in the first time it is switched
     * away from, so there is nothing to build here.
     *
     * Its stacks are the ones from the linker script rather than the page
     * allocator, which is why they are recorded as NULL: nothing may ever
     * hand them back.
     */
    t->state = THREAD_RUNNING;
    t->id = 0;
    strcpy(t->name, "boot");
    t->sched.next = NULL;   /* running, so not in the queue */
    t->process = NULL;
    t->space = NULL;
    t->stack = NULL;
    t->exception_stack = NULL;

    /*
     * A table of its own, as every kernel thread has - and set here because
     * an adopted thread never passes through `thread_create`, which is where
     * the others get theirs. While the table was an array inside the thread,
     * a zeroed slot was an empty table and nothing had to be said; a
     * pointer that nobody set is a data abort on the first capability.
     */
    captable_init(&t->own_caps);
    t->caps = &t->own_caps;
    t->tls = 0;
    t->sibling = NULL;
    t->index = 0;
    t->exit_code = 0;
    t->joiner = NULL;
    t->user_entry = 0;
    t->user_arg = 0;
    t->user_stack_pages = NULL;
    t->ended = false;

    /* The boot thread is core zero's, and becomes its idle thread. */
    t->sched.cpu = 0;

    current = t;

    /*
     * And one for every other processor, reserved here and adopted there.
     *
     * A secondary's idle thread is the same shape as this one: not created,
     * but the code already running becoming a thread. It cannot adopt a slot
     * for itself, because `alloc_thread` walks a pool that no lock protects
     * and two cores arriving at once would take the same one - so core zero
     * reserves them all now, while it is the only processor in the machine,
     * and each secondary picks up the one with its own index.
     *
     * `THREAD_RUNNING` rather than a state of their own, and that is what
     * keeps them reserved: `alloc_thread` hands out only `THREAD_UNUSED` and
     * `THREAD_DEAD` slots, so a running one is invisible to it. They are
     * running - or will be, in a few hundred microseconds - which makes this
     * the true state rather than a convenient one.
     *
     * Stacks are NULL for the reason thread zero's are: they came from
     * `boot/start.S` rather than the page allocator, and nothing may ever
     * hand them back.
     */
    for (unsigned i = 1; i < nr_cpus; i++) {
        struct thread *idle = slot(i);

        idle->state = THREAD_RUNNING;
        idle->id = i;
        strcpy(idle->name, "idle");
        idle->name[4] = (char)('0' + i);
        idle->name[5] = '\0';
        idle->sched.next = NULL;
        idle->process = NULL;
        idle->space = NULL;
        idle->stack = NULL;
        idle->exception_stack = NULL;
        captable_init(&idle->own_caps);
        idle->caps = &idle->own_caps;
        idle->tls = 0;

        /* Its own core's, by definition: an idle thread is never enqueued
         * anywhere, but the field should say what is true rather than
         * default to zero and mean core zero. */
        idle->sched.cpu = i;

        percpu_at(i)->idle_thread = idle;
    }
}

/*
 * This processor's idle thread, adopted by the code that is running.
 *
 * Called once by each secondary as it comes up. Everything it needs was
 * reserved by core zero in `thread_init`; all this does is point `current`
 * at it, which is what makes `thread_current` answer on this core and what
 * lets `thread_tick` tell idle from busy here.
 *
 * It runs no other thread. There is one runqueue and it is core zero's, so
 * a secondary has nothing to switch to - `docs/smp.md` step five is what
 * changes that, and it needs the locks step two skipped.
 */
void thread_adopt_idle_here(void)
{
    struct thread *idle = this_cpu()->idle_thread;

    if (idle == NULL) {
        panic("thread: this processor was given no idle thread");
    }

    current = idle;
}

struct thread *thread_create_suspended(const char *name,
                                      void (*entry)(void *), void *arg)
{
    struct thread *t = alloc_thread();
    void *stack_top;
    void *exception_top;

    if (t == NULL) {
        return NULL;
    }

    if (t->stack != NULL) {
        /* A recycled slot, with its stacks and their guard pages already in
         * place. Only the top of each has to be recomputed. */
        stack_top     = stack_top_of(t->stack);
        exception_top = stack_top_of(t->exception_stack);
    } else {
        stack_top = alloc_stack(&t->stack);
        if (stack_top == NULL) {
            release_thread(t);
            return NULL;
        }

        exception_top = alloc_stack(&t->exception_stack);
        if (exception_top == NULL) {
            /* The first stack is deliberately not handed back. Freeing it
             * would mean re-mapping its guard page, and this path only
             * happens when memory has already run out, where leaking four
             * pages matters far less than a half-undone unmap. */
            release_thread(t);
            return NULL;
        }
    }

    memset(&t->ctx, 0, sizeof(t->ctx));

    /*
     * Everything the previous occupant of this slot left behind.
     *
     * The capability table above all: a recycled thread inheriting the dead
     * one's capabilities would reach endpoints it was never handed, which is
     * the one thing capabilities exist to prevent. It would also be a
     * particularly quiet bug, since everything would appear to work.
     */
    captable_init(&t->own_caps);
    t->caps = &t->own_caps;
    t->tls = 0;
    t->sibling = NULL;
    t->index = 0;
    t->exit_code = 0;
    t->joiner = NULL;
    t->user_entry = 0;
    t->user_arg = 0;
    t->user_stack_pages = NULL;
    t->ended = false;
    t->process = NULL;
    t->space = NULL;

    /* The previous occupant's time is not this thread's. Nothing summed a
     * thread's count until a process was charged with its workers (28
     * September), so a recycled slot carrying one went unnoticed. */
    t->ticks = 0;
    memset(&t->ipc, 0, sizeof(t->ipc));
    memset(&t->sched, 0, sizeof(t->sched));

    /*
     * Normal, not zero.
     *
     * Zeroing the whole struct is right for everything else in it and wrong
     * for this one field: level 0 is the idle band, so every thread created
     * would have been the least important thing on the machine and the
     * scheduler would have run them in the order they happened to be
     * enqueued - which looks exactly like round robin working, and is not.
     */
    t->sched.priority = SCHED_PRIO_NORMAL;
    t->sched.effective = SCHED_PRIO_NORMAL;

    /*
     * A context that has never run, built by the architecture rather than
     * here. What this function knows is that a thread is a function, an
     * argument and two stacks; which register each of those goes in is the
     * one thing about a thread that is not the same on every machine.
     */
    context_init(&t->ctx, entry, arg, stack_top, exception_top);

    /*
     * Under the pool's lock, because two cores creating a thread at the same
     * instant would otherwise be handed the same id - and an id is what
     * `procs`, `kill` and every capability check name a thread by.
     */
    {
        unsigned long idflags = spin_lock(&threads_lock);

        t->id = next_id++;

        /*
         * And where it will live, which is the whole of placement: the least
         * busy of the processors that take new threads, chosen once and
         * never revisited. `place_new_thread` says how it counts, and why
         * that is not balancing.
         *
         * What a better choice would need, it still cannot see: which
         * threads talk to each other (put them together, or the IPC crosses
         * cores), which are compute-bound rather than merely runnable at this
         * instant, and on a machine with unequal cores, which kind each one
         * wants. `docs/targets.md` has such a laptop in it. The ThinkPad's
         * first spread boot looked like the second of those: most of the
         * load on three cores and three at 0%, which is what counting only
         * runnable threads predicts when a demo waiting for its next frame
         * counts as nothing.
         *
         * Under the pool lock because `next_cpu`, its rotating tie-break, is
         * a counter two cores would otherwise increment together - the same
         * reason the id is here, and free once the lock is already held.
         */
        t->sched.cpu = place_new_thread();

        spin_unlock(&threads_lock, idflags);

    }
    t->switches = 0;
    t->woken_at = 0;
    t->on_cpu = false;
    t->suspend.count = 0;
    t->suspend.parked = false;
    t->user_frame = NULL;
    t->child_next = NULL;
    t->sched.move_to = 0;
    t->sched.pinned = false;
    t->sched.game = false;
    t->sched.game_spent = false;
    t->sched.game_run_ticks = 0;

    copy_name(t->name, name);

    /* Blocked rather than ready: the caller decides when it may run, which
     * is what lets it finish building whatever the thread will need. */
    t->state = THREAD_BLOCKED;

    return t;
}

struct thread *thread_create(const char *name, void (*entry)(void *), void *arg)
{
    struct thread *t = thread_create_suspended(name, entry, arg);

    if (t != NULL) {
        thread_wake(t);
    }

    return t;
}

/*
 * A thread that runs on a processor of the caller's choosing.
 *
 * `thread_create_suspended` already homes every new thread on the least busy
 * of `thread_cpu_count` cores (`place_new_thread`). This is for a caller that
 * must say which: a test that asks about one core, or about crossing to
 * another, and cannot leave that to placement.
 *
 * The home is set between creating and waking, which is the only window
 * where it can be: before creation there is no thread, and after waking it
 * is already on a queue and moving it would be migration.
 *
 * Everything a cross-core thread depends on is exercised by using this
 * once - placement, the target core's runqueue and its lock, the IPI that
 * wakes it out of `wfi`, and the idle loop that picks it up. That is the
 * whole of `docs/smp.md` steps five and six on one thread, which is what
 * the suite does with it.
 */
struct thread *thread_create_on(unsigned cpu, const char *name,
                                void (*entry)(void *), void *arg)
{
    struct thread *t;

    if (cpu >= smp_online()) {
        return NULL;
    }

    t = thread_create_suspended(name, entry, arg);

    if (t != NULL) {
        t->sched.cpu = cpu;
        t->sched.pinned = true;         /* made for this core: never moved */
        thread_wake(t);
    }

    return t;
}

/*
 * The far side of a switch, run by the thread that arrives.
 *
 * A thread runs again by returning out of `context_switch` in `switch_into`
 * below, or runs for the first time from `thread_entry`, and both call this
 * before anything else. By then the switch is over: the outgoing thread's
 * registers are saved and this processor is off its stacks. So a thread that
 * exited in that switch has left, and its slot may be handed out.
 *
 * **With interrupts masked, both ways in** - a resumed thread because the
 * switch saved masked flags, a new one because `context_init` plants them
 * masked and `thread_entry` lifts the mask only after this. It started new
 * threads unmasked, which was harmless while this was one store to
 * `leaving`; with `on_cpu` it was not. An interrupt in that window could
 * switch again and overwrite `switching_from`, leaving a thread marked on
 * this core for ever, or wake the thread just left and wait for that mark
 * with this core masked under it - which is what `x86-share` hung on, one
 * run in three, from 0.11.217 (`testing.md` 18.614).
 */
/*
 * **The thread switched away from is off this processor now** (`on_cpu`):
 * its registers are saved and nothing here stands on its stack, so a core
 * it has moved to may run it. Before `leaving` is let go, which may hand
 * its slot to somebody else.
 */
static void arrived(struct percpu *me)
{
    struct thread *was = me->switching_from;

    if (was != NULL) {
        __atomic_store_n(&was->on_cpu, false, __ATOMIC_RELEASE);
        me->switching_from = NULL;
    }

    me->leaving = NULL;
}

void thread_switch_finished(void)
{
    /* Checked rather than hoped, as `switch_into` checks its own: a new
     * thread planted unmasked fails here on the first one of every boot,
     * not one run in three of a suite that happens to wake the right
     * thread at the wrong instant. */
    if (cpu_interrupts_enabled()) {
        panic("thread: a new thread started with interrupts enabled");
    }

    arrived(this_cpu());
}

/*
 * Where the time since the last crossing goes.
 *
 * Three sides rather than two because idling is the kernel's code and not
 * its work: the idle thread runs at EL1, and counting it as kernel time
 * would make an idle machine look like one spending itself on system
 * calls. Idle is already `idle_ticks`; here it is simply not counted.
 */
enum { TIME_KERNEL = 0, TIME_USER = 1, TIME_IDLE = 2 };

/*
 * Charge the time since the mark to the side it was on, and start the new
 * side. Per core and with interrupts masked - every caller is a trap or a
 * switch - so nothing here needs a lock; another core reading the two
 * totals reads each whole, since each is one aligned 64-bit word.
 */
static void time_cross(unsigned char side)
{
    /*
     * Masked for the few lines it takes. Every trap and every switch is
     * masked already; the one caller that may not be is the first drop to
     * EL0 (`process.c`), and a tick there could switch into idle half-way
     * through this and leave a mark older than the one it just set.
     */
    bool was_on = cpu_interrupts_enabled();

    if (was_on) {
        cpu_irq_disable();
    }

    struct percpu *c = this_cpu();
    uint64_t now = cpu_cycles();

    /* The first crossing after boot has no mark to measure from. */
    if (c->time_mark != 0) {
        if (c->time_side == TIME_USER) {
            c->user_counter += now - c->time_mark;
        } else if (c->time_side == TIME_KERNEL) {
            c->kernel_counter += now - c->time_mark;
        }
    }

    c->time_mark = now;
    c->time_side = side;

    if (was_on) {
        cpu_irq_enable();
    }
}

/*
 * Hands the CPU to `next`, from `prev`.
 *
 * The one place a switch happens. thread_exit used to have its own copy of
 * this and the two drifted: this one learned to switch the address space and
 * that one did not, so a process exiting left the page table root on the
 * kernel's tables
 * and whichever process ran next did so with somebody else's memory
 * underneath it. Duplicated control flow does not stay duplicated.
 */
static void switch_into(struct thread *prev, struct thread *next)
{
    /*
     * **This core's slot, read once** (`testing.md` 18.343). The register
     * read is volatile, so every `current` and `this_cpu()` below was a read
     * of its own - four a switch; and it cannot change under this function,
     * since a thread never leaves its core: what resumes after the switch is
     * this thread, here.
     */
    struct percpu *me = this_cpu();

    /*
     * **With interrupts masked, and checked rather than hoped.**
     *
     * From `current = next` below until `context_switch` has saved `prev`'s
     * registers, `current` names a thread whose registers are not the ones on
     * this processor. An interrupt that lands in between runs the scheduler
     * on `prev`'s stack believing it is `next`'s: it enqueues `next`,
     * switches away, and saves the registers it is really running on into
     * `next`. Two threads then own one stack.
     *
     * That was the x86 suite faulting in four runs of forty - a general
     * protection fault at the `iretq` in `isr_common`, a `swapgs` in ring 0
     * that left GS pointing at nothing, `spinlock: console held by nobody` -
     * and every blocking path in this file had the window, on both boards,
     * whenever a kernel thread blocked. `docs/smp.md` has the account.
     *
     * A panic, because the failure it replaces is two threads silently
     * sharing a stack, and a panic here names the switch rather than a
     * fault a long way from it.
     */
    if (cpu_interrupts_enabled()) {
        panic("thread: a switch with interrupts enabled");
    }

    /*
     * **The thread's own pointer** (`threads.md` step 2): one comparison, and
     * a register written only when the two threads' pointers differ - so
     * every switch between kernel threads, whose pointer is zero, writes
     * nothing and reads nothing.
     *
     * **The kernel does not save it**, and that is a rule rather than an
     * oversight: the register is the kernel's, a thread says what belongs in
     * it with `SYS_SET_TLS`, and the record here is what a switch loads.
     * AArch64 does let a program write `TPIDR_EL0` itself; x86 does not let
     * it near the FS base at all, so a program that relied on writing it
     * would work on one board and not the other. What it gets instead is a
     * value that lasts until its next switch.
     *
     * Three versions were measured on `context_switch`, which is two kernel
     * threads: saving and restoring every time cost 3.6%, saving only when a
     * user pointer was loaded cost 4.1% - the branch and the per-CPU lookup
     * being dearer than the register read - and this costs about 1%.
     */
    if (prev->tls != next->tls) {
        cpu_set_thread_pointer(next->tls);
    }

    next->state = THREAD_RUNNING;
    next->switches++;
    cores[me->index].switches++;

    if (next->woken_at != 0) {
        lane_waited(me->index, next->sched.effective, cpu_cycles() - next->woken_at);
        next->woken_at = 0;
    }
    *running_slot(me) = next;

    /*
     * Into idle, or out of it, is a crossing (`time_cross`): the time
     * before it was the kernel's - a switch is always made from kernel code
     * - and the time after it is nobody's until something runs.
     */
    if (next == me->idle_thread) {
        time_cross(TIME_IDLE);
    } else if (prev == me->idle_thread) {
        time_cross(TIME_KERNEL);
    }

    /*
     * The address space follows the thread. Safe to do here, from kernel
     * code, precisely because the kernel is mapped in every space: the
     * instruction after this one is fetched through the new tables and finds
     * itself where it was.
     */
    if (next->space != prev->space) {
        as_switch(next->space);
    }

    /*
     * Marked on this core until the next thread here has arrived (`arrived`)
     * - which is what `thread_wake` waits for before it hands a thread that
     * moved to its new core. **The wait is the waker's and never this
     * switch's**: a switch waiting for another core's switch can wait for
     * one that is waiting for it - two cores each switching to the thread
     * the other is leaving, both with interrupts masked, both for ever. That
     * was the first version, and the kernel suite's TLB shootdown found the
     * core it left hanging. Linux waits in the waker for the same reason.
     */
    next->on_cpu = true;
    me->switching_from = prev;

    context_switch(&prev->ctx, &next->ctx);

    /*
     * Reached as whichever thread this processor has just resumed - **and
     * this processor read again**: since a thread can move, the core it
     * resumes on is not necessarily the one it switched away from.
     */
    arrived(this_cpu());
}

static void switch_to(struct thread *next)
{
    struct thread *prev = current;

    if (next == prev) {
        return;
    }

    if (prev->state == THREAD_RUNNING) {
        prev->state = THREAD_READY;
    }

    switch_into(prev, next);

    /*
     * Reached when this thread is scheduled again, which may be a long time
     * later and from a different thread than the one it switched to. Nothing
     * below here may assume anything about `next`.
     */
}

/*
 * How busy the machine is.
 *
 * Sampled rather than accumulated: at every timer tick, whichever thread was
 * running gets the tick charged to it - to `idle` if it was the one that has
 * nothing to do, and to `busy` otherwise. `TICK_HZ` samples a second is
 * plenty to say what fraction of the time the machine is working, and it
 * costs one comparison on the interrupt path.
 *
 * Accumulating real elapsed time per thread would be more precise and would
 * mean reading the counter twice on every context switch, which is a cost
 * paid on the hottest path in the kernel to answer a question nobody asks
 * more than once a second.
 *
 * Both counters only ever rise. Whoever wants a percentage takes two
 * readings and divides the difference, which is also the only way to get a
 * number that means "recently" rather than "since boot".
 */
/*
 * Per core, and written out rather than hidden behind a macro.
 *
 * `current` gets one because it has twenty-nine call sites and because
 * `this_cpu()->current` at every one of them would be a diff whose only
 * content is spelling. These three have a dozen between them, and the macro
 * bought a trap instead: `cpus[index].idle_ticks`, as `thread_load_cpu` read
 * it then, expanded to `cpus[index].(this_cpu()->idle_ticks)` and would not
 * compile.
 *
 * A macro that shadows a *field name* is only safe while nothing indexes
 * the array by hand, which is exactly what the per-CPU work is going to do
 * more of, not less.
 */

void thread_set_idle(struct thread *t)
{
    this_cpu()->idle_thread = t;

    /*
     * And into the band that only runs when nothing else will. Without
     * this the idle loop competes with real work at normal priority and
     * takes a turn in the rotation, which is not idling, it is spinning
     * politely.
     */
    if (t != NULL) {
        t->sched.priority = SCHED_PRIO_IDLE;
        refresh_effective(t);
    }
}

/*
 * Takes the lock of the queue `t` belongs to. A thread that moved as it
 * blocked (`take_up_move`) changed its home under its old core's lock, so
 * the home is read again under the lock taken.
 */
static unsigned long lock_home(struct thread *t)
{
    unsigned      cpu   = __atomic_load_n(&t->sched.cpu, __ATOMIC_ACQUIRE);
    unsigned long flags = spin_lock(&cores[cpu].lock);

    while (t->sched.cpu != cpu) {
        spin_unlock(&cores[cpu].lock, flags);
        cpu = __atomic_load_n(&t->sched.cpu, __ATOMIC_ACQUIRE);
        flags = spin_lock(&cores[cpu].lock);
    }

    return flags;
}

/* Asks `cpu` for a switch if `t`, ready there, goes before what it runs. The
 * caller holds the queue's lock, and wakes the core after letting it go. */
static void preempt_for(unsigned cpu, struct thread *t)
{
    struct percpu *target  = percpu_at(cpu);
    struct thread *running = percpu_running(target);

    if (running != NULL && t != running
        && (t->sched.effective > running->sched.effective
            || (t->sched.effective == running->sched.effective && running->sched.computing))
        && cores[cpu].policy->preempts != NULL && cores[cpu].policy->preempts(running, t)) {
        target->preempt_pending = true;
    }
}

/*
 * The one place the effective band is worked out. Everything that changes
 * either input calls this; nothing else writes the field.
 */
static void refresh_effective(struct thread *t)
{
    unsigned band = t->sched.inherited > t->sched.priority
                  ? t->sched.inherited : t->sched.priority;

    if (t->sched.lent > band) {
        band = t->sched.lent;
    }

    /* A game's normal thread, while game mode is on and its budget lasts. */
    if (band == SCHED_PRIO_NORMAL && t->sched.game && !t->sched.game_spent) {
        band = SCHED_PRIO_GAME;
    }

    t->sched.effective = band;
}

/* Whether `t` is in game mode, or was when its band was last worked out.
 * Game mode changes from another core, so the band is worked out again as
 * the thread is queued. */
static inline bool in_game(const struct thread *t)
{
    return t->sched.game || t->sched.effective == SCHED_PRIO_GAME;
}

static const char *const band_names[SCHED_PRIORITIES] = {
    [SCHED_PRIO_IDLE] = "idle", [SCHED_PRIO_LOW] = "low", [SCHED_PRIO_NORMAL] = "normal",
    [SCHED_PRIO_GAME] = "game", [SCHED_PRIO_DISPLAY] = "display", [SCHED_PRIO_AUDIO] = "audio",
    [SCHED_PRIO_INPUT] = "input",
};

const char *sched_band_name(unsigned band)
{
    return band < SCHED_PRIORITIES && band_names[band] != NULL ? band_names[band] : "";
}

unsigned thread_effective_priority(const struct thread *t)
{
    return t == NULL ? SCHED_PRIO_NORMAL : t->sched.effective;
}

void thread_inherit(struct thread *to, const struct thread *from)
{
    if (to == NULL || from == NULL || to == from) {
        return;
    }

    /*
     * Only ever upward, and only while it is higher than what the thread
     * already carries. A server serving two clients at once - which a
     * coroutine server does - keeps the more urgent of them, and `reply`
     * clears it rather than trying to work out which one just left. That is
     * imprecise for exactly one request and self-correcting on the next.
     */
    if (thread_lifts(from, to)) {
        unsigned long flags = lock_home(to);

        to->sched.inherited = from->sched.effective;
        refresh_effective(to);
        spin_unlock(&cores[to->sched.cpu].lock, flags);
    }
}

/* `t`, the thread running here, has given a band back: whoever waits for
 * this core and outranks it now has it at once. Under the queue's lock. */
static void dropped(struct thread *t)
{
    const struct scheduler *p = cores[t->sched.cpu].policy;

    refresh_effective(t);

    if (t == current && p->outranked != NULL && p->outranked(t->sched.cpu, t)) {
        this_cpu()->preempt_pending = true;
    }
}

void thread_disinherit(struct thread *t)
{
    if (t != NULL && t->sched.inherited != 0) {
        unsigned long flags = lock_home(t);

        t->sched.inherited = 0;
        dropped(t);
        spin_unlock(&cores[t->sched.cpu].lock, flags);
    }
}

bool thread_lend(struct thread *t, unsigned id, unsigned band, const void *at)
{
    unsigned long flags = lock_home(t);
    unsigned cpu = t->sched.cpu;
    unsigned was = t->sched.effective;
    bool raised;

    if (t->id != id || t->state == THREAD_UNUSED || t->state == THREAD_DEAD) {
        spin_unlock(&cores[cpu].lock, flags);
        return false;
    }

    t->sched.lent_at = t->sched.lent == 0 || t->sched.lent_at == at ? at : NULL;

    if (band > t->sched.lent) {
        t->sched.lent = band;
    }

    refresh_effective(t);
    raised = t->sched.effective > was;

    if (raised && t->state == THREAD_READY && cores[cpu].policy->requeue != NULL) {
        cores[cpu].policy->requeue(cpu, t);
        preempt_for(cpu, t);
    }

    spin_unlock(&cores[cpu].lock, flags);

    if (raised && cpu != here()) {
        hal_cpu_wake(cpu);
    }

    return raised;
}

void thread_repay(const void *at)
{
    struct thread *self = current;

    if (self->sched.lent != 0 && (at == NULL || self->sched.lent_at == at)) {
        unsigned long flags = lock_home(self);

        self->sched.lent = 0;
        dropped(self);
        spin_unlock(&cores[self->sched.cpu].lock, flags);
    }
}

/*
 * The calling thread into the audio band (`sched.h`), from whatever band it
 * is in, which is where it drops back to if it overruns. Whether it may is
 * the syscall's question, asked of its process; this is only the move.
 */
void thread_enter_audio_band(struct thread *t)
{
    if (t == NULL) {
        return;
    }

    if (!t->sched.audio) {
        t->sched.audio_fallback = t->sched.priority;
        t->sched.audio = true;
    }

    t->sched.audio_run_ticks = 0;
    t->sched.priority = SCHED_PRIO_AUDIO;
    refresh_effective(t);
}

void thread_set_priority(struct thread *t, unsigned priority)
{
    if (t == NULL) {
        return;
    }

    if (priority >= SCHED_PRIORITIES) {
        priority = SCHED_PRIORITIES - 1;
    }

    /* A band given outright ends one asked for: a sound thread that steps
     * down is not put back in the audio band by its next wake. */
    t->sched.audio = false;
    t->sched.priority = priority;
    refresh_effective(t);
}


/*
 * How many processors new threads are spread across.
 *
 * **The mechanism and the policy are different questions, and this is the
 * policy.** Every processor that arrived can run threads - `thread_create_on`
 * puts one on any of them and it does. This says how many `thread_create`
 * spreads across by default, and it exists as a variable because the answer
 * is not the same for every image.
 *
 * `smp_online()` for a machine somebody uses. **One for the test image**,
 * set by the suite before it runs anything, and that is not a hedge - it is
 * the honest reading of what those tests ask. A dozen of them mask
 * interrupts, create three threads and drive them by yielding, which is a
 * question about *this* processor's scheduler and only means anything if
 * those threads are here. Spreading them would not make the tests better,
 * it would make them stop asking. The checks that are about SMP say so by
 * using `thread_create_on`.
 */
static unsigned placement_cores;

void thread_place_across(unsigned cores)
{
    if (cores == 0) {
        cores = 1;
    }

    placement_cores = (cores > nr_cpus) ? nr_cpus : cores;
}

unsigned thread_cpu_count(void)
{
    /*
     * **How many processors new threads are spread across.** Three numbers
     * are easy to confuse here and all three exist:
     *
     *   `nr_cpus`      how many `struct percpu` slots exist - the room, so
     *                  a core that starts has somewhere to put itself: as
     *                  many as the machine has, up to `CPU_MAX`.
     *   `smp_online()` how many have executed kernel code. Four.
     *   this           how many are given work. All of them, unless asked
     *                  for fewer.
     *
     * Returning the slots here once said "4 scheduling" on a machine where
     * three cores were parked in `wfi`, which is why they are kept apart.
     *
     * Every processor that reached `secondary_main` has its own runqueue,
     * its own idle thread and its own timer, and runs the same loop core
     * zero runs. So the mechanism is finished and this is the *policy*;
     * `thread_place_across` sets it, and `opt/kosmos/smp` - `SMPWORK` from
     * the Makefile - narrows it from the command line.
     *
     * **Work spreads now**: six compute-bound processes on four processors
     * read 100% on every core. It did not until the two faults in the
     * preemption path were fixed, and both are in this file - `thread_tick`
     * returned before `policy->tick` on every core but zero, and
     * `thread_wake` decided preemption about the waking core rather than
     * the target. Placement was never the fault; a trace showed the six
     * going to cpu 0,1,2,3,0,1 all along.
     *
     * **It was one by default until 0.10.22**, held there last by a
     * failure that survived both: under `SMPWORK=4` the display harness did
     * not get past its editor phase, because `ipc_call` could lose a reply
     * to a receiver on another core. With that fixed, and x86 given a TLB
     * shootdown and locked drivers, every processor that arrived is given
     * work unless the boot option asks for fewer.
     *
     * **This comment once said the blocker was the four virtio drivers
     * having no locks, in two contradictory blocks stacked on top of each
     * other.** They were locked in 0.9.20. `docs/smp.md` has the
     * measurements and what was ruled out to reach them.
     */
    /*
     * Zero means "however many are online", asked *now* rather than latched,
     * and zero is what a plain boot leaves it at.
     *
     * It was latched on the first call, and the first call happens inside
     * `thread_init` - which runs before `smp_start_others`, when
     * `smp_online()` is still one. So the machine cached the answer from
     * before the other processors existed and placed every thread on core
     * zero for ever, while reporting "1 runs threads" on a screen showing
     * four. A cache whose first read is guaranteed to be wrong.
     *
     * **And never more than are online.** A number from a boot option is
     * whatever somebody typed: `smp=8` on a four-core machine would have
     * homed threads on four processors that never started, where they would
     * never run. The option narrows; it cannot widen.
     */
    if (placement_cores != 0 && placement_cores < smp_online()) {
        return placement_cores;
    }

    return smp_online();
}

void thread_load_cpu(unsigned index, unsigned long *idle, unsigned long *busy)
{
    if (index >= nr_cpus) {
        *idle = 0;
        *busy = 0;
        return;
    }

    *idle = percpu_at(index)->idle_ticks;
    *busy = percpu_at(index)->busy_ticks;
}

/*
 * The machine's total, which is the sum and not this core's.
 *
 * It read `this_cpu()->idle_ticks` - a macro over *this* processor's - which is the
 * same number on a machine with one core and quietly the wrong one on any
 * other. Written as a sum now, while the loop runs once and the mistake is
 * still free to fix.
 */
void thread_load(unsigned long *idle, unsigned long *busy)
{
    unsigned i;

    *idle = 0;
    *busy = 0;

    for (i = 0; i < nr_cpus; i++) {
        *idle += percpu_at(i)->idle_ticks;
        *busy += percpu_at(i)->busy_ticks;
    }
}


void thread_time_enter(void)
{
    time_cross(TIME_KERNEL);
}

void thread_time_return(unsigned long to_user)
{
    if (to_user) {
        time_cross(TIME_USER);
    }
}

/*
 * One tick, in the counter's units: 0 until `main.c` knows the counter's
 * rate, which on x86 is after the timer has measured it. Written once
 * before a second processor starts and only read after.
 */
static uint64_t tick_interval;

void thread_set_tick_interval(uint64_t counts)
{
    tick_interval = counts;
}

uint64_t thread_held_off_cpu(unsigned index)
{
    return index < nr_cpus ? percpu_at(index)->held_off_counter : 0;
}

/*
 * **The speed every core is asked to choose for itself** (`roadmap.md`,
 * "The processor's speed", step 2): a leaning from 0, speed, to 255, saving
 * power, which each core applies on its next tick - its registers are its
 * own - when the generation moves. Generation 0 is "as the firmware left
 * it", which is where every core starts.
 */
static unsigned speed_generation;
static unsigned speed_leaning_wanted;

void thread_set_speed(unsigned leaning)
{
    speed_leaning_wanted = leaning & 0xffu;
    __atomic_store_n(&speed_generation, speed_generation + 1, __ATOMIC_RELEASE);
}

int thread_speed_cpu(unsigned index)
{
    if (index >= nr_cpus || percpu_at(index)->speed_applied == 0) {
        return -1;
    }

    return percpu_at(index)->speed_leaning;
}

/*
 * **The package's heat and power** (`roadmap.md`, "The processor's heat and
 * power"), read by core 0 on its tick. The energy counter is 32 bits and
 * wraps in about a minute at 60 W on a 61 microjoule unit, so it is
 * gathered here into a 64-bit total of microjoules, a tick's difference at
 * a time; a tick's is far below a wrap. Read without a lock: one writer,
 * and a reader that sees a field from one tick and the next beside it is
 * showing a person two numbers 4 ms apart.
 */
static struct cpu_heat heat_now;
static bool heat_known;
static uint64_t heat_energy_uj;
static uint32_t heat_gpu_energy_uj;     /* wraps, as sysinfo says */

static void heat_tick(void)
{
    struct cpu_heat h;

    if (!cpu_package_heat(&h)) {
        return;
    }

    if (heat_known) {
        uint64_t used = (uint32_t)(h.energy_raw - heat_now.energy_raw);

        heat_energy_uj += (used * 1000000u) >> h.energy_shift;

        if (h.gpu_known) {
            uint64_t gpu = (uint32_t)(h.gpu_energy_raw - heat_now.gpu_energy_raw);

            heat_gpu_energy_uj += (uint32_t)((gpu * 1000000u) >> h.energy_shift);
        }
    }

    heat_now = h;
    __atomic_store_n(&heat_known, true, __ATOMIC_RELEASE);
}

bool thread_heat(struct cpu_heat *out, uint64_t *energy_uj, uint32_t *gpu_energy_uj)
{
    if (!__atomic_load_n(&heat_known, __ATOMIC_ACQUIRE)) {
        return false;
    }

    *out = heat_now;
    *energy_uj = heat_energy_uj;
    *gpu_energy_uj = heat_gpu_energy_uj;
    return true;
}

int thread_temp_cpu(unsigned index)
{
    if (index >= nr_cpus || percpu_at(index)->last_tick_at == 0) {
        return CPU_HEAT_NONE;
    }

    return percpu_at(index)->temp_c;
}

void thread_clock_cpu(unsigned index, uint64_t *actual, uint64_t *reference)
{
    *actual = index < nr_cpus ? percpu_at(index)->clock_actual : 0;
    *reference = index < nr_cpus ? percpu_at(index)->clock_reference : 0;
}

void thread_time_cpu(unsigned index, uint64_t *user, uint64_t *kernel)
{
    if (index >= nr_cpus) {
        *user = 0;
        *kernel = 0;
        return;
    }

    *user = percpu_at(index)->user_counter;
    *kernel = percpu_at(index)->kernel_counter;
}

void thread_tick(void)
{
    /*
     * **Whether this processor was held off** (`percpu.h`, `roadmap.md`
     * 4i-f): a tick more than two intervals after the last one arrived late
     * by what the machine took, past the one interval it is owed. Two, so
     * the jitter of an ordinary tick is not counted. Before anything else,
     * so a tick that preempts nothing is still a tick that was on time or
     * was not.
     */
    {
        struct percpu *c = this_cpu();
        uint64_t now = cpu_cycles();

        if (tick_interval != 0 && c->last_tick_at != 0
            && now - c->last_tick_at > 2 * tick_interval) {
            c->held_off_counter += now - c->last_tick_at - tick_interval;
        }

        c->last_tick_at = now;

        /* And how fast it is running, from its own counters. */
        cpu_clock_counts(&c->clock_actual, &c->clock_reference);

        /* And how hot it is; and the package, by the first core alone. */
        if (!cpu_core_temperature(&c->temp_c)) {
            c->temp_c = CPU_HEAT_NONE;
        }

        if (c->index == 0) {
            heat_tick();
        }

        /* And the speed it was asked to choose, once each time it changes:
         * the registers are this core's own, so this core writes them. */
        unsigned wanted = __atomic_load_n(&speed_generation, __ATOMIC_ACQUIRE);

        if (c->speed_applied != wanted) {
            c->speed_applied = wanted;
            c->speed_leaning = cpu_speed_set(speed_leaning_wanted) ? (int)speed_leaning_wanted : -1;
        }
    }

    /* Before thread_init has run there is nothing to preempt, and the timer
     * starts before the first thread exists. */
    if (current == NULL || cores[here()].policy->tick == NULL) {
        return;
    }

    if (current == this_cpu()->idle_thread) {
        this_cpu()->idle_ticks++;
    } else {
        this_cpu()->busy_ticks++;
    }

    /*
     * **Machine-wide work, and only core zero may do it.**
     *
     * `thread_wake_sleepers` scans every slot made so far. Four cores
     * doing that at TICK_HZ each would be four scans a tick finding the
     * same deadlines, and the `wake_at` it clears is not claimed under any
     * lock - so two cores can both decide the same sleeper is due. One core
     * owning the scan is the cheap answer and there is no reason to want
     * another.
     *
     * First, so a thread whose deadline has arrived is runnable before any
     * core's policy decision below is made rather than one tick later.
     */
    if (this_cpu()->index == 0) {
        thread_wake_sleepers();
    }

    /*
     * **And everything below is this processor's, which is the fix.**
     *
     * This was behind the `index != 0` return above, and the comment there
     * explained why that was safe: "a secondary runs only its own idle
     * thread, so there is no thread of its own to preempt". It called
     * itself "a temporary invariant, named so it is found when the locks
     * arrive". The locks arrived at step two, the runqueues at step five,
     * and nothing came back here.
     *
     * **What it cost is that only core zero ever preempted on a quantum.**
     * A compute-bound thread on cores 1-3 could not be taken off by the
     * timer at all: it ran until it blocked or exited. With placement on,
     * that is most of the machine.
     *
     * It is safe on every core because neither line touches anything
     * shared. `current` is `this_cpu()->current`, so `ticks++` is this
     * core's own thread; and both policies' `tick` do nothing but decrement
     * `running->sched.quantum` on the thread handed to them. The switch it
     * asks for is not taken here either - `preempt_pending` is this core's
     * flag, read by this core's exception epilogue, which is the one place
     * where moving the stack is safe.
     */
    current->ticks++;

    /* What ran this tick, for the Scheduler's lanes. */
    lane_band[here()][cores[here()].ticks % SCHED_LANE_TICKS] =
        current == this_cpu()->idle_thread ? SCHED_LANE_IDLE : (uint8_t)current->sched.effective;
    lane_ticked(here());

    /*
     * **The audio band's budget** (`sched.h`): a thread there that has run
     * this long without sleeping drops back to its own band, and the switch
     * is asked for at once so whatever it was holding off runs. It comes
     * back when it is next woken.
     */
    if (current->sched.audio && current->sched.priority == SCHED_PRIO_AUDIO
        && ++current->sched.audio_run_ticks > SCHED_AUDIO_BUDGET_TICKS) {
        current->sched.priority = current->sched.audio_fallback;
        refresh_effective(current);
        current->sched.audio_overruns++;
        this_cpu()->preempt_pending = true;
    }

    /*
     * **And this core takes up a policy asked for elsewhere**
     * (`sched_switch_to`), before its own decides about the thread here.
     */
    if (cores[here()].policy != __atomic_load_n(&policy, __ATOMIC_ACQUIRE)) {
        unsigned long flags = spin_lock(&cores[here()].lock);

        change_over(here());
        spin_unlock(&cores[here()].lock, flags);
    }

    /*
     * **The game band's budget** (`sched.h`): a game thread that has run a
     * second without sleeping is held at normal until it sleeps, and the
     * switch asked for so whatever it was holding off runs.
     */
    if (current->sched.effective == SCHED_PRIO_GAME
        && ++current->sched.game_run_ticks > SCHED_GAME_BUDGET_TICKS) {
        current->sched.game_spent = true;
        refresh_effective(current);
        this_cpu()->preempt_pending = true;
    }

    if (cores[here()].policy->tick(current)) {
        this_cpu()->preempt_pending = true;
    }
}

/*
 * **A choice is being made, so whatever asked for one has its answer**
 * (`testing.md` 18.340). Called under this core's queue lock, before the
 * policy picks.
 *
 * `preempt_pending` asks the next exception's epilogue to choose again. It
 * was cleared only there, so a thread that chose by itself - yielding,
 * blocking, exiting - left a flag standing from before its choice, and the
 * next interrupt preempted whichever thread it had chosen. The kernel
 * suite's own thread, idle-band, set it on every thread it made under the
 * priority policy and then yielded to them; `sched: the policy is
 * pluggable` then saw its first thread preempted before its first line and
 * put behind the other two - `231`, seven times in 230 loaded runs.
 *
 * Under the lock because a wake sets the flag under the same one: a flag
 * set before this was set with its thread already in the queue the policy
 * is about to read, and one set after stands.
 */
static inline void choosing(void)
{
    this_cpu()->preempt_pending = false;
}

void thread_preempt_if_needed(void)
{
    struct thread *next;

    if (!this_cpu()->preempt_pending) {
        return;
    }

    this_cpu()->preempt_pending = false;

    if (current == NULL) {
        return;
    }

    /*
     * Only a thread that is still runnable may be preempted. One that
     * blocked inside the handler has already chosen its successor, and
     * putting it back on the queue here would make it runnable again with
     * nothing to wake it for.
     */
    if (current->state != THREAD_RUNNING) {
        return;
    }

    /*
     * Decide under the lock, switch outside it.
     *
     * `context_switch` returns on another stack, so a lock held across it
     * would be released by a different thread than took it. Everything that
     * touches the queue happens between these two lines and nothing else
     * does.
     */
    /*
     * **Back in the queue first, then the choice** - and the order is the
     * whole of strict priority here. It chose first and put the running
     * thread back only if something else was queued, so the choice was made
     * among *the others*: when a thread's turn ran out, whatever waited ran
     * next, from any band, and a display-band thread spinning handed its
     * core to a NORMAL one every quantum. Found on 29 September by a test
     * whose control would not fail (`testing.md` 18.268): a thread left at
     * NORMAL ran under a display-band spinner on its own core. In the queue
     * with the rest, the running thread is chosen again unless a peer or a
     * higher band is waiting - a turn among equals, and nothing for lower.
     */
    {
        unsigned      cpu   = here();
        unsigned long flags = spin_lock(&cores[cpu].lock);

        choosing();
        if (in_game(current)) {
            refresh_effective(current);     /* from its next turn */
        }

        if (cores[cpu].policy->preempted != NULL) {
            cores[cpu].policy->preempted(cpu, current);
        } else {
            cores[cpu].policy->enqueue(cpu, current);
        }

        next = cores[cpu].policy->pick_next(cpu);

        spin_unlock(&cores[cpu].lock, flags);
    }

    if (next == NULL || next == current) {
        return;     /* it is still the one that should run */
    }

    switch_to(next);
}

/*
 * Is there another thread that wants the CPU?
 *
 * Only the idle loop asks. See the comment on `ready` in sched.h for what
 * happens when the answer is not consulted.
 */
bool thread_any_ready(void)
{
    unsigned      cpu;
    unsigned long flags;
    bool          any;

    if (cores[here()].policy->ready == NULL) {
        return false;
    }

    /*
     * This core's queue, and only this core's.
     *
     * The idle loop asks so that it knows whether it may sleep, and the
     * answer it needs is about work *it* can run. Another core having a
     * runnable thread is not a reason for this one to stay awake - that
     * thread has a home and this is not it.
     */
    cpu = here();
    flags = spin_lock(&cores[cpu].lock);
    any = cores[cpu].policy->ready(cpu);
    spin_unlock(&cores[cpu].lock, flags);

    return any;
}

void thread_yield(void)
{
    unsigned long  irqstate;
    struct thread *next;

    /*
     * Masked for the duration, and this one was found the hard way.
     *
     * A syscall arrives with interrupts already masked, so `SYS_YIELD` was
     * safe. A *kernel* thread calling this is not: it runs with interrupts
     * enabled, and there is a window of three instructions below where a
     * timer tick corrupts the runqueue.
     *
     * The tick lands between the enqueue and the switch. `current` is on the
     * runqueue by then and its state is still THREAD_RUNNING, because
     * `switch_to` is what changes it - so `thread_preempt_if_needed`, whose
     * whole guard is that state, does not recognise the situation and
     * enqueues `current` a *second* time.
     *
     * `prio_enqueue` then does `tail[level]->sched.next = t` on a thread
     * already in that list. If it is the tail, `t->sched.next = t` - a
     * self-loop, so `head[level]` never empties, the occupancy bit never
     * clears, and every other thread in that band becomes unreachable. If it
     * is mid-list, `t->sched.next = NULL` truncates the list while
     * `tail[level]` still points past the end, and the next pick reads
     * through a NULL head.
     *
     * Which is exactly the two symptoms: a machine that hangs, and
     * `sched_prio.c` faulting on a NULL `head[level]` while the bitmask said
     * that band had somebody in it. Both were intermittent for the same
     * reason - the window is three instructions wide and needs a tick to
     * land inside it.
     *
     * Saved and restored rather than unconditionally re-enabled, so this
     * stays correct when called from somewhere that already held them off -
     * the same reason `sched_switch_to` does it that way.
     */
    irqstate = cpu_interrupts_save();

    /*
     * Ask before offering. Picking first and enqueuing afterwards is what
     * makes this a yield rather than a no-op: enqueuing the caller first
     * would let a FIFO policy hand it straight back.
     *
     * **The lock is the other half of what the mask above buys.** Masking
     * stops a tick on *this* core landing in the window; the lock stops
     * another core scheduling in it. Both are needed and neither replaces
     * the other - a mask is a statement about one processor.
     *
     * `spin_unlock` restores the interrupt state `spin_lock` found, which is
     * already masked because of the save above, so the mask survives to the
     * switch and is put back by the caller's `cpu_interrupts_restore`.
     */
    {
        unsigned      cpu   = here();
        unsigned long flags = spin_lock(&cores[cpu].lock);

        choosing();
        next = cores[cpu].policy->pick_next(cpu);

        if (next != NULL) {
            if (in_game(current)) {
                refresh_effective(current);
            }

            cores[cpu].policy->enqueue(cpu, current);
        }

        spin_unlock(&cores[cpu].lock, flags);
    }

    if (next != NULL) {
        switch_to(next);
    }

    /*
     * Reached when this thread runs again. `context_switch` restored this
     * thread's own saved mask on the way back in, and this puts back what
     * the caller had.
     */
    cpu_interrupts_restore(irqstate);
}

/*
 * Block, and let go of a lock the caller was holding, at the one instant
 * where letting go is safe.
 *
 * --------------------------------------------------------------------
 * Why this exists
 * --------------------------------------------------------------------
 *
 * IPC has an ordering problem that only appears with two cores. `ipc_call`
 * hands the message to the receiver and *then* puts itself on the endpoint's
 * `awaiting_reply` list, records `waiting_on`, and blocks. On one core that
 * is fine, because nothing runs in between. On two, the receiver can run on
 * another core and reply before the sender is on the list at all - and
 * `ipc_reply` then finds no peer and returns an error, or worse, finds a
 * sender whose state is still THREAD_RUNNING and whose wake is therefore
 * dropped on the floor. That does not corrupt anything. It silently loses a
 * message, which is harder to find.
 *
 * The fix is to hold the endpoint's lock from before the hand-off until
 * after this thread is *both* findable and blocked - and those two facts
 * become true at different moments, which is why the release has to happen
 * in here rather than at the call site.
 *
 * --------------------------------------------------------------------
 * Why it can release before the switch, which is the interesting part
 * --------------------------------------------------------------------
 *
 * The textbook answer is that the lock must be handed to the *next* thread
 * and released on the far side of `context_switch` - Linux does exactly
 * that. The reason is a genuine race: this thread is marked blocked and is
 * findable, so another core can wake it and a third can resume it, on the
 * stack this core is still saving.
 *
 * **That race cannot happen here, and the reason is placement.** A thread
 * has a home core, assigned when it is created, and never migrates. So a
 * wake can only ever enqueue it on *its own* core's runqueue, and only that
 * core picks from that queue - and that core is this one, which is busy
 * inside the switch. By the time this core looks at its queue again the
 * context is long saved.
 *
 * So the simple thing is correct, and it is correct *because* of a decision
 * made somewhere else. If work stealing is ever added - or migration, or a
 * balancer - this comment is where the cost shows up: the release would have
 * to move to the far side of the switch. That side exists now, because an
 * exiting thread needed it first: `thread_switch_finished`, which every entry
 * into a thread passes through, a brand new one starting at its trampoline
 * included.
 */
void thread_block_and_release(struct spinlock *lock, unsigned long flags)
{
    struct percpu *me;
    struct thread *next;
    unsigned       cpu;
    unsigned long  rq;
    unsigned long  irqstate;

    /*
     * Masked until this thread runs again, whatever the caller held - the
     * rule `switch_into` checks. So `rq` below is a masked state, and it is
     * what both locks are released into.
     */
    irqstate = cpu_interrupts_save();

    me = this_cpu();            /* once: `switch_into` says why */
    cpu = me->index;
    rq = spin_lock(&cores[cpu].lock);

    (*running_slot(me))->state = THREAD_BLOCKED;
    take_up_move(*running_slot(me));
    choosing();
    next = cores[cpu].policy->pick_next(cpu);

    spin_unlock(&cores[cpu].lock, rq);

    /*
     * Now, and not before: this thread is on the caller's list *and* is
     * blocked, so a waker on another core finds it and the wake sticks.
     *
     * **The lock goes and the mask stays.** This passed `flags` - the state
     * from before the caller locked - and `spin_unlock` puts that back, so a
     * kernel thread blocking here switched with interrupts on. They come back
     * once this thread runs again, below.
     */
    if (lock != NULL) {
        spin_unlock(lock, rq);
        irqstate = flags;
    }

    /*
     * Nothing to run here means idle, not deadlock.
     *
     * **That panic was a statement about the machine and is now a statement
     * about one processor.** With a single runqueue, "nothing is runnable"
     * really did mean every thread in the system was blocked with nobody
     * left to wake anybody - a deadlock, and saying so beat hanging. With a
     * queue per core it means this core has nothing to do, which is the
     * ordinary state of an idle processor and happens constantly.
     *
     * So it falls back to this core's idle thread, which is what an idle
     * thread is for. It was the first thing to break when placement was
     * turned on: three cores went to the panic within a second of getting
     * their first thread.
     */
    if (next == NULL) {
        next = me->idle_thread;
    }

    if (next == NULL || next == *running_slot(me)) {
        panic("thread_block: this processor has no idle thread");
    }

    switch_to(next);

    /* Reached when this thread runs again: what the caller had. */
    cpu_interrupts_restore(irqstate);
}

void thread_block(void)
{
    struct thread *next;
    unsigned       cpu;
    unsigned long  flags;
    unsigned long  irqstate;

    /*
     * Masked until this thread runs again, as `thread_yield` is and for the
     * reason `switch_into` checks: releasing the queue lock puts back the
     * state it found, which for a kernel thread is interrupts on, and the
     * switch came after that.
     */
    irqstate = cpu_interrupts_save();

    /*
     * The state change and the pick under one lock.
     *
     * **They have to be one step.** `docs/smp.md`'s audit found this: if
     * `state = THREAD_BLOCKED` is visible before a successor is chosen,
     * another core's timer can see a blocked thread whose `wake_at` has
     * expired, mark it READY and enqueue it - while this core is still
     * inside `switch_to` running on that thread's stack. A third core then
     * picks it up and resumes it, on a stack somebody is using.
     *
     * The switch itself is outside, because a lock cannot be held across
     * `context_switch`.
     */
    cpu = here();
    flags = spin_lock(&cores[cpu].lock);

    current->state = THREAD_BLOCKED;

    /* Killed since it last left the kernel: the next tick wakes it. */
    if (process_killed_before_wait(current->process)) {
        current->wake_at = 1;
    }

    take_up_move(current);
    choosing();
    next = cores[cpu].policy->pick_next(cpu);

    spin_unlock(&cores[cpu].lock, flags);

    /* This core's idle thread when its queue is empty; see
     * `thread_block_and_release` for why that is not a deadlock any more. */
    if (next == NULL) {
        next = this_cpu()->idle_thread;
    }

    if (next == NULL || next == current) {
        panic("thread_block: this processor has no idle thread");
    }

    switch_to(next);

    cpu_interrupts_restore(irqstate);
}

/*
 * Sleeping, and waking the sleepers.
 *
 * A deadline on the thread and a scan on core zero's tick, rather than a
 * sorted queue: the scan is one comparison for every slot the pool has made,
 * `TICK_HZ` times a second, and a sorted structure would be more code to get
 * wrong than the thing it saves. The pool grows, so if the scan ever shows in
 * a profile, `thread_wake_sleepers` is the function to replace with a
 * deadline-ordered queue.
 */
/*
 * How fast the counter counts, asked once.
 *
 * Cached rather than passed in at boot, so there is no initialisation order
 * to get right: the first sleep asks, and every one after it is a load.
 * `cpu_identify` is a register read on one board and a CPUID on the other,
 * and neither belongs on a path a syscall takes.
 *
 * The fallback is what `sysinfo` reports when the board could not say -
 * never zero, because the division below would be one.
 */
static uint64_t counter_hz(void)
{
    static uint64_t hz;

    if (hz == 0) {
        struct cpu_info cpu;

        cpu_identify(&cpu);
        hz = cpu.counter_hz != 0 ? cpu.counter_hz : 62500000UL;
    }

    return hz;
}

uint64_t thread_counter_hz(void)
{
    return counter_hz();
}

uint64_t thread_deadline_in(unsigned long ticks)
{
    return cpu_cycles() + (uint64_t)ticks * counter_hz() / TICK_HZ;
}

void thread_sleep_until(uint64_t deadline)
{
    if (deadline <= cpu_cycles()) {
        return;
    }

    current->wake_at = deadline;
    thread_block();
    current->wake_at = 0;
}

void thread_wait_input_until(uint64_t deadline)
{
    if (deadline <= cpu_cycles()) {
        return;
    }

    current->wake_at       = deadline;
    current->wake_on_input = true;
    thread_block();
    current->wake_on_input = false;
    current->wake_at       = 0;
}

void thread_wake_sleepers(void)
{
    uint64_t now = cpu_cycles();
    unsigned i;

    unsigned made = slots_made();

    for (i = 0; i < made; i++) {
        struct thread *t = slot(i);

        if (t->state == THREAD_BLOCKED && t->wake_at != 0
            && now >= t->wake_at) {
            t->wake_at = 0;

            /* If it was waiting on an endpoint rather than merely sleeping,
             * take it off that queue *before* it becomes runnable - see
             * `ipc_timed_out`. Harmless for a plain sleeper. */
            ipc_timed_out(t);
            futex_timed_out(t);
            thread_wake(t);
        }
    }
}

void thread_wake_sleepers_now(void)
{
    unsigned i;

    unsigned made = slots_made();

    for (i = 0; i < made; i++) {
        struct thread *t = slot(i);

        /* `wake_on_input`, not merely `wake_at`. A thread that asked to
         * sleep is not a thread waiting for a key, and waking it here is
         * what made every sleep on x86 last one tick. */
        if (t->state == THREAD_BLOCKED && t->wake_on_input) {
            t->wake_at       = 0;
            t->wake_on_input = false;
            thread_wake(t);
        }
    }
}

void thread_wake(struct thread *t)
{
    /*
     * **This look is a hint. The decision is made again under the lock**,
     * fifteen lines down, and the difference between those two sentences
     * was three cores going idle with runnable threads on them.
     *
     * `t->state` is read here with nothing held, and a thread becomes
     * BLOCKED only under `cores[t->sched.cpu].lock` - so between this test
     * and that lock the answer can change, and when two cores are waking
     * the same thread they can both be told yes. Both then enqueued it.
     *
     * What that does to the queue is worse than it sounds, because
     * `prio_enqueue` begins by writing `t->sched.next = NULL`. Enqueuing a
     * thread that is already *in* the list therefore cuts the list at that
     * thread while `tail` still points past the cut: everything after it
     * becomes unreachable from `head` and is never scheduled again. The
     * queue then drains to empty, `occupied` clears, and the core parks in
     * `wfi` holding threads that are ready to run and can no longer be
     * found.
     *
     * It is not subtle when it happens. Six spinners placed across four
     * processors: within a second, three of the four read 0% and stay
     * there, and the machine that was using four cores is using one. The
     * desktop showed the same thing more quietly - one bar that would not
     * rise - and the display harness showed it as an editor that never ran
     * the program typed into it.
     *
     * The second waker is real rather than theoretical, and `ipc.c` is
     * where it comes from: `deliver` clears `waiting_on` and then wakes,
     * while core zero's tick is inside `thread_wake_sleepers` for the same
     * thread, and `ipc_timed_out` returns immediately once `waiting_on` is
     * NULL without ever taking the endpoint lock. Nothing serialises the
     * two, and nothing did.
     *
     * The fast path is kept because it is worth keeping: almost every call
     * here is a wake of a thread that really is blocked, and the ones that
     * are not - a wake racing a wake - are exactly the ones that must not
     * take the cheap answer.
     */
    if (t->state == THREAD_BLOCKED) {
        /*
         * Onto **its** queue, which is not necessarily this core's.
         *
         * A thread has a home - `t->sched.cpu`, set when it was created -
         * and a wake can come from anywhere: core zero's timer walking the
         * sleepers, an IPC reply on whichever core the server ran on, an
         * input interrupt. So this is the one place where a core routinely
         * takes *another* core's lock, and it is why the lock is per queue
         * rather than per core in the sense of "the lock this core uses".
         *
         * One lock, not two: nothing here touches this core's queue, so
         * there is no ordering between two queue locks to get wrong. That is
         * a property worth keeping - the moment work stealing arrives it
         * stops being true, which is one of the reasons work stealing is
         * not here.
         */
        unsigned long flags = lock_home(t);
        unsigned      cpu   = t->sched.cpu;

        /*
         * And now, holding the lock that guards the transition, ask again.
         *
         * Whoever else was waking this thread either has not started or has
         * finished; if they finished, it is READY or RUNNING by now and this
         * call has nothing left to do. Returning here rather than falling
         * through also skips the poke and the preemption check below, which
         * is right: the core has already been told, by the waker that won.
         */
        if (t->state != THREAD_BLOCKED) {
            spin_unlock(&cores[cpu].lock, flags);
            return;
        }

        /*
         * **A thread that moved may still be leaving its old core**: it
         * blocked there, took up its move (`take_up_move`), and is being
         * woken onto its new one before that core has finished switching
         * away from it - for a few instructions, with interrupts masked and
         * nothing to wait for. Until then its stack is in use, so it is not
         * put where another core could run it. The waker is never in the
         * middle of a switch, so this always ends; a thread that did not
         * move is off its core by the time anything can wake it.
         */
        while (__atomic_load_n(&t->on_cpu, __ATOMIC_ACQUIRE)) {
            cpu_relax();
        }

        t->state = THREAD_READY;
        t->woken_at = cpu_cycles();

        /* It slept: a game thread's budget is whole again. */
        if (in_game(t)) {
            t->sched.game_spent = false;
            t->sched.game_run_ticks = 0;
            refresh_effective(t);
        }

        /* A sound thread that slept is doing a sound thread's work again:
         * back in the audio band, with its budget whole. */
        if (t->sched.audio) {
            t->sched.audio_run_ticks = 0;

            if (t->sched.priority != SCHED_PRIO_AUDIO) {
                t->sched.priority = SCHED_PRIO_AUDIO;
                refresh_effective(t);
            }
        }

        if (cores[cpu].policy->woken != NULL) {
            cores[cpu].policy->woken(cpu, t);
        } else {
            cores[cpu].policy->enqueue(cpu, t);
        }

        /*
         * **And if it outranks whoever is running *there*, say so there.**
         *
         * This is the second half of the same bug as the tick above, and it
         * is the one that mattered for IPC. The comparison below used to
         * read `current` - which is `this_cpu()->current`, the thread on the
         * *waking* core - and set `this_cpu()->preempt_pending`, the
         * *waking* core's flag. Neither has anything to do with the core the
         * woken thread lives on.
         *
         * So a cross-core wake preempted the wrong processor, or more often
         * nothing at all: it compared a woken thread against a thread it
         * will never compete with, and flagged a core that is not going to
         * run it. The woken thread then waited for the target's own quantum
         * to expire - which, before the fix above, never happened on a
         * secondary.
         *
         * Both halves are read through `percpu_at(cpu)` now, which is what
         * that function exists for.
         *
         * Enqueuing alone means the woken thread waits for the running one's
         * quantum to expire - up to a hundred milliseconds, for a thread the
         * policy considers more important. That is the whole of why an input
         * event could sit behind a compute-bound one.
         *
         * The switch is not done here on either core. `thread_wake` is
         * called from inside IPC and from the interrupt path, and switching
         * there would move the stack while something above is still reading
         * the trap frame at `sp`. Setting the flag the timer already sets
         * means the vector's epilogue does it, at the one place where it is
         * safe - and on the target core that is exactly what the IPI below
         * brings about.
         *
         * The band comparison is done here, before the policy is asked. IPC
         * wakes a thread on every message and almost always wakes a peer -
         * a server and its client both run at NORMAL - so the indirect call
         * through `preempts` was paid on every round trip to be told "no".
         * Comparing the two numbers first settles the common case without a
         * call. It assumes a larger band outranks a smaller one, which is a
         * property of `SCHED_PRIO_*` in sched.h rather than a secret of any
         * one policy; the call below still has the final say.
         *
         * **Under the queue lock, beside the enqueue** (`testing.md`
         * 18.340). Every choice of a next thread clears the flag under this
         * same lock, so a flag is either set before a choice - which then
         * saw this thread in the queue - or after it, and stands. Set after
         * the unlock, as it was, it could land just after the target had
         * chosen and stand over whatever it chose, preempting a thread for
         * a reason already answered.
         */
        preempt_for(cpu, t);

        spin_unlock(&cores[cpu].lock, flags);

        /*
         * And if it lives somewhere else, tell that processor to look.
         *
         * **Outside the lock, and after the enqueue**, both deliberately.
         * After, because the poke is only meaningful once the thread is
         * findable - the barrier inside `hal_cpu_wake` is what makes that
         * ordering visible to the other core rather than merely written
         * here. Outside, because the target takes the interrupt immediately
         * and its first act is to want this same lock.
         *
         * Without this the wake is not lost, it is late: the target notices
         * at its own next tick, up to four milliseconds away. For a
         * background thread that is nothing. For IPC it is everything - a
         * shell command is dozens of round trips, and a tick each way would
         * make four processors slower than one, which is the way this whole
         * exercise could have been got exactly wrong.
         *
         * Not sent to this core. An interrupt to oneself is a wasted
         * exception: the epilogue on the way out of whatever is running
         * already asks the scheduler, which is the thing the poke exists to
         * make happen.
         */
        /*
         * And then tell that processor to look, which is what turns the flag
         * above into a switch: the target takes the interrupt, and the
         * epilogue on its way out asks the scheduler.
         *
         * **After the flag, and the barrier inside `hal_cpu_wake` is what
         * makes that ordering visible to the other core** rather than merely
         * written in this order here. Outside the queue lock, because the
         * target's first act on taking the interrupt is to want it.
         *
         * Not sent to this core. An interrupt to oneself is a wasted
         * exception: the epilogue on the way out of whatever is running here
         * already asks the scheduler.
         */
        if (cpu != here()) {
            hal_cpu_wake(cpu);
        }
    }
}

/*
 * The FP registers may still be attributed to a thread that is going away.
 * From each board's `fp.c`; saving into a slot that is about to be recycled
 * is silent corruption the moment somebody else gets it.
 */
void fp_forget(struct thread *t);

void thread_abandon(struct thread *t)
{
    if (t == NULL || t == current || t->state != THREAD_BLOCKED) {
        panic("thread_abandon: not an unstarted thread");
    }

    /* Dead rather than unused, so the slot is recycled with its stacks
     * still allocated and their guard pages still unmapped, which is what
     * alloc_thread expects to find. */
    if (t->caps == &t->own_caps) {
        ipc_caps_release(&t->own_caps);
    }

    fp_forget(t);
    t->state = THREAD_DEAD;
}

void thread_exit(void)
{
    struct thread *next;

    /*
     * **A kernel thread's own capabilities, and the pages its table grew**,
     * before anything else and with interrupts still on, because releasing
     * them takes locks and hands pages back.
     *
     * Only its own: a process's threads point at the process's table, which
     * `process_exit` releases when the process ends - releasing it here would
     * take capabilities out from under its siblings. A table that never grew
     * gives nothing back and costs a scan.
     */
    if (current->caps == &current->own_caps) {
        ipc_caps_release(&current->own_caps);
    }

    /*
     * Masked from here to the switch, and never put back: nothing this thread
     * returns to wants them, and the switch loads its successor's own.
     *
     * **For `leaving`, not for the locks**, which mask for themselves. A
     * thread exiting with interrupts on could be preempted between the two
     * blocks below, and the thread that arrived in its place would let go of
     * `leaving` - so when this one ran again and finished dying, nothing would
     * be keeping its slot.
     */
    (void)cpu_interrupts_save();

    fp_forget(current);

    /*
     * **Named as leaving before it is marked dead**, and that is the fix for
     * "thread_exit: a dead thread was scheduled".
     *
     * Between the mark below and the end of `switch_into`, this thread is
     * still running on its stacks and its registers are not saved.
     * `alloc_thread` hands out dead slots with their stacks, and any processor
     * may call it. So a thread created on another core in that window was
     * given this slot and had its context planted - and then `context_switch`
     * saved this thread's registers over it. Scheduled, the new thread resumed
     * below the switch at the end of this function, and panicked there.
     * Started a moment sooner, it would have been running on the stack this
     * one was still using.
     *
     * On one processor the window did not exist, because nothing ran between
     * the mark and the switch. Under the pool's lock because the scan reads it
     * under that lock; see `still_leaving`.
     */
    {
        unsigned long flags = spin_lock(&threads_lock);

        this_cpu()->leaving = current;

        spin_unlock(&threads_lock, flags);
    }

    /*
     * Dead and a successor chosen, under one lock, for the reason
     * `thread_block` gives: a state visible before the pick lets another
     * core act on this thread while it is still running on its own stack.
     */
    {
        unsigned      cpu   = here();
        unsigned long flags = spin_lock(&cores[cpu].lock);

        current->state = THREAD_DEAD;
        choosing();
        next = cores[cpu].policy->pick_next(cpu);

        spin_unlock(&cores[cpu].lock, flags);
    }

    /* The same fallback `thread_block_and_release` explains: a core with an
     * empty queue idles rather than panicking. */
    if (next == NULL) {
        next = this_cpu()->idle_thread;
    }

    if (next == NULL || next == current) {
        panic("thread_exit: the last thread returned");
    }

    /*
     * A dead thread is never enqueued again, so it leaves the policy's
     * structures by simply not going back in.
     *
     * Its stacks stay allocated, and stay with the slot: whoever reuses it
     * inherits them, guard pages and all, once `thread_switch_finished` says
     * this thread is off them. Handing them back would mean re-mapping those
     * guards only to unmap them again for the next thread.
     */
    switch_into(current, next);

    panic("thread_exit: a dead thread was scheduled");
}
