/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit's lanes: one stereo frame as one vector, `{ left, right }`,
 * which GCC makes a NEON register on AArch64 and an SSE2 one on x86-64.
 * Private to the kit's own files.
 *
 * Loads and stores go through `__builtin_memcpy` of a vector's size, which
 * GCC makes one instruction. Plain `memcpy` was a call under `-ffreestanding`
 * (`user/kits/gfx/pack.c`, `roadmap.md` 6zz h).
 *
 * **Every lane does the scalar arithmetic in the scalar order**, one IEEE
 * operation for one, so the vector path and the `_scalar` reference are one
 * answer to the bit. That holds while nothing fuses a multiply into an add
 * behind our back: GCC does not under `-std=c11` (its ISO mode is
 * `-ffp-contract=off`), and the host test is compiled with
 * `-ffp-contract=off` so clang does not either.
 */
#ifndef KOSMOS_DSP_LANES_H
#define KOSMOS_DSP_LANES_H

#include <stdint.h>

typedef double   v2d __attribute__((vector_size(16)));
typedef int64_t  v2l __attribute__((vector_size(16)));
typedef uint64_t v2u __attribute__((vector_size(16)));
typedef int32_t  v2i __attribute__((vector_size(8)));

static inline v2d lanes_load(const double *p)
{
    v2d v;

    __builtin_memcpy(&v, p, sizeof v);
    return v;
}

static inline void lanes_store(double *p, v2d v)
{
    __builtin_memcpy(p, &v, sizeof v);
}

static inline v2d lanes_splat(double a)
{
    v2d v = { a, a };

    return v;
}

/* |v|: the sign bit cleared, as `fabs` does. */
static inline v2d lanes_abs(v2d v)
{
    v2u bits = (v2u)v & (v2u){ 0x7fffffffffffffffull, 0x7fffffffffffffffull };

    return (v2d)bits;
}

/* `a > b ? a : b` in each lane, which is what the scalar code writes. */
static inline v2d lanes_max(v2d a, v2d b)
{
    v2u m = (v2u)(a > b);

    return (v2d)(((v2u)a & m) | ((v2u)b & ~m));
}

static inline v2d lanes_min(v2d a, v2d b)
{
    v2u m = (v2u)(a < b);

    return (v2d)(((v2u)a & m) | ((v2u)b & ~m));
}

#endif
