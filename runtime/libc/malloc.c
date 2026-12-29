/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A segregated-fit heap with boundary coalescing.
 *
 * Two structures over the same blocks, and keeping them straight is the
 * whole of this file:
 *
 *   - **the physical list**, every block in address order, which is what
 *     lets `free` look at its neighbours and merge them. Unchanged.
 *   - **the bins**, the free blocks only, threaded by size class, which is
 *     what lets `malloc` find one without looking at the rest.
 *
 * The bin links live *inside the free block's own payload*, so they cost
 * nothing: a free block's payload is unused by definition, and the minimum
 * payload is sixteen bytes, which is exactly two pointers.
 *
 * **It was a first-fit scan over the physical list**, which meant every
 * allocation walked every block, free *or allocated*. That is fine on an
 * empty heap and quadratic in aggregate on a full one - a process holding
 * ten thousand live objects walked ten thousand headers to allocate one
 * more. The comment here used to say the scan was "known and not fixed yet,
 * because nothing has measured them", which was true for as long as nobody
 * built the benchmark; `alloc_table` is that benchmark, and it is the number
 * this change is answerable to.
 *
 * What has *not* changed, because it is what the design depends on: free
 * coalesces in both directions, so Lua's collector can get memory back
 * rather than facing a heap of small adjacent holes.
 *
 * The header is still 32 bytes, which is a lot for the many small
 * allocations Lua makes. That one is measured but not fixed: it needs the
 * physical `prev` to go and come back as a footer on free blocks, and it
 * touches every pointer computation here. Worth doing when a number asks
 * for it, and not before.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <panic.h>
#include <setjmp.h>

#ifdef KOSMOS_USER
#include <kosmos.h>
#endif

/*
 * 16 bytes, because that is what a double and a long double want on
 * AArch64 and Lua puts both inside its values. Returning an 8-aligned
 * pointer works until something takes a 16-byte load across it.
 */
#define ALIGNMENT       16
#define ALIGN_UP(n)     (((n) + (ALIGNMENT - 1)) & ~(size_t)(ALIGNMENT - 1))

struct block {
    size_t        size;     /* payload bytes, always a multiple of ALIGNMENT */
    struct block *prev;     /* the block physically before this one */
    struct block *next;     /* the block physically after this one */
    size_t        free;     /* a word rather than a bit, to keep the header
                             * 32 bytes and therefore 16-byte aligned */
};

#define HEADER      ALIGN_UP(sizeof(struct block))
#define PAYLOAD(b)  ((void *)((char *)(b) + HEADER))
#define BLOCK(p)    ((struct block *)((char *)(p) - HEADER))

/*
 * Where a free block's bin links live: in its payload, which nobody is
 * using. This is why the minimum payload is ALIGNMENT and not less.
 */
struct link {
    struct block *next;
    struct block *prev;
};

#define LINK(b)     ((struct link *)PAYLOAD(b))

/*
 * The size classes.
 *
 * Exact bins up to 512 bytes, one per 16-byte step, because that is where
 * almost everything Lua allocates lands and an exact bin means the first
 * block in it always fits. Powers of two above that, where the sizes are
 * too spread out for one bin each and a short scan within the bin is
 * cheaper than a bin per size.
 */
#define SMALL_MAX       512u
#define BINS_SMALL      (SMALL_MAX / ALIGNMENT)     /* 32: 16, 32 ... 512 */
#define BINS_LARGE      24u                         /* up to 2^32 */
#define BINS            (BINS_SMALL + BINS_LARGE)

static struct block *bins[BINS];
static struct block *first;
static uintptr_t first_end;     /* where `heap_init`'s arena ends: never reserved */

/*
 * **Which bins hold anything, a bit each** (`roadmap.md` 6zz g, the
 * allocator). `malloc` used to try every bin from the size's own upwards,
 * one at a time, to find one that was not empty - and while a heap grows,
 * which is what parsing a page is, the small bins are empty and the free
 * space is one large block at the top, so nearly every allocation walked
 * forty-odd empty bins to reach it. The profile of Wikipedia's Dam article
 * had `malloc` itself as the browser's largest function, 14% of it. With a
 * bit for each bin, the nearest one above that holds a block is one
 * count-trailing-zeros away.
 */
static uint64_t filled;

_Static_assert(BINS <= 64, "a bin is a bit of `filled`");
static size_t total;
static size_t used;

static unsigned bin_of(size_t size)
{
    unsigned k;

    if (size <= SMALL_MAX) {
        return (unsigned)(size / ALIGNMENT) - 1u;
    }

    /* floor(log2(size)); 512 is 2^9, so that class starts the large bins. */
    k = BINS_SMALL + (unsigned)(63 - __builtin_clzll((unsigned long long)size))
        - 9u;

    return (k < BINS) ? k : BINS - 1u;
}

static void bin_insert(struct block *b)
{
    unsigned k = bin_of(b->size);

    LINK(b)->next = bins[k];
    LINK(b)->prev = NULL;

    if (bins[k] != NULL) {
        LINK(bins[k])->prev = b;
    }

    bins[k] = b;
    filled |= (uint64_t)1 << k;
}

static void bin_remove(struct block *b)
{
    struct block *n = LINK(b)->next;
    struct block *p = LINK(b)->prev;

    if (p != NULL) {
        LINK(p)->next = n;
    } else {
        unsigned k = bin_of(b->size);

        bins[k] = n;

        if (n == NULL) {
            filled &= ~((uint64_t)1 << k);
        }
    }

    if (n != NULL) {
        LINK(n)->prev = p;
    }
}

void heap_init(void *base, size_t size)
{
    unsigned k;

    if (size <= HEADER) {
        panic("heap_init: the region is smaller than one header");
    }

    for (k = 0; k < BINS; k++) {
        bins[k] = NULL;
    }

    filled = 0;
    first = base;
    first_end = (uintptr_t)base + size;
    first->size = ALIGN_UP(size - HEADER) - ALIGNMENT;
    first->prev = NULL;
    first->next = NULL;
    first->free = 1;

    total = first->size;
    used  = 0;

    bin_insert(first);
}


size_t heap_used(void) { return used; }
size_t heap_size(void) { return total; }

/*
 * Cuts a block in two when the tail is big enough to be worth having.
 *
 * `b` must already be out of its bin - it is about to change size, and a
 * block in the wrong bin is a block `malloc` will hand out too small.
 */
static void split(struct block *b, size_t want)
{
    struct block *tail;

    if (b->size < want + HEADER + ALIGNMENT) {
        return;     /* the remainder could not hold a header and a payload */
    }

    tail = (struct block *)((char *)PAYLOAD(b) + want);
    tail->size = b->size - want - HEADER;
    tail->free = 1;
    tail->prev = b;
    tail->next = b->next;

    if (b->next != NULL) {
        b->next->prev = tail;
    }

    b->next = tail;
    b->size = want;

    bin_insert(tail);
}

/*
 * How much to ask the kernel for when the heap runs out.
 *
 * A page at a time would be correct and would mean a syscall, a fresh
 * arena and a block that cannot merge with anything, over and over. This is
 * 256 KB, which is small against what a process may map and large enough
 * that a program growing steadily asks rarely.
 */
#define GROW_PAGES  64u

/* An arena this large, left wholly free, is given back (`free`). */
#define RETURN_BYTES (1024u * 1024u)

/* And a block freed inside one, this many whole pages of it or more. */
#define RETURN_RUN_PAGES 16u

/*
 * More heap, from the kernel, as a new arena.
 *
 * **The arenas are not adjacent and must never be merged.** `sys_map` bumps
 * a cursor and never reuses an address, so what comes back is somewhere
 * else entirely; two blocks in different arenas can be neighbours in a bin
 * and are never neighbours in memory. What keeps that safe is that each
 * arena is its own physical list with NULL at both ends, so `free` looking
 * at `prev` and `next` can only ever find a block in the same arena.
 *
 * This is what the fixed 2 MB heap used to be instead of. `USER_HEAP_PAGES`
 * is a compile-time answer to a runtime question, which is why `make DOOM=1`
 * once existed - Doom wanted a 5 MB zone and the only way to give it one
 * was to rebuild the system with a different `-D`. A program that needs
 * memory can now ask for it, and one that does not never pays for it.
 */
#ifdef KOSMOS_USER

/*
 * **The heap's addresses are reserved, and never thrown away** (14 November
 * 2026, `testing.md` 18.810). Arenas came from `kosmos_map`, whose addresses
 * are a bump pointer through a 4 GB window and never handed out again, and
 * an arena a megabyte or more left wholly free was unmapped - so every large
 * allocation freed spent its size of that window for good. JetSki's UI
 * process copies the page's picture on each paint, 3.7 MB, and on
 * Wikipedia's repaints had spent the four gigabytes within a minute:
 * `std::bad_alloc`, with almost nothing in use. SQLite had met it first
 * (`heap_realloc`'s half again), and that was the instance.
 *
 * So arenas are carved from ranges reserved a gigabyte at a time
 * (`kosmos_reserve`, a 192 GB window and more), committed as they are made
 * (`RESERVE_RW`: a zeroed page on first touch, as `kosmos_map`'s were
 * zeroed); and an arena that empties gives its pages back with
 * `RESERVE_DISCARD` and *keeps its addresses* - it stays in its bin, and the
 * next large allocation is made in the same place. Memory goes back to the
 * machine as before, and no address is spent twice.
 */
#define RESERVE_CHUNK_PAGES (262144UL)          /* a gigabyte of addresses */

static uintptr_t reserved_at, reserved_end;     /* the range being carved */

static long heap_pages(size_t pages)
{
    long at;

    if (reserved_at + pages * 4096u > reserved_end) {
        /* A request too large for a chunk's tail has a range of its own;
         * what is left of the chunk stays to be carved. */
        unsigned long chunk = pages > RESERVE_CHUNK_PAGES / 4 ? pages : RESERVE_CHUNK_PAGES;

        at = kosmos_reserve(chunk);
        if (at < 0) {
            return at;
        }
        if (chunk == pages) {
            return kosmos_protect((void *)(uintptr_t)at, pages, RESERVE_RW) == 0 ? at : -1;
        }
        reserved_at = (uintptr_t)at;
        reserved_end = reserved_at + chunk * 4096u;
    }

    if (kosmos_protect((void *)reserved_at, pages, RESERVE_RW) != 0) {
        return -1;
    }
    at = (long)reserved_at;
    reserved_at += pages * 4096u;
    return at;
}

static bool grow(size_t want)
{
    size_t need = want + HEADER + ALIGNMENT;
    size_t pages = (need + 4095u) / 4096u;
    struct block *b;
    long at;

    if (pages < GROW_PAGES) {
        pages = GROW_PAGES;
    }

    at = heap_pages(pages);

    if (at < 0) {
        return false;
    }

    /* Page-aligned from the kernel, so the payload sixteen bytes in is
     * aligned too - the one property this cast depends on. */
    b = (struct block *)(uintptr_t)at;

    b->size = pages * 4096u - HEADER;
    b->prev = NULL;
    b->next = NULL;
    b->free = 1;

    total += b->size;
    bin_insert(b);

    return true;
}

#else

/*
 * And at EL1, where there is nothing to ask.
 *
 * The kernel's test image links this file for its guest-side C tests, and
 * `kosmos_map` is a *syscall* - the kernel does not make one to itself. So
 * there the heap stays what it was handed, which is what it has always been.
 *
 * Worth being explicit that this is not a hole in `CLAUDE.md`'s "no dynamic
 * allocator in the kernel": that rule is about the kernel's own memory, and
 * the kernel proper links `string.c` and not this file. What compiles here
 * is a userland allocator that a test image happens to carry.
 */
static bool grow(size_t want)
{
    (void)want;
    return false;
}

#endif

/* Takes a free block out of its bin and makes it `want` bytes, in use. */
static void *take(struct block *b, size_t want)
{
    bin_remove(b);
    split(b, want);
    b->free = 0;
    used += b->size;

    return PAYLOAD(b);
}

static void *heap_alloc(size_t n)
{
    size_t want;
    unsigned k;

    if (n == 0) {
        /* Returning NULL would be legal, and it would also be
         * indistinguishable from failure at every call site. */
        n = 1;
    }

    want = ALIGN_UP(n);

    /*
     * The bin the size belongs to, and then the nearest above it that holds
     * anything. An exact small bin's first block always fits; a large bin
     * holds a range, so its blocks are checked. Every block in a *higher*
     * bin is bigger than any size this one holds - the bins are ordered by
     * size and do not overlap - so the first block there fits, and which
     * bin that is comes from `filled` rather than from looking.
     */
    for (;;) {
        uint64_t above;
        struct block *b;

        k = bin_of(want);

        for (b = bins[k]; b != NULL; b = LINK(b)->next) {
            if (b->size >= want) {
                return take(b, want);
            }
        }

        above = filled & ~(((uint64_t)2 << k) - 1);

        if (above != 0) {
            return take(bins[__builtin_ctzll(above)], want);
        }

        /* Nothing fits. Ask for more and look once more; if the kernel says
         * no, so does this. */
        if (!grow(want)) {
            return NULL;
        }
    }
}

void *calloc(size_t count, size_t size)
{
    size_t n;
    void *p;

    /* The overflow check is the only reason calloc is not malloc plus
     * memset at the call site. */
    if (count != 0 && size > (size_t)-1 / count) {
        return NULL;
    }

    n = count * size;
    p = malloc(n);

    if (p != NULL) {
        memset(p, 0, n);
    }

    return p;
}

/*
 * Absorbs the following block unconditionally.
 *
 * The caller checks that there is one and that it is free, and takes it out
 * of its bin first. Split that way round because both callers already know
 * the answer and the bin has to be left correct either way.
 */
static void absorb(struct block *b)
{
    struct block *n = b->next;

    b->size += HEADER + n->size;
    b->next = n->next;

    if (n->next != NULL) {
        n->next->prev = b;
    }
}

static void heap_free(void *p)
{
    struct block *b;

    if (p == NULL) {
        return;
    }

    b = BLOCK(p);

    if (b->free) {
        panic("free: double free");
    }

#ifdef KOSMOS_USER
    uintptr_t freed_at = (uintptr_t)b;
    uintptr_t freed_end = (uintptr_t)PAYLOAD(b) + b->size;
#endif

    used -= b->size;
    b->free = 1;

    /*
     * Both directions, every time. Coalescing forward only leaves the heap
     * looking full of small holes that are physically adjacent.
     *
     * Each neighbour comes out of its bin before it is merged, because
     * merging changes a size and a bin is indexed by size. The block that
     * survives goes into its new bin once, at the end.
     */
    if (b->next != NULL && b->next->free) {
        bin_remove(b->next);
        absorb(b);
    }

    if (b->prev != NULL && b->prev->free) {
        struct block *prev = b->prev;

        bin_remove(prev);
        absorb(prev);           /* takes in `b` */
        b = prev;
    }

#ifdef KOSMOS_USER
    /*
     * **An arena left wholly free, a megabyte or more, gives its pages
     * back to the kernel** and keeps its addresses (`grow`). A large allocation is an arena of
     * its own (`grow` sizes one to it), so a picture decoded and freed -
     * a JPEG is decoded into `malloc`'s memory before it becomes a surface
     * - used to leave its whole size in this process's heap for good:
     * Preferences making thirteen wallpapers' thumbnails kept 30 MB it
     * would never use again, and on a 512 MB machine the window manager
     * then could not find room for a wallpaper (13 October 2026). The first
     * arena is the one `heap_init` was handed, not one `grow` mapped, and
     * stays; one smaller than a megabyte stays too, since the next growth
     * would only ask for it again.
     */
    if (b != first && b->prev == NULL && b->next == NULL && b->size + HEADER >= RETURN_BYTES) {
        /* Every page but the first, which holds the header and the bin
         * links; the addresses are kept, and the arena goes into its bin
         * to be made again where it is (`grow`). */
        (void)kosmos_protect((char *)b + 4096, (b->size + HEADER) / 4096u - 1, RESERVE_DISCARD);
    } else if ((uintptr_t)b >= first_end || (uintptr_t)b < (uintptr_t)first) {
        /*
         * **And the pages a block freed inside an arena held** (`roadmap.md`,
         * *A daily driver* 5, piece 1; `testing.md` 18.1044). An arena gave
         * its pages back only once it was wholly free, so a heap with one
         * small allocation left in each arena - every long-running program's
         * - kept every page it had ever touched: fifty megabytes of strings
         * let go in the shell, every tenth kept, went back not at all. Now
         * the whole pages of what was freed go back, sixteen or more of
         * them, as `madvise(MADV_DONTNEED)` gives them back on Linux: from
         * the first page past the surviving block's header and links to the
         * last before whatever follows it. They come back zeroed when they
         * are touched again, and the addresses are kept.
         */
        uintptr_t keep = (uintptr_t)PAYLOAD(b) + sizeof(struct link);
        uintptr_t lo = (freed_at > keep ? freed_at : keep);
        uintptr_t hi = freed_end;

        lo = (lo + 4095u) & ~(uintptr_t)4095u;
        hi &= ~(uintptr_t)4095u;

        if (hi > lo && (hi - lo) / 4096u >= RETURN_RUN_PAGES) {
            (void)kosmos_protect((void *)lo, (hi - lo) / 4096u, RESERVE_DISCARD);
        }
    }
#endif

    bin_insert(b);
}

static void *heap_realloc(void *p, size_t n)
{
    struct block *b;
    void *fresh;
    size_t copy;

    if (p == NULL) {
        return heap_alloc(n);
    }

    if (n == 0) {
        heap_free(p);
        return NULL;
    }

    b = BLOCK(p);

    if (b->size >= ALIGN_UP(n)) {
        /* Growing into the block it already has. Not split back down: the
         * tail would usually be too small to reuse and splitting on every
         * shrink is how a heap gets fragmented. */
        return p;
    }

    /* Try to grow in place by swallowing a free neighbour, which is the
     * common case for a string being appended to. */
    if (b->next != NULL && b->next->free
        && b->size + HEADER + b->next->size >= ALIGN_UP(n)) {
        used -= b->size;
        bin_remove(b->next);
        absorb(b);
        split(b, ALIGN_UP(n));
        used += b->size;
        return p;
    }

    /*
     * **A large block that has to move moves with room to grow** - half as
     * much again. A megabyte or more is an arena of its own, given back
     * when freed, and `sys_map` never reuses an address: SQLite's
     * `fuzzcheck` grows a file in memory a page at a time, and a page at
     * a time meant a new arena and the old one returned for every page -
     * the four gigabytes of a process's window gone in one database, and
     * every byte copied again each time (12 November 2026, `docs/w5.md`
     * W5c). With half again, a block growing steadily moves a logarithmic
     * number of times. Asked once more without it when the room is not
     * there.
     */
    fresh = NULL;
    if (n >= RETURN_BYTES / 2 && n + n / 2 > n) {
        fresh = heap_alloc(n + n / 2);
    }
    if (fresh == NULL) {
        fresh = heap_alloc(n);
    }
    if (fresh == NULL) {
        return NULL;    /* the original is untouched, as the standard requires */
    }

    copy = (b->size < n) ? b->size : n;
    memcpy(fresh, p, copy);
    heap_free(p);
    return fresh;
}

/*
 * **One lock over the heap, because a process has more than one thread.**
 * The Playback Kit's thread decodes a film's AAC through FFmpeg, which
 * allocates a packet for every frame, while the window's Lua allocates on
 * its own thread at the same moment. Without this the two tore the bins
 * apart: the Video Player died in `bin_remove` four seconds into a film on
 * the M700 (10 November 2026, `testing.md` 18.758), and QEMU had never
 * shown it. `threads.md` step 7 had listed it as still to do.
 *
 * **`kosmos_lock`, on a futex** (`docs/w2.md` part 1): an allocation
 * nobody else wants never enters the kernel, and a thread that finds the
 * heap held sleeps until it is let go. Until 0.11.369 a waiter spun and
 * then slept a whole tick - a waiter in the audio band could not yield,
 * since strict priority would hand the core straight back to it, so it
 * slept a tick instead, and every contended allocation cost one.
 */
#ifdef KOSMOS_USER
static kosmos_lock_t heap_word = KOSMOS_LOCK_INIT;

/* Set before a second thread starts, and never cleared. A process with one
 * thread has nobody to keep out. */
bool kosmos_threaded;

static inline void heap_lock(void)
{
    if (kosmos_threaded) {
        kosmos_lock(&heap_word);
    }
}

static inline void heap_unlock(void)
{
    if (kosmos_threaded) {
        kosmos_unlock(&heap_word);
    }
}
#else
static void heap_lock(void) {}
static void heap_unlock(void) {}
#endif

void *malloc(size_t n)
{
    void *p;

    heap_lock();
    p = heap_alloc(n);
    heap_unlock();
    return p;
}

/*
 * **Memory on a boundary wider than sixteen** - C11's `aligned_alloc`, which
 * C++'s `new` of an over-aligned type comes to (`docs/webkit.md` W1c).
 *
 * Sixteen is what every block already has, so anything up to it is plain
 * `malloc`. Wider, a block is taken large enough to hold a boundary with a
 * whole block's room in front of it - a header and the smallest payload -
 * and cut there: the front goes back to the heap as a free block of its
 * own, and the block from the boundary on is the one handed out, its tail
 * cut off as `take` would. So `free` and `realloc` see an ordinary block
 * and need to know nothing about how it was made.
 */
static void *heap_aligned(size_t align, size_t n)
{
    char *payload, *at;
    struct block *b, *nb;

    if (n == 0) {
        n = 1;
    }

    if (n > (size_t)-1 / 2 - align - HEADER - ALIGNMENT) {
        return NULL;
    }

    payload = heap_alloc(n + align + HEADER + ALIGNMENT);
    if (payload == NULL) {
        return NULL;
    }

    if (((uintptr_t)payload & (align - 1)) == 0) {
        return payload;     /* already on it; the slack stays in the block */
    }

    b = BLOCK(payload);
    at = (char *)(((uintptr_t)payload + HEADER + ALIGNMENT + align - 1) & ~(uintptr_t)(align - 1));
    nb = BLOCK(at);

    nb->size = b->size - (size_t)(at - payload);
    nb->free = 0;
    nb->prev = b;
    nb->next = b->next;
    if (b->next != NULL) {
        b->next->prev = nb;
    }
    b->next = nb;
    b->size = (size_t)((char *)nb - payload);

    /* The front is freed as any block is, and merges with a free block
     * before it. `used` falls by the front's size there, which leaves
     * `nb`'s and its header - a header that was payload when the block was
     * taken - so the header comes off here, with `nb` while it is cut. */
    heap_free(payload);

    used -= nb->size + HEADER;
    split(nb, ALIGN_UP(n));
    used += nb->size;

    return at;
}

void *aligned_alloc(size_t align, size_t n)
{
    void *p;

    /* A power of two, as C requires; anything else is refused rather
     * than rounded to something the caller did not ask for. */
    if (align == 0 || (align & (align - 1)) != 0) {
        return NULL;
    }

    heap_lock();
    p = align <= ALIGNMENT ? heap_alloc(n) : heap_aligned(align, n);
    heap_unlock();
    return p;
}

void free(void *p)
{
    heap_lock();
    heap_free(p);
    heap_unlock();
}

void *realloc(void *p, size_t n)
{
    void *q;

    heap_lock();
    q = heap_realloc(p, n);
    heap_unlock();
    return q;
}

/*
 * How much of `p`'s block can be used: its payload, at least what was
 * asked for (`<malloc.h>`, for ported code). The block's own size, which
 * nothing but `realloc` of this same pointer changes.
 */
size_t malloc_usable_size(void *p)
{
    return p == NULL ? 0 : BLOCK(p)->size;
}

/*
 * Said with where it was called from. In an image with the C++ runtime
 * the unwinder walks the tables every C++ image carries (`--eh-frame-hdr`)
 * and gives the true chain, a dozen frames of it; elsewhere it is the
 * caller alone. `addr2line -e` on the unstripped image turns either into
 * lines: a port's `abort` is otherwise anonymous.
 */
struct _Unwind_Context;
typedef int (*kosmos_unwind_fn)(struct _Unwind_Context *, void *);
int _Unwind_Backtrace(kosmos_unwind_fn, void *) __attribute__((weak));
unsigned long _Unwind_GetIP(struct _Unwind_Context *) __attribute__((weak));

struct frames {
    char said[640];
    int used, count;
};

static int one_frame(struct _Unwind_Context *context, void *arg)
{
    struct frames *f = arg;

    if (f->count++ >= 14 || f->used >= (int)sizeof f->said - 24) {
        return 5;                       /* _URC_END_OF_STACK */
    }

    f->used += snprintf(f->said + f->used, sizeof f->said - (size_t)f->used,
                        " %#lx", _Unwind_GetIP(context));
    return 0;                           /* _URC_NO_REASON */
}

void abort(void)
{
    struct frames f;

    /* Its caller first, always: the unwinder starts inside this function,
     * and when it cannot step out of it - as on 16 November, a web process
     * that said only "from" and this function's own address - the caller
     * is the one address that says who. */
    f.used = snprintf(f.said, sizeof f.said, "abort() was called, from %#lx;",
                      (unsigned long)__builtin_return_address(0));
    f.count = 0;

    if (_Unwind_Backtrace != 0 && _Unwind_GetIP != 0) {
        (void)_Unwind_Backtrace(one_frame, &f);
    }

    /* And the frame pointers' chain, where the unwinder found nothing to
     * step through: each frame's record is its caller's frame and the
     * address it returns to, on both architectures. Followed only upwards,
     * aligned, and a megabyte at most a step, so a chain that is not one
     * ends rather than faults. */
    {
        unsigned long *fp = (unsigned long *)__builtin_frame_address(0);
        int i;

        f.used += snprintf(f.said + f.used, sizeof f.said - (size_t)f.used, " frames:");

        for (i = 0; i < 16 && fp != NULL && f.used < (int)sizeof f.said - 24; i++) {
            unsigned long *next = (unsigned long *)fp[0];

            f.used += snprintf(f.said + f.used, sizeof f.said - (size_t)f.used, " %#lx", fp[1]);

            if (next <= fp || ((unsigned long)next & 7) != 0
                || (unsigned long)next - (unsigned long)fp > (1ul << 20)) {
                break;
            }
            fp = next;
        }
    }

    panic(f.said);
}

/*
 * Somewhere to land, for a program that thinks it owns the process.
 *
 * `exit()` used to panic, and the comment was right: there is nothing to
 * exit *to*, because this process is not a Unix program with a `main` that
 * somebody called. It is a Lua application that happens to have some C in
 * it.
 *
 * That is exactly the case a vendored port breaks. Doom calls `I_Error`
 * when it does not like something, `I_Error` prints and calls `exit`, and
 * with a panic on the end of that the process dies with the explanation
 * still in a buffer nobody read. What that looks like from outside is a
 * black window and total silence, which is the least useful failure a
 * system can have.
 *
 * So a caller may arm a landing place. `exit` jumps back to it and the
 * caller carries on - drains the message, closes the window, tells the
 * person what happened. Nothing is unwound: no destructors run and no
 * memory is freed, and that is fine here because the whole heap goes when
 * the process does.
 *
 * Unarmed, it still panics, because then the old comment is true again.
 */
jmp_buf    kosmos_exit_to;
static int exit_armed;

/* Only the flag: the landing is the caller's own `setjmp` (`stdlib.h`). */
void kosmos_exit_arm(void)
{
    exit_armed = 1;
}

void kosmos_exit_disarm(void)
{
    exit_armed = 0;
}

void exit(int status)
{
    if (exit_armed) {
        exit_armed = 0;

        /* 1 when the status was 0, because longjmp(0) is defined to arrive
         * as 1 and the caller has to be able to tell a landing from the
         * first pass. The status itself is not carried: nothing here reads
         * it, and inventing an encoding for it would be inventing a
         * requirement. */
        longjmp(kosmos_exit_to, (status == 0) ? 1 : 2);
    }

    panic("exit() was called: there is nothing to exit to");
}

/*
 * A copy of a string on the heap.
 *
 * Here rather than in `string.c` with its siblings because it allocates,
 * and `string.c` is linked into the kernel, which has no allocator and must
 * not have one. The link error that put it here was the rule enforcing
 * itself, which is the best kind.
 *
 * Returns NULL when there is no room. That is the one thing about `strdup`
 * worth care: it allocates and almost nobody checks. Doom does not check
 * either, which is Doom's problem rather than a reason to hand back
 * something that is not a string.
 */
char *strdup(const char *s)
{
    size_t n = strlen(s) + 1;
    char *out = malloc(n);

    if (out != NULL) {
        memcpy(out, s, n);
    }

    return out;
}

/* At most `n` bytes of `s`, and a NUL - POSIX's, which NetSurf's forms keep
 * a field's text with (`roadmap.md` 6zz j6). Here for `strdup`'s reason. */
char *strndup(const char *s, size_t n)
{
    size_t len = 0;
    char *out;

    while (len < n && s[len] != '\0') {
        len++;
    }

    out = malloc(len + 1);

    if (out != NULL) {
        memcpy(out, s, len);
        out[len] = '\0';
    }

    return out;
}
