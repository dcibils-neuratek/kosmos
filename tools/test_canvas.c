/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Canvas Kit's core (`user/kits/canvas/canvas_core.c`, `docs/photoedit.md`
 * P1) held to a model that has no tiles at all: every plane kept here as one
 * whole picture, written by the same operations, and a compositor that works
 * on whole pictures a channel at a time (`gfx_blend16_scalar`).
 *
 *   1. Undo by tiles: a step of random writes - rectangles put, rectangles
 *      filled (whole tiles become uniform, or absent), tiles written
 *      directly, a duplicated layer painted - leaves every plane it touched
 *      as the model says; undone, every plane is what it was before, pixel
 *      for pixel and tile kind for tile kind; redone, what it was after.
 *      At the end every step is undone, back to the beginning, and redone.
 *      A duplicated plane's original is never changed by painting the copy.
 *   2. A hundred random stacks at each depth - pixel layers and groups
 *      nested three deep, isolated and passing through, clipped layers and
 *      their bases, masks on and off, every blend mode, opacities of 0, full
 *      and between - rendered at levels 0 to 3 equal the whole-picture
 *      compositor to the bit, over rectangles that start and end inside
 *      tiles and reach past the canvas's edge.
 *      Every fourth stack is rendered, a step painted on one of its layers
 *      and rendered, and the step undone and rendered once more, so that
 *      what undo puts back is never drawn from smaller levels made of what
 *      it took away.
 *   3. The cache under the focus: with a layer focused, a render equals the
 *      reference twice over, the second from the cache; a write under the
 *      focus and a write to the focus each still equal it.
 *   4. The budget: with room for four tiles and a spill file in memory, the
 *      stacks and the undo rounds give the same pixels as with no budget,
 *      and tiles were spilled, read back, and caches dropped; with no spill
 *      file only caches go, and the pixels are still the same.
 *   5. Refusals: a stack with a repeated id, a parent that is not a group or
 *      comes later, an unknown flag, a mask that is a pixel plane; deleting
 *      a plane an undo step holds.
 *
 * The control is a build, `test_canvas_nocopy`, compiled with
 * `-DCANVAS_CONTROL_NOCOPY`: the kit writes a tile an undo step shares
 * where it is, without copying it, and check 1 must fail.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "blendmode.h"
#include "canvas_core.h"

#define T CANVAS_TILE
#define W 333                           /* the canvas */
#define H 251
#define O (-128)                        /* the model's region at level 0: from O, SX by SY */
#define SX 640
#define SY 512
#define MAXP 96
#define MAXE 24

static unsigned failures, checks;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        if (failures < 40) printf("  %s\n", what);
    }
}

static uint64_t seed = 0x9e3779b97f4a7c15ull;

static uint32_t rnd(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 7;
    seed ^= seed << 17;
    return (uint32_t)(seed >> 16);
}

static uint32_t below(uint32_t n)
{
    return rnd() % n;
}

/* ---- the model: one whole picture a plane ------------------------------ */

struct mplane {
    uint32_t id;
    unsigned ch, bpc, pxb;
    uint8_t fill;
    uint8_t *px;                        /* SX by SY from (O, O) */
};

static struct canvas *cv;
static unsigned depth;
static struct mplane mp[MAXP];
static unsigned nmp, npix, nmask;
static uint32_t pix_ids[MAXP], mask_ids[MAXP], id_seq;

static struct mplane *model(uint32_t id)
{
    unsigned i;

    for (i = 0; i < nmp; i++) if (mp[i].id == id) return &mp[i];
    return NULL;
}

static uint8_t *at(struct mplane *m, long x, long y)
{
    return m->px + ((size_t)(y - O) * SX + (size_t)(x - O)) * m->pxb;
}

static void empty_of(struct mplane *m, uint8_t *px)
{
    memset(px, 0, 8);
    if (m->ch == 1) px[0] = m->fill;
}

/* A random pixel of the plane's kind, premultiplied, often opaque or clear. */
static void random_pixel(struct mplane *m, uint8_t *px)
{
    unsigned k, r = below(8);

    memset(px, 0, 8);
    if (m->ch == 1) {
        px[0] = r == 0 ? 0 : r == 1 ? 255 : (uint8_t)rnd();
        return;
    }
    if (m->bpc == 1) {
        uint8_t a = r < 3 ? 255 : r == 3 ? 0 : (uint8_t)rnd();

        for (k = 0; k < 3; k++) px[k] = (uint8_t)(rnd() % (a + 1u));
        px[3] = a;
    } else {
        uint16_t v[4], a = r < 3 ? 65535 : r == 3 ? 0 : (uint16_t)rnd();

        for (k = 0; k < 3; k++) v[k] = (uint16_t)(rnd() % (a + 1u));
        v[3] = a;
        memcpy(px, v, 8);
    }
}

static uint32_t new_plane(unsigned ch, uint8_t fill)
{
    struct mplane *m = &mp[nmp];
    uint8_t e[8];
    size_t i;

    m->id = ++id_seq;
    m->ch = ch;
    m->bpc = ch == 4 ? depth / 8 : 1;
    m->pxb = m->ch * m->bpc;
    m->fill = fill;
    m->px = malloc((size_t)SX * SY * m->pxb);
    empty_of(m, e);
    for (i = 0; i < (size_t)SX * SY; i++) memcpy(m->px + i * m->pxb, e, m->pxb);
    check(canvas_plane_new(cv, m->id, ch, fill) == CANVAS_OK, "a plane is made");
    nmp++;
    if (ch == 4) pix_ids[npix++] = m->id;
    else mask_ids[nmask++] = m->id;
    return m->id;
}

static uint32_t copy_plane(uint32_t from)
{
    struct mplane *a = model(from), *b = &mp[nmp];

    *b = *a;
    b->id = ++id_seq;
    b->px = malloc((size_t)SX * SY * a->pxb);
    memcpy(b->px, a->px, (size_t)SX * SY * a->pxb);
    check(canvas_plane_copy(cv, from, b->id) == CANVAS_OK, "a plane is copied");
    nmp++;
    if (b->ch == 4) pix_ids[npix++] = b->id;
    else mask_ids[nmask++] = b->id;
    return b->id;
}

static void random_rect(long *x, long *y, unsigned *w, unsigned *h, unsigned most)
{
    *w = 1 + below(most);
    *h = 1 + below(most);
    if (below(4) == 0) {                /* whole tiles, so fills become uniform */
        *w = T * (1 + below(3));
        *h = T * (1 + below(2));
        *x = O + (long)T * below((SX - *w) / T + 1);
        *y = O + (long)T * below((SY - *h) / T + 1);
        return;
    }
    *x = O + (long)below(SX - *w + 1);
    *y = O + (long)below(SY - *h + 1);
}

static void op_put(struct mplane *m)
{
    long x, y, r;
    unsigned w, h, i;
    uint8_t *rows, px[8];

    random_rect(&x, &y, &w, &h, 200);
    rows = malloc((size_t)w * h * m->pxb);
    random_pixel(m, px);
    for (i = 0; i < w * h; i++) {
        if (below(4) != 0) random_pixel(m, px);  /* runs of one pixel as well */
        memcpy(rows + (size_t)i * m->pxb, px, m->pxb);
    }
    check(canvas_put(cv, m->id, x, y, w, h, rows, (size_t)w * m->pxb) == CANVAS_OK, "a put is taken");
    for (r = 0; r < (long)h; r++) memcpy(at(m, x, y + r), rows + (size_t)r * w * m->pxb, (size_t)w * m->pxb);
    free(rows);
}

static void op_fill(struct mplane *m)
{
    long x, y, r, k;
    unsigned w, h;
    uint8_t px[8];

    random_rect(&x, &y, &w, &h, 300);
    if (below(3) == 0) empty_of(m, px);
    else random_pixel(m, px);
    check(canvas_fill(cv, m->id, x, y, w, h, px) == CANVAS_OK, "a fill is taken");
    for (r = 0; r < (long)h; r++) for (k = 0; k < (long)w; k++) memcpy(at(m, x + k, y + r), px, m->pxb);
}

static void op_tile(struct mplane *m)
{
    long tx = (long)(O / (long)T) + (long)below(SX / T), ty = (long)(O / (long)T) + (long)below(SY / T);
    unsigned x0 = below(T), y0 = below(T), x1 = x0 + 1 + below(T - x0), y1 = y0 + 1 + below(T - y0), x, y;
    uint8_t *tile = canvas_tile_write(cv, m->id, tx, ty), px[8];

    check(tile != NULL, "a tile to write is given");
    if (tile == NULL) return;
    for (y = y0; y < y1; y++) {
        for (x = x0; x < x1; x++) {
            random_pixel(m, px);
            memcpy(tile + ((size_t)y * T + x) * m->pxb, px, m->pxb);
            memcpy(at(m, tx * (long)T + x, ty * (long)T + y), px, m->pxb);
        }
    }
    canvas_tile_done(cv, m->id, tx, ty);
}

static void op_random(struct mplane *m)
{
    switch (below(3)) {
    case 0: op_put(m); break;
    case 1: op_fill(m); break;
    default: op_tile(m); break;
    }
}

/* The plane as the kit has it, over the model's whole region. */
static uint8_t *read_back(struct mplane *m)
{
    uint8_t *b = malloc((size_t)SX * SY * m->pxb);

    if (canvas_get(cv, m->id, O, O, SX, SY, b, (size_t)SX * m->pxb) != CANVAS_OK) memset(b, 0xa5, 1);
    return b;
}

static int same_as(struct mplane *m, const uint8_t *want)
{
    uint8_t *b = read_back(m);
    int same = memcmp(b, want, (size_t)SX * SY * m->pxb) == 0;

    free(b);
    return same;
}

#define NTILES ((SX / T) * (SY / T))

static void kinds(struct mplane *m, int *k)
{
    unsigned i;

    for (i = 0; i < NTILES; i++) {
        k[i] = canvas_tile_kind(cv, m->id, (long)(O / (long)T) + (long)(i % (SX / T)),
                                (long)(O / (long)T) + (long)(i / (SX / T)));
    }
}

/* ---- 1. undo by tiles ------------------------------------------------------ */

static uint32_t steps[4096];
static unsigned nsteps;

static void undo_rounds(unsigned rounds)
{
    unsigned r;

    for (r = 0; r < rounds; r++) {
        struct mplane *touched[6];
        uint8_t *before[6], *after[6];
        int kb[6][NTILES], ka[NTILES];
        unsigned nt = 0, i, nops = 1 + below(3);
        uint32_t original = 0, id;
        char what[160];

        if (below(6) == 0 && nmp < MAXP - 2) {      /* a duplicated layer, then painted */
            original = pix_ids[below(npix)];
            touched[nt++] = model(copy_plane(original));
            touched[nt++] = model(original);
        }
        while (nt < nops + (original ? 2u : 0u)) {
            struct mplane *m = model(below(5) == 0 ? mask_ids[below(nmask)] : pix_ids[below(npix)]);

            for (i = 0; i < nt; i++) if (touched[i] == m) break;
            if (i == nt) touched[nt++] = m;
            else break;
        }
        for (i = 0; i < nt; i++) {
            before[i] = malloc((size_t)SX * SY * touched[i]->pxb);
            memcpy(before[i], touched[i]->px, (size_t)SX * SY * touched[i]->pxb);
            kinds(touched[i], kb[i]);
        }

        id = canvas_step_begin(cv);
        check(id != 0, "a step begins");
        steps[nsteps++] = id;
        if (original) {
            op_random(touched[0]);
            op_random(touched[0]);
        }
        for (i = original ? 2 : 0; i < nt; i++) op_random(touched[i]);
        canvas_step_end(cv);

        for (i = 0; i < nt; i++) {
            snprintf(what, sizeof what, "round %u: plane %u is what was written", r, (unsigned)touched[i]->id);
            check(same_as(touched[i], touched[i]->px), what);
            after[i] = malloc((size_t)SX * SY * touched[i]->pxb);
            memcpy(after[i], touched[i]->px, (size_t)SX * SY * touched[i]->pxb);
        }
        if (original) check(memcmp(model(original)->px, before[1], (size_t)SX * SY * model(original)->pxb) == 0,
                            "painting a copy leaves its original");

        check(canvas_step_undo(cv, id) == CANVAS_OK, "a step is undone");
        for (i = 0; i < nt; i++) {
            snprintf(what, sizeof what, "round %u: plane %u undone is what it was", r, (unsigned)touched[i]->id);
            check(same_as(touched[i], before[i]), what);
            kinds(touched[i], ka);
            snprintf(what, sizeof what, "round %u: plane %u undone has the tiles it had", r, (unsigned)touched[i]->id);
            check(memcmp(ka, kb[i], sizeof ka) == 0, what);
        }
        check(canvas_step_redo(cv, id) == CANVAS_OK, "a step is redone");
        for (i = 0; i < nt; i++) {
            snprintf(what, sizeof what, "round %u: plane %u redone is what it became", r, (unsigned)touched[i]->id);
            check(same_as(touched[i], after[i]), what);
        }
        if (below(8) == 0) {
            canvas_compact(cv);
            for (i = 0; i < nt; i++) check(same_as(touched[i], after[i]), "compacting changes no pixel");
        }
        for (i = 0; i < nt; i++) {
            free(before[i]);
            free(after[i]);
        }
    }
}

/* Every step undone back to `start` and redone, against the whole model. */
static void undo_everything(uint8_t **start, unsigned nstart)
{
    unsigned i;
    int ok = 1;

    for (i = nsteps; i > 0; i--) ok &= canvas_step_undo(cv, steps[i - 1]) == CANVAS_OK;
    check(ok, "every step undoes, newest first");
    for (i = 0; i < nstart; i++) check(same_as(&mp[i], start[i]), "every step undone is the beginning");
    ok = 1;
    for (i = 0; i < nsteps; i++) ok &= canvas_step_redo(cv, steps[i]) == CANVAS_OK;
    check(ok, "every step redoes, oldest first");
    for (i = 0; i < nmp; i++) check(same_as(&mp[i], mp[i].px), "every step redone is the end");
    check(canvas_step_redo(cv, steps[0]) == CANVAS_BAD, "a step that is done is not redone");
    if (nsteps > 1) check(canvas_step_undo(cv, steps[0]) == CANVAS_BAD, "only the newest step undoes");
}

/* ---- the whole-picture compositor ------------------------------------------- */

static struct canvas_entry stack[MAXE];
static unsigned nstack;
static int first[MAXE], next_of[MAXE], root;

static uint8_t *levels[MAXP][4];

/* A plane at level `l`, as one picture of (SX >> l) by (SY >> l) from O >> l. */
static uint8_t *level_of(struct mplane *m, unsigned l)
{
    unsigned i = (unsigned)(m - mp), x, y, ch, w = SX >> l, h = SY >> l;
    uint8_t *up, *o;

    if (l == 0) return m->px;
    if (levels[i][l] != NULL) return levels[i][l];
    up = level_of(m, l - 1);
    o = levels[i][l] = malloc((size_t)w * h * m->pxb);
    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            for (ch = 0; ch < m->ch; ch++) {
                uint32_t s = 0, k;

                for (k = 0; k < 4; k++) {
                    const uint8_t *p = up + ((size_t)(2 * y + k / 2) * (2 * w) + 2 * x + k % 2) * m->pxb + ch * m->bpc;

                    if (m->bpc == 1) s += *p;
                    else { uint16_t v; memcpy(&v, p, 2); s += v; }
                }
                s = (s + 2) >> 2;
                if (m->bpc == 1) o[((size_t)y * w + x) * m->pxb + ch] = (uint8_t)s;
                else { uint16_t v = (uint16_t)s; memcpy(o + ((size_t)y * w + x) * m->pxb + 2 * ch, &v, 2); }
            }
        }
    }
    return o;
}

static void levels_forget(void)
{
    unsigned i, l;

    for (i = 0; i < MAXP; i++) for (l = 1; l < 4; l++) { free(levels[i][l]); levels[i][l] = NULL; }
}

struct view { unsigned l; long x, y; unsigned w, h; };

/* A plane's rectangle as 16-bit pixels (`ch` 4) or as a cover (`ch` 1). */
static void extract(struct mplane *m, const struct view *v, uint16_t *out)
{
    unsigned row, x, lw = SX >> v->l;
    long lo = O >> v->l;
    const uint8_t *pic = level_of(m, v->l);

    for (row = 0; row < v->h; row++) {
        for (x = 0; x < v->w; x++) {
            const uint8_t *p = pic + ((size_t)(v->y + row - lo) * lw + (size_t)(v->x + x - lo)) * m->pxb;
            size_t i = (size_t)row * v->w + x;

            if (m->ch == 1) out[i] = (uint16_t)(p[0] * 257u);
            else if (m->bpc == 1) gfx_widen8(out + 4 * i, p, 4);
            else memcpy(out + 4 * i, p, 8);
        }
    }
}

static void ref_run(const struct view *v, int from, int stop, uint16_t *acc);

static void ref_draw(const struct view *v, int i, uint16_t *dst, unsigned blend, uint32_t opacity, int atop)
{
    const struct canvas_entry *e = &stack[i];
    size_t n = (size_t)v->w * v->h;
    uint16_t *cover = NULL, *src = calloc(n, 8);

    if (e->mask != 0 && (e->flags & CANVAS_MASK_ON)) {
        cover = malloc(n * 2);
        extract(model(e->mask), v, cover);
    }
    if (e->kind == CANVAS_PIXELS) extract(model(e->plane), v, src);
    else ref_run(v, first[i], -1, src);
    gfx_blend16_scalar(dst, src, n, blend, opacity, cover, atop);
    free(src);
    free(cover);
}

static void ref_run(const struct view *v, int from, int stop, uint16_t *acc)
{
    size_t n = (size_t)v->w * v->h;
    int i = from;

    while (i != -1 && i != stop) {
        const struct canvas_entry *e = &stack[i];
        int j = next_of[i];

        while (j != -1 && j != stop && (stack[j].flags & CANVAS_CLIP)) j = next_of[j];
        if (e->flags & CANVAS_VISIBLE) {
            if (j != next_of[i]) {
                uint16_t *b = calloc(n, 8);
                int k;

                ref_draw(v, i, b, GFX_BLEND_NORMAL, 65535u, 0);
                for (k = next_of[i]; k != j; k = next_of[k]) {
                    if (stack[k].flags & CANVAS_VISIBLE) ref_draw(v, k, b, stack[k].blend, stack[k].opacity, 1);
                }
                gfx_blend16_scalar(acc, b, n, e->blend, e->opacity, NULL, 0);
                free(b);
            } else if (e->kind == CANVAS_GROUP && (e->flags & CANVAS_PASS_THROUGH)) {
                uint16_t *was = malloc(n * 8), *cover = NULL;

                memcpy(was, acc, n * 8);
                ref_run(v, first[i], -1, acc);
                if (e->mask != 0 && (e->flags & CANVAS_MASK_ON)) {
                    cover = malloc(n * 2);
                    extract(model(e->mask), v, cover);
                }
                gfx_lerp16_scalar(acc, was, n, e->opacity, cover);
                free(was);
                free(cover);
            } else {
                ref_draw(v, i, acc, e->blend, e->opacity, 0);
            }
        }
        i = j;
    }
}

static void tree(void)
{
    int last[MAXE], root_last = -1;
    unsigned i, k;

    root = -1;
    for (i = 0; i < nstack; i++) first[i] = next_of[i] = last[i] = -1;
    for (i = 0; i < nstack; i++) {
        if (stack[i].parent == 0) {
            if (root_last < 0) root = (int)i; else next_of[root_last] = (int)i;
            root_last = (int)i;
            continue;
        }
        for (k = 0; k < i; k++) {
            if (stack[k].id == stack[i].parent) {
                if (last[k] < 0) first[k] = (int)i; else next_of[last[k]] = (int)i;
                last[k] = (int)i;
            }
        }
    }
}

static void gen(uint32_t parent, unsigned deep)
{
    unsigned n = 1 + below(4), i;

    for (i = 0; i < n && nstack < MAXE - 1; i++) {
        struct canvas_entry *e = &stack[nstack++];
        unsigned r = below(10);

        memset(e, 0, sizeof(*e));
        e->id = 1000 + nstack;
        e->parent = parent;
        e->kind = deep < 3 && below(4) == 0 ? CANVAS_GROUP : CANVAS_PIXELS;
        e->flags = below(10) != 0 ? CANVAS_VISIBLE : 0;
        if (below(4) == 0) e->flags |= CANVAS_CLIP;
        if (below(3) == 0) {
            e->mask = mask_ids[below(nmask)];
            if (below(4) != 0) e->flags |= CANVAS_MASK_ON;
        }
        if (e->kind == CANVAS_GROUP && below(2) == 0) e->flags |= CANVAS_PASS_THROUGH;
        e->blend = below(GFX_BLEND_MODES);
        e->opacity = r < 4 ? 65535u : r == 4 ? 0u : below(65536);
        if (e->kind == CANVAS_PIXELS) e->plane = pix_ids[below(npix)];
        else gen(e->id, deep + 1);
    }
}

static void random_stack(void)
{
    nstack = 0;
    gen(0, 0);
    tree();
}

/* The kit's render of `v` against the reference's, to the bit. */
static int render_matches(const struct view *v, const char *what)
{
    size_t n = (size_t)v->w * v->h, i;
    uint16_t *got = malloc(n * 8), *want = calloc(n, 8);
    int same;
    char line[200];

    check(canvas_render(cv, v->l, v->x, v->y, v->w, v->h, got, v->w) == CANVAS_OK, "a render is done");
    ref_run(v, root, -1, want);
    same = memcmp(got, want, n * 8) == 0;
    if (!same) {
        for (i = 0; i < n * 4 && got[i] == want[i]; i++) {}
        snprintf(line, sizeof line, "%s: level %u at %ld,%ld: pixel %zu,%zu channel %zu is %u, wanted %u",
                 what, v->l, v->x, v->y, (i / 4) % v->w, (i / 4) / v->w, i % 4, got[i], want[i]);
    }
    check(same, same ? what : line);
    free(got);
    free(want);
    return same;
}

/* Level 0 a rectangle that starts and ends inside tiles; 1 to 3 the canvas
 * and a margin past its edge. */
static void view_of(unsigned l, struct view *v)
{
    v->l = l;
    if (l == 0) {
        v->w = 150 + below(60);
        v->h = 120 + below(50);
        v->x = -40 + (long)below(W + 80 - v->w);
        v->y = -40 + (long)below(H + 80 - v->h);
    } else {
        v->x = -(32L >> l);
        v->y = -(32L >> l);
        v->w = ((W + 32 + (1u << l) - 1) >> l) + (32u >> l);
        v->h = ((H + 32 + (1u << l) - 1) >> l) + (32u >> l);
    }
}

static int stack_matches(const char *what)
{
    struct view v;
    unsigned l;
    int all = 1;

    levels_forget();
    for (l = 0; l < 4; l++) {
        view_of(l, &v);
        all &= render_matches(&v, what);
    }
    return all;
}

/* A step on a layer of the stack, rendered - so its smaller levels are
 * made - then undone and rendered again: what undo puts back must not be
 * drawn from levels made of what it took away. */
static void undo_after_render(const char *what)
{
    struct mplane *m = model(pix_ids[below(npix)]);
    size_t bytes = (size_t)SX * SY * m->pxb;
    uint8_t *was = malloc(bytes);
    unsigned i;
    uint32_t id;
    char line[120];

    for (i = 0; i < nstack; i++) if (stack[i].kind == CANVAS_PIXELS && below(2) == 0) m = model(stack[i].plane);
    bytes = (size_t)SX * SY * m->pxb;
    was = realloc(was, bytes);
    memcpy(was, m->px, bytes);
    stack_matches(what);
    id = canvas_step_begin(cv);
    op_put(m);
    op_fill(m);
    canvas_step_end(cv);
    snprintf(line, sizeof line, "%s, after a step", what);
    stack_matches(line);
    check(canvas_step_undo(cv, id) == CANVAS_OK, "the step is undone");
    memcpy(m->px, was, bytes);
    snprintf(line, sizeof line, "%s, the step undone", what);
    stack_matches(line);
    free(was);
}

/* ---- 3. the focus ---------------------------------------------------------- */

static void focus_round(void)
{
    struct canvas_stats a, b;
    struct view v;
    int at = -1, i, k;
    uint32_t id;

    for (i = root; i != -1; i = next_of[i]) {
        if (!(stack[i].flags & CANVAS_CLIP) && (next_of[i] == -1 || !(stack[next_of[i]].flags & CANVAS_CLIP))) {
            at = i;
            if (below(2) == 0) break;
        }
    }
    if (at < 0) return;
    check(canvas_focus(cv, stack[at].id) == CANVAS_OK, "a layer is focused");
    view_of(1, &v);
    levels_forget();
    render_matches(&v, "focused, the first time");
    canvas_stats(cv, &a);
    render_matches(&v, "focused, from the cache");
    canvas_stats(cv, &b);
    /* Past a budget of four tiles the cache is what goes first, so the
     * second render is only promised to use it with room to keep it. */
    check(at == root || b.budget < 64u * T * T * 8u || b.below_hits > a.below_hits,
          "the second render uses the cache");

    /* A write under the focus, then to the focus, each in a step. */
    for (k = 0; k < 2; k++) {
        struct mplane *m = NULL;

        if (k == 0) {
            for (i = root; i != at; i = next_of[i]) if (stack[i].kind == CANVAS_PIXELS) m = model(stack[i].plane);
        } else if (stack[at].kind == CANVAS_PIXELS) {
            m = model(stack[at].plane);
        }
        if (m == NULL) continue;
        id = canvas_step_begin(cv);
        steps[nsteps++] = id;
        op_put(m);
        op_fill(m);
        canvas_step_end(cv);
        levels_forget();
        render_matches(&v, k == 0 ? "focused, after a write under it" : "focused, after a write to it");
    }
    check(canvas_focus(cv, 0) == CANVAS_OK, "the focus is let go");
}

/* ---- 4. the spill file in memory -------------------------------------------- */

struct memfile { uint8_t *b; size_t n; };

static int mem_write(void *user, uint64_t at, const void *bytes, size_t n)
{
    struct memfile *f = user;

    if (at + n > f->n) {
        uint8_t *more = realloc(f->b, at + n);

        if (more == NULL) return -1;
        f->b = more;
        f->n = at + n;
    }
    memcpy(f->b + at, bytes, n);
    return 0;
}

static int mem_read(void *user, uint64_t at, void *bytes, size_t n)
{
    struct memfile *f = user;

    if (at + n > f->n) return -1;
    memcpy(bytes, f->b + at, n);
    return 0;
}

/* ---- each depth ---------------------------------------------------------------- */

static void refusals(void)
{
    struct canvas_entry e[3];
    uint32_t spare;

    memset(e, 0, sizeof e);
    e[0].id = 1; e[0].kind = CANVAS_GROUP; e[0].flags = CANVAS_VISIBLE; e[0].opacity = 65535;
    e[1].id = 2; e[1].parent = 1; e[1].kind = CANVAS_PIXELS; e[1].plane = pix_ids[0]; e[1].opacity = 65535;
    check(canvas_set(cv, e, 2) == CANVAS_OK, "a group and its layer are a stack");
    e[1].id = 1;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a repeated id is refused");
    e[1].id = 2; e[1].parent = 3;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a parent that is not there is refused");
    e[1].parent = 2;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a layer its own parent is refused");
    e[2] = e[1]; e[2].id = 3; e[1].parent = 3; e[2].parent = 0;
    check(canvas_set(cv, e, 3) == CANVAS_BAD, "a parent after its child is refused");
    e[1].parent = 1; e[1].flags = 1u << 7;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "an unknown flag is refused");
    e[1].flags = 0; e[1].mask = pix_ids[1];
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a pixel plane as a mask is refused");
    e[1].mask = 0; e[1].plane = mask_ids[0];
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a mask plane as a picture is refused");
    e[1].plane = 999999;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a plane that is not there is refused");
    e[1].plane = pix_ids[0]; e[1].blend = GFX_BLEND_MODES;
    check(canvas_set(cv, e, 2) == CANVAS_BAD, "a mode past the last is refused");

    check(canvas_plane_new(cv, pix_ids[0], 4, 0) == CANVAS_BAD, "a plane id is not made twice");
    check(canvas_plane_new(cv, 0, 4, 0) == CANVAS_BAD, "a plane id 0 is refused");
    spare = ++id_seq;
    check(canvas_plane_new(cv, spare, 4, 0) == CANVAS_OK && canvas_plane_delete(cv, spare) == CANVAS_OK,
          "a plane no step holds is deleted");
}

static void one_depth(unsigned bits)
{
    uint8_t *start[MAXP];
    unsigned nstart, i, s;
    struct memfile f = { NULL, 0 };
    struct canvas_spill io = { &f, mem_write, mem_read };
    struct canvas_stats st;
    char what[80];
    clock_t t0 = clock();

    depth = bits;
    nmp = npix = nmask = nsteps = 0;
    cv = canvas_new(W, H, bits);
    check(cv != NULL, "a canvas is made");
    check(canvas_new(W, H, 12) == NULL, "a depth of 12 is refused");
    for (i = 0; i < 6; i++) new_plane(4, 0);
    new_plane(1, 255);
    new_plane(1, 0);
    new_plane(1, 255);
    for (i = 0; i < 40; i++) op_random(&mp[below(nmp)]);
    refusals();

    /* 1. */
    nstart = nmp;
    for (i = 0; i < nstart; i++) start[i] = read_back(&mp[i]);
    undo_rounds(120);
    undo_everything(start, nstart);
    for (i = 0; i < nstart; i++) free(start[i]);
    steps[nsteps++] = canvas_step_begin(cv);
    op_put(model(pix_ids[0]));
    canvas_step_end(cv);
    check(canvas_plane_delete(cv, pix_ids[0]) == CANVAS_BUSY, "a plane an undo step holds is not deleted");

    /* 2. and 3. */
    for (s = 0; s < 100; s++) {
        for (i = below(3); i > 0; i--) op_random(model(pix_ids[below(npix)]));
        random_stack();
        check(canvas_set(cv, stack, nstack) == CANVAS_OK, "a random stack is taken");
        snprintf(what, sizeof what, "%u bits, stack %u", bits, s);
        if (s % 4 == 1) undo_after_render(what);
        else stack_matches(what);
        if (s % 5 == 0) focus_round();
    }

    /* 4. Four tiles of room and a spill file, then none. */
    canvas_spill_to(cv, &io);
    canvas_budget(cv, 4u * T * T * 8u);
    for (s = 0; s < 15; s++) {
        random_stack();
        canvas_set(cv, stack, nstack);
        snprintf(what, sizeof what, "%u bits, past the budget, stack %u", bits, s);
        if (s % 4 == 1) undo_after_render(what);
        else stack_matches(what);
        if (s % 5 == 0) focus_round();
    }
    undo_rounds(20);
    canvas_stats(cv, &st);
    check(st.spill_writes > 0, "past the budget, tiles were spilled");
    check(st.spill_reads > 0, "past the budget, spilled tiles were read back");
    check(st.cache_drops > 0, "past the budget, caches were dropped");
    canvas_budget(cv, 4u * T * T * 8u);
    canvas_stats(cv, &st);
    check(st.resident <= st.budget, "with nothing held, the budget is kept");
    printf("  %u bits: %u tiles spilled now, %u writes, %u reads, %u caches dropped, %zu KB resident\n",
           bits, st.spilled, st.spill_writes, st.spill_reads, st.cache_drops, st.resident / 1024);

    canvas_spill_to(cv, NULL);
    canvas_budget(cv, 2u * T * T * 8u);
    for (s = 0; s < 5; s++) {
        random_stack();
        canvas_set(cv, stack, nstack);
        snprintf(what, sizeof what, "%u bits, no spill file, stack %u", bits, s);
        stack_matches(what);
    }
    canvas_budget(cv, (size_t)-1);
    random_stack();
    canvas_set(cv, stack, nstack);
    stack_matches("with the budget lifted again");
    for (i = 0; i < nmp; i++) check(same_as(&mp[i], mp[i].px), "every plane survives the budget");

    canvas_free(cv);
    levels_forget();
    for (i = 0; i < nmp; i++) free(mp[i].px);
    free(f.b);
    printf("  %u bits: %u planes, %u steps, %.1f s\n", bits, nmp, nsteps, (double)(clock() - t0) / CLOCKS_PER_SEC);
}

int main(void)
{
    one_depth(8);
    one_depth(16);
#ifdef CANVAS_CONTROL_NOCOPY
    printf("canvas: %u checks, %u failed (the no-copy control: it must fail)\n", checks, failures);
#else
    printf("canvas: %u checks, %u failed\n", checks, failures);
#endif
    return failures != 0;
}
