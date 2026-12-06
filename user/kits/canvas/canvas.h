/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CANVAS_H
#define KOSMOS_CANVAS_H

/*
 * **The stack, as a declared shape** (`docs/photoedit.md` §4, *What travels
 * in a region and what in a message*): what `paintdoc:describe()` builds
 * and `c:set` copies whole into the Canvas Kit, so the kit's threads never
 * walk a Lua table. Not a server boundary, but held to the same rule: fixed
 * fields, fixed sizes, and `canvas_set` refuses a stack that is not one
 * (`canvas_core.c` says what it checks).
 *
 * **One entry a layer**, listed bottom to top within its parent. A group's
 * children name it as their `parent` and come after it in the list - so a
 * parent is always seen before its children, and a cycle cannot be said.
 * The document itself is parent 0.
 *
 * **Pixels live in planes**, not in entries: a plane is a picture in tiles,
 * four channels at the document's depth for a pixel layer, one channel at
 * 8 bits for a mask, made and filled through `canvas_core.h` and named by
 * id. An entry points at its plane and its mask's plane. A duplicated layer
 * is a plane copied, which shares every tile until one is written.
 */

#include <stdint.h>

/* The kinds of entry P1 composites. Adjustment, fill, text and shape
 * layers (P6, P9) join this list; their parameters are `params`. */
enum canvas_kind {
    CANVAS_PIXELS = 1,
    CANVAS_GROUP = 2,
};

enum canvas_flag {
    CANVAS_VISIBLE      = 1u << 0,
    CANVAS_CLIP         = 1u << 1,  /* clipped to the layer under it (its base) */
    CANVAS_MASK_ON      = 1u << 2,  /* `mask` is applied */
    CANVAS_PASS_THROUGH = 1u << 3,  /* a group whose layers blend with what is
                                       under the group, Photoshop's default;
                                       without it a group is composited on its
                                       own first (isolated) */
};

#define CANVAS_PARAMS 32

struct canvas_entry {
    uint32_t id;                    /* the document's layer id, not 0 */
    uint32_t parent;                /* 0, or a group's id earlier in the list */
    uint32_t kind;                  /* enum canvas_kind */
    uint32_t flags;                 /* enum canvas_flag */
    uint32_t blend;                 /* enum gfx_blendmode (`blendmode.h`) */
    uint32_t opacity;               /* 0 to 65535 */
    uint32_t plane;                 /* a pixel layer's plane */
    uint32_t mask;                  /* its mask's plane, or 0 */
    float params[CANVAS_PARAMS];    /* an adjustment's values (P6) */
};

#endif /* KOSMOS_CANVAS_H */
