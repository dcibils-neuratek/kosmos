/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CANVAS_CORE_H
#define KOSMOS_CANVAS_CORE_H

/*
 * **The Canvas Kit's core, with no Lua and no threads** (`docs/photoedit.md`
 * P1): pixels in tiles, layers, groups, masks and clipping composited in
 * 16-bit lanes, a pyramid of smaller levels, a cache of what is under the
 * layer being painted, undo by tiles, and a memory budget past which tiles
 * go to a spill file. `canvas_core.c` says how each works; `canvas.h` is
 * the stack's declared shape.
 *
 * What is not here yet, and why: the render thread, the workers and the
 * view's ring are the Lua door's (P3), which stands on this; deflating
 * spilled tiles is the Compress Kit's and arrives with saving (P3) - here a
 * spilled tile is written as it is; adjustment layers are P6's.
 *
 * Everything per pixel is `blendmode.h`'s: four `uint16_t`, RGBA,
 * premultiplied. An 8-bit document keeps its tiles at 8 bits and widens
 * them as it composites.
 */

#include <stddef.h>
#include <stdint.h>

#include "canvas.h"

#define CANVAS_TILE 128u                /* pixels along a tile's side */
#define CANVAS_LEVELS 12u               /* level 0 and eleven halvings */

enum canvas_result {
    CANVAS_OK = 0,
    CANVAS_NO_MEMORY = -1,
    CANVAS_BAD = -2,                    /* a stack, plane or argument that is not one */
    CANVAS_BUSY = -3,                   /* an undo step still holds the plane's tiles */
};

/* A tile, as a test or the save path asks about it. */
enum canvas_tile_kind { CANVAS_ABSENT = 0, CANVAS_UNIFORM = 1, CANVAS_FULL = 2 };

/*
 * Where cold tiles go past the budget: the document's `Cache/spill`, written
 * at an offset (`DISK_OP_WRITE_AT`) by the Lua door's writer, or memory in
 * a host test. Each returns 0 when all `n` bytes were moved.
 */
struct canvas_spill {
    void *user;
    int (*write)(void *user, uint64_t at, const void *bytes, size_t n);
    int (*read)(void *user, uint64_t at, void *bytes, size_t n);
};

struct canvas_stats {
    size_t resident;                    /* bytes of tiles' pixels in memory */
    size_t budget;
    unsigned full, uniform, spilled;    /* tiles alive of each kind */
    unsigned spill_writes, spill_reads, cache_drops;
    unsigned below_hits, below_misses;
};

struct canvas;

/* A document `w` by `h` at `depth` bits a channel, 8 or 16; NULL on refusal. */
struct canvas *canvas_new(unsigned w, unsigned h, unsigned depth);
void canvas_free(struct canvas *c);
/* The document's size, and its bytes a channel (1 or 2). */
void canvas_size(const struct canvas *c, unsigned *w, unsigned *h, unsigned *bpc);

/*
 * A plane: `channels` 4 is a pixel layer's picture at the document's depth,
 * 1 a mask's at 8 bits. `fill` is what a mask is where nothing was ever
 * written (255 shows the layer, 0 hides it); a pixel layer is transparent
 * there. Ids are the caller's and not 0.
 */
int canvas_plane_new(struct canvas *c, uint32_t id, unsigned channels, uint8_t fill);
int canvas_plane_copy(struct canvas *c, uint32_t from, uint32_t to);     /* tiles shared */
int canvas_plane_delete(struct canvas *c, uint32_t id);                  /* CANVAS_BUSY while undo holds it */

/* The stack, copied whole; refused whole if any entry is wrong. */
int canvas_set(struct canvas *c, const struct canvas_entry *e, unsigned n);

/*
 * The layer being painted: the composite of everything under it is kept,
 * tile by tile and level by level, until something under it changes - so a
 * stroke recomposites only its layer and those above. 0 for none. Only a
 * layer of the document's own level that is neither clipped nor a base can
 * be the focus; for any other, nothing is kept and everything still works.
 */
int canvas_focus(struct canvas *c, uint32_t entry_id);

int canvas_budget(struct canvas *c, size_t bytes);
void canvas_spill_to(struct canvas *c, const struct canvas_spill *io);
void canvas_stats(const struct canvas *c, struct canvas_stats *s);

/*
 * Writing. A tile of a plane's level 0 to write into: copied first if
 * anything else shares it (an undo step, a duplicated layer), made full if
 * it was absent or uniform, and held in memory until `canvas_tile_done`.
 * Tiles are `CANVAS_TILE` pixels square, rows `CANVAS_TILE` pixels apart, at
 * the plane's pixel size. NULL when memory ran out.
 */
void *canvas_tile_write(struct canvas *c, uint32_t plane, long tx, long ty);
void canvas_tile_done(struct canvas *c, uint32_t plane, long tx, long ty);

/* A rectangle of pixels at the plane's pixel size, rows `pitch` bytes apart. */
int canvas_put(struct canvas *c, uint32_t plane, long x, long y, unsigned w, unsigned h,
               const void *rows, size_t pitch);
/* A rectangle of one pixel (`pixel` at the plane's size); a tile wholly
 * inside becomes uniform, and the plane's own empty value makes it absent. */
int canvas_fill(struct canvas *c, uint32_t plane, long x, long y, unsigned w, unsigned h,
                const void *pixel);
/* Level 0 read back, at the plane's pixel size. */
int canvas_get(struct canvas *c, uint32_t plane, long x, long y, unsigned w, unsigned h,
               void *rows, size_t pitch);
/* What a tile is now, and whether level 0's tiles of one colour can be one word. */
int canvas_tile_kind(struct canvas *c, uint32_t plane, long tx, long ty);
void canvas_compact(struct canvas *c);

/*
 * Undo by tiles. Between `begin` and `end` every tile written or filled is
 * remembered once, as it was; `end` says how many bytes of pixels the step
 * keeps alive, for `undo.lua`'s budget. Undo and redo swap the remembered
 * tiles with the plane's - nothing is copied - and must be asked in the
 * order `undo.lua` keeps. Beginning a step forgets the steps that were
 * undone. A step's id is never 0.
 */
uint32_t canvas_step_begin(struct canvas *c);
size_t canvas_step_end(struct canvas *c);
int canvas_step_undo(struct canvas *c, uint32_t id);
int canvas_step_redo(struct canvas *c, uint32_t id);
void canvas_step_forget(struct canvas *c, uint32_t id);

/*
 * The composite of `w` by `h` pixels of level `level` (level 0 the
 * document's size, each next half the one before, rounding up), starting at
 * `x`, `y` in that level's pixels, into `out`, rows `pitch` pixels apart.
 */
int canvas_render(struct canvas *c, unsigned level, long x, long y, unsigned w, unsigned h,
                  uint16_t *out, size_t pitch);

#endif /* KOSMOS_CANVAS_CORE_H */
