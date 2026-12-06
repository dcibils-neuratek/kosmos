/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_RESAMPLE_H
#define KOSMOS_GFX_RESAMPLE_H

/*
 * **A picture at another size** (`docs/photoedit.md` P0): Lanczos-3,
 * bilinear and box, for Paint's image size and free transform, Cut's
 * export at another size, Photo Viewer and thumbnails. `stretch` stays the
 * desktop's, which wants speed and not these filters.
 *
 * The pixel is `blendmode.h`'s: four `uint16_t`, RGBA, premultiplied - and
 * premultiplied is what makes a filter right at an edge of transparency,
 * since a transparent pixel's colour then weighs nothing.
 *
 * **The arithmetic.** An output pixel's centre `x + 0.5` lands at `u = (x +
 * 0.5) * sw / dw - 0.5` in the source. Each source pixel `j` near it weighs
 * `K((j - u) / s)`, where `s` is how much smaller the output is (1 when it
 * is larger), so a reduction widens the kernel and averages what it drops.
 * Past the edge the edge pixel stands in. The weights of each output pixel
 * are normalised to sum to 1, the image is filtered down the columns then
 * across, in floats, and each pixel is rounded, clamped to 0..65535 and
 * its colour held to its alpha (Lanczos rings past both).
 *
 * `tools/test_resample.c` holds the vector loops to the scalar ones to the
 * bit, and both to a direct two-dimensional sum of the kernel in doubles.
 */

#include <stddef.h>
#include <stdint.h>

enum gfx_filter {
    GFX_FILTER_BOX = 0,
    GFX_FILTER_BILINEAR,
    GFX_FILTER_LANCZOS3,
    GFX_FILTERS
};

/* The kernel itself, for a test or a caller that draws it. */
double gfx_filter_kernel(unsigned filter, double t);
double gfx_filter_support(unsigned filter);     /* where it ends, at scale 1 */

/* Bytes of scratch a resample of these sizes needs: the caller's, since a
 * kit does not choose where that much memory comes from. 0 for a size of
 * 0 or a filter that is not one. */
size_t gfx_resample_room(unsigned sw, unsigned sh, unsigned dw, unsigned dh,
                         unsigned filter);

/*
 * `src`, `sw` by `sh` with rows `spitch` pixels apart, into `dst`, `dw` by
 * `dh` with rows `dpitch` pixels apart. `scratch` is at least
 * `gfx_resample_room` bytes, aligned to 16. False and nothing written if
 * a size is 0 or the filter is not one.
 */
int gfx_resample16(const uint16_t *src, size_t spitch, unsigned sw, unsigned sh,
                   uint16_t *dst, size_t dpitch, unsigned dw, unsigned dh,
                   unsigned filter, void *scratch);

/* The same a channel at a time: the reference and nothing else. */
int gfx_resample16_scalar(const uint16_t *src, size_t spitch, unsigned sw, unsigned sh,
                          uint16_t *dst, size_t dpitch, unsigned dw, unsigned dh,
                          unsigned filter, void *scratch);

#endif /* KOSMOS_GFX_RESAMPLE_H */
