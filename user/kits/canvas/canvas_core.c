/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Canvas Kit's core. `canvas_core.h` says what it offers and
 * `canvas.h` what a stack is; this says how.
 *
 * **Tiles of three kinds** (`photoedit.md` §6): a slot with no tile is
 * *absent* - transparent, or a mask's fill - and costs nothing; a *uniform*
 * tile is one pixel, kept in one word; a *full* tile is 128 by 128 pixels.
 * A tile counts its references: each slot that shows it, and each undo
 * step that remembers it. Writing a tile anything else holds copies it
 * first (copy-on-write), so undo, a duplicated layer and a snapshot share
 * pixels until somebody paints.
 *
 * **Undo by tiles**: the first time a step writes a slot, the slot's tile
 * is remembered in the step (one more reference). Undo swaps each
 * remembered tile with the slot's; redo swaps them back. No pixel is copied
 * either way, and a step's cost is the remembered full tiles' bytes.
 *
 * **The pyramid**: each plane keeps levels 1 to 11, each tile made on
 * demand from the four under it by a 2 by 2 average and kept until one of
 * them changes. Level-1-and-up tiles are a cache: past the budget they are
 * dropped, never spilled, since they can be made again.
 *
 * **Compositing**, one output tile at a time, into a 16-bit premultiplied
 * buffer, through `blendmode.h`:
 *
 *   - a pixel layer is blended with its mode and opacity, its mask as the
 *     cover;
 *   - a group is composited on its own (isolated) and then blended so; a
 *     group that passes through puts its layers straight onto what is under
 *     it, and its opacity and mask then pull the result back towards what
 *     was there (`gfx_lerp16`);
 *   - a base and the layers clipped to it are composited on their own: the
 *     base with its mask, then each clipped layer *atop* it - shown only
 *     where the base is, the base's alpha kept - and the whole blended with
 *     the base's mode and opacity. This is the clipping group composited in
 *     isolation; Photoshop blends a clipped layer whose mode is not Normal
 *     with what is under the base as well, and that difference is written
 *     in `photoedit.md`'s built note for Diego to decide.
 *
 * **What is under the focus** - the layer being painted - is kept as a
 * cache tile at each level: the buffer exactly as compositing left it just
 * before the focus. So a composite that starts from it does the same
 * operations as one that does not, and gives the same pixels to the bit.
 *
 * **The budget**: every full tile's pixels count, the caches' included.
 * Past it the coldest unheld tile goes, in `photoedit.md`'s order: tiles
 * only undo remembers are spilled first, then caches are dropped, then the
 * layers' tiles are spilled. A spilled tile comes back when it is touched.
 * A tile being written or read is held and never chosen. Without a spill
 * file only caches can go, and the budget is exceeded rather than refused.
 *
 * Single-threaded: the Lua door (P3) puts it behind its render thread and
 * gives its workers whole tiles.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "blendmode.h"
#include "canvas_core.h"

#define T CANVAS_TILE
#define N (CANVAS_TILE * CANVAS_TILE)

struct cv_slot;

struct cv_tile {
    struct cv_tile *prev, *next;        /* resident full tiles, warmest first */
    uint8_t *px;                        /* a full tile's pixels; NULL while spilled */
    uint64_t value;                     /* a uniform tile's pixel */
    uint64_t spill;                     /* offset + 1 in the spill file, or 0 */
    struct cv_slot *owner;              /* a cache tile's one slot */
    uint32_t refs, slot_refs, pins, bytes;
    uint8_t kind, cache;
};

struct cv_slot {
    struct cv_tile *t;
    uint32_t recorded;                  /* the step that remembered this slot last */
    uint8_t valid;                      /* levels 1 and up, and caches: made */
};

struct cv_grid {
    long x0, y0;
    unsigned w, h;
    struct cv_slot *s;
};

struct cv_plane {
    uint32_t id;                        /* 0: a slot of the array not in use */
    unsigned channels, bpc, px_bytes;
    uint64_t empty;                     /* the absent pixel */
    int below;                          /* used under the focus */
    struct cv_grid lv[CANVAS_LEVELS];
};

struct cv_record {
    uint32_t plane;
    long tx, ty;
    struct cv_tile *t;
};

struct cv_step {
    uint32_t id;
    int undone;
    struct cv_record *r;
    unsigned n, cap;
};

struct spill_free {
    uint64_t at;
    uint32_t bytes;
};

struct canvas {
    unsigned w, h, bpc;
    struct cv_plane *planes;
    unsigned nplanes;

    struct canvas_entry *e;
    unsigned ne;
    int *first, *next, root;            /* each entry's first child and next sibling */

    uint32_t focus;
    int focus_at;                       /* the focus's entry index, or -1 */
    struct cv_grid below[CANVAS_LEVELS];

    struct cv_step **steps;
    unsigned nsteps, cap_steps;
    uint32_t serial;
    struct cv_step *open;

    size_t budget, resident;
    struct cv_tile lru;                 /* sentinel */

    struct canvas_spill io;
    int has_io;
    uint64_t spill_end;
    struct spill_free *spill_free;
    unsigned nfree, cap_free;

    uint16_t **bufs;
    unsigned nbufs, used;

    struct canvas_stats st;
};

/* ---- small things ----------------------------------------------------- */

static long fdiv(long a, long b)
{
    long q = a / b;

    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q;
}

static struct cv_plane *plane_of(struct canvas *c, uint32_t id)
{
    unsigned i;

    if (id == 0) return NULL;
    for (i = 0; i < c->nplanes; i++) if (c->planes[i].id == id) return &c->planes[i];
    return NULL;
}

static struct cv_slot *slot_at(struct cv_grid *g, long tx, long ty)
{
    if (g->s == NULL || tx < g->x0 || ty < g->y0 || tx >= g->x0 + (long)g->w || ty >= g->y0 + (long)g->h) {
        return NULL;
    }
    return &g->s[(size_t)(ty - g->y0) * g->w + (size_t)(tx - g->x0)];
}

/* The buffers compositing works in: a stack, grown as deep as groups go. */
static uint16_t *buf_push(struct canvas *c)
{
    if (c->used == c->nbufs) {
        uint16_t **more = realloc(c->bufs, (c->nbufs + 1) * sizeof(*more));

        if (more == NULL) return NULL;
        c->bufs = more;
        if ((c->bufs[c->nbufs] = malloc((size_t)N * 8u)) == NULL) return NULL;
        c->nbufs++;
    }
    return c->bufs[c->used++];
}

static void buf_pop(struct canvas *c)
{
    c->used--;
}

/* ---- tiles, their memory and the LRU ----------------------------------- */

static void lru_remove(struct cv_tile *t)
{
    t->prev->next = t->next;
    t->next->prev = t->prev;
    t->prev = t->next = NULL;
}

static void lru_front(struct canvas *c, struct cv_tile *t)
{
    if (t->prev != NULL) lru_remove(t);
    t->next = c->lru.next;
    t->prev = &c->lru;
    c->lru.next->prev = t;
    c->lru.next = t;
}

static void spill_release(struct canvas *c, struct cv_tile *t)
{
    if (t->spill == 0) return;
    if (c->nfree == c->cap_free) {
        unsigned cap = c->cap_free ? 2 * c->cap_free : 16;
        struct spill_free *more = realloc(c->spill_free, cap * sizeof(*more));

        if (more == NULL) {             /* the place is lost to the file, not to memory */
            t->spill = 0;
            c->st.spilled--;
            return;
        }
        c->spill_free = more;
        c->cap_free = cap;
    }
    c->spill_free[c->nfree].at = t->spill - 1;
    c->spill_free[c->nfree].bytes = t->bytes;
    c->nfree++;
    t->spill = 0;
    c->st.spilled--;
}

static void tile_free(struct canvas *c, struct cv_tile *t)
{
    if (t->px != NULL) {
        c->resident -= t->bytes;
        lru_remove(t);
        free(t->px);
    }
    spill_release(c, t);
    if (t->kind == CANVAS_FULL) c->st.full--;
    else c->st.uniform--;
    free(t);
}

static void unref(struct canvas *c, struct cv_tile *t)
{
    if (t != NULL && --t->refs == 0) tile_free(c, t);
}

static void slot_put(struct canvas *c, struct cv_slot *s, struct cv_tile *t)
{
    struct cv_tile *old = s->t;

    if (t != NULL) {
        t->refs++;
        t->slot_refs++;
    }
    s->t = t;
    if (old != NULL) {
        old->slot_refs--;
        unref(c, old);
    }
}

static int spill_out(struct canvas *c, struct cv_tile *t)
{
    uint64_t at = c->spill_end;
    unsigned i;

    for (i = 0; i < c->nfree; i++) {
        if (c->spill_free[i].bytes == t->bytes) {
            at = c->spill_free[i].at;
            break;
        }
    }
    if (c->io.write(c->io.user, at, t->px, t->bytes) != 0) return -1;
    if (i < c->nfree) c->spill_free[i] = c->spill_free[--c->nfree];
    else c->spill_end += t->bytes;

    c->resident -= t->bytes;
    lru_remove(t);
    free(t->px);
    t->px = NULL;
    t->spill = at + 1;
    c->st.spilled++;
    c->st.spill_writes++;
    return 0;
}

static void drop_cache(struct canvas *c, struct cv_tile *t)
{
    struct cv_slot *s = t->owner;

    s->valid = 0;
    slot_put(c, s, NULL);
    c->st.cache_drops++;
}

/* The coldest unheld tile of a class: 1 only undo holds it, 2 a cache,
 * 3 a layer's. */
static struct cv_tile *victim(struct canvas *c)
{
    unsigned want;
    struct cv_tile *t;

    for (want = 1; want <= 3; want++) {
        if (want != 2 && !c->has_io) continue;
        for (t = c->lru.prev; t != &c->lru; t = t->prev) {
            if (t->pins != 0) continue;
            if (want == 1 && !t->cache && t->slot_refs == 0) return t;
            if (want == 2 && t->cache) return t;
            if (want == 3 && !t->cache) return t;
        }
    }
    return NULL;
}

static void evict(struct canvas *c, size_t need)
{
    while (c->resident + need > c->budget) {
        struct cv_tile *t = victim(c);

        if (t == NULL) return;
        if (t->cache) drop_cache(c, t);
        else if (spill_out(c, t) != 0) return;
    }
}

static struct cv_tile *tile_new(struct canvas *c, unsigned kind, uint32_t bytes, int cache)
{
    struct cv_tile *t = calloc(1, sizeof(*t));

    if (t == NULL) return NULL;
    t->kind = (uint8_t)kind;
    t->bytes = bytes;
    t->cache = (uint8_t)cache;
    if (kind == CANVAS_FULL) {
        evict(c, bytes);
        if ((t->px = malloc(bytes)) == NULL) {
            free(t);
            return NULL;
        }
        c->resident += bytes;
        lru_front(c, t);
        c->st.full++;
    } else {
        c->st.uniform++;
    }
    return t;
}

/* A full tile's pixels in memory, and warm. */
static int resident(struct canvas *c, struct cv_tile *t)
{
    if (t->px != NULL) {
        lru_front(c, t);
        return 0;
    }
    t->pins++;
    evict(c, t->bytes);
    t->pins--;
    if ((t->px = malloc(t->bytes)) == NULL) return CANVAS_NO_MEMORY;
    if (c->io.read(c->io.user, t->spill - 1, t->px, t->bytes) != 0) {
        free(t->px);
        t->px = NULL;
        return CANVAS_NO_MEMORY;
    }
    spill_release(c, t);
    c->resident += t->bytes;
    lru_front(c, t);
    c->st.spill_reads++;
    return 0;
}

/* A tile's pixel `i`, whatever its kind: absent is the plane's empty value. */
static void fill_pixels(uint8_t *dst, uint64_t value, unsigned px_bytes, size_t n)
{
    size_t i;

    for (i = 0; i < n; i++) memcpy(dst + i * px_bytes, &value, px_bytes);
}

/* ---- grids and levels -------------------------------------------------- */

static int grid_make(struct cv_grid *g, long x0, long y0, unsigned w, unsigned h)
{
    g->x0 = x0;
    g->y0 = y0;
    g->w = w;
    g->h = h;
    g->s = calloc((size_t)w * h, sizeof(struct cv_slot));
    return g->s != NULL ? 0 : CANVAS_NO_MEMORY;
}

static void grid_clear(struct canvas *c, struct cv_grid *g)
{
    size_t i;

    if (g->s == NULL) return;
    for (i = 0; i < (size_t)g->w * g->h; i++) slot_put(c, &g->s[i], NULL);
    free(g->s);
    g->s = NULL;
}

/* Levels 1 and up made afresh, empty and unmade, from level 0's extent. */
static int levels_reset(struct canvas *c, struct cv_plane *p)
{
    unsigned l;

    for (l = 1; l < CANVAS_LEVELS; l++) {
        struct cv_grid *g0 = &p->lv[0];
        long s = 1L << l;
        long x0 = fdiv(g0->x0, s), y0 = fdiv(g0->y0, s);
        long x1 = fdiv(g0->x0 + (long)g0->w - 1, s), y1 = fdiv(g0->y0 + (long)g0->h - 1, s);

        grid_clear(c, &p->lv[l]);
        if (grid_make(&p->lv[l], x0, y0, (unsigned)(x1 - x0 + 1), (unsigned)(y1 - y0 + 1)) != 0) {
            return CANVAS_NO_MEMORY;
        }
    }
    return 0;
}

/* Level 0 grown to hold tile `tx`, `ty`, with room to spare. */
static int grow(struct canvas *c, struct cv_plane *p, long tx, long ty)
{
    struct cv_grid *g = &p->lv[0], n;
    long x0, y0, x1, y1, y;

    if (slot_at(g, tx, ty) != NULL) return 0;
    x0 = tx < g->x0 ? tx - 2 : g->x0;
    y0 = ty < g->y0 ? ty - 2 : g->y0;
    x1 = tx >= g->x0 + (long)g->w ? tx + 2 : g->x0 + (long)g->w - 1;
    y1 = ty >= g->y0 + (long)g->h ? ty + 2 : g->y0 + (long)g->h - 1;
    if (grid_make(&n, x0, y0, (unsigned)(x1 - x0 + 1), (unsigned)(y1 - y0 + 1)) != 0) return CANVAS_NO_MEMORY;
    for (y = 0; y < (long)g->h; y++) {
        memcpy(&n.s[(size_t)(g->y0 + y - y0) * n.w + (size_t)(g->x0 - x0)], &g->s[(size_t)y * g->w],
               g->w * sizeof(struct cv_slot));
    }
    free(g->s);
    *g = n;
    return levels_reset(c, p);
}

/* What depended on level 0's tile `tx`, `ty` of `p` is made again. */
static void changed(struct canvas *c, struct cv_plane *p, long tx, long ty)
{
    unsigned l;

    for (l = 1; l < CANVAS_LEVELS; l++) {
        struct cv_slot *s = slot_at(&p->lv[l], fdiv(tx, 1L << l), fdiv(ty, 1L << l));

        if (s != NULL) {
            s->valid = 0;
            slot_put(c, s, NULL);
        }
    }
    if (p->below) {
        for (l = 0; l < CANVAS_LEVELS; l++) {
            struct cv_slot *s = slot_at(&c->below[l], fdiv(tx, 1L << l), fdiv(ty, 1L << l));

            if (s != NULL) {
                s->valid = 0;
                slot_put(c, s, NULL);
            }
        }
    }
}

static void below_clear(struct canvas *c)
{
    unsigned l;
    size_t i;

    for (l = 0; l < CANVAS_LEVELS; l++) {
        struct cv_grid *g = &c->below[l];

        for (i = 0; i < (size_t)g->w * g->h; i++) {
            g->s[i].valid = 0;
            slot_put(c, &g->s[i], NULL);
        }
    }
}

/* ---- the pyramid ------------------------------------------------------- */

/* A 64 by 64 quarter of `dst` from a whole tile (`src`, rows `stride`
 * pixels apart; a stride of 0 is one pixel everywhere). */
static void quarter(uint8_t *dst, unsigned q, const uint8_t *src, unsigned stride,
                    unsigned channels, unsigned bpc)
{
    unsigned x, y, ch, ox = (q & 1u) * (T / 2), oy = (q >> 1) * (T / 2);
    unsigned px = channels * bpc;

    for (y = 0; y < T / 2; y++) {
        for (x = 0; x < T / 2; x++) {
            const uint8_t *a = src + ((size_t)(2 * y) * stride + 2 * x * (stride ? 1 : 0)) * px;
            const uint8_t *b = a + (stride ? px : 0);
            const uint8_t *cc = a + (size_t)stride * px;
            const uint8_t *d = cc + (stride ? px : 0);
            uint8_t *o = dst + ((size_t)(oy + y) * T + ox + x) * px;

            for (ch = 0; ch < channels; ch++) {
                if (bpc == 1) {
                    o[ch] = (uint8_t)((a[ch] + b[ch] + cc[ch] + d[ch] + 2u) >> 2);
                } else {
                    uint16_t va, vb, vc, vd, v;

                    memcpy(&va, a + 2 * ch, 2); memcpy(&vb, b + 2 * ch, 2);
                    memcpy(&vc, cc + 2 * ch, 2); memcpy(&vd, d + 2 * ch, 2);
                    v = (uint16_t)(((uint32_t)va + vb + vc + vd + 2u) >> 2);
                    memcpy(o + 2 * ch, &v, 2);
                }
            }
        }
    }
}

static struct cv_tile *plane_tile(struct canvas *c, struct cv_plane *p, unsigned l, long tx, long ty)
{
    struct cv_slot *s = slot_at(&p->lv[l], tx, ty);
    struct cv_tile *k[4], *t = NULL;
    unsigned q, uniform = 1;
    uint64_t v[4];

    if (s == NULL) return NULL;
    if (l == 0 || s->valid) return s->t;

    for (q = 0; q < 4; q++) {
        k[q] = plane_tile(c, p, l - 1, 2 * tx + (long)(q & 1u), 2 * ty + (long)(q >> 1));
        if (k[q] != NULL) k[q]->pins++;
        v[q] = k[q] == NULL ? p->empty : k[q]->value;
        if (k[q] != NULL && k[q]->kind == CANVAS_FULL) uniform = 0;
    }
    if (uniform && v[0] == v[1] && v[0] == v[2] && v[0] == v[3]) {
        if (v[0] != p->empty && (t = tile_new(c, CANVAS_UNIFORM, (uint32_t)N * p->px_bytes, 1)) != NULL) {
            t->value = v[0];
        }
    } else if ((t = tile_new(c, CANVAS_FULL, (uint32_t)N * p->px_bytes, 1)) != NULL) {
        t->pins++;                      /* bringing a quarter back must not drop it */
        for (q = 0; q < 4; q++) {
            if (k[q] != NULL && k[q]->kind == CANVAS_FULL && resident(c, k[q]) == 0) {
                quarter(t->px, q, k[q]->px, T, p->channels, p->bpc);
            } else {
                quarter(t->px, q, (const uint8_t *)&v[q], 0, p->channels, p->bpc);
            }
        }
    }
    for (q = 0; q < 4; q++) if (k[q] != NULL) k[q]->pins--;
    if (t != NULL && t->kind == CANVAS_FULL) t->pins--;

    /* `s` is where it was: nothing under a build moves a grid. */
    s->valid = 1;
    if (t != NULL) {
        t->owner = s;
        slot_put(c, s, t);
    }
    return t;
}

/* ---- planes -------------------------------------------------------------- */

struct canvas *canvas_new(unsigned w, unsigned h, unsigned depth)
{
    struct canvas *c;
    unsigned l;

    if (w == 0 || h == 0 || (depth != 8 && depth != 16)) return NULL;
    if ((c = calloc(1, sizeof(*c))) == NULL) return NULL;
    c->w = w;
    c->h = h;
    c->bpc = depth / 8;
    c->budget = (size_t)-1;
    c->lru.next = c->lru.prev = &c->lru;
    c->root = -1;
    c->focus_at = -1;
    for (l = 0; l < CANVAS_LEVELS; l++) {
        unsigned lw = (w + (1u << l) - 1) >> l, lh = (h + (1u << l) - 1) >> l;

        if (grid_make(&c->below[l], 0, 0, (lw + T - 1) / T, (lh + T - 1) / T) != 0) {
            canvas_free(c);
            return NULL;
        }
    }
    return c;
}

static void step_free(struct canvas *c, struct cv_step *s)
{
    unsigned i;

    for (i = 0; i < s->n; i++) unref(c, s->r[i].t);
    free(s->r);
    free(s);
}

void canvas_free(struct canvas *c)
{
    unsigned i, l;

    if (c == NULL) return;
    for (i = 0; i < c->nsteps; i++) step_free(c, c->steps[i]);
    free(c->steps);
    for (l = 0; l < CANVAS_LEVELS; l++) grid_clear(c, &c->below[l]);
    for (i = 0; i < c->nplanes; i++) {
        for (l = 0; l < CANVAS_LEVELS; l++) grid_clear(c, &c->planes[i].lv[l]);
    }
    free(c->planes);
    free(c->e);
    free(c->first);
    free(c->next);
    for (i = 0; i < c->nbufs; i++) free(c->bufs[i]);
    free(c->bufs);
    free(c->spill_free);
    free(c);
}

int canvas_plane_new(struct canvas *c, uint32_t id, unsigned channels, uint8_t fill)
{
    struct cv_plane *p = NULL, *more;
    unsigned i;

    if (id == 0 || plane_of(c, id) != NULL || (channels != 4 && channels != 1)) return CANVAS_BAD;
    for (i = 0; i < c->nplanes; i++) if (c->planes[i].id == 0) p = &c->planes[i];
    if (p == NULL) {
        if ((more = realloc(c->planes, (c->nplanes + 1) * sizeof(*more))) == NULL) return CANVAS_NO_MEMORY;
        c->planes = more;
        p = &c->planes[c->nplanes++];
    }
    memset(p, 0, sizeof(*p));
    p->channels = channels;
    p->bpc = channels == 4 ? c->bpc : 1;
    p->px_bytes = p->channels * p->bpc;
    p->empty = channels == 1 ? fill : 0;
    if (grid_make(&p->lv[0], 0, 0, (c->w + T - 1) / T, (c->h + T - 1) / T) != 0 || levels_reset(c, p) != 0) {
        for (i = 0; i < CANVAS_LEVELS; i++) grid_clear(c, &p->lv[i]);
        return CANVAS_NO_MEMORY;
    }
    p->id = id;
    return CANVAS_OK;
}

int canvas_plane_copy(struct canvas *c, uint32_t from, uint32_t to)
{
    struct cv_plane *a = plane_of(c, from), *b;
    unsigned ch;
    uint8_t fill;
    size_t i;
    int r;

    if (a == NULL) return CANVAS_BAD;
    ch = a->channels;
    fill = (uint8_t)a->empty;
    if ((r = canvas_plane_new(c, to, ch, fill)) != CANVAS_OK) return r;
    a = plane_of(c, from);              /* the array may have moved */
    b = plane_of(c, to);
    grid_clear(c, &b->lv[0]);
    if (grid_make(&b->lv[0], a->lv[0].x0, a->lv[0].y0, a->lv[0].w, a->lv[0].h) != 0) return CANVAS_NO_MEMORY;
    for (i = 0; i < (size_t)a->lv[0].w * a->lv[0].h; i++) slot_put(c, &b->lv[0].s[i], a->lv[0].s[i].t);
    return levels_reset(c, b);
}

int canvas_plane_delete(struct canvas *c, uint32_t id)
{
    struct cv_plane *p = plane_of(c, id);
    unsigned i, k, l;

    if (p == NULL) return CANVAS_BAD;
    for (i = 0; i < c->nsteps; i++) {
        for (k = 0; k < c->steps[i]->n; k++) if (c->steps[i]->r[k].plane == id) return CANVAS_BUSY;
    }
    if (p->below) below_clear(c);
    for (l = 0; l < CANVAS_LEVELS; l++) grid_clear(c, &p->lv[l]);
    p->id = 0;
    return CANVAS_OK;
}

/* ---- the stack ----------------------------------------------------------- */

static void mark_below(struct canvas *c, int i)
{
    struct cv_plane *p;
    int k;

    if ((p = plane_of(c, c->e[i].plane)) != NULL) p->below = 1;
    if ((p = plane_of(c, c->e[i].mask)) != NULL) p->below = 1;
    for (k = c->first[i]; k != -1; k = c->next[k]) mark_below(c, k);
}

int canvas_focus(struct canvas *c, uint32_t id)
{
    unsigned i;
    int k, at = -1;

    below_clear(c);
    for (i = 0; i < c->nplanes; i++) c->planes[i].below = 0;
    c->focus = id;
    c->focus_at = -1;
    if (id == 0) return CANVAS_OK;

    for (i = 0; i < c->ne; i++) if (c->e[i].id == id) at = (int)i;
    if (at < 0) return CANVAS_BAD;
    if (c->e[at].parent != 0 || (c->e[at].flags & CANVAS_CLIP)) return CANVAS_OK;
    if (c->next[at] != -1 && (c->e[c->next[at]].flags & CANVAS_CLIP)) return CANVAS_OK;

    for (k = c->root; k != -1 && k != at; k = c->next[k]) mark_below(c, k);
    c->focus_at = at;
    return CANVAS_OK;
}

int canvas_set(struct canvas *c, const struct canvas_entry *e, unsigned n)
{
    struct canvas_entry *copy = NULL;
    int *first = NULL, *next = NULL, *last = NULL, root = -1, root_last = -1;
    unsigned i, k;
    const uint32_t known = CANVAS_VISIBLE | CANVAS_CLIP | CANVAS_MASK_ON | CANVAS_PASS_THROUGH;

    for (i = 0; i < n; i++) {
        const struct canvas_entry *x = &e[i];
        struct cv_plane *p;
        int parent_ok = x->parent == 0;

        if (x->id == 0 || (x->flags & ~known) || x->blend >= GFX_BLEND_MODES || x->opacity > 65535u) return CANVAS_BAD;
        for (k = 0; k < i; k++) {
            if (e[k].id == x->id) return CANVAS_BAD;
            if (e[k].id == x->parent && e[k].kind == CANVAS_GROUP) parent_ok = 1;
        }
        if (!parent_ok) return CANVAS_BAD;
        if (x->kind == CANVAS_PIXELS) {
            if ((p = plane_of(c, x->plane)) == NULL || p->channels != 4) return CANVAS_BAD;
        } else if (x->kind == CANVAS_GROUP) {
            if (x->plane != 0) return CANVAS_BAD;
        } else {
            return CANVAS_BAD;
        }
        if (x->mask != 0 && ((p = plane_of(c, x->mask)) == NULL || p->channels != 1)) return CANVAS_BAD;
    }

    if (n != 0) {
        copy = malloc(n * sizeof(*copy));
        first = malloc(n * sizeof(int));
        next = malloc(n * sizeof(int));
        last = malloc(n * sizeof(int));
        if (copy == NULL || first == NULL || next == NULL || last == NULL) {
            free(copy); free(first); free(next); free(last);
            return CANVAS_NO_MEMORY;
        }
        memcpy(copy, e, n * sizeof(*copy));
    }
    for (i = 0; i < n; i++) first[i] = next[i] = last[i] = -1;
    for (i = 0; i < n; i++) {
        if (copy[i].parent == 0) {
            if (root_last < 0) root = (int)i; else next[root_last] = (int)i;
            root_last = (int)i;
            continue;
        }
        for (k = 0; k < i; k++) {
            if (copy[k].id == copy[i].parent) {
                if (last[k] < 0) first[k] = (int)i; else next[last[k]] = (int)i;
                last[k] = (int)i;
                break;
            }
        }
    }
    free(last);
    free(c->e); free(c->first); free(c->next);
    c->e = copy;
    c->first = first;
    c->next = next;
    c->ne = n;
    c->root = root;
    canvas_focus(c, c->focus);          /* a focus the new stack lacks keeps nothing */
    return CANVAS_OK;
}

/* ---- writing ------------------------------------------------------------- */

static int record(struct canvas *c, struct cv_plane *p, struct cv_slot *s, long tx, long ty)
{
    struct cv_step *st = c->open;

    if (st == NULL || s->recorded == st->id) return 0;
    if (st->n == st->cap) {
        unsigned cap = st->cap ? 2 * st->cap : 16;
        struct cv_record *more = realloc(st->r, cap * sizeof(*more));

        if (more == NULL) return CANVAS_NO_MEMORY;
        st->r = more;
        st->cap = cap;
    }
    st->r[st->n].plane = p->id;
    st->r[st->n].tx = tx;
    st->r[st->n].ty = ty;
    st->r[st->n].t = s->t;
    if (s->t != NULL) s->t->refs++;
    st->n++;
    s->recorded = st->id;
    return 0;
}

void *canvas_tile_write(struct canvas *c, uint32_t id, long tx, long ty)
{
    struct cv_plane *p = plane_of(c, id);
    struct cv_slot *s;
    struct cv_tile *t;

    if (p == NULL || grow(c, p, tx, ty) != 0) return NULL;
    s = slot_at(&p->lv[0], tx, ty);
    if (record(c, p, s, tx, ty) != 0) return NULL;
    t = s->t;

    if (t != NULL && t->kind == CANVAS_FULL && t->refs == 1) {
        /* Nobody else has it: written where it is. */
#ifdef CANVAS_CONTROL_NOCOPY
    } else if (t != NULL && t->kind == CANVAS_FULL) {
        /* The control (`tools/test_canvas.c`): a shared tile written where
         * it is, which an undo step then sees changed. It must fail. */
#endif
    } else {
        struct cv_tile *n;

        if (t != NULL) t->pins++;
        n = tile_new(c, CANVAS_FULL, (uint32_t)N * p->px_bytes, 0);
        if (n != NULL) {
            n->pins++;                  /* bringing `t` back must not spill it */
            if (t == NULL) fill_pixels(n->px, p->empty, p->px_bytes, N);
            else if (t->kind == CANVAS_UNIFORM) fill_pixels(n->px, t->value, p->px_bytes, N);
            else if (resident(c, t) == 0) memcpy(n->px, t->px, n->bytes);
            n->pins--;
        }
        if (t != NULL) t->pins--;
        if (n == NULL) return NULL;
        slot_put(c, s, n);
        t = n;
    }
    if (resident(c, t) != 0) return NULL;
    t->pins++;
    changed(c, p, tx, ty);
    return t->px;
}

void canvas_tile_done(struct canvas *c, uint32_t id, long tx, long ty)
{
    struct cv_plane *p = plane_of(c, id);
    struct cv_slot *s = p != NULL ? slot_at(&p->lv[0], tx, ty) : NULL;

    if (s != NULL && s->t != NULL && s->t->pins > 0) s->t->pins--;
}

/* The part of tile `tx`, `ty` a rectangle covers, in the tile's pixels. */
static void span(long x, long y, unsigned w, unsigned h, long tx, long ty,
                 unsigned *x0, unsigned *y0, unsigned *x1, unsigned *y1)
{
    long ax = tx * (long)T, ay = ty * (long)T;
    long l = x > ax ? x : ax, t = y > ay ? y : ay;
    long r = x + (long)w < ax + (long)T ? x + (long)w : ax + (long)T;
    long b = y + (long)h < ay + (long)T ? y + (long)h : ay + (long)T;

    *x0 = (unsigned)(l - ax);
    *y0 = (unsigned)(t - ay);
    *x1 = (unsigned)(r - ax);
    *y1 = (unsigned)(b - ay);
}

int canvas_put(struct canvas *c, uint32_t id, long x, long y, unsigned w, unsigned h,
               const void *rows, size_t pitch)
{
    struct cv_plane *p = plane_of(c, id);
    long tx, ty;

    if (p == NULL) return CANVAS_BAD;
    if (w == 0 || h == 0) return CANVAS_OK;
    for (ty = fdiv(y, T); ty <= fdiv(y + (long)h - 1, T); ty++) {
        for (tx = fdiv(x, T); tx <= fdiv(x + (long)w - 1, T); tx++) {
            unsigned x0, y0, x1, y1, row;
            uint8_t *px = canvas_tile_write(c, id, tx, ty);

            if (px == NULL) return CANVAS_NO_MEMORY;
            span(x, y, w, h, tx, ty, &x0, &y0, &x1, &y1);
            for (row = y0; row < y1; row++) {
                const uint8_t *from = (const uint8_t *)rows
                    + (size_t)(ty * (long)T + row - y) * pitch + (size_t)(tx * (long)T + x0 - x) * p->px_bytes;

                memcpy(px + ((size_t)row * T + x0) * p->px_bytes, from, (size_t)(x1 - x0) * p->px_bytes);
            }
            canvas_tile_done(c, id, tx, ty);
        }
    }
    return CANVAS_OK;
}

int canvas_fill(struct canvas *c, uint32_t id, long x, long y, unsigned w, unsigned h,
                const void *pixel)
{
    struct cv_plane *p = plane_of(c, id);
    uint64_t value = 0;
    long tx, ty;

    if (p == NULL) return CANVAS_BAD;
    if (w == 0 || h == 0) return CANVAS_OK;
    memcpy(&value, pixel, p->px_bytes);

    for (ty = fdiv(y, T); ty <= fdiv(y + (long)h - 1, T); ty++) {
        for (tx = fdiv(x, T); tx <= fdiv(x + (long)w - 1, T); tx++) {
            unsigned x0, y0, x1, y1, row;

            span(x, y, w, h, tx, ty, &x0, &y0, &x1, &y1);
            if (x0 == 0 && y0 == 0 && x1 == T && y1 == T) {
                struct cv_slot *s;
                struct cv_tile *u = NULL;

                if (grow(c, p, tx, ty) != 0) return CANVAS_NO_MEMORY;
                s = slot_at(&p->lv[0], tx, ty);
                if (record(c, p, s, tx, ty) != 0) return CANVAS_NO_MEMORY;
                if (value != p->empty) {
                    if ((u = tile_new(c, CANVAS_UNIFORM, (uint32_t)N * p->px_bytes, 0)) == NULL) return CANVAS_NO_MEMORY;
                    u->value = value;
                }
                slot_put(c, s, u);
                changed(c, p, tx, ty);
            } else {
                uint8_t *px = canvas_tile_write(c, id, tx, ty);

                if (px == NULL) return CANVAS_NO_MEMORY;
                for (row = y0; row < y1; row++) {
                    fill_pixels(px + ((size_t)row * T + x0) * p->px_bytes, value, p->px_bytes, x1 - x0);
                }
                canvas_tile_done(c, id, tx, ty);
            }
        }
    }
    return CANVAS_OK;
}

void canvas_size(const struct canvas *c, unsigned *w, unsigned *h, unsigned *bpc)
{
    *w = c->w;
    *h = c->h;
    *bpc = c->bpc;
}

int canvas_get(struct canvas *c, uint32_t id, long x, long y, unsigned w, unsigned h,
               void *rows, size_t pitch)
{
    struct cv_plane *p = plane_of(c, id);
    long tx, ty;

    if (p == NULL) return CANVAS_BAD;
    if (w == 0 || h == 0) return CANVAS_OK;
    for (ty = fdiv(y, T); ty <= fdiv(y + (long)h - 1, T); ty++) {
        for (tx = fdiv(x, T); tx <= fdiv(x + (long)w - 1, T); tx++) {
            struct cv_slot *s = slot_at(&p->lv[0], tx, ty);
            struct cv_tile *t = s != NULL ? s->t : NULL;
            unsigned x0, y0, x1, y1, row;

            span(x, y, w, h, tx, ty, &x0, &y0, &x1, &y1);
            if (t != NULL && t->kind == CANVAS_FULL && resident(c, t) != 0) return CANVAS_NO_MEMORY;
            for (row = y0; row < y1; row++) {
                uint8_t *to = (uint8_t *)rows + (size_t)(ty * (long)T + row - y) * pitch
                            + (size_t)(tx * (long)T + x0 - x) * p->px_bytes;

                if (t != NULL && t->kind == CANVAS_FULL) {
                    memcpy(to, t->px + ((size_t)row * T + x0) * p->px_bytes, (size_t)(x1 - x0) * p->px_bytes);
                } else {
                    fill_pixels(to, t != NULL ? t->value : p->empty, p->px_bytes, x1 - x0);
                }
            }
        }
    }
    return CANVAS_OK;
}

int canvas_tile_kind(struct canvas *c, uint32_t id, long tx, long ty)
{
    struct cv_plane *p = plane_of(c, id);
    struct cv_slot *s = p != NULL ? slot_at(&p->lv[0], tx, ty) : NULL;

    if (s == NULL || s->t == NULL) return CANVAS_ABSENT;
    return s->t->kind;
}

/*
 * Full tiles of one colour made uniform, and of the empty value absent.
 * The pixels do not change, so neither the pyramid nor an undo step needs
 * to know: a step that remembered the full tile still swaps it back.
 */
void canvas_compact(struct canvas *c)
{
    unsigned i;
    size_t k, j;

    for (i = 0; i < c->nplanes; i++) {
        struct cv_plane *p = &c->planes[i];

        if (p->id == 0) continue;
        for (k = 0; k < (size_t)p->lv[0].w * p->lv[0].h; k++) {
            struct cv_slot *s = &p->lv[0].s[k];
            struct cv_tile *t = s->t, *u = NULL;
            uint64_t v = 0;

            if (t == NULL || t->kind != CANVAS_FULL || t->pins != 0 || resident(c, t) != 0) continue;
            for (j = 1; j < N; j++) if (memcmp(t->px, t->px + j * p->px_bytes, p->px_bytes) != 0) break;
            if (j < N) continue;
            memcpy(&v, t->px, p->px_bytes);
            if (v != p->empty) {
                if ((u = tile_new(c, CANVAS_UNIFORM, t->bytes, 0)) == NULL) continue;
                u->value = v;
            }
            slot_put(c, s, u);
        }
    }
}

/* ---- undo ------------------------------------------------------------------ */

static struct cv_step *step_find(struct canvas *c, uint32_t id, unsigned *at)
{
    unsigned i;

    for (i = 0; i < c->nsteps; i++) {
        if (c->steps[i]->id == id) {
            *at = i;
            return c->steps[i];
        }
    }
    return NULL;
}

static void step_remove(struct canvas *c, unsigned at)
{
    step_free(c, c->steps[at]);
    memmove(&c->steps[at], &c->steps[at + 1], (c->nsteps - at - 1) * sizeof(c->steps[0]));
    c->nsteps--;
}

uint32_t canvas_step_begin(struct canvas *c)
{
    struct cv_step *s;
    unsigned i;

    if (c->open != NULL) canvas_step_end(c);
    for (i = c->nsteps; i > 0; i--) if (c->steps[i - 1]->undone) step_remove(c, i - 1);
    if (c->nsteps == c->cap_steps) {
        unsigned cap = c->cap_steps ? 2 * c->cap_steps : 16;
        struct cv_step **more = realloc(c->steps, cap * sizeof(*more));

        if (more == NULL) return 0;
        c->steps = more;
        c->cap_steps = cap;
    }
    if ((s = calloc(1, sizeof(*s))) == NULL) return 0;
    s->id = ++c->serial;
    if (s->id == 0) s->id = ++c->serial;
    c->steps[c->nsteps++] = s;
    c->open = s;
    return s->id;
}

size_t canvas_step_end(struct canvas *c)
{
    struct cv_step *s = c->open;
    size_t bytes = 0;
    unsigned i;

    if (s == NULL) return 0;
    for (i = 0; i < s->n; i++) {
        if (s->r[i].t != NULL && s->r[i].t->kind == CANVAS_FULL) bytes += s->r[i].t->bytes;
    }
    c->open = NULL;
    return bytes;
}

static void swap(struct canvas *c, struct cv_step *s)
{
    unsigned i;

    for (i = 0; i < s->n; i++) {
        struct cv_record *r = &s->r[i];
        struct cv_plane *p = plane_of(c, r->plane);
        struct cv_slot *slot;
        struct cv_tile *was;

        if (p == NULL || grow(c, p, r->tx, r->ty) != 0) continue;
        slot = slot_at(&p->lv[0], r->tx, r->ty);
        was = slot->t;
        slot->t = r->t;
        if (r->t != NULL) r->t->slot_refs++;
        if (was != NULL) was->slot_refs--;
        r->t = was;
        changed(c, p, r->tx, r->ty);
    }
}

int canvas_step_undo(struct canvas *c, uint32_t id)
{
    unsigned at, i;
    struct cv_step *s;

    if (c->open != NULL) canvas_step_end(c);
    if ((s = step_find(c, id, &at)) == NULL || s->undone) return CANVAS_BAD;
    for (i = at + 1; i < c->nsteps; i++) if (!c->steps[i]->undone) return CANVAS_BAD;
    swap(c, s);
    s->undone = 1;
    return CANVAS_OK;
}

int canvas_step_redo(struct canvas *c, uint32_t id)
{
    unsigned at, i;
    struct cv_step *s;

    if (c->open != NULL) canvas_step_end(c);
    if ((s = step_find(c, id, &at)) == NULL || !s->undone) return CANVAS_BAD;
    for (i = 0; i < at; i++) if (c->steps[i]->undone) return CANVAS_BAD;
    swap(c, s);
    s->undone = 0;
    return CANVAS_OK;
}

void canvas_step_forget(struct canvas *c, uint32_t id)
{
    unsigned at;

    if (step_find(c, id, &at) == NULL) return;
    if (c->open == c->steps[at]) c->open = NULL;
    step_remove(c, at);
}

/* ---- compositing ------------------------------------------------------------ */

/*
 * A pixel layer's tile at level `l` as 16-bit RGBA: the tile itself when it
 * is 16-bit and full (held in `*held` until the blend is done), else made
 * in `scratch`. NULL when it is transparent.
 */
static const uint16_t *pixels16(struct canvas *c, uint32_t id, unsigned l, long tx, long ty,
                                uint16_t *scratch, struct cv_tile **held)
{
    struct cv_plane *p = plane_of(c, id);
    struct cv_tile *t;

    *held = NULL;
    if (p == NULL || (t = plane_tile(c, p, l, tx, ty)) == NULL) return NULL;
    if (t->kind == CANVAS_UNIFORM) {
        uint16_t px[4];
        uint8_t b[4];
        size_t i;

        if (t->value == 0) return NULL;
        if (p->bpc == 2) {
            memcpy(px, &t->value, 8);
        } else {
            memcpy(b, &t->value, 4);
            gfx_widen8(px, b, 4);
        }
        for (i = 0; i < N; i++) memcpy(scratch + 4 * i, px, 8);
        return scratch;
    }
    if (resident(c, t) != 0) return NULL;
    if (p->bpc == 2) {
        t->pins++;
        *held = t;
        return (const uint16_t *)(const void *)t->px;
    }
    gfx_widen8(scratch, t->px, (size_t)N * 4u);
    return scratch;
}

/*
 * A mask's tile at level `l` as a cover from 0 to 65535 in `scratch`; NULL
 * when it covers everything, and `*none` set when it covers nothing.
 */
static const uint16_t *cover16(struct canvas *c, uint32_t id, unsigned l, long tx, long ty,
                               uint16_t *scratch, int *none)
{
    struct cv_plane *p = plane_of(c, id);
    struct cv_tile *t;
    uint8_t v;
    size_t i;

    *none = 0;
    if (p == NULL) return NULL;
    t = plane_tile(c, p, l, tx, ty);
    if (t == NULL || t->kind == CANVAS_UNIFORM) {
        v = (uint8_t)(t == NULL ? p->empty : t->value);
        if (v == 255) return NULL;
        if (v == 0) {
            *none = 1;
            return NULL;
        }
        for (i = 0; i < N; i++) scratch[i] = (uint16_t)(v * 257u);
        return scratch;
    }
    if (resident(c, t) != 0) return NULL;
    gfx_widen8(scratch, t->px, N);
    return scratch;
}

static void run(struct canvas *c, unsigned l, long tx, long ty, int from, int stop, uint16_t *acc);

/* Entry `i`'s content - its pixels, or its group composited on its own -
 * laid on `dst` with its mask, in `blend` at `opacity`, atop or not. */
static void draw(struct canvas *c, unsigned l, long tx, long ty, int i, uint16_t *dst,
                 unsigned blend, uint32_t opacity, int atop)
{
    const struct canvas_entry *e = &c->e[i];
    uint16_t *mask_buf = buf_push(c), *src_buf = buf_push(c);
    const uint16_t *cover = NULL, *src = NULL;
    struct cv_tile *held = NULL;
    int none = 0;

    if (mask_buf == NULL || src_buf == NULL) goto out;
    if (e->mask != 0 && (e->flags & CANVAS_MASK_ON)) cover = cover16(c, e->mask, l, tx, ty, mask_buf, &none);
    if (none) goto out;

    if (e->kind == CANVAS_PIXELS) {
        src = pixels16(c, e->plane, l, tx, ty, src_buf, &held);
    } else {
        memset(src_buf, 0, (size_t)N * 8u);
        run(c, l, tx, ty, c->first[i], -1, src_buf);
        src = src_buf;
    }
    if (src != NULL) {
        if (atop) gfx_blend16_atop(dst, src, N, blend, opacity, cover);
        else gfx_blend16(dst, src, N, blend, opacity, cover);
    }
    if (held != NULL) held->pins--;
out:
    if (src_buf != NULL) buf_pop(c);
    if (mask_buf != NULL) buf_pop(c);
}

/* A group that passes through: its layers onto `acc`, then pulled back. */
static void pass_through(struct canvas *c, unsigned l, long tx, long ty, int i, uint16_t *acc)
{
    const struct canvas_entry *e = &c->e[i];
    uint16_t *was = buf_push(c), *mask_buf = buf_push(c);
    const uint16_t *cover = NULL;
    int none = 0;

    if (was != NULL && mask_buf != NULL) {
        memcpy(was, acc, (size_t)N * 8u);
        run(c, l, tx, ty, c->first[i], -1, acc);
        if (e->mask != 0 && (e->flags & CANVAS_MASK_ON)) cover = cover16(c, e->mask, l, tx, ty, mask_buf, &none);
        if (none) memcpy(acc, was, (size_t)N * 8u);
        else gfx_lerp16(acc, was, N, e->opacity, cover);
    }
    if (mask_buf != NULL) buf_pop(c);
    if (was != NULL) buf_pop(c);
}

/* Siblings from `from` up to `stop` (not including it), onto `acc`. */
static void run(struct canvas *c, unsigned l, long tx, long ty, int from, int stop, uint16_t *acc)
{
    int i = from;

    while (i != -1 && i != stop) {
        const struct canvas_entry *e = &c->e[i];
        int j = c->next[i];

        while (j != -1 && j != stop && (c->e[j].flags & CANVAS_CLIP)) j = c->next[j];

        if (e->flags & CANVAS_VISIBLE) {
            if (j != c->next[i]) {
                /* A base and the layers clipped to it, on their own. */
                uint16_t *b = buf_push(c);
                int k;

                if (b != NULL) {
                    memset(b, 0, (size_t)N * 8u);
                    draw(c, l, tx, ty, i, b, GFX_BLEND_NORMAL, 65535u, 0);
                    for (k = c->next[i]; k != j; k = c->next[k]) {
                        if (c->e[k].flags & CANVAS_VISIBLE) draw(c, l, tx, ty, k, b, c->e[k].blend, c->e[k].opacity, 1);
                    }
                    gfx_blend16(acc, b, N, e->blend, e->opacity, NULL);
                    buf_pop(c);
                }
            } else if (e->kind == CANVAS_GROUP && (e->flags & CANVAS_PASS_THROUGH)) {
                pass_through(c, l, tx, ty, i, acc);
            } else {
                draw(c, l, tx, ty, i, acc, e->blend, e->opacity, 0);
            }
        }
        i = j;
    }
}

static void composite_tile(struct canvas *c, unsigned l, long tx, long ty, uint16_t *acc)
{
    struct cv_slot *s = c->focus_at >= 0 ? slot_at(&c->below[l], tx, ty) : NULL;

    memset(acc, 0, (size_t)N * 8u);
    if (s == NULL) {
        run(c, l, tx, ty, c->root, -1, acc);
        return;
    }
    if (s->valid && s->t != NULL && resident(c, s->t) == 0) {
        memcpy(acc, s->t->px, (size_t)N * 8u);
        c->st.below_hits++;
    } else {
        struct cv_tile *t;

        run(c, l, tx, ty, c->root, c->focus_at, acc);
        c->st.below_misses++;
        if ((t = tile_new(c, CANVAS_FULL, (uint32_t)N * 8u, 1)) != NULL) {
            memcpy(t->px, acc, (size_t)N * 8u);
            t->owner = s;
            s->valid = 1;
            slot_put(c, s, t);
        }
    }
    run(c, l, tx, ty, c->focus_at, -1, acc);
}

int canvas_render(struct canvas *c, unsigned l, long x, long y, unsigned w, unsigned h,
                  uint16_t *out, size_t pitch)
{
    uint16_t *acc;
    long tx, ty;

    if (l >= CANVAS_LEVELS) return CANVAS_BAD;
    if (w == 0 || h == 0) return CANVAS_OK;
    if ((acc = buf_push(c)) == NULL) return CANVAS_NO_MEMORY;

    for (ty = fdiv(y, T); ty <= fdiv(y + (long)h - 1, T); ty++) {
        for (tx = fdiv(x, T); tx <= fdiv(x + (long)w - 1, T); tx++) {
            unsigned x0, y0, x1, y1, row;

            composite_tile(c, l, tx, ty, acc);
            span(x, y, w, h, tx, ty, &x0, &y0, &x1, &y1);
            for (row = y0; row < y1; row++) {
                memcpy(out + ((size_t)(ty * (long)T + row - y) * pitch + (size_t)(tx * (long)T + x0 - x)) * 4u,
                       acc + ((size_t)row * T + x0) * 4u, (size_t)(x1 - x0) * 8u);
            }
        }
    }
    buf_pop(c);
    return CANVAS_OK;
}

/* ---- the budget ------------------------------------------------------------ */

int canvas_budget(struct canvas *c, size_t bytes)
{
    c->budget = bytes;
    evict(c, 0);
    return CANVAS_OK;
}

void canvas_spill_to(struct canvas *c, const struct canvas_spill *io)
{
    if (io != NULL && io->write != NULL && io->read != NULL) {
        c->io = *io;
        c->has_io = 1;
    } else {
        c->has_io = 0;
    }
}

void canvas_stats(const struct canvas *c, struct canvas_stats *s)
{
    *s = c->st;
    s->resident = c->resident;
    s->budget = c->budget;
}
