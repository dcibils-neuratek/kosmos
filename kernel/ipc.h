/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KERNEL_IPC_H
#define KERNEL_IPC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "spinlock.h"
#include "page.h"

struct thread;
struct memobj;
struct process;

/*
 * Synchronous IPC, and the capability table that names it.
 *
 * Rendezvous with no buffering in the kernel, L4 style, as `design.md` §4.2
 * decided. The sender blocks until a receiver takes the message; the
 * receiver blocks until a sender arrives. Nothing is queued anywhere except
 * the threads themselves, which means there is no buffer to size, no
 * backpressure policy to invent, and no queue to overflow. It is also faster
 * on the hot path, because a send is a direct switch to the receiver.
 *
 * The cost is that code written over synchronous IPC normally turns into
 * ugly state machines. Coroutines are what answer that, in userland, from
 * M5. The kernel stays this simple on purpose.
 *
 * There is one detail here that is easy to leave out and ruins server
 * restart: **when an endpoint is destroyed, every thread blocked on it has
 * to be woken with an error.** Otherwise they wait forever for a server that
 * no longer exists. `roadmap.md` names it as this milestone's trap and it is
 * why `ipc_endpoint_destroy` is as long as it is.
 */

/*
 * A message is a tag and a run of bytes.
 *
 * `design.md` §14 makes the tag mandatory: with no types in a system of tens
 * of thousands of lines of Lua, a message that does not say what it is
 * becomes a silent nil three layers down. The kernel does not interpret it,
 * it only insists it is there.
 *
 * The bytes are the two ends' business, and **the kernel has no opinion
 * about them at all**. It copies them. Every system server speaks a declared
 * shape - a fixed struct in a header both sides compile against, the
 * `...proto.h` files in `user/include/` - and an application's own name in
 * `/Running` still takes a serialised Lua table. The thing in the middle
 * understands neither, which is why a protocol can change without it.
 *
 * 2 KB. A namespace read or a drawing command is tens of bytes, but a
 * console request is about a kilobyte, and a reply that lists a directory
 * a page at a time wants the room. Anything genuinely large wants shared
 * memory rather than a copy, and a stream of data always does: a message
 * says what to do, and a region holds what to do it to.
 *
 * The size costs memory rather than time, because only `length` bytes are
 * ever copied. What it does cost is stack: a syscall holding two of these
 * would put 4 KB on a 16 KB exception stack, which is why `sys_call` uses
 * one buffer for the request and the reply.
 */
#define MSG_BYTES   2048

struct message {
    uint64_t tag;

    /* The badge of the capability a request came through, written by the
     * kernel on delivery whatever the sender put here (`SYS_CAP_BADGE`).
     * Zero for a capability with none, for a reply and for a pulse. */
    uint64_t badge;

    /*
     * A capability travelling with the message.
     *
     * Out of band rather than inside the serialised bytes, and it has to be:
     * a capability is an index into the *sender's* table and means nothing in
     * the receiver's. The kernel translates it on delivery, so what arrives
     * is the receiver's own index for the same endpoint. Serialising it as
     * data would send a number that names something else on the other side.
     *
     * This is what lets userland do its own mounting. Without it only the
     * kernel can hand out capabilities, so only the kernel decides what a
     * process may reach, and `design.md` §4.4 puts that decision in the
     * namespace server, which passes on what it holds.
     *
     * **Stored as index plus one, so that zero means none.** `struct message
     * m = {0}` is how every message in this codebase is written, and a field
     * whose safe value is not zero is a field that will be wrong at whichever
     * construction site was written in a hurry. With -1 for none, a zeroed
     * message would have quietly transferred the sender's capability 0 on
     * every send.
     */
    uint32_t cap_plus_one;

    uint32_t length;            /* bytes of `data` in use */
    uint8_t  data[MSG_BYTES];
};

/*
 * A capability is an index into a per-thread table, never a global
 * identifier. `design.md` §4.3: a thread cannot name what it was not handed.
 * Declared here rather than below because the helpers under it need the type.
 */
typedef int cap_t;


/* The two ends of the +1 encoding, so nothing else has to know about it. */
static inline void message_set_cap(struct message *m, cap_t c)
{
    m->cap_plus_one = (c >= 0) ? (uint32_t)(c + 1) : 0u;
}

/* The capability that came with the message, or negative for none. */
static inline cap_t message_get_cap(const struct message *m)
{
    return (m->cap_plus_one == 0) ? -1 : (cap_t)(m->cap_plus_one - 1);
}

/* Results. Negative is failure, so `if (ipc_call(...) < 0)` reads correctly. */
#define IPC_OK              0
#define IPC_ERR_BAD_CAP    (-1)     /* the index names nothing, or something stale */
#define IPC_ERR_GONE       (-2)     /* the endpoint was destroyed while waiting */
#define IPC_ERR_NO_PEER    (-3)     /* replying to a thread that is not waiting */
#define IPC_ERR_NO_SPACE   (-4)     /* out of endpoints, or out of capability slots */
#define IPC_NO_MESSAGE     (-7)     /* nobody was waiting, and blocking was refused */
#define IPC_ERR_FULL       (-8)     /* a pulse of a new code, and the ring is full */

/*
 * **A pulse: a small message sent without waiting** (`docs/pulses.md`).
 *
 * Call and reply makes a sender wait for its receiver, which is right for a
 * request and wrong for news: a publisher that calls its subscribers waits
 * on each of them. A pulse is queued on the endpoint and the sender goes on
 * - QNX's answer, and its shape: a `code` saying what happened and a
 * `value` with it. It arrives through the same receive a request does, with
 * the tag below and no sender to answer.
 *
 * **Bounded, and merged when full.** Each endpoint keeps `PULSE_RING`; a
 * pulse whose code is already waiting adds to that one's `count` and
 * replaces its value, so a receiver that fell behind learns "seven times"
 * rather than a sender being made to wait. A new code into a full ring is
 * refused with `IPC_ERR_FULL`, which the sender sees. Never blocked, never
 * silently lost.
 */
#define PULSE_RING 32u

#define MSG_TAG_PULSE 0x50554c5345000000ull   /* "PULSE" - no request uses it */

struct pulse {
    uint32_t code;
    uint32_t count;      /* how many arrived since it was last received */
    uint64_t value;      /* the newest one's */
};

_Static_assert(sizeof(struct pulse) == 16, "a pulse is two words");

int ipc_pulse(cap_t index, uint32_t code, uint64_t value);

/*
 * **A pulse to an endpoint held by pointer**, for the kernel's own news: a
 * child's end, told to the endpoint its parent named (`SYS_CHILD_PULSE`).
 * `generation` is what the parent's capability held when it named it, so an
 * endpoint destroyed since - and its slot taken by another - is told
 * nothing. `ipc_endpoint_of` is that naming: the endpoint and generation the
 * running thread's `index` holds, or NULL.
 */
struct endpoint;
struct endpoint *ipc_endpoint_of(cap_t index, unsigned *generation);
int ipc_pulse_endpoint(struct endpoint *ep, unsigned generation,
                       uint32_t code, uint64_t value);

/*
 * How many capabilities a thread may hold.
 *
 * There is no global table to enumerate and no identifier to guess, so the
 * check on every operation is a bounds check rather than a permission
 * lookup.
 */
/*
 * How many capabilities a table holds: a process's, or a kernel thread's.
 *
 * Sixteen, until a graphical application turned out to need more than that
 * on its own. A PDF viewer holds its console, its `/dev/wm` endpoint, the
 * filesystem, its window's shared region, a read buffer, the buffers a page
 * is decoded through, and a region per embedded font - and every one of them
 * is a slot. It ran out mid-page and the failure arrived as `NO_ROOM`, which
 * reads as "out of memory" and sent two rounds of debugging at the
 * allocator. There were 117,000 free pages at the time.
 *
 * Then thirty-two, and it was still a number chosen in advance - "a process
 * that leaks capabilities should hit a wall rather than grow without bound",
 * which is the argument every pool in this kernel used to make
 * (`threads.md` step 1b).
 *
 * **Thirty-two inline, and pages beyond them.** The first `CAPS_INLINE` live
 * in the table itself, so an ordinary process - which holds a handful -
 * allocates nothing at all; past them the table takes a page of chunk
 * pointers and a page of capabilities at a time, up to `captable_limit`,
 * which is 52,224 on a 4 KB page. The pages go back when the process ends.
 *
 * The wall is still there. It is the machine's now rather than a number: a
 * chunk is a page like any other, and `pmm_room_for_user` refuses one to a
 * program eating the reserve.
 */
#define CAPS_INLINE       32u
#define CAPS_PER_CHUNK    (PAGE_SIZE / sizeof(struct cap))
#define CAPS_CHUNKS_MAX   (PAGE_SIZE / sizeof(struct cap *))

struct endpoint;
struct memobj;
struct irq_line;

#define CAP_NONE      0
#define CAP_ENDPOINT  1
#define CAP_MEMORY    2

/*
 * A hardware interrupt line, claimed by a driver. `kernel/irq.h` is the
 * argument; what matters here is that it is a capability like the other two,
 * so a driver names a line by an index into its own table and cannot reach
 * one it was not given.
 */
#define CAP_IRQ       3

/*
 * A guest and a virtual CPU (`kernel/vm.h`, `docs/virtualization.md` V2).
 * Owned by the process that made them, as a line is, so a capability names
 * one without counting toward its life; the slot keeps it as `object`.
 */
#define CAP_GUEST     4
#define CAP_VCPU      5

/*
 * **A capability table, and whose it is.**
 *
 * A capability names one of three kinds of thing: an endpoint, a region of
 * memory two processes share, or an interrupt line. The kind is stored
 * rather than inferred, so a slot holding one can never be read as another -
 * which is the mistake a union without a tag invites, and which would be a
 * process handing out a pointer to somebody's pixels as a place to send
 * messages. The generation is checked for all three, against the same
 * hazard: a slot whose object was destroyed and replaced.
 *
 * **The table is the process's**, which is where `design.md` always put it,
 * since 19 September (`threads.md` step 1). It was the thread's - a comment
 * said it would move "at M4", and it never did - which is the same thing
 * while a process has one thread and the wrong thing as soon as it has two:
 * a capability one thread received would be a number its sibling could not
 * use. So a process's threads all point at their process's table, and a
 * kernel thread, which belongs to no process, points at one of its own.
 *
 * **With a lock**, because two threads on two cores can now reach one table
 * at once. Before, the only writer from outside was a delivery, under the
 * endpoint's lock, and the thread itself needed none. Taken after an
 * endpoint's lock and before the region pool's, never the other way round,
 * and never held across freeing pages.
 */
struct cap {
    unsigned char    kind;      /* CAP_NONE, CAP_ENDPOINT, CAP_MEMORY, CAP_IRQ */
    struct endpoint *endpoint;
    struct memobj   *memory;
    struct irq_line *irq;
    void            *object;    /* CAP_GUEST, CAP_VCPU */
    unsigned         generation;
    /* A region that may only be read through this capability: mapped
     * without write access, never executable, and still so in whoever it
     * is passed to (`SYS_MEM_READONLY`, `docs/w7.md` W7a). */
    bool             readonly;
    /* The endpoint again, if this holder may receive on it and destroy it
     * (`CAP_SERVE`); NULL otherwise. One pointer says both, so a reader
     * without the lock cannot join one capability's right to another's
     * endpoint (`resolve_serving`). */
    struct endpoint *served;
    /* A capability with a badge (`SYS_CAP_BADGE`) names its endpoint here and
     * leaves `endpoint` NULL, so a reader without the lock cannot take one for
     * a capability without. The badge goes wherever the capability goes. */
    struct endpoint *badged;
    uint64_t         badge;
    /* Goes up before and after each change to the slot, so it is odd during
     * one: what lets `read_badged` read the slot whole without the lock. */
    uint64_t         changes;
};

struct captable {
    struct spinlock lock;

    /* The first, in the table; then chunks of `CAPS_PER_CHUNK`, reached
     * through a page of pointers made when the first chunk is. */
    struct cap      first[CAPS_INLINE];
    struct cap    **chunk;
    unsigned        chunks;
};

/* The most capabilities one table can hold: inline and every chunk. */
unsigned captable_limit(void);

/* An empty table with its lock ready: for a process, or a kernel thread. */
void captable_init(struct captable *c);

/* How many slots hold something, for `sysinfo`. */
unsigned captable_count(struct captable *c);

/*
 * How many endpoints there can be: the pool's ceiling, for `SYS_SYSINFO`'s
 * "in use, of this many". It was ninety-six, compiled in - three a process -
 * and grows now (`ipc.c`, `threads.md` step 1b).
 */
unsigned ipc_endpoints_total(void);

/* Prepares the endpoint pool. Called once, before any thread uses IPC. */
void ipc_init(void);

/* Unblocks a thread and unlinks it from whatever queue it was on.
 * For killing: a blocked thread cannot notice anything by itself. */
void ipc_abort(struct thread *t);

/* A blocked receiver whose deadline has arrived. Called from the timer,
 * before the thread is made runnable, so that no sender can be handed a
 * thread that is about to give up. */
void ipc_timed_out(struct thread *t);

/* Capabilities to shared memory: the same two operations endpoints have. */
struct memobj *ipc_resolve_memory(struct thread *t, cap_t index);

/* A region, resolved and referenced; NULL if the capability no longer names
 * one. The reference is the caller's to let go of. `readonly`, when it is
 * not NULL, says whether the capability lets its holder only read it. */
struct memobj *ipc_hold_memory_as(struct thread *t, cap_t index, bool *readonly);

/* The same pair for an interrupt line. `kernel/irq.h` is the argument, and
 * `ipc.c` has the one difference: a line has no reference count, because it
 * belongs to the process that claimed it rather than to its capabilities. */
struct irq_line;
struct irq_line *ipc_resolve_irq(struct thread *t, cap_t index);
cap_t ipc_install_irq(struct thread *t, struct irq_line *line);
cap_t ipc_install_memory(struct thread *t, struct memobj *m);
/* A second capability to the region `index` names, which may only read it:
 * what `SYS_MEM_READONLY` answers. */
cap_t ipc_readonly_memory(struct thread *t, cap_t index);

/* A guest or a vCPU into a free slot, and back out of one: `kind` is
 * CAP_GUEST or CAP_VCPU, and resolving answers NULL for any other kind.
 * Whether the object is still the one the generation names is `vm.c`'s to
 * say, under its own lock. */
cap_t ipc_install_object(struct thread *t, unsigned kind, void *object,
                         unsigned generation);
void *ipc_resolve_object(struct thread *t, cap_t index, unsigned kind,
                         unsigned *generation);

/* One capability back. Dropping is not destroying: see ipc.c. */
int  ipc_cap_drop(struct thread *t, cap_t index);

/* Drops everything a table holds. Only memory needs it - an endpoint
 * capability going stale is harmless, a region's pages are not. */
void ipc_caps_release(struct captable *c);

/*
 * A new endpoint, with a capability to it installed in the calling thread.
 * Returns the index, or a negative error.
 */
cap_t ipc_endpoint_create(void);

/*
 * Hands a capability for the same endpoint to another thread, and returns
 * the index it will use. The two indices are unrelated: an index is
 * meaningful only inside the table it came from, which is the whole point.
 * `from_index + CAP_SERVE` hands on the right to serve it as well, and is
 * refused to a holder without that right.
 */
cap_t ipc_cap_grant(struct thread *to, cap_t from_index);

/*
 * Destroys the endpoint and wakes everything blocked on it with
 * IPC_ERR_GONE, including senders already waiting for a reply.
 *
 * Every capability naming it becomes stale rather than dangling: the slot
 * carries a generation number, so a capability that outlives its endpoint
 * fails cleanly instead of addressing whatever is created next.
 */
int ipc_endpoint_destroy(cap_t index);

/*
 * Destroys every endpoint `p` made, as `ipc_endpoint_destroy` would: an
 * endpoint ends with the process that made it. Called by `process_exit`.
 */
void ipc_endpoints_release(struct process *p);

/*
 * IPC_OK while `index` names a live endpoint or region, IPC_ERR_BAD_CAP once
 * it names nothing. Touches nothing, so a holder of somebody else's endpoint
 * can ask whether it is still there without calling it.
 */
int ipc_cap_check(struct thread *t, cap_t index);

/*
 * Send and wait for the reply. Blocks until a receiver takes the message and
 * answers it. This is the operation a client uses, and the one the round
 * trip benchmark measures.
 */
int ipc_call(cap_t index, const struct message *msg, struct message *reply);

/*
 * Wait for a message. Blocks until a sender arrives. `sender` comes back
 * holding whoever sent it, which is the token `ipc_reply` needs; it is not a
 * capability and cannot be stored or passed on.
 */
/* `timeout` is in scheduler ticks: 0 waits for ever, anything else returns
 * IPC_NO_MESSAGE if nothing has arrived by then. Ignored when nonblocking,
 * which already returns immediately. */
int ipc_receive(cap_t index, struct message *msg, struct thread **sender,
                bool nonblocking, unsigned long timeout);

/*
 * Sleep until a caller arrives on `index`, `ticks` scheduler ticks pass, or -
 * with `or_input` - input arrives. Collects nothing; see ipc.c.
 */
int ipc_wait_for_caller(cap_t index, unsigned long ticks, bool or_input);

/*
 * For `irq_wait_any`'s endpoints, and nothing else: an endpoint locked by the
 * capability `t` holds for it, whether a caller is queued there, and a
 * watcher recorded or taken off - the last three under the lock the first
 * took. `irq.c` has why that wait holds an endpoint's lock and the lines'.
 */
struct endpoint;
struct endpoint *ipc_endpoint_lock(struct thread *t, cap_t index,
                                   unsigned long *flags);
void ipc_endpoint_unlock(struct endpoint *ep, unsigned long flags);
bool ipc_endpoint_has_caller(const struct endpoint *ep);
bool ipc_endpoint_watch(struct endpoint *ep, struct thread *t, unsigned slot);
void ipc_endpoint_unwatch(struct endpoint *ep, struct thread *t,
                          unsigned slot);

/*
 * Which endpoint `index` names, without its lock, or NULL: only to put two
 * endpoints in the order their locks are taken, and to see that they are not
 * the same one. Never read through - the endpoint may go the moment after.
 */
struct endpoint *ipc_endpoint_peek(struct thread *t, cap_t index);

/*
 * Whether the server at an endpoint is there. Returns 0 while a thread is
 * waiting to receive or watching for a caller. Otherwise returns how many
 * times this was called since the last receive, this call included, or
 * IPC_ERR_BAD_CAP. The caller must hold the right to serve.
 */
long ipc_endpoint_asked(cap_t index);

/*
 * Says whether the server at an endpoint has ended for good. While it has, a
 * call that finds nobody waiting is refused with IPC_ERR_GONE, and so are the
 * calls already queued. The caller must hold the right to serve.
 */
int ipc_endpoint_left(cap_t index, bool left);

/* Answer a sender obtained from ipc_receive, unblocking it. */
int ipc_reply(struct thread *sender, const struct message *msg);

/*
 * **A reply by token** (`SYS_REPLY`): `ipc_reply` for a process, which
 * holds a token rather than a thread (`thread_reply_token`). Refused - with
 * IPC_ERR_NO_PEER, and nothing touched - unless the token names a thread of
 * the pool still waiting in that very call, and this thread's process is the
 * one that took the call's message.
 */
int ipc_reply_token(uint64_t token, const struct message *msg);

/*
 * A second capability to the endpoint `index` names, with `badge` on it and
 * without the right to serve. Only a capability with the right to serve takes
 * one, SYS_ERR_DENIED otherwise: a badge is the server's word, so a client can
 * neither choose its own nor change the one it was given.
 */
int ipc_cap_badge(cap_t index, uint64_t badge);

/* For tests and inspection. */
unsigned ipc_endpoints_in_use(void);

#endif /* KERNEL_IPC_H */
