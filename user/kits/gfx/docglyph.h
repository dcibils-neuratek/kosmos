/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A font out of a document, which may be damaged or made to do harm: every
 * offset is checked before `stb_truetype` follows it, and what the library
 * gives up on is a glyph not drawn.
 */
#ifndef KOSMOS_GFX_DOCGLYPH_H
#define KOSMOS_GFX_DOCGLYPH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct docglyph;

struct docglyph_bitmap {
    unsigned char *coverage;        /* w * h bytes, or NULL where there is no ink */
    int            w, h;
    int            xoff, yoff;      /* from the pen, at the baseline */
};

/* The font at `px` pixels an em, or NULL. The bytes stay the caller's. */
struct docglyph *docglyph_open(const uint8_t *bytes, size_t length, int px);
void docglyph_close(struct docglyph *f);

void docglyph_metrics(const struct docglyph *f, int *ascent, int *descent);

/*
 * One glyph drawn. `coverage` holds until the next call. False where the
 * font has no such glyph or its outline is damaged.
 */
bool docglyph_draw(struct docglyph *f, int glyph, struct docglyph_bitmap *out);

#endif
