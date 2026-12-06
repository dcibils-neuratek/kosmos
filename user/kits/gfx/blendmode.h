/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_BLENDMODE_H
#define KOSMOS_GFX_BLENDMODE_H

/*
 * **Blend modes** (`docs/photoedit.md` P0): one layer laid over another the
 * way Photoshop, the W3C's *Compositing and Blending Level 1* and every
 * editor after them define it. The Canvas Kit composites with these, Cut's
 * effect stack will, and Draw's.
 *
 * **The pixel** is four `uint16_t`, R, G, B, A in that order in memory,
 * premultiplied, 0 to 65535: a 16-bit document's own, and an 8-bit one's
 * widened by 257 (`gfx_widen8`), so one compositor serves both depths
 * (decision 6). Blending is in the document's own encoding, as Photoshop
 * does by default (decision 7).
 *
 * **The arithmetic** is the specification's, in single-precision floats:
 *
 *     Cs' = (1 - ab) Cs + ab B(Cb, Cs)
 *     co  = as Fa Cs' + cb (1 - as)
 *     ao  = as Fa + ab (1 - as)
 *
 * with `Cb`, `Cs` the straight colours, `cb`, `cs` the premultiplied ones,
 * the source's alpha `as` already multiplied by the opacity and the cover,
 * and `Fa` 1 for an ordinary layer and `ab` for one clipped to what is
 * under it (*source-atop*: a clipping mask; `gfx_blend16_atop`).
 *
 * **Lanes**: a pixel's four channels are a vector's four lanes, in GCC's own
 * vector types, as `blur.c`'s rows are; the scalar loop is the reference
 * the vector one is held to, bit for bit, by `tools/test_blendmode.c`,
 * natively (NEON) and through Rosetta (SSE2). Both are compiled with no
 * fused multiply-add (`-std=c11` gives GCC that; the host test passes
 * `-ffp-contract=off` to clang), so the two units round alike.
 */

#include <stddef.h>
#include <stdint.h>

/*
 * The Tier 1 modes (`photoedit.md` §2): the W3C's twelve separable modes
 * and Photoshop's Linear Dodge (Add) and Linear Burn. Hue, Saturation,
 * Colour and Luminosity - the non-separable four - and the rest of
 * Photoshop's set are Tier 2 (P13). The numbers are the document's: a
 * `.paint` stores the name (`gfx_blendmode_name`), never the number.
 */
enum gfx_blendmode {
    GFX_BLEND_NORMAL = 0,
    GFX_BLEND_MULTIPLY,
    GFX_BLEND_SCREEN,
    GFX_BLEND_OVERLAY,
    GFX_BLEND_DARKEN,
    GFX_BLEND_LIGHTEN,
    GFX_BLEND_COLOUR_DODGE,
    GFX_BLEND_COLOUR_BURN,
    GFX_BLEND_HARD_LIGHT,
    GFX_BLEND_SOFT_LIGHT,
    GFX_BLEND_DIFFERENCE,
    GFX_BLEND_EXCLUSION,
    GFX_BLEND_ADD,              /* Photoshop's Linear Dodge (Add) */
    GFX_BLEND_LINEAR_BURN,
    GFX_BLEND_MODES
};

/* The name a document stores ("multiply", "colour-dodge"), and back: -1
 * for a name that is not one. */
const char *gfx_blendmode_name(unsigned mode);
int gfx_blendmode_find(const char *name);

/*
 * `src` laid over `dst`, `n` pixels, in `mode`, at `opacity` (0 to 65535)
 * and, when `cover` is not NULL, each pixel's own cover (0 to 65535 - a
 * layer's mask). `dst` is written in place. A mode past the last is
 * Normal. An opacity or cover of 65535 is exactly full: a cover of all
 * 65535 gives the same pixels as no cover, to the bit.
 */
void gfx_blend16(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                 uint32_t opacity, const uint16_t *cover);

/* The same clipped to `dst`'s alpha: what is drawn shows only where `dst`
 * is, and `dst`'s alpha does not change (a clipping mask). */
void gfx_blend16_atop(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                      uint32_t opacity, const uint16_t *cover);

/* The two, a channel at a time: the reference and nothing else. */
void gfx_blend16_scalar(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                        uint32_t opacity, const uint16_t *cover, int atop);

/*
 * `dst` moved back towards `was` where it is not covered: `dst = was +
 * (dst - was) * opacity * cover`, per channel - exactly `dst` where that is
 * full and exactly `was` where it is 0. A group that passes through
 * (Photoshop's default) composites its layers straight onto what is under
 * it, and its opacity and mask are this afterwards.
 */
void gfx_lerp16(uint16_t *dst, const uint16_t *was, size_t n,
                uint32_t opacity, const uint16_t *cover);
void gfx_lerp16_scalar(uint16_t *dst, const uint16_t *was, size_t n,
                       uint32_t opacity, const uint16_t *cover);

/* An 8-bit channel widened (`x * 257`, exact) and a 16-bit one narrowed
 * (`round(x / 257)`, exact for every value), `n` channels - not pixels. */
void gfx_widen8(uint16_t *dst, const uint8_t *src, size_t n);
void gfx_narrow16(uint8_t *dst, const uint16_t *src, size_t n);

/*
 * A premultiplied 16-bit row as the desktop's surfaces hold pixels: straight
 * `0xAARRGGBB` at 8 bits, each channel `round(c * 255 / a)`. What the
 * canvas's view hands the window.
 */
void gfx_rows16_to_argb(uint32_t *dst, const uint16_t *src, size_t n);

#endif /* KOSMOS_GFX_BLENDMODE_H */
