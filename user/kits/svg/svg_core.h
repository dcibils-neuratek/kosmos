/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SVG Kit's core: an SVG file read once into a list of drawing commands,
 * then drawn at any size through the Graphics Kit's outlines and paths.
 *
 * It runs no script and opens nothing outside the file. What it cannot draw
 * is left out and named by `svg_skipped`. A file past one of the limits below
 * is refused, and so is a drawing that would take too much work.
 *
 * Pure C with no Lua and no surface, so `tools/test_svg.c` builds it on the
 * Mac.
 */

#ifndef KOSMOS_SVG_CORE_H
#define KOSMOS_SVG_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define SVG_OK         0
#define SVG_MALFORMED -1    /* not well-formed XML */
#define SVG_NOT_SVG   -2    /* XML whose first element is not <svg> */
#define SVG_LIMIT     -3    /* past one of the limits below */
#define SVG_MEMORY    -4    /* no memory */

#define SVG_MAX_BYTES        (8u << 20)     /* the file */
#define SVG_MAX_ENTITY_BYTES (256u << 10)   /* a file that declares entities */
#define SVG_MAX_ELEMENTS     100000u
#define SVG_MAX_TEXT         (16u << 20)    /* attribute values, in all */
#define SVG_MAX_DEPTH        64             /* elements inside elements */
#define SVG_MAX_USES         16             /* <use> inside <use> */
#define SVG_MAX_NUMBERS      4000000u       /* path coordinates, in all */
#define SVG_MAX_RULES        1024u          /* CSS rules */
#define SVG_MAX_COMMANDS     200000u        /* once every <use> is expanded */
#define SVG_MAX_GROUPS       12             /* opacity groups inside groups */
#define SVG_MAX_CLIPS        16             /* clips inside clips */

/* What a file used that was left out. */
#define SVG_SKIP_TEXT       (1u << 0)
#define SVG_SKIP_FILTER     (1u << 1)   /* drawn without its filter */
#define SVG_SKIP_MASK       (1u << 2)   /* drawn without its mask */
#define SVG_SKIP_PATTERN    (1u << 3)   /* its fallback colour, or nothing */
#define SVG_SKIP_IMAGE      (1u << 4)
#define SVG_SKIP_MARKER     (1u << 5)
#define SVG_SKIP_FOREIGN    (1u << 6)
#define SVG_SKIP_ANIMATION  (1u << 7)   /* drawn as it is before it moves */
#define SVG_SKIP_SCRIPT     (1u << 8)
#define SVG_SKIP_EXTERNAL   (1u << 9)   /* a reference out of the file */
#define SVG_SKIP_BLEND      (1u << 10)  /* drawn with the ordinary blend */
#define SVG_SKIP_CSS        (1u << 11)  /* a selector or rule not understood */
#define SVG_SKIP_PROPERTY   (1u << 12)  /* vector-effect, paint-order, ... */
#define SVG_SKIP_COUNT      13

struct svg;

struct svg_error {
    unsigned long line, column;     /* 0 when it is not about one place */
    const char   *message;          /* static text */
};

/* Reads a file. The answer goes to `out`, to be given back with `svg_free`. */
int svg_parse(const char *bytes, size_t len, struct svg **out,
              struct svg_error *err);
void svg_free(struct svg *svg);

/* The size the file asks for, in pixels, both more than nought. */
void svg_size(const struct svg *svg, float *w, float *h);

/* SVG_SKIP_ flags, and one flag's name by its bit's number. */
uint32_t svg_skipped(const struct svg *svg);
const char *svg_skip_name(unsigned bit);

/* How many commands and how many bytes the file became. */
void svg_weight(const struct svg *svg, size_t *commands, size_t *bytes);

/* Where to draw: the picture fills this box, which may lie partly outside
 * the pixels. `colour` is what `currentColor` means, 0xAARRGGBB. */
struct svg_place {
    float    x, y, w, h;
    uint32_t colour;
};

/*
 * Draws over `pixels`: `w` by `h` of straight 0xAARRGGBB, `pitch` bytes a
 * row, as gfx keeps a surface. On SVG_LIMIT and SVG_MEMORY part of the
 * picture has been drawn.
 */
int svg_draw(const struct svg *svg, uint32_t *pixels, unsigned pitch,
             unsigned w, unsigned h, const struct svg_place *place);

#endif
