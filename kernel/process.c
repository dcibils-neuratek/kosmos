/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "process.h"
#include "usercopy.h"
#include "irq.h"
#include "vm.h"
#include "spinlock.h"
#include "screen.h"
#include "syscall.h"
#include "sched.h"
#include "thread.h"
#include "ipc.h"
#include "futex.h"
#include "reserve.h"
#include "mmu.h"
#include "page.h"
#include "pmm.h"
#include "panic.h"
#include "console.h"
#include "hal.h"
#include "pool.h"
#include "memobj.h"
#include "sharemap.h"
#include "cpu.h"
#include "percpu.h"
#include "trap.h"


/*
 * **The pool, which grows** (`kernel/pool.h`, `threads.md` step 1b).
 *
 * Thirty-two slots until 19 September 2026, and spawning once failed at
 * twenty-six. A slot for every megabyte of memory now, thirty-two made at
 * boot: a process costs about 2.3 MB when it exists (`process.h`), so memory
 * runs out long before slots do, and it is the machine that says no.
 */
static struct pool processes;
static unsigned next_id = 1;

static struct process *proc(unsigned i)
{
    return pool_at(&processes, i);
}

static unsigned procs_made(void)
{
    return pool_slots(&processes);
}

unsigned process_ceiling(void)
{
    return pool_ceiling(&processes);
}

void process_init(void)
{
    /* A zeroed slot is `in_use == false`: nothing to prepare. */
    pool_init(&processes, "processes", sizeof(struct process),
              pool_ceiling_for(PROCESS_RAM_EACH, PROCESS_BOOT_SLOTS),
              PROCESS_BOOT_SLOTS, NULL);

    /* Never fewer spaces than processes: see `as_pool_init`. */
    as_pool_init(pool_ceiling(&processes) + ADDRSPACE_SPARE,
                 PROCESS_BOOT_SLOTS + ADDRSPACE_SPARE);
}

struct process *process_current(void)
{
    /* Whichever process this thread is running. Not a global: with more than
     * one process a global names whichever ran last, which is the wrong
     * answer in exactly the situation the question is asked. */
    struct thread *t = thread_current();

    return (t != NULL) ? t->process : NULL;
}

unsigned process_count(void)
{
    unsigned n = 0;
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        if (proc(i)->in_use && !proc(i)->exited) {
            n++;
        }
    }

    return n;
}

/*
 * Slots occupied, which is not the same as processes running.
 *
 * A process that has exited keeps its slot until somebody waits for it -
 * that is what makes an exit code readable after the fact. `process_count`
 * deliberately does not count those, and reporting only that number was a
 * bug of exactly the kind ADDRSPACE_MAX was: spawning failed at twenty-six
 * while every report said five of thirty-two were in use, because twenty-one
 * slots were held by processes nobody had waited for and nothing counted
 * them.
 *
 * So both numbers are reported now. A pool that says fewer are in use than
 * are occupied is a pool that will run out for reasons nobody can see.
 */
/* Defined with the pool it guards, below; the table takes it too. */
static struct spinlock processes_lock;

/*
 * **What a process has been charged: every thread of it** - the first, the
 * workers on its list, ended or not, and the ones already collected. A
 * thread's slot leaves the list and adds its count to `collected_ticks`
 * under `processes_lock`, which the caller holds, so the sum never counts a
 * worker twice or loses one, and only rises.
 */
static unsigned long process_ticks(struct process *p)
{
    unsigned long sum = p->collected_ticks;
    struct thread *t;

    if (p->thread != NULL) {
        sum += p->thread->ticks;
    }

    for (t = p->threads; t != NULL; t = t->sibling) {
        sum += t->ticks;
    }

    return sum;
}

/*
 * Every process, as a table. See `struct proc_info`.
 *
 * The kernel fills in what it knows and interprets none of it: a name is
 * whatever the process called itself, and what that name *means* is decided
 * where the tables live, in Lua.
 */
long process_table(const struct process *to, uintptr_t out, unsigned max)
{
    unsigned i, n = 0;

    for (i = 0; i < procs_made() && n < max; i++) {
        struct process *p = proc(i);
        struct proc_info row;

        if (!p->in_use) {
            continue;
        }

        memset(&row, 0, sizeof(row));
        row.id        = p->id;
        row.state     = (p->thread != NULL) ? (uint32_t)p->thread->state : 0;
        row.exited    = p->exited ? 1u : 0u;
        row.exit_code = (int32_t)p->exit_code;
        /* From the threads while they exist, from the process afterwards -
         * looked at under the lock an exit clears `p->thread` under, or a
         * sum taken just after that would leave the first thread out. */
        {
            unsigned long flags = spin_lock(&processes_lock);

            if (p->thread != NULL) {
                p->ticks = process_ticks(p);
            }

            spin_unlock(&processes_lock, flags);
        }

        row.ticks = p->ticks;
        /*
         * Everything the process holds, not only what it asked for.
         *
         * `mapped_pages` is the surfaces and buffers it took with SYS_MAP,
         * and reporting only that says zero for every process that has not
         * taken one - which is most of them, and none of which are using no
         * memory. The heap and the stacks are the same for everybody.
         *
         * **`image_page_count` is the writable half of the image, which is
         * the only half a process has to itself.** The read-only half is one
         * set of pages mapped into every address space, so charging each of
         * them 2.8 MB for it would be the same memory counted sixteen times
         * - and this column is what somebody reads to find out which process
         * is the expensive one.
         *
         * Shared regions are left out for the same reason, with one
         * difference worth stating: a region *is* charged, to whoever
         * created it, so the total is still somewhere. The read-only image
         * is charged to nobody, because nobody asked for it. `mem` reports
         * what the machine actually holds and is where the two reconcile.
         */
        row.pages     = (uint32_t)p->mapped_pages;
        row.held      = (uint32_t)(p->mapped_pages + p->touched_pages
                                      + p->committed_pages);
        row.caps      = captable_count(&p->caps);
        row.priority  = (p->thread != NULL)
                           ? thread_effective_priority(p->thread)
                           : 0u;

        /* Its home, which does not move. See `struct proc_info`. */
        row.cpu       = (p->thread != NULL)
                           ? (uint32_t)p->thread->sched.cpu
                           : PROC_CPU_NONE;

        row.owns      = (p->owns_console ? 1u : 0u)
                         | (p->owns_screen ? 2u : 0u)
                         | (p->owns_disk ? 4u : 0u)
                         | (p->owns_procctl ? 8u : 0u)
                         | (p->owns_devices ? 16u : 0u);
        row.parent    = p->parent_id;

        memcpy(row.name, p->name, sizeof(row.name) - 1);
        row.name[sizeof(row.name) - 1] = '\0';
        memcpy(row.from, p->from, sizeof(row.from) - 1);
        row.from[sizeof(row.from) - 1] = '\0';

        /*
         * Its threads: the first, while it has not ended, and the rest,
         * which `live_threads` counts and the first is not among. See
         * `struct proc_info`.
         */
        row.threads   = ((p->thread != NULL && !p->exited) ? 1u : 0u)
                         + p->live_threads;

        if (!user_write(to, out + n * sizeof(row), &row, sizeof(row))) {
            return SYS_ERR_FAULT;
        }

        n++;
    }

    return n;
}

/*
 * One process, by its id, as SYS_SENDER reports it: -1 when no process in
 * use has that id - it has ended and been reaped, which is what a server
 * asking about a caller that has since gone is told. Read as
 * `process_table` reads, without a lock: a name and a file are labels set
 * before the program runs, and a process ending under the copy is told
 * apart by the id, which is not reused.
 */
int process_describe(unsigned id, struct sender_info *out)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *p = proc(i);

        if (!p->in_use || p->id != id) {
            continue;
        }

        out->id     = p->id;
        out->parent = p->parent_id;
        memcpy(out->name, p->name, sizeof(out->name) - 1);
        out->name[sizeof(out->name) - 1] = '\0';
        memcpy(out->from, p->from, sizeof(out->from) - 1);
        out->from[sizeof(out->from) - 1] = '\0';
        return 0;
    }

    return -1;
}

/* A process says what it is. The kernel does not name anything: a spawned
 * child inherits its parent's name, which made every process in the system
 * "init" until this existed. */
void process_set_name(struct process *p, const char *name, size_t len)
{
    size_t i;

    if (p == NULL) {
        return;
    }

    if (len > sizeof(p->name) - 1) {
        len = sizeof(p->name) - 1;
    }

    for (i = 0; i < len; i++) {
        /* Printable only. A name reaches a screen and a log, and a control
         * character in one of those is a mess somebody has to debug. */
        char c = name[i];
        p->name[i] = (c >= 0x20 && c < 0x7f) ? c : '?';
    }

    p->name[len] = '\0';
}

/* And what it runs, with the same rule: printable, cut to fit, and only
 * ever what the process said. An empty one says it runs nothing but the
 * image it was born with. */
void process_set_from(struct process *p, const char *from, size_t len)
{
    size_t i;

    if (p == NULL) {
        return;
    }

    if (len > sizeof(p->from) - 1) {
        len = sizeof(p->from) - 1;
    }

    for (i = 0; i < len; i++) {
        char c = from[i];
        p->from[i] = (c >= 0x20 && c < 0x7f) ? c : '?';
    }

    p->from[len] = '\0';
}

unsigned process_slots_used(void)
{
    unsigned n = 0;
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        if (proc(i)->in_use) {
            n++;
        }
    }

    return n;
}

/*
 * The process pool's lock.
 *
 * Same shape as the thread pool's and for the same reason: the scan and the
 * claim are one operation, and splitting them leaves a window where two
 * cores are handed the same slot. `in_use` is set here rather than by the
 * caller, which is what closes it.
 *
 * `process_count` reads the pool without taking this, deliberately. It is a
 * statistic - `procs` and `sysinfo` show it - and a count that is one out
 * because a process was being created while it was read is a count that was
 * true a microsecond earlier. Taking a lock to make a number briefly more
 * accurate would put every reader of `sysinfo` in the way of every process
 * that starts.
 */
static struct spinlock processes_lock = SPINLOCK("processes");

static struct process *alloc_process(void)
{
    unsigned long flags;
    unsigned i;

again:
    flags = spin_lock(&processes_lock);

    for (i = 0; i < procs_made(); i++) {
        if (!proc(i)->in_use) {
            /*
             * Zeroed here, inside the lock, and that is not tidiness.
             *
             * `process_create` used to `memset` the slot itself, right after
             * this returned - which cleared the very `in_use` flag that
             * claims it. The slot read as free again for the length of a
             * 160-byte memset, and a second core scanning in that window
             * took it: two processes on one slot, the second overwriting the
             * first's address space, and a translation fault at the user
             * text base a moment later with nothing to say why.
             *
             * It was caught by the suite the first time it ran, which is the
             * argument for locking the pools before anything contends for
             * them rather than after.
             */
            memset(proc(i), 0, sizeof(struct process));
            proc(i)->in_use = true;
            spin_unlock(&processes_lock, flags);
            return proc(i);
        }
    }

    spin_unlock(&processes_lock, flags);

    /* Every slot taken: one more slab, then look again - or, at the ceiling
     * or with no pages to spare, the refusal it always was. */
    if (pool_grow(&processes)) {
        goto again;
    }

    return NULL;
}

/*
 * A slot `alloc_process` claimed, given back by a create that failed.
 *
 * Under the lock that claimed it, so a scanner on another core sees the slot
 * free only after everything this create wrote into it. It was missing from
 * the six early refusals - an empty image, a bad header or read-only half, a
 * misaligned image, no address space, no pages for the writable half - which
 * returned `NULL` holding the slot, and `process_count` counted each as a
 * live process that never ran (`threads.md` step 0).
 */
static struct process *give_back(struct process *p)
{
    unsigned long flags = spin_lock(&processes_lock);

    p->in_use = false;
    spin_unlock(&processes_lock, flags);
    return NULL;
}

/*
 * The thread side of a process.
 *
 * Runs once, in kernel context, to install the address space and then hand
 * the CPU to user level. It never comes back: from that return onwards this
 * thread is
 * the process, and every return into the kernel is an exception.
 */
static void process_main(void *arg)
{
    struct process *p = arg;

    thread_current()->process = p;

    /* Recorded on the thread as well, because from here every switch has to
     * carry it: the space belongs to the thread, not to whoever set it last. */
    thread_current()->space = p->space;
    as_switch(p->space);

    /* Past the header, which is data rather than code. */
    thread_time_return(1);     /* from here on this is the process's time */
    enter_user(USER_TEXT_VA + USER_IMAGE_HEADER, USER_STACK_TOP, p->arg);
}

/* A run of pages back to the allocator, one at a time, as everything here
 * frees them: the allocator does not remember that a run was a run. */
static void free_pages(void *base, size_t count)
{
    size_t i;

    for (i = 0; i < count; i++) {
        pmm_free_page((char *)base + i * PAGE_SIZE);
    }
}

/*
 * A thread's own block: one page, mapped at the bottom of its stack slot,
 * holding its own address in its first word (`USER_TBLOCK`). Written here
 * through the kernel's own view of the page, because the process cannot be
 * asked to do it - it would have to read `errno` to report a failure.
 */
static bool give_thread_a_block(struct process *p, struct thread *t,
                                unsigned index)
{
    void *page;

    if (!pmm_room_for_user(1)) {
        return false;
    }

    page = pmm_alloc_page();

    if (page == NULL) {
        return false;
    }

    memset(page, 0, PAGE_SIZE);
    *(unsigned long *)page = (unsigned long)USER_TBLOCK(index);

    if (as_map(p->space, (uintptr_t)USER_TBLOCK(index), virt_to_phys(page), 1,
               MAP_USER_RW) != AS_OK) {
        kputs("block: as_map refused index ");
        kputu(index);
        kputs("\n");
        pmm_free_page(page);
        return false;
    }

    t->tls_page = page;
    t->tls = (unsigned long)USER_TBLOCK(index);
    return true;
}

/*
 * **A thread of a process that is already running** (`threads.md` step 3).
 *
 * It begins where `process_main` begins - in kernel context, with the
 * address space installed - and reads where to go from its own slot, because
 * the thread does not exist when `SYS_THREAD_CREATE` is deciding those
 * numbers. From the `enter_user` below it is user code like any other, and
 * every return into the kernel is an exception.
 */
static void user_thread_main(void *arg)
{
    struct thread *self = thread_current();

    (void)arg;
    as_switch(self->space);

    /* Suspended before it ever ran: parked before its first instruction,
     * as it would be on any other way into user level. */
    (void)process_park_if_suspended();
    thread_time_return(1);
    enter_user(self->user_entry, user_function_sp(USER_TSTACK_TOP(self->index)),
               self->user_arg);
}

/* `t` off `p->starting`; `processes_lock` is held. */
static void unlink_starting(struct process *p, struct thread *t)
{
    struct thread **link = &p->starting;

    while (*link != NULL && *link != t) {
        link = &(*link)->sibling;
    }

    if (*link == t) {
        *link = t->sibling;
    }

    t->sibling = NULL;
}

/* A thread that will not be made after all gives its index back. */
static void not_starting(struct process *p, struct thread *t)
{
    unsigned long flags = spin_lock(&processes_lock);

    unlink_starting(p, t);
    spin_unlock(&processes_lock, flags);
}

/*
 * **The lowest thread index `p` does not hold**, from 1, or `USER_TSTACK_MAX`
 * when it holds them all. Called with `processes_lock` held.
 *
 * Indices are tried 512 at a time: one walk of the living threads and the
 * ones being made marks which of a window are taken, in a bitmap on the
 * stack, and the first clear bit is the answer. The lowest free index is at
 * most one past the number held, so `n` threads cost `n / 512 + 1` walks.
 * It was one walk per index tried - n squared over two steps, under a lock
 * that masks interrupts: 3.6 ms a thread made at 2,000 threads and 138 ms at
 * 8,000, measured on this Mac's cores, against 0.014 and 0.66 like this
 * (`cleanup.md` finding 172, `testing.md` 18.919).
 */
static unsigned lowest_free_index(const struct process *p)
{
    enum { WINDOW = 512, WORDS = WINDOW / 64 };
    unsigned base;

    for (base = 1; base < USER_TSTACK_MAX; base += WINDOW) {
        uint64_t taken[WORDS] = { 0 };
        const struct thread *lists[2] = { p->threads, p->starting };
        unsigned l, w;

        for (l = 0; l < 2; l++) {
            const struct thread *q;

            for (q = lists[l]; q != NULL; q = q->sibling) {
                if (q->index >= base && q->index - base < WINDOW) {
                    unsigned d = q->index - base;

                    taken[d / 64] |= (uint64_t)1 << (d % 64);
                }
            }
        }

        for (w = 0; w < WORDS; w++) {
            if (taken[w] != ~(uint64_t)0) {
                unsigned found = base + w * 64
                                 + (unsigned)__builtin_ctzll(~taken[w]);

                return found < USER_TSTACK_MAX ? found : USER_TSTACK_MAX;
            }
        }
    }

    return USER_TSTACK_MAX;
}

/*
 * One more thread for `p`, entering at `entry` with `arg`, and its stack.
 * Returns its index, or a negative error. The caller is one of `p`'s own
 * threads; nothing else may make one.
 */
int process_thread_create(struct process *p, unsigned long entry,
                          unsigned long arg, bool audio, int cpu)
{
    unsigned long flags;
    struct thread *t;
    void *pages;
    unsigned index;
    uintptr_t top;

    if (p == NULL || !p->in_use || p->exited) {
        return -1;
    }

    if (!pmm_room_for_user(USER_STACK_PAGES)) {
        return -2;                          /* the reserve: `pmm.c` */
    }

    pages = pmm_alloc_contiguous(USER_STACK_PAGES);

    if (pages == NULL) {
        return -2;
    }

    memset(pages, 0, USER_STACK_PAGES * PAGE_SIZE);

    t = thread_create_suspended(p->name, user_thread_main, NULL);

    if (t == NULL) {
        free_pages(pages, USER_STACK_PAGES);
        return -3;
    }

    /*
     * **The lowest index no thread of it holds**, taken and recorded under
     * one hold of the lock. A thread holds its index until it has been
     * collected, ended or not (`process_thread_wait`), and one being made
     * holds it from here, on `starting` - which nothing else walks, so it
     * cannot be nudged or waited for before it exists.
     *
     * It was `next_index++` and never given back, so the stack window
     * bounded the threads a process could *ever* make; with the window
     * capped at 64 GB for reservations (`process.h`) that would have been
     * 57,344 over a lifetime, and a browser makes and ends threads all
     * day. Now it is 57,344 at once.
     */
    flags = spin_lock(&processes_lock);
    index = lowest_free_index(p);

    if (index < USER_TSTACK_MAX) {
        t->index = index;
        t->sibling = p->starting;
        p->starting = t;
    }

    spin_unlock(&processes_lock, flags);

    if (index >= USER_TSTACK_MAX) {
        thread_abandon(t);
        free_pages(pages, USER_STACK_PAGES);
        return -2;
    }

    top = (uintptr_t)USER_TSTACK_TOP(index);

    t->process = p;
    t->sched.game = p->game;            /* a game's new threads are the game's */
    t->space = p->space;
    t->caps = &p->caps;
    t->user_entry = entry;
    t->user_arg = arg;

    /* The stack at the top of its slot, and the rest of the slot left
     * unmapped: an overflow faults rather than reaching a neighbour. */
    if (as_map(p->space, top - USER_STACK_PAGES * PAGE_SIZE,
               virt_to_phys(pages), USER_STACK_PAGES,
               MAP_USER_RW) != AS_OK) {
        not_starting(p, t);
        thread_abandon(t);
        free_pages(pages, USER_STACK_PAGES);
        return -2;
    }

    t->user_stack_pages = pages;

    if (!give_thread_a_block(p, t, index)) {
        not_starting(p, t);
        thread_abandon(t);
        (void)as_unmap(p->space, top - USER_STACK_PAGES * PAGE_SIZE,
                       USER_STACK_PAGES);
        free_pages(pages, USER_STACK_PAGES);
        return -2;
    }

    flags = spin_lock(&processes_lock);
    unlink_starting(p, t);
    t->sibling = p->threads;
    p->threads = t;
    p->live_threads++;
    spin_unlock(&processes_lock, flags);

    /* In the audio band from its first instruction, when asked for and
     * allowed (`THREAD_START_AUDIO`): before it is ever queued. */
    if (audio) {
        thread_enter_audio_band(t);
    }

    /* On the core asked for (`THREAD_START_ON`): between creating and
     * waking, the one moment a home can be set (`thread_create_on`). */
    if (cpu >= 0) {
        t->sched.cpu = (unsigned)cpu;
        t->sched.pinned = true;         /* asked for a core: never moved */
    }

    thread_wake(t);
    return (int)index;
}

/*
 * A thread of `p` that has ended: off the list, its stack given back, and
 * whoever was waiting for it woken with its code.
 */

/*
 * A thread's stack pages below its eager ones, given on touch
 * (`USER_TSTACK_FLOOR`), unmapped and given back as it ends. Under the
 * fill lock, so a first touch on another core of a page here - which only
 * a pointer into this stack could make - is seen before or after.
 */
static void give_back_stack_below(struct process *p, unsigned index)
{
    uintptr_t va = (uintptr_t)USER_TBLOCK(index) + USER_TSTACK_FLOOR;
    uintptr_t end = (uintptr_t)USER_TSTACK_TOP(index) - USER_STACK_PAGES * PAGE_SIZE;
    unsigned long flags = spin_lock(&p->fill_lock);

    for (; va < end; va += PAGE_SIZE) {
        uintptr_t phys = as_page_phys(p->space, va);

        if (phys != 0) {
            (void)as_unmap(p->space, va, 1);
            pmm_free_page(phys_to_virt(phys));
            p->touched_pages--;
        }
    }

    spin_unlock(&p->fill_lock, flags);
}

void process_thread_ended(struct process *p, struct thread *t, int code)
{
    unsigned long flags;
    struct thread *joiner;

    /*
     * **Everything this thread had in the address space first, and the
     * count last** (11 November 2026, `testing.md` 18.764). The count is
     * what `wait_for_siblings` waits on, and the first thread frees the
     * page tables the moment it reads zero. It used to be counted out
     * here before its stack and block were unmapped - so a worker woken by
     * the end of its process could still be walking the tables in
     * `as_unmap`, on its own core, while the first thread freed them on
     * another: a page fault in `reach_pd`. The futex's test is what woke a
     * worker at exactly that moment.
     */
    if (t->tls_page != NULL) {
        (void)as_unmap(p->space, (uintptr_t)USER_TBLOCK(t->index), 1);
        pmm_free_page(t->tls_page);
        t->tls_page = NULL;
    }

    if (t->user_stack_pages != NULL) {
        give_back_stack_below(p, t->index);
        (void)as_unmap(p->space,
                       (uintptr_t)USER_TSTACK_TOP(t->index)
                       - USER_STACK_PAGES * PAGE_SIZE,
                       USER_STACK_PAGES);
        free_pages(t->user_stack_pages, USER_STACK_PAGES);
        t->user_stack_pages = NULL;
    }

    /*
     * **And off the process's tables before it is counted out**, as the
     * first thread goes before it takes them apart (`process_exit`): this
     * core keeps running this thread, in kernel code mapped in both, until
     * it switches away - and between the count and the switch the first
     * thread may already have freed the tables this core's translation
     * would still be describing.
     */
    if (t == thread_current()) {
        as_switch(NULL);
        t->space = NULL;
    }

    flags = spin_lock(&processes_lock);

    /* Left on the list, marked ended: its code is kept until a sibling waits
     * for it, and `alloc_thread` steps over the slot until then. */
    t->exit_code = code;
    t->ended = true;
    p->live_threads--;
    joiner = t->joiner;
    t->joiner = NULL;
    spin_unlock(&processes_lock, flags);

    if (joiner != NULL) {
        thread_wake(joiner);
    }
}

/*
 * Waits for the thread with that index and answers with its code.
 *
 * A thread that has already ended is answered at once - which is the usual
 * way round, since a thread that does a little work finishes before whoever
 * made it gets round to asking. Its slot is handed back here, which is what
 * `ended` was keeping.
 */
/*
 * **A thread of the caller's own process suspended, read and resumed**
 * (`docs/w2.md` part 3).
 *
 * A suspended thread runs none of its process's code. It is held in one
 * place, `process_park_if_suspended`, which every way back to user level
 * passes through - the end of a syscall, an interrupt or a first touch
 * taken from user level, and a new thread's first entry - so a thread
 * blocked in the kernel when it is suspended keeps blocking, and when it is
 * woken it finishes its call and parks before the answer reaches it.
 *
 * So `SUSPEND` waits for one of two things: the thread parked, or blocked
 * and off its processor. A thread running user code on another core is
 * made to take an interrupt there (`hal_cpu_wake`), whose way out parks it;
 * one on this core, or ready and waiting for its turn, gets there at its
 * next interrupt, the timer's at the latest - so the wait spins briefly for
 * the first case and then sleeps a tick at a time, letting a thread of a
 * lower band than the caller's run to where it parks.
 */

/* `thread.suspend`, for every thread. One lock for the system: a suspend
 * is a collector's, a few a second, and never on a hot path. Taken inside
 * `processes_lock` where both are held. */
static struct spinlock suspend_lock = SPINLOCK("suspend");

/* `p`'s thread `index`, or NULL; `processes_lock` is held. Not one that
 * has ended: it has no registers left to read and nothing to stop. */
static struct thread *thread_of(struct process *p, unsigned index)
{
    struct thread *t;

    if (index == 0) {
        t = p->thread;
    } else {
        for (t = p->threads; t != NULL && t->index != index; t = t->sibling) {
        }
    }

    return t != NULL && !t->ended ? t : NULL;
}

long process_thread_suspend(struct process *p, unsigned index)
{
    struct thread *me = thread_current();
    struct thread *t;
    unsigned long flags, held;
    unsigned spins;

    flags = spin_lock(&processes_lock);
    t = thread_of(p, index);

    if (t == NULL || p->killed) {
        spin_unlock(&processes_lock, flags);
        return t == NULL ? SYS_ERR_NO_CHILD : SYS_ERR_DENIED;
    }

    if (t == me) {
        spin_unlock(&processes_lock, flags);
        return SYS_ERR_DENIED;          /* nobody would be left to resume it */
    }

    held = spin_lock(&suspend_lock);
    t->suspend.count++;
    spin_unlock(&suspend_lock, held);
    spin_unlock(&processes_lock, flags);

    for (spins = 0;; spins++) {
        bool off, gone;

        flags = spin_lock(&processes_lock);
        gone = thread_of(p, index) != t || p->killed;
        off = __atomic_load_n(&t->suspend.parked, __ATOMIC_ACQUIRE)
              || (t->state == THREAD_BLOCKED
                  && !__atomic_load_n(&t->on_cpu, __ATOMIC_ACQUIRE));
        spin_unlock(&processes_lock, flags);

        if (gone || off) {
            return 0;               /* an ended thread runs nothing either */
        }

        if (spins == 0 && t->sched.cpu != this_cpu()->index) {
            hal_cpu_wake(t->sched.cpu);
        }

        if (spins < 4096) {
            cpu_relax();
        } else {
            thread_sleep_until(thread_deadline_in(1));
        }
    }
}

long process_thread_regs(struct process *p, unsigned index, uintptr_t out)
{
    struct kosmos_regs regs;
    struct thread *t;
    unsigned long flags;
    bool suspended;

    if (!process_may_write(p, out, sizeof(regs))) {
        return SYS_ERR_FAULT;
    }

    memset(&regs, 0, sizeof(regs));
    flags = spin_lock(&processes_lock);
    t = thread_of(p, index);
    suspended = t != NULL && __atomic_load_n(&t->suspend.count, __ATOMIC_ACQUIRE) > 0;

    if (suspended && t->user_frame != NULL) {
        arch_user_regs(t->user_frame, t->user_frame_kind, &regs);
    }

    spin_unlock(&processes_lock, flags);

    if (t == NULL) {
        return SYS_ERR_NO_CHILD;
    }

    if (!suspended) {
        return SYS_ERR_DENIED;          /* registers that are still moving */
    }

    return user_write(p, out, &regs, sizeof(regs)) ? 0 : SYS_ERR_FAULT;
}

long process_thread_resume(struct process *p, unsigned index)
{
    struct thread *t;
    unsigned long flags, held;
    bool wake = false;
    long result = 0;

    flags = spin_lock(&processes_lock);
    t = thread_of(p, index);

    if (t == NULL) {
        spin_unlock(&processes_lock, flags);
        return SYS_ERR_NO_CHILD;
    }

    held = spin_lock(&suspend_lock);

    if (t->suspend.count == 0) {
        result = SYS_ERR_DENIED;
    } else if (--t->suspend.count == 0 && t->suspend.parked) {
        t->suspend.parked = false;
        wake = true;
    }

    spin_unlock(&suspend_lock, held);
    spin_unlock(&processes_lock, flags);

    /* Woken outside both, as every wake here is: it takes the thread's
     * runqueue lock. */
    if (wake) {
        thread_wake(t);
    }

    return result;
}

bool process_park_if_suspended(void)
{
    struct thread *me = thread_current();
    unsigned long flags;

    if (me == NULL || __atomic_load_n(&me->suspend.count, __ATOMIC_ACQUIRE) == 0) {
        return false;
    }

    flags = spin_lock(&suspend_lock);

    /*
     * Parked and blocked under the lock a resume takes, so a resume either
     * comes first - the count is nought and this does not block - or finds
     * it parked and wakes it. A kill lets it go the same way (`nudge`).
     */
    while (me->suspend.count > 0 && !process_should_die()) {
        me->suspend.parked = true;
        thread_block_and_release(&suspend_lock, flags);
        flags = spin_lock(&suspend_lock);
    }

    me->suspend.parked = false;
    spin_unlock(&suspend_lock, flags);
    return true;
}

int process_thread_wait(struct process *p, unsigned index)
{
    for (;;) {
        unsigned long flags = spin_lock(&processes_lock);
        struct thread **link = &p->threads;
        struct thread *t;
        int code;

        /*
         * **Its process is ending: nothing collected, and no wait.** Looked
         * at under the lock `mark_ending` sets it under, before anything
         * else - so once a process is ending no sibling's slot leaves the
         * list, which is what lets `nudge_all` walk it a thread at a time.
         */
        if (p->killed) {
            spin_unlock(&processes_lock, flags);
            return SYS_ERR_DENIED;
        }

        while (*link != NULL && (*link)->index != index) {
            link = &(*link)->sibling;
        }

        t = *link;

        if (t == NULL) {
            spin_unlock(&processes_lock, flags);
            return SYS_ERR_NO_CHILD;        /* no thread of this process */
        }

        if (t->ended) {
            code = t->exit_code;
            p->collected_ticks += t->ticks;
            *link = t->sibling;
            t->sibling = NULL;
            t->ended = false;               /* the slot is the pool's again */
            spin_unlock(&processes_lock, flags);
            return code;
        }

        if (t->joiner != NULL && t->joiner != thread_current()) {
            spin_unlock(&processes_lock, flags);
            return SYS_ERR_DENIED;          /* somebody is already waiting */
        }

        t->joiner = thread_current();
        thread_block_and_release(&processes_lock, flags);
    }
}

/* The slots of threads that ended and were never waited for, back to the
 * pool: a process that ends takes its zombies with it. */
static void release_ended_threads(struct process *p)
{
    unsigned long flags = spin_lock(&processes_lock);
    struct thread *t = p->threads;

    while (t != NULL) {
        struct thread *next = t->sibling;

        p->collected_ticks += t->ticks;
        t->sibling = NULL;
        t->ended = false;
        t = next;
    }

    p->threads = NULL;
    spin_unlock(&processes_lock, flags);
}

/* Wakes every thread waiting for a child of `parent`: each looks again, and
 * one of them collects it. Under `processes_lock`. */
static void wake_child_waiters(struct process *parent)
{
    struct thread *t;

    for (t = parent->waiters; t != NULL; t = t->child_next) {
        thread_wake(t);
    }
}

/* `parent` has ended: its children are nobody's, and those that had ended
 * already are collected. The same lock. */
static void orphan_children(struct process *parent)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *c = proc(i);

        if (c->in_use && c->parent == parent) {
            c->parent = NULL;
            c->orphan = true;

            if (c->exited) {
                c->in_use = false;
            }
        }
    }
}

/* Takes `t` off `parent`'s waiting threads, if it is there. The same lock. */
static void stop_awaiting(struct process *parent, struct thread *t)
{
    struct thread **link = &parent->waiters;

    while (*link != NULL && *link != t) {
        link = &(*link)->child_next;
    }

    if (*link != NULL) {
        *link = t->child_next;
        t->child_next = NULL;
    }
}

/*
 * **One thread of a process that is ending, out of whatever it waits in**
 * (`threads.md` step 6). Each kind of wait is reached under the lock it
 * blocks with, so the wake lands after its look at `killed` and cannot fall
 * between that look and the block - and only a wait the thread is really
 * in, because a bare wake to a thread queued on an endpoint would be taken
 * for an answer. Every one of them looks at `killed` before blocking again
 * and returns, and the thread leaves on its way back to user level.
 *
 * A thread running at user level needs nothing: the next tick finds it
 * there, and a tick is what bounds a kill already.
 */
static void nudge(struct process *p, struct thread *t)
{
    unsigned long flags;
    struct thread *q;

    /* It ends in the band of whoever ends it. In a lower one of its own it
     * might never run again, and its process would keep what it holds. */
    (void)thread_lend(t, t->id, thread_effective_priority(thread_current()), p);

    /* `killed` is stored before anything below is read
     * (`process_killed_before_wait`). */
    __atomic_thread_fence(__ATOMIC_SEQ_CST);

    /* A line, or an endpoint it watches. */
    irq_nudge(t);

    /* Its process's children, or a sibling it waits for. */
    flags = spin_lock(&processes_lock);

    for (q = p->waiters; q != NULL; q = q->child_next) {
        if (q == t) {
            thread_wake(t);
        }
    }

    for (q = p->threads; q != NULL; q = q->sibling) {
        if (q->joiner == t) {
            thread_wake(t);
        }
    }

    spin_unlock(&processes_lock, flags);

    /* An endpoint's queue: taken off it and told the endpoint is gone. */
    ipc_abort(t);

    /* A futex's bucket: taken off it, so no wake can find a thread that is
     * ending. W1d's hang was this case on an endpoint. */
    if (futex_timed_out(t)) {
        thread_wake(t);
    }

    /* Parked by a suspend: let go, so it can see the kill and end. A
     * suspended thread is never resumed by an ending process. */
    {
        unsigned long held = spin_lock(&suspend_lock);
        bool parked = t->suspend.parked;

        t->suspend.parked = false;
        spin_unlock(&suspend_lock, held);

        if (parked) {
            thread_wake(t);
        }
    }

    /* A sleep, ended the way the timer ends one - early, which every wait
     * with a deadline already has to allow for. */
    if (t->state == THREAD_BLOCKED && t->wake_at != 0) {
        ipc_timed_out(t);
        thread_wake(t);
    }
}

/*
 * Every thread of `p` but `except`, nudged. Found one at a time under the
 * lock and nudged outside it, because a nudge takes other locks; the list
 * cannot lose a thread in between, since a process that is ending collects
 * no ended sibling (`process_thread_wait`) and an ended one stays listed.
 */
static void nudge_all(struct process *p, struct thread *except)
{
    unsigned n;

    for (n = 0;; n++) {
        unsigned long flags = spin_lock(&processes_lock);
        struct thread *t;
        unsigned k = 0;
        bool past, skip;

        if (n == 0) {
            t = p->thread;
        } else {
            for (t = p->threads; t != NULL && ++k < n; t = t->sibling) {
            }
        }

        past = (n > 0 && t == NULL) || !p->killed;
        skip = (t == NULL || t == except || t->ended);
        spin_unlock(&processes_lock, flags);

        if (past) {
            return;
        }

        if (!skip) {
            nudge(p, t);
        }
    }
}

/*
 * `p` is ending, with `code` unless something ended it first. Returns the
 * code it ends with, which is the first one given.
 */
static int mark_ending_locked(struct process *p, int code)
{
    if (!p->ending) {
        p->ending = true;
        p->end_code = code;
    }

    p->killed = true;
    return p->end_code;
}

static int mark_ending(struct process *p, int code)
{
    unsigned long flags = spin_lock(&processes_lock);

    code = mark_ending_locked(p, code);
    spin_unlock(&processes_lock, flags);
    return code;
}

/*
 * The first thread's wait for the others to leave, before a byte of what
 * they run on is freed.
 *
 * **Told, and told again.** Until 25 September nothing told them: a worker
 * that faulted called `process_exit`, which waited here for the first
 * thread - off running its program, never told - and after five seconds
 * panicked, "a thread would not leave". Any program with a thread that
 * faulted could stop the machine. Now every sibling is nudged each time
 * round, a tick apart, so a nudge that met one between its look and its
 * block is simply made again.
 *
 * **And never a panic.** A thread that still does not leave is a kernel bug
 * - a wait that does not look at `killed` - and it is said once, with the
 * process's name, while this goes on waiting. A process that will not end
 * is a bug report; a kernel that stops is every program's.
 */
static void wait_for_siblings(struct process *p)
{
    unsigned long start = hal_ticks();
    bool said = false;

    while (p->live_threads > 0) {
        nudge_all(p, thread_current());

        if (!said && hal_ticks() - start > 5UL * TICK_HZ) {
            kputs("process ");
            kputu((unsigned long)p->id);
            kputs(" (");
            kputs(p->name[0] != '\0' ? p->name : "?");
            kputs("): a thread has not left after five seconds; still waiting\n");
            said = true;
        }

        thread_sleep_until(thread_deadline_in(1));
    }
}

/*
 * Whether `len` bytes starting at `header` begin an image.
 *
 * The header is checked rather than trusted, even for the image built
 * alongside the kernel. A loader that assumes its input is well formed is a
 * loader that will be wrong exactly once - and images come off a disk now
 * (`docs/elf.md`).
 *
 * `rx_bytes > len` is the one that matters now the read-only half is mapped
 * rather than copied. `rx_pages > pages` only said the half fits in the
 * image *rounded up to a page*, which was enough while the tail of that page
 * was zeroed on the way in. Mapping in place has no such moment: an 80-byte
 * blob whose header claims a 4096-byte read-only half would have the rest
 * of the page - whatever the linker put after it - readable by the process.
 * So the half has to be bytes the image actually has.
 */
bool process_image_ok(const void *header, size_t len)
{
    const uint64_t *h = header;
    size_t rx_bytes;

    if (h == NULL || len < USER_IMAGE_HEADER || h[0] != USER_IMAGE_MAGIC) {
        return false;
    }

    /*
     * **And it fits the gigabyte it has** (`USER_IMAGE_MAX`). The heap sits
     * right above, so a longer image would map its pages over the heap's
     * addresses. Only the Lua that plans an ELF checked this, and an image
     * reaches `SYS_SPAWN_IMAGE` from a region its caller filled - so the
     * kernel says no itself, rather than trusting the caller to have asked.
     */
    if (len > USER_IMAGE_MAX) {
        return false;
    }

    rx_bytes = (size_t)h[1];

    return (rx_bytes & PAGE_MASK) == 0 && rx_bytes != 0 && rx_bytes <= len;
}

/*
 * Page `i` of an image: the system's, one run in `.rodata`, or the kernel's
 * copy of a region, in pages of its own (`SYS_SPAWN_IMAGE`).
 */
static const char *image_page(const void *image, struct memobj *obj, size_t i)
{
    if (obj != NULL) {
        return memobj_page(obj, i);
    }

    return (const char *)image + i * PAGE_SIZE;
}

/*
 * The one way a process is made, from either kind of image: `image` for
 * the system's, or `obj` for a copy the kernel made of a region - exactly
 * one of them.
 */
static struct process *create(const char *name, const void *image,
                              struct memobj *obj, size_t len,
                              unsigned long arg)
{
    struct process *p = alloc_process();   /* zeroed and claimed */
    const uint64_t *header;
    size_t pages = (len + PAGE_SIZE - 1) / PAGE_SIZE;
    size_t rx_bytes;
    size_t rx_pages;
    size_t i;

    if (p == NULL) {
        return NULL;                        /* no slot, so none to give back */
    }

    captable_init(&p->caps);

    if (pages == 0 || (image == NULL) == (obj == NULL)
        || (obj != NULL && pages > obj->pages)) {
        return give_back(p);
    }

    header = (const uint64_t *)image_page(image, obj, 0);

    if (!process_image_ok(header, len)) {
        return give_back(p);
    }

    rx_bytes = (size_t)header[1];
    rx_pages = rx_bytes / PAGE_SIZE;

    /*
     * The read-only half is mapped where it lies; only the writable half is
     * copied.
     *
     * **This is the same physical memory in every process.** There is one
     * userland image, so `.text`, `.rodata` - the code, the fonts, the icons
     * and the Lua source of every program - was 2.8 MB copied per process,
     * sixteen times, and no process could tell the difference because none
     * of them can write a byte of it. A second mapping of the kernel's own
     * pages at `USER_TEXT_VA`, read-only and executable to the process,
     * costs nothing and is exactly as isolated: the permissions live in the
     * *mapping*, and every process has its own.
     *
     * The comment that stood here said the opposite - that the image's pages
     * are the kernel's alone, and giving them user permissions would give
     * them to everything at once. That is true of the *identity* map, which
     * is shared, and this does not touch it. `USER_TEXT_VA` is above RAM on
     * both boards, in a slot of the top-level table the kernel never uses,
     * so the tables built here belong to this address space alone.
     *
     * **And the alias is safe because both mappings carry the same memory
     * attributes**, not because they carry the same permissions. Different
     * permissions for the same physical page are the entire point. What
     * both architectures forbid is two mappings that disagree about
     * *cacheability* - ARM's rule is about Normal, inner-shareable,
     * write-back memory and x86's is about the PAT and MTRR types, and they
     * amount to the same requirement. Both mappings here are ordinary
     * write-back memory, so both are satisfied.
     *
     * The writable half is still copied, and has to be: two processes from
     * one image must not share their globals.
     */
    if (image != NULL && ((uintptr_t)image & PAGE_MASK) != 0) {
        /*
         * Refused rather than rounded down, and rather than silently copying
         * instead. An image mapped from an unaligned address maps whatever
         * precedes it, which is a process running on somebody else's bytes -
         * a failure that would look like anything except its cause.
         * `bin2c.py` aligns what it generates; a loader that arrives later
         * has to align its buffer, and this is where it will find that out.
         */
        return give_back(p);
    }


    p->space = as_create();
    if (p->space == NULL) {
        return give_back(p);
    }

    /*
     * **The writable half, the heap and the stack are not made here.** Each
     * page is given the first time the process touches it, a copy of the
     * image's page or zeroes (`process_fill`), so what a process holds is
     * what it has used. All that is recorded is where they are.
     */
    p->image_page_count = pages - rx_pages;
    p->rw_va = USER_TEXT_VA + rx_bytes;
    p->touched_pages = 0;

    /*
     * One mapping made now, the code: read only and executable. Everything
     * else is writable and never executable, and is mapped as it is touched.
     * A page is executable by exactly one exception level and writable by at
     * most one purpose.
     */
    /*
     * `image` is the userland blob the build linked in - a symbol in
     * `.rodata`, identity mapped, so its address already is its physical
     * address - while everything else mapped here came from the page
     * allocator and lives in the window. `virt_to_phys` answers for both,
     * which is why `mmu.h` makes it total over kernel pointers rather than
     * leaving each caller to know which kind it is holding.
     */
    if (image != NULL) {
        if (as_map(p->space, USER_TEXT_VA, virt_to_phys(image),
                   rx_pages, MAP_USER_RX) != AS_OK) {
            goto fail;
        }
    } else {
        /* The kernel's copy: its pages, one at a time, and no process holds
         * a capability to it, so nothing can map them writable. */
        for (i = 0; i < rx_pages; i++) {
            if (as_map(p->space, USER_TEXT_VA + i * PAGE_SIZE,
                       virt_to_phys(memobj_page(obj, i)), 1,
                       MAP_USER_RX) != AS_OK) {
                goto fail;
            }
        }
    }

    p->next_map     = USER_MAP_VA;
    p->spans        = NULL;
    p->next_reserve = USER_RESERVE_VA;
    p->committed_pages = 0;
    p->shares       = NULL;
    p->mapped_pages = 0;

    /*
     * `in_use` is already true - `alloc_process` set it when it claimed the
     * slot - and this says so rather than setting it again, because a reader
     * finding it set here would reasonably conclude the claim happens at
     * this line and that the window above is open.
     */
    p->exited = false;
    memset(&p->death, 0, sizeof p->death);

    /* The id under the pool's lock, for the reason the thread id is: two
     * cores creating a process at once would otherwise be handed the same
     * one, and an id is what `procs` and `kill` name a process by. */
    {
        unsigned long idflags = spin_lock(&processes_lock);

        p->id = next_id++;
        spin_unlock(&processes_lock, idflags);
    }
    p->arg = arg;
    p->image = image;
    p->image_len = len;

    /* Held for as long as this process is, and let go in `release_memory`
     * after its address space is gone, never while anything maps it. */
    if (obj != NULL) {
        memobj_ref(obj);
        p->image_obj = obj;
    }

    for (i = 0; i + 1 < PROCESS_NAME_MAX && name[i] != '\0'; i++) {
        p->name[i] = name[i];
    }
    p->name[i] = '\0';

    /* Not inherited, unlike the name: a child runs the image until it says
     * otherwise, and a runner that has not yet been told which file it runs
     * is not its parent's file. */
    p->from[0] = '\0';

    p->thread = thread_create_suspended(p->name, process_main, p);

    if (p->thread == NULL) {
        goto fail;
    }

    /* Its capabilities are the process's, from before it first runs. */
    p->thread->caps = &p->caps;
    p->thread->index = 0;
    p->starting = NULL;

    /* And its own block, as every thread has: slot zero's, the first
     * thread's stack being where it always was. */
    if (!give_thread_a_block(p, p->thread, 0)) {
        goto fail;
    }

    return p;

fail:
    /* Nothing has run, so none of its own memory was touched and there is
     * none to give back: only the tables. */
    as_destroy(p->space);

    if (p->image_obj != NULL) {
        memobj_unref(p->image_obj);
        p->image_obj = NULL;
    }

    return give_back(p);
}

struct process *process_create(const char *name, const void *image,
                               size_t len, unsigned long arg)
{
    return create(name, image, NULL, len, arg);
}

struct process *process_spawn(struct process *parent, unsigned long arg)
{
    struct process *child;

    if (parent == NULL || (parent->image == NULL && parent->image_obj == NULL)) {
        return NULL;
    }

    /* From the image the parent was made from - the system's, or the
     * kernel's copy of a file's, which the child holds as well. */
    child = create(parent->name, parent->image, parent->image_obj,
                   parent->image_len, arg);

    if (child != NULL) {
        child->parent = parent;
        child->parent_id = parent->id;
    }

    return child;
}

struct process *process_spawn_image(struct process *parent,
                                    struct memobj *region, size_t len,
                                    unsigned long arg, bool *not_image)
{
    size_t pages = (len + PAGE_SIZE - 1) / PAGE_SIZE;
    struct memobj *copy;
    struct process *child;
    size_t i;

    *not_image = false;

    if (region == NULL || len < USER_IMAGE_HEADER || pages > region->pages) {
        *not_image = true;
        return NULL;
    }

    copy = memobj_create(pages, false, false);

    if (copy == NULL) {
        return NULL;
    }

    for (i = 0; i < pages; i++) {
        memcpy(memobj_page(copy, i), memobj_page(region, i), PAGE_SIZE);
    }

    /* Past the image's end, in its last page, is whatever the region held:
     * not the image's, so not the child's. */
    if ((len & PAGE_MASK) != 0) {
        memset((char *)memobj_page(copy, pages - 1) + (len & PAGE_MASK), 0,
               PAGE_SIZE - (len & PAGE_MASK));
    }

    /* Checked on the copy, after the copy: what the region says now is not
     * what the child will run, and only the copy is. */
    if (!process_image_ok(memobj_page(copy, 0), len)) {
        memobj_unref(copy);
        *not_image = true;
        return NULL;
    }

    child = create(parent != NULL ? parent->name : "image", NULL, copy, len, arg);

    /* The create's own reference; a child holds one of its own. */
    memobj_unref(copy);

    if (child != NULL && parent != NULL) {
        child->parent = parent;
        child->parent_id = parent->id;
    }

    return child;
}

int process_wait(struct process *parent, unsigned *id, int *code,
                 struct process_death *death, bool nonblocking)
{
    unsigned i;

    if (parent == NULL) {
        return -1;
    }

    for (;;) {
        bool any = false;
        unsigned long flags = spin_lock(&processes_lock);

        stop_awaiting(parent, thread_current());

        /* The waiting thread's own process is ending (`threads.md` step 6):
         * it leaves on its way back to user level, and the children are
         * init's to collect. */
        if (process_should_die()) {
            spin_unlock(&processes_lock, flags);
            return -1;
        }

        for (i = 0; i < procs_made(); i++) {
            struct process *c = proc(i);

            if (!c->in_use || c->parent != parent) {
                continue;
            }

            if (c->exited) {
                if (id != NULL) {
                    *id = c->id;
                }

                if (code != NULL) {
                    *code = c->exit_code;
                }

                if (death != NULL) {
                    *death = c->death;
                }

                /* Reaped here, so a supervisor looping on wait does not have
                 * to remember to, and so the same child is not reported
                 * twice - under the lock `exited` was published under,
                 * which is what makes the slot this frees one that nothing
                 * is still writing to. */
                c->in_use = false;
                spin_unlock(&processes_lock, flags);
                return 0;
            }

            any = true;
        }

        if (!any) {
            spin_unlock(&processes_lock, flags);
            return -1;      /* nothing left to wait for */
        }

        /*
         * Park until a child ends. The thread joins the parent's list, so
         * process_exit knows whom to wake; without it this would have to poll, and a
         * supervisor that polls is a supervisor that burns a core doing
         * nothing.
         */
        /* Asked not to block, and nothing has exited yet. Nought children
         * *ready*, which is a different answer from no children at all and
         * has to be distinguishable: a caller draining zombies must be able
         * to stop without being told its children have gone. */
        if (nonblocking) {
            spin_unlock(&processes_lock, flags);
            return -2;
        }

        /*
         * **Findable and blocked before the lock is let go**, which is the
         * whole of the fix and the same one IPC needed.
         *
         * This set `waiter` and called `thread_block` with nothing held. On
         * one core that was safe: a child cannot run between the scan above
         * and the block. On two it can, and there are two ways to lose the
         * wake - the child ends on another core after the scan and finds no
         * waiter yet, or finds the waiter and wakes a thread that has not
         * blocked yet, which `thread_wake` ignores. Either way the parent
         * sleeps for ever beside an exited child, and the shell's `sys.wait`
         * after every foreground command is this call.
         *
         * `process_exit` publishes and wakes under `processes_lock`, so it
         * either ran before the scan above - which then found the child - or
         * runs after this thread is blocked and named, where its wake
         * sticks. `thread_block_and_release` lets go of the lock at the one
         * instant that is true, and why that instant may come before the
         * switch rather than after it is written above it in `thread.c`.
         */
        thread_current()->child_next = parent->waiters;
        parent->waiters = thread_current();
        thread_block_and_release(&processes_lock, flags);
    }
}

void process_grant_console(struct process *p)
{
    if (p != NULL) {
        p->owns_console = true;

        /*
         * **Not** promoted to SCHED_PRIO_INPUT, and the reason is worth
         * keeping.
         *
         * It looks right: the console owner is the one process allowed to
         * read the keyboard and the pointer, so it is what every keystroke
         * waits on, and priority following capability rather than being
         * asked for is the shape the rest of this system has. Nothing can
         * promote itself; it can only be handed something that comes with a
         * promotion.
         *
         * It was tried and it starves the machine. The console owner is not
         * only the input reader - it is also the *output* path, and every
         * program that prints asks it to. At the top band it outranks
         * everything it is serving, and strict priority means the things it
         * serves never run. `thread: three threads interleave` failed
         * within a minute of the change, which is the fairness property
         * that test exists to hold.
         *
         * **Priority inheritance is the answer, and it exists now.** A server runs
         * at the band of whoever is blocked waiting for it - `thread_inherit`,
         * called from `ipc_call` and `ipc_receive`, given back in `ipc_reply`.
         * So the console does not need promoting: it sits at NORMAL and
         * *becomes* urgent for exactly as long as something urgent is waiting
         * on it, and goes back to being ordinary the moment it answers.
         *
         * Which is why this promotion is not merely disabled but wrong. A
         * band says "this thread is always important". Inheritance says "it
         * is as important as whoever needs it", and for a server that is
         * both the input path and the print path, only the second is true.
         */
    }
}

void process_grant_procctl(struct process *p)
{
    if (p != NULL) {
        p->owns_procctl = true;
    }
}

/*
 * Hardware. See `SPAWN_DEVICES` for what this is and why a driver does not
 * get it - it is the authority to *mint* a device capability, not the
 * capability itself.
 *
 * **And the display band**, as the audio server and the compositor are
 * given it: a driver is on a deadline the hardware sets. At NORMAL a busy
 * desktop held the USB driver off its core for tens of milliseconds, and on
 * 24 September QEMU's xHCI dropped the camera's Transfer Events and the
 * C920's picture froze (`usb.md` §11); on the ThinkPad the same driver is
 * the USB mouse, which `sched.h` would put higher still. Diego: "Do 6i yes"
 * (`roadmap.md` 6i). Not INPUT, for `process_grant_audio`'s reason below:
 * a band that high is safe only while the thread blocks, and nothing yet
 * enforces that it does. At DISPLAY a driver that spins shares its core
 * with the compositor rather than taking it.
 */
void process_grant_devices(struct process *p)
{
    if (p != NULL) {
        p->owns_devices = true;
        thread_set_priority(p->thread, SCHED_PRIO_DISPLAY);
    }
}

/*
 * The right to play sound.
 *
 * Nothing is mapped and nothing is reserved: unlike the screen there are no
 * pages to hand over, because samples go through a syscall rather than into
 * a shared buffer. Which is a deliberate difference and not an oversight -
 * a period is a kilobyte and arrives every five milliseconds, so the copy
 * is cheap and the alternative is a shared ring that two sides have to
 * agree about under a deadline.
 *
 * False when the board has no sound device, so that a process asking for
 * audio on a machine without any finds out at spawn rather than at the
 * first silent `beep`.
 */
bool process_grant_audio(struct process *p)
{
    if (p == NULL || !hal_snd_present()) {
        return false;
    }

    p->owns_audio = true;

    /*
     * **Promoted to the display band, and it took three tries to earn it.**
     *
     * First refusal: the server spun, so a DISPLAY-band spinner starved the
     * clients that had real work to do before they could play anything. The
     * note here said a spinning server is the wrong shape and no band fixes
     * it, and that was right.
     *
     * Second: the spin became a sleep, and priority inheritance made the
     * question look moot - `ipc_call` lifts a server to its caller's band
     * for as long as the caller waits, so the server *became* urgent
     * whenever anybody needed it and was ordinary otherwise, which is
     * strictly better than a fixed band.
     *
     * Third, and the reason this is here now: **the samples stopped
     * travelling as messages.** A client writes into a shared ring and calls
     * nothing, so there is no call to inherit from - and the mechanism that
     * had been quietly holding this server up disappeared along with the
     * copying. That is a real cost of `CLAUDE.md`'s "control by message,
     * data by shared memory", and it is worth naming: inheritance only
     * works on a path somebody is blocked on, so the moment a data path
     * stops blocking, whatever was riding on it needs saying out loud.
     *
     * A band is honest here in a way it was not for the console. The console
     * is both the input path and the print path, so "always urgent" is true
     * of half its job and false of the other half. This server has one job,
     * it arrives every 5.8 milliseconds whether anybody asks or not, and the
     * work is bounded: mix at most a device-queue's worth of periods, then
     * block. A thread that cannot run long cannot starve anybody, which is
     * what made the first refusal true and makes this safe.
     *
     * **The input band, and the display band was measured to be wrong.**
     *
     * Equal priority is round robin, and this system's quantum is a tenth
     * of a second. So a server sharing a band with the program feeding it
     * can wait up to 100 ms for its turn - against a device holding 23 ms
     * of sound. That is the argument, and it is a structural one rather
     * than a measured one: moving this from the display band to here did
     * not change the underrun count, and the 106 ms stall that first
     * suggested it turned out to be teardown - unmapping a region and
     * dropping a capability, once, after the sound had stopped - measured
     * by a probe that ran after `close` instead of during play. During play
     * the worst gap is 24 ms, which is the device's whole buffer and a
     * different problem.
     *
     * It stays because the hazard is real even though it was not what was
     * being seen: a periodic server that round-robins with its own client
     * at a tenth of a second is one slow client away from a gap, and
     * nothing else in the design prevents it.
     *
     * That is also what priority inheritance had been hiding. A server
     * lifted by `ipc_call` does not wait for a turn, it *preempts* - the
     * caller's band arrives with the call. Take the calls away and equal
     * priority is not "as urgent as its client", it is "after its client,
     * for up to a quantum".
     *
     * **The display band, not the input band, and that was tried the hard
     * way.** Above its clients is the tidier argument and it was put at
     * `SCHED_PRIO_INPUT` for an afternoon. Then `refill` stopped blocking -
     * a separate bug, in Lua, in this same change - and a spin at the top
     * of a strict-priority scheduler took the desktop with it: the whole
     * user interface stopped responding while anything played.
     *
     * The lesson is not "the band was wrong". It is that **the safety of a
     * high band rests entirely on the thread blocking**, and that is a
     * property of code somebody can break in a different file. The display
     * band leaves the compositor able to fight back, which for a bug of
     * that shape is the difference between bad audio and no machine.
     *
     * Above the clients remains the right answer once there is something
     * enforcing the bound rather than a promise. A budget the scheduler
     * checks would be that; there is not one yet.
     *
     * The remaining discomfort is honest: a 100 ms quantum is a long time
     * for anything, and a band is being used to work around it. Bands are
     * the right answer for a periodic deadline; the quantum is a separate
     * question and `sched_prio.c` says it is a variable so that it can be
     * asked.
     *
     * **And then there was one** (28 September 2026, `roadmap.md` 4i step
     * c): the audio band, above the display band, with the budget this
     * waited for - a thread there that runs too long without sleeping
     * drops back (`sched.h`). So nothing is promoted here any more. The
     * device is one grant and the band another, `SPAWN_AUDIO_BAND`, and the
     * server's thread asks for the band itself, as a program's sound thread
     * does. This grant used to raise whoever held the device to DISPLAY -
     * init, and the window manager and the Deskbar, which declared `needs
     * audio` to reach the Mixer's numbers they read as clients anyway.
     */
    return true;
}

/* The right to see where every processor is (`SPAWN_PROFILE`, `profile.c`). */
void process_grant_profile(struct process *p)
{
    if (p != NULL) {
        p->owns_profile = true;
    }
}

/* Keys and the pointer, with no hardware and no band (`SPAWN_INPUT`). */
void process_grant_input(struct process *p)
{
    if (p != NULL) {
        p->owns_input = true;
    }
}

/* Waking the network stack, with no hardware and no band (`SPAWN_WIRE`). */
/* Setting the wall clock (`SPAWN_CLOCK`). */
void process_grant_clock(struct process *p)
{
    if (p != NULL) {
        p->owns_clock = true;
    }
}

void process_grant_wire(struct process *p)
{
    if (p != NULL) {
        p->owns_wire = true;
    }
}

/*
 * The right to put a thread in the audio band (`SPAWN_AUDIO_BAND`,
 * `sched.h`). Nothing moves until a thread asks.
 */
void process_grant_audio_band(struct process *p)
{
    if (p != NULL) {
        p->owns_audio_band = true;
    }
}

/*
 * Wake whoever holds the sound device, because the device asked.
 *
 * Called from the interrupt path. There is exactly one such process - that
 * is what `SPAWN_AUDIO` means and what makes per-application volume possible
 * - so there is no search to do beyond finding it, and no ambiguity about
 * who to wake.
 *
 * **This is what an interrupt is for.** The server was blocking with a
 * deadline and being woken by the timer, which is a poll wearing a
 * different hat: it asked the device whether it wanted anything at a rate
 * somebody had picked. Now the device says so, and the deadline it still
 * carries is a backstop rather than the mechanism.
 *
 * Only a thread that is *waiting* is touched. Waking a running thread is
 * meaningless, and waking one blocked on something else - a reply it is
 * owed, a child it is waiting for - would be a bug that presents as a
 * server returning from a call nobody answered.
 */
void process_wake_audio(void)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *p = proc(i);

        if (p->in_use && p->owns_audio && p->thread != NULL
            && p->thread->state == THREAD_BLOCKED
            && p->thread->wake_at != 0) {
            /*
             * `wake_at` is the giveaway that this is the timed wait in
             * `ipc_receive`, and clearing it before waking is what makes the
             * receive report "nothing arrived" rather than believing a
             * message came - `ipc_timed_out` does the unlinking that goes
             * with it.
             */
            p->thread->wake_at = 0;
            ipc_timed_out(p->thread);
            futex_timed_out(p->thread);
            thread_wake(p->thread);

            /*
             * **Every holder, not the first**, for the reason
             * `process_wake_net` sets out at length: init holds every grant
             * it passes on and comes first in this table, so stopping at the
             * first one woke init and left the server that wanted the wake
             * asleep until its own deadline.
             */
        }
    }
}

/*
 * **The disk, started once.** `hal_blk_init` starts the controller - an NVMe
 * drive reset and given new queues, or a virtio device taken back to status 0
 * and brought up again - and it was called for every `SYS_DISK_INFO` and
 * every grant: every `sys.disk()` anybody made, including the one the disk
 * server makes each time `/home/.super` is read, and the one This Machine
 * makes as it opens. QEMU's trace counted the NVMe controller started ten
 * times in a boot that ran `diskinfo` three times, and a virtio disk walked
 * through its whole start again for each; on x86 every NVMe start also spent
 * one of four MSI vectors and a mapping. It worked for as long as nothing was
 * in flight when it happened, which was all anything had tested.
 *
 * So `kmain` starts it here, beside sound, while it is the only thing running
 * - no other thread, no other processor started, no process - and what it
 * answered is kept. Nothing writes these afterwards, which is why reading
 * them takes no lock.
 */
static struct blkdev kept_disk;
static bool kept_disk_found;

void process_disk_start(void)
{
    kept_disk_found = hal_blk_init(&kept_disk);
}

bool process_disk(struct blkdev *out)
{
    if (!kept_disk_found) {
        return false;
    }

    if (out != NULL) {
        *out = kept_disk;
    }

    return true;
}

bool process_grant_disk(struct process *p)
{
    if (p == NULL || !process_disk(NULL)) {
        return false;
    }

    p->owns_disk = true;
    return true;
}

/*
 * The network.
 *
 * `hal_net_init` was already called at boot - the card needs its receive
 * buffers before the first frame arrives, not when somebody first asks - so
 * this only records who may use it. Asking the HAL again would re-run the
 * handshake on a device that is already running, which is a reset with
 * frames in flight.
 *
 * **It does not ask whether there is a card**, and did until 22 September.
 * The grant says *who holds the network*, and the kernel's part in that is
 * making sure it is one process; whether this machine has a card the kernel
 * can see is a different question, and `SYS_NET_INFO` is where it is asked
 * and answered. A machine whose network arrives on a USB Ethernet adapter
 * has no card here and one stack all the same (`usb.md` 7d) - and it needs
 * this flag, because `process_wake_net` finds the stack by it. Without the
 * change a frame taken off a USB adapter woke nobody, and a ping over it
 * came back in the stack's receive deadline, 104 ms, rather than the
 * network's.
 *
 * Nothing is reachable that was not: every syscall behind this flag asks
 * `hal_net_present` for itself and answers a machine with no card honestly.
 */
bool process_grant_net(struct process *p)
{
    if (p == NULL) {
        return false;
    }

    p->owns_net = true;
    return true;
}

/*
 * Wake whoever holds the network, because a frame arrived.
 *
 * The same shape as `process_wake_audio` next door, down to the `wake_at`
 * check that says this is the timed wait in `ipc_receive` rather than a
 * thread blocked on something it is owed.
 *
 * **Every one of them, not the first**, and that correction is worth the
 * paragraph. This said "there is exactly one such process - that is what
 * `SPAWN_NET` means", and there is not: a process can only pass on a grant
 * it holds, so **init holds it too**, and init comes first in this table. So
 * the wake went to init, which was blocked in its own timed receive and had
 * nothing to do with the frame, and the stack was left to find out when its
 * deadline came round.
 *
 * It cost 100 milliseconds on every round trip and nobody noticed, because
 * it looks exactly like a network that is slow: a ping over the kernel's own
 * virtio card came back in 103 ms, and with the stack's deadline shortened
 * by hand it came back in 6. Found on 22 September, in the USB Ethernet work
 * (`usb.md` 7d), by a wake that was added for a driver in userland and
 * changed nothing at all.
 *
 * Waking the others costs each of them one pass of a loop they were about to
 * make anyway. Waking the wrong one costs every packet a tenth of a second.
 *
 * Without any of it the stack has to come back and ask, which is a poll
 * wearing a different hat: it would look at the card at a rate somebody
 * picked, and the round-trip time it reported would be that rate rather than
 * the network's - which is precisely what it did.
 */
unsigned process_wake_net(void)
{
    unsigned i, woke = 0;

    for (i = 0; i < procs_made(); i++) {
        struct process *p = proc(i);

        if (p->in_use && p->owns_net && p->thread != NULL
            && p->thread->state == THREAD_BLOCKED
            && p->thread->wake_at != 0) {
            p->thread->wake_at = 0;
            ipc_timed_out(p->thread);
            futex_timed_out(p->thread);
            thread_wake(p->thread);
            woke++;
        }
    }

    return woke;
}

bool process_grant_screen(struct process *p)
{
    struct fb fb;
    size_t bytes;
    size_t pages;

    if (p == NULL || !screen_get(&fb)) {
        return false;
    }

    /*
     * The same physical pages the board is scanning out, mapped a second
     * time into this process. Not a copy: a linear framebuffer's whole
     * value is that a store lands on the screen with nothing in between,
     * and a copy would need three megabytes somewhere and a flush after
     * every frame.
     *
     * **`fb.phys`, not `fb.pixels`.** They are the same number on a board
     * whose framebuffer is in RAM and are not on a board whose firmware
     * provided one; `struct fb` has the whole account.
     *
     * Rounded up from pitch * height rather than from width * height * 4,
     * because the pitch is padded and the last row runs to the end of its
     * stride. Getting this wrong leaves the bottom row unmapped, and the
     * fault would arrive on whatever happened to draw near the bottom of
     * the screen rather than at the mapping.
     */
    bytes = (size_t)fb.pitch * fb.height;
    pages = (bytes + PAGE_SIZE - 1) / PAGE_SIZE;

    /*
     * **A screen too large for its window is refused, and said.**
     *
     * The window was sixteen megabytes and nothing checked: a 3440x1440
     * framebuffer is 18.9, so the mapping ran past it and into
     * `USER_MAP_VA`, where the next surface the compositor asked for was
     * mapped over the bottom of the screen. The desktop drew its top three
     * quarters and the kernel's console showed through the rest, and
     * nothing anywhere said why (`USER_SCREEN_MAX`).
     *
     * A machine with no screen is a supported way to run, so this is a
     * refusal rather than a panic - and it is printed, because a desktop
     * that does not start is a question somebody will have to answer.
     */
    if (bytes > USER_SCREEN_MAX) {
        kputs("screen: this display needs more of a process's address space "
              "than the window for it holds; not handed over\n");
        return false;
    }

    /*
     * **`MAP_USER_FB`, not `MAP_USER_RW`**, and the difference is the
     * memory type rather than the permissions.
     *
     * These are the same physical pages the kernel mapped write-combining,
     * and a second mapping of them does not inherit that: the type lives in
     * the page table entry, so two mappings of one framebuffer can disagree
     * about it. This one did, and on a machine with a real cache it meant
     * the console was quick and the desktop was unusable - the console
     * draws through the kernel's mapping and the compositor through this
     * one. `arch/x86_64/mmu.h` has the account and the assertion that stops
     * the two drifting apart again.
     */
    if (as_map(p->space, USER_SCREEN_VA, fb.phys,
               pages, MAP_USER_FB) != AS_OK) {
        return false;
    }

    /*
     * **Read back, because "the constant is right" and "this call used it"
     * are two claims and only one of them was ever true.**
     *
     * `arch/` asserts at compile time that `MAP_USER_FB` carries the
     * framebuffer's memory type. That says nothing about whether this line
     * passed it - which is precisely the mistake that happened, and it went
     * unnoticed for as long as it did because every suite here runs under
     * an emulator that models no cache and so cannot tell the two types
     * apart. So the entry the mapping actually produced is asked.
     *
     * It reports rather than refusing. A desktop drawing through the wrong
     * memory type works and is slow, and a machine that says so on its own
     * boot log is worth much more than one that will not start.
     */
    {
        const uint64_t *entry = as_page_entry(p->space, USER_SCREEN_VA);

        if (entry == NULL || !mmu_entry_matches_framebuffer(*entry)) {
            kputs("screen: the compositor's mapping does not carry the "
                  "framebuffer's memory type; the desktop will be slow\n");
        }
    }

    p->owns_screen = true;

    /*
     * The compositor is what the eye is waiting for, so it outranks ordinary
     * work and is outranked by input. Same argument as the console: whoever
     * was handed the screen is the one drawing it, and nothing else needs to
     * be asked.
     */
    thread_set_priority(p->thread, SCHED_PRIO_DISPLAY);
    return true;
}

/*
 * Ends a child.
 *
 * Marks and unblocks; the process dies on its own next entry into the
 * kernel. It cannot be torn down from here, because the teardown ends with
 * the thread that performs it and this is not that thread - `process_exit`
 * says so with a panic rather than behaving like cleanup and acting like
 * suicide.
 */
/* Ends process `id` in slot `c`, for whoever may. Looked at under the lock,
 * since an orphan's slot may be another process's the moment it ends. */
static void end_child(struct process *c, unsigned id)
{
    unsigned long flags = spin_lock(&processes_lock);
    bool there = c->in_use && c->id == id && !c->exited;

    if (there) {
        (void)mark_ending_locked(c, -1);
    }

    spin_unlock(&processes_lock, flags);

    if (!there) {
        return;                     /* already gone; nothing to do */
    }

    /*
     * A thread that is waiting is not running, so it cannot notice the
     * mark. Nudging it here is what makes the kill take effect on a
     * process that is not spinning - it resumes, its wait fails, and the
     * check on the way back to user level ends it. **Every thread**,
     * since `threads.md` step 6: the first one alone left a worker
     * asleep in a process that was ending.
     */
    nudge_all(c, NULL);
}

/*
 * The same, for a process that holds SPAWN_PROCCTL.
 *
 * Written as its own function rather than as a NULL parent, because a NULL
 * parent already means something here - a process init did not start - and
 * a flag that turns a safety check off is the kind of parameter that gets
 * passed by accident. Two names, one of which no ordinary caller has.
 *
 * init itself is refused. Ending it ends the system, and doing that by
 * clicking a row in a task manager is not a power worth having; the machine
 * has a reset for that.
 */
int process_kill_any(unsigned id)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *c = proc(i);

        if (!c->in_use || c->id != id) {
            continue;
        }

        if (c->parent == NULL && !c->orphan) {
            return -1;              /* init, or something init did not start */
        }

        end_child(c, id);
        return 0;
    }

    return -1;
}

int process_set_game(struct process *parent, unsigned id, bool on)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *c = proc(i);
        unsigned long flags;
        struct thread *t;

        if (!c->in_use || c->parent != parent || c->id != id || c->exited) {
            continue;
        }

        /*
         * The process's flag for the threads it makes, and each thread's
         * own, read by the scheduler as the thread is next queued. Under
         * the lock that guards the list of its threads.
         */
        flags = spin_lock(&processes_lock);
        c->game = on;

        if (c->thread != NULL) {
            c->thread->sched.game = on;
        }

        for (t = c->threads; t != NULL; t = t->sibling) {
            t->sched.game = on;
        }

        spin_unlock(&processes_lock, flags);

        /*
         * **And a core of its own while it has the band** (G4): its first
         * thread - the one a game draws and thinks on - given the least
         * busy core but zero, nothing new placed there, and everybody
         * else's threads asked to leave it. Given back when the band is.
         */
        if (on) {
            int core = thread_give_core(c->thread);

            return core >= 0 ? core : 0x7fffffff;
        }

        thread_reserve_core(-1);
        return 0x7fffffff;
    }

    return -1;
}

int process_kill(struct process *parent, unsigned id)
{
    unsigned i;

    for (i = 0; i < procs_made(); i++) {
        struct process *c = proc(i);

        if (!c->in_use || c->parent != parent || c->id != id) {
            continue;
        }

        end_child(c, id);
        return 0;
    }

    return -1;
}

bool process_should_die(void)
{
    struct process *p = thread_current()->process;

    return p != NULL && p->killed && !p->exited;
}

void process_start(struct process *p)
{
    if (p != NULL && p->thread != NULL) {
        thread_wake(p->thread);
    }
}

/* Whatever of `pages` pages from `va` the process touched, given back. */
static void free_touched(struct process *p, uintptr_t va, size_t pages)
{
    size_t i;

    for (i = 0; i < pages; i++) {
        uintptr_t phys = as_page_phys(p->space, va + i * PAGE_SIZE);

        if (phys != 0) {
            pmm_free_page(phys_to_virt(phys));
        }
    }
}

/* Frees the memory a process owns. Shared by exiting and abandoning, which
 * differ only in whose thread ends. */
static void release_memory(struct process *p)
{
    /* The first thread's own block, which no `process_thread_ended` will
     * reach: that one is for the threads it made. */
    if (p->thread != NULL && p->thread->tls_page != NULL) {
        pmm_free_page(p->thread->tls_page);
        p->thread->tls_page = NULL;
    }

    /* Before the thread is gone, so the figure outlives it. */
    if (p->thread != NULL) {
        unsigned long flags = spin_lock(&processes_lock);

        p->ticks = process_ticks(p);
        spin_unlock(&processes_lock, flags);
    }

    uintptr_t va;

    /*
     * Its own memory: whatever of the writable half, the heap and the stack
     * it touched, found the way the mappings below are, in the page tables.
     * Never the read-only half, which is the kernel's own image, mapped
     * rather than copied - or the kernel's copy of a file's, which is let
     * go below, once nothing maps it.
     */
    free_touched(p, p->rw_va, p->image_page_count);
    free_touched(p, USER_HEAP_VA, USER_HEAP_PAGES);
    free_touched(p, USER_STACK_TOP - USER_STACK_PAGES * PAGE_SIZE, USER_STACK_PAGES);
    p->touched_pages = 0;

    /*
     * And whatever it mapped with SYS_MAP and never unmapped.
     *
     * There is no list of those: they were allocated a page at a time and
     * the only record is in the page tables, so the way to find them is to
     * walk the range the bump pointer covers and free whatever is still
     * mapped. `as_destroy` will not do it - it says so - because it did not
     * allocate them and does not know who did.
     *
     * Without this a process that exits holding a surface leaks it, and the
     * leak is invisible: the pages are gone from the free count and nothing
     * points at them.
     */
    for (va = USER_MAP_VA; va < p->next_map; va += PAGE_SIZE) {
        uintptr_t phys = as_page_phys(p->space, va);

        if (phys != 0) {
            pmm_free_page(phys_to_virt(phys));
        }
    }

    p->next_map     = USER_MAP_VA;
    p->mapped_pages = 0;

    /* And its reservations: every committed page, found from its spans
     * rather than by walking 192 GB of addresses (`reserve.c`). */
    reserve_teardown(p);

    as_destroy(p->space);

    /*
     * **And every region it mapped, let go of now** - after the address
     * space, since a mapping holds its region (`sharemap.h`) and the pages
     * must not go back while a page table still points at them.
     */
    sharemap_release_all(p);

    /* An image from a file, once nothing maps it: its pages go back when the
     * last process made from it has gone the same way. */
    if (p->image_obj != NULL) {
        memobj_unref(p->image_obj);
        p->image_obj = NULL;
    }

    p->space = NULL;
}

/*
 * A process that was made and never started, taken apart.
 *
 * **Its capabilities are released**, and they were not until 19 September
 * (`threads.md` step 1b): `sys_spawn` grants a child its capabilities before
 * it starts, and abandons it if a later grant fails - so a child abandoned
 * holding a region kept that region's reference, and the region was never
 * freed. The table was its thread's then and nothing looked at it; it is the
 * process's now, and taking a process apart includes it.
 *
 * And the slot goes back under the lock that claims them (`give_back`).
 */
void process_abandon(struct process *p)
{
    if (p == NULL || !p->in_use) {
        return;
    }

    if (p->thread != NULL) {
        /* Its block by hand, because `release_memory` reaches it through the
         * pointer this is about to clear. */
        if (p->thread->tls_page != NULL) {
            pmm_free_page(p->thread->tls_page);
            p->thread->tls_page = NULL;
        }

        thread_abandon(p->thread);
        p->thread = NULL;
    }

    release_ended_threads(p);
    ipc_caps_release(&p->caps);
    release_memory(p);
    (void)give_back(p);
}

/* Appends `s` to the line `at` ends, and returns the line's new end. */
static char *line_text(char *at, const char *end, const char *s)
{
    while (*s != '\0' && at < end) {
        *at++ = *s++;
    }

    return at;
}

static char *line_number(char *at, const char *end, unsigned long v)
{
    char digits[24];
    unsigned n = sizeof(digits) - 1;

    digits[n] = '\0';

    do {
        digits[--n] = (char)('0' + v % 10);
        v /= 10;
    } while (v > 0);

    return line_text(at, end, digits + n);
}

/* Prints that `p` has ended, as one write, so that what another program
 * prints at the same moment cannot land inside the line. */
static void say_ended(const struct process *p, int code)
{
    char line[sizeof(p->name) + 80];
    const char *end = line + sizeof(line) - 1;
    char *at = line_text(line, end, "process ");

    at = line_number(at, end, (unsigned long)p->id);
    at = line_text(at, end, " (");
    at = line_text(at, end, p->name[0] != '\0' ? p->name : "?");
    at = line_text(at, end, code < 0 ? ") ended, code -" : ") ended, code ");
    at = line_number(at, end, code < 0 ? (unsigned long)-(long)code : (unsigned long)code);
    at = line_text(at, end, "\n");
    *at = '\0';
    kputs(line);
}

void process_exit(struct process *p, int code)
{

    if (p == NULL || p->exited) {
        return;
    }

    if (thread_current()->process != p) {
        /*
         * Ending somebody else's process here would end *this* thread, not
         * theirs: the thread_exit at the bottom is unconditional and has to
         * be, because that is what exiting means. Saying so is better than
         * the alternative, which reads as cleanup and behaves as suicide.
         */
        panic("process_exit: only the running process may exit");
    }

    /*
     * **Whichever thread ends it, every thread leaves** (`threads.md` step
     * 6). Marked, with the code of whatever ended it first, and every
     * sibling nudged out of its wait.
     */
    code = mark_ending(p, code);
    nudge_all(p, thread_current());

    /*
     * **A second thread leaves as a thread.** The first is the one that
     * tears the process down, because only it is certain to be here last:
     * it waits below for the rest. A worker that faulted used to wait for
     * the first thread instead, which nothing had told to come - and then
     * the kernel panicked.
     */
    if (thread_current() != p->thread) {
        process_thread_ended(p, thread_current(), code);
        thread_exit();                      /* does not return */
    }

    /* Its other threads first, before a byte of what they run on is freed
     * (`wait_for_siblings`). Nothing below may assume it is alone until this
     * has returned. */
    wait_for_siblings(p);

    /*
     * **Every death says so, not only the ones that fault.**
     *
     * A process that takes an exception is reported by `trap.c` with a
     * register dump. A process that merely *stops* - returned, was killed,
     * or ended because a Lua chunk raised and the runtime unwound - printed
     * nothing at all, and the log said nothing about the most interesting
     * thing that had happened.
     *
     * That is not hypothetical. Four applications on the first real machine
     * drew their windows and went silent, and `log error` found nothing,
     * because nothing was written when they went. Whether they died at all
     * was unanswerable from the one record the machine keeps.
     *
     * One line, at the moment it becomes true, with the name and the number
     * a person can match against `ps` and against the window that was left
     * behind.
     */
    say_ended(p, code);

    /*
     * Back to the kernel's own address space before the process's is taken
     * apart. The thread is still executing, and it is executing kernel code
     * mapped in both, but the moment as_destroy frees the tables the running
     * translation regime would be describing freed pages.
     */
    as_switch(NULL);
    thread_current()->process = NULL;
    thread_current()->space = NULL;

    /*
     * The endpoints it made, ended with it.
     *
     * Before its capabilities, because this is not about its own table:
     * those endpoints are in other processes' tables too, and some of those
     * processes are blocked on them. A server killed with a client waiting
     * for its answer left the client waiting for ever, and a registry
     * holding its name kept a capability that still resolved. Destroying
     * them wakes the first with an error and makes the second stale, which
     * is how anything else learns that this process has gone.
     *
     * And before `exited` is published below, so a parent whose wait
     * returns finds them already gone.
     */
    ipc_endpoints_release(p);

    /*
     * **Interrupt lines, and this one is not a leak but a live device.**
     *
     * A driver that exits or is killed leaves its hardware asserting and
     * nothing left to quieten it. `irq_release` masks each line on the way
     * out, which is what stops a level-triggered source from delivering for
     * ever into a claim nobody owns - and it wakes anything still blocked on
     * one, so a driver with a thread inside `SYS_IRQ_WAIT` can finish dying.
     *
     * Before the capabilities, because those name these.
     */
    irq_release_owned_by(p);

    /*
     * A device this process drove may still be writing into the pages freed
     * below, so it loses its access to memory first (`hal_device_let_go`).
     */
    {
        const struct sharemap *s;

        for (s = p->shares; s != NULL; s = s->next) {
            if (s->device != 0) {
                hal_device_let_go(s->device);
            }
        }
    }

    /*
     * **Its guests and their vCPUs** (`vm.h`): owned as a line is, so they
     * end here, with every thread already gone and before the capabilities
     * that name them. A guest lets go of the regions it held, which the
     * capability release below may then free.
     */
    vm_release_owned_by(p);

    /*
     * **And the pointer's buttons, for the same reason**: a driver that
     * reported one down and ended - killed, faulted, or gone before its
     * device said the button came up - leaves the desktop dragging for
     * good, because it was the only one who could ever have said so. No
     * movement and no buttons, reported on its behalf, is that release,
     * and the sleepers are woken as its own report would have woken them,
     * so the window manager sees the button come up now rather than at its
     * next deadline.
     *
     * The board keeps one set of buttons for every device a process drives,
     * so a second such driver's would come up too. There is one, the USB
     * driver.
     */
    if (p->moved_pointer) {
        (void)hal_pointer_move(0, 0, 0, 0);
        thread_wake_sleepers_now();
    }

    /* And any key it pressed and did not let go - a game controller's
     * button, held when its driver died - for the same reason. */
    if (p->pushed_keys && hal_key_release_all()) {
        thread_wake_sleepers_now();
    }

    /*
     * Capabilities before memory. A shared region's pages come back only
     * when the last capability naming it is dropped, and this thread's are
     * about to stop existing - so a process that exits holding one would
     * leak it for the life of the machine.
     */
    release_ended_threads(p);
    ipc_caps_release(&p->caps);

    release_memory(p);

    /*
     * **And only now is it exited**, published under the pool's lock with
     * the wake that goes with it.
     *
     * `exited` was set on this function's first line, before any of the
     * teardown above, and on one core nothing could see the difference: a
     * parent cannot run until this thread has switched away for good. On
     * two it runs at once: `process_wait` can find the child exited, reap
     * the slot and return while this thread is still on another core giving
     * back the child's capabilities and pages - so a parent that counts what
     * the machine holds the moment its wait returns counts a child that is
     * still leaving. And a slot reaped mid-teardown can be claimed by the
     * next spawn while this thread still writes to it: `release_memory`
     * reading the new process's pages, `p->thread = NULL` clearing its
     * thread.
     *
     * So everything that touches `p` happens first, and `exited` means what
     * `process.h` says - finished, holding only its exit code. The waiter
     * is read and woken under the lock `process_wait` blocks with, which is
     * what stops that wake being lost.
     *
     * `in_use` stays set. What is left is the exit code, and the moment a
     * process dies is exactly when somebody wants to know why.
     * `process_wait` or `process_reap` releases the slot.
     */
    {
        unsigned long flags = spin_lock(&processes_lock);

        struct endpoint *told = NULL;
        unsigned         told_generation = 0;
        uint32_t         told_code = 0;
        unsigned         my_id = p->id;  /* the slot may be reaped once let go */

        p->thread = NULL;
        p->exit_code = code;
        p->exited = true;

        orphan_children(p);

        if (p->orphan) {
            p->in_use = false;
        }

        if (p->parent != NULL) {
            wake_child_waiters(p->parent);
            told = p->parent->child_pulse;
            told_generation = p->parent->child_generation;
            told_code = p->parent->child_code;
        }

        spin_unlock(&processes_lock, flags);

        /* After `exited`, so the parent's `wait` finds this one when the
         * pulse wakes it; and outside the pool's lock, which an endpoint's
         * lock is never taken under. */
        if (told != NULL) {
            (void)ipc_pulse_endpoint(told, told_generation, told_code, my_id);
        }
    }

    /* Never returns. The thread's slot and stacks go back to the pool. */
    thread_exit();
}

void process_set_child_pulse(struct process *p, struct endpoint *ep,
                             unsigned generation, uint32_t code)
{
    unsigned long flags = spin_lock(&processes_lock);

    p->child_pulse = ep;
    p->child_generation = generation;
    p->child_code = code;
    spin_unlock(&processes_lock, flags);
}

/*
 * **How it died**, written by the trap that is about to end it
 * (`struct process_death`): only its own thread writes it, before
 * `process_exit` publishes `exited`, and the parent reads it after - under
 * the lock that publication is made under.
 */
void process_record_death(struct process *p, const struct process_death *d)
{
    if (p != NULL && d != NULL) {
        p->death = *d;
        p->death.faulted = 1;
    }
}

void process_reap(struct process *p)
{
    unsigned long flags;

    if (p == NULL) {
        return;
    }

    /* Under the lock `exited` is published under, for the reason
     * `process_wait` gives. */
    flags = spin_lock(&processes_lock);

    if (p->in_use && p->exited) {
        p->in_use = false;
    }

    spin_unlock(&processes_lock, flags);
}

/*
 * **A page of a process's own memory, the first time it is touched.**
 *
 * The writable half of the image, the heap and the stack are address space
 * when a process is made and nothing more. The first load or store to a
 * page of them faults, and this gives it one: a copy of the image's page
 * there - its `.data`, or the zeroes the image carries for `.bss` - or, in
 * the heap and the stack, zeroes. The fault is then retried, and the
 * process never knows. A syscall handed a pointer into a page not touched
 * yet gets the same, from `range_ok`, before the kernel reads or writes it.
 *
 * **Only those three ranges.** The gap above the heap and the page below
 * the stack stay unmapped, so running off either end is still a fault that
 * names the address, which is what the guards are for.
 *
 * Under the process's `fill_lock`, and the page looked at again inside it:
 * two threads of one process can fault on the same page on two cores, and
 * the second must find the first's page rather than map another over it.
 * Mapping where nothing was mapped needs no TLB maintenance on either
 * architecture - neither caches a translation that faulted.
 */
bool process_fill(struct process *p, uintptr_t va)
{
    uintptr_t page = va & ~(uintptr_t)PAGE_MASK;
    uintptr_t stack_bottom = USER_STACK_TOP - USER_STACK_PAGES * PAGE_SIZE;
    unsigned long flags;
    char *mem;
    bool image, ok = true;

    if (p == NULL || p->space == NULL) {
        return false;
    }

    image = page >= p->rw_va && page < p->rw_va + p->image_page_count * PAGE_SIZE;

    /* A page it reserved and gave an access (`reserve.c`). */
    if (page >= USER_RESERVE_VA && page < USER_RESERVE_END) {
        return reserve_fill(p, page);
    }

    /* A thread's stack below its eager pages, down to the floor, in a slot
     * whose block is mapped - a live thread's (`USER_TSTACK_FLOOR`). */
    bool tstack = page >= USER_TSTACK_VA && page < USER_TSTACK_END
                  && (page - USER_TSTACK_VA) % USER_TSTACK_SLOT >= USER_TSTACK_FLOOR
                  && as_page_phys(p->space, page - (page - USER_TSTACK_VA) % USER_TSTACK_SLOT) != 0;

    /* Anywhere else, a region it mapped that is given on touch - a
     * sandbox's memory, in its monitor (`sharemap_fill`) - or nothing. */
    if (!image && !tstack
        && !(page >= USER_HEAP_VA && page < USER_HEAP_VA + USER_HEAP_PAGES * PAGE_SIZE)
        && !(page >= stack_bottom && page < USER_STACK_TOP)) {
        return sharemap_fill(p, page);
    }

    flags = spin_lock(&p->fill_lock);

    if (as_page_phys(p->space, page) == 0) {
        mem = pmm_alloc_page();

        if (mem == NULL) {
            ok = false;
        } else {
            size_t at = page - USER_TEXT_VA;     /* bytes into the image */
            size_t n = 0;

            if (image && at < p->image_len) {
                n = p->image_len - at < PAGE_SIZE ? p->image_len - at : PAGE_SIZE;
                memcpy(mem, image_page(p->image, p->image_obj, at / PAGE_SIZE), n);
            }

            /* Past the image's bytes, and all of a heap or stack page: what
             * the previous owner left must not be readable. */
            memset(mem + n, 0, PAGE_SIZE - n);

            if (as_map(p->space, page, virt_to_phys(mem), 1, MAP_USER_RW) != AS_OK) {
                pmm_free_page(mem);
                ok = false;
            } else {
                p->touched_pages++;
            }
        }
    }

    spin_unlock(&p->fill_lock, flags);
    return ok;
}

/*
 * Whether an address range belongs to the process.
 *
 * This is the check that stands between a syscall and an arbitrary read of
 * kernel memory. A process handing over a kernel pointer is not caught by
 * the MMU: the kernel dereferences it privileged, where that mapping is
 * valid
 * and privileged. Nothing about the hardware notices; only this does.
 *
 * It walks the process's own page tables rather than comparing against a
 * range, so it answers the question actually being asked, which is whether
 * that address is mapped *for this process* with the permission needed.
 */
static bool range_ok(const struct process *p, uintptr_t va, size_t len,
                     bool need_write)
{
    uintptr_t page;
    uintptr_t last;

    if (p == NULL || p->space == NULL) {
        return false;
    }

    if (len == 0) {
        return true;
    }

    /* Overflow would otherwise wrap a huge length into a small range and
     * pass a check it should fail. */
    if (va + len < va) {
        return false;
    }

    last = va + len - 1;

    for (page = va & ~(uintptr_t)PAGE_MASK;
         page <= (last & ~(uintptr_t)PAGE_MASK);
         page += PAGE_SIZE) {
        /*
         * Asked of the address space rather than decoded here.
         *
         * This is the check on every pointer a process hands the kernel,
         * and it used to read the descriptor's AP field directly - which
         * meant the most security-critical line in the kernel was also the
         * one most quietly tied to one processor. On a machine where those
         * bits mean something else it would not crash; it would answer
         * wrongly.
         */
        if (!as_user_may(p->space, page, need_write)
            /* Not yet touched is not the same as not there: the one
             * place a check gives a process something, and why the
             * pointer loses its `const` here. */
            && !(process_fill((struct process *)p, page)
                 && as_user_may(p->space, page, need_write))) {
            return false;
        }
    }

    return true;
}

bool process_may_read(const struct process *p, uintptr_t va, size_t len)
{
    return range_ok(p, va, len, false);
}

bool process_may_write(const struct process *p, uintptr_t va, size_t len)
{
    return range_ok(p, va, len, true);
}

bool user_read(const struct process *p, void *to, uintptr_t from, size_t n)
{
    return process_may_read(p, from, n) && user_copy(to, (const void *)from, n);
}

bool user_write(const struct process *p, uintptr_t to, const void *from, size_t n)
{
    return process_may_write(p, to, n) && user_copy((void *)to, from, n);
}
