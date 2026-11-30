/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Argon2 (RFC 9106), the slow hash the login password is made a key by
 * (`docs/login.md`, decision 2): Argon2id, 64 MiB, one lane, as many
 * passes as a quarter of a second buys on the machine. Argon2d and Argon2i
 * come with it, because they are the same code with another rule for
 * choosing a block, and RFC 9106's vectors for all three hold that rule.
 *
 * **What it is**: memory filled with 1 KiB blocks, each made from the one
 * before it and one chosen from what is already there, pass after pass. A
 * guess at the password costs the whole of that memory for the whole of
 * that time, which is what makes guessing on a graphics card dear. In
 * Argon2id the first half of the first pass chooses blocks by a counter
 * (Argon2i: nothing about the password shows in which memory is touched)
 * and the rest by the blocks' own contents (Argon2d: harder to trade time
 * for memory).
 *
 * **Where the time goes is G**, the compression of two blocks into one
 * (3.5): R = X ^ Y, BLAKE2b's round function without its message - with a
 * multiplication added to each addition, "BlaMka" - over each of R's eight
 * rows of sixteen words, then over each of its eight columns, and the
 * result XORed with R. A check at the lock is G about 200,000 times. So G is
 * written twice, as `blake2b.c`'s compression is: `g_scalar`, RFC 9106 3.6
 * word for word, the reference; and `g_lanes`, the same in GCC's vector
 * types two 64-bit words a lane, which the compiler turns into NEON and
 * SSE2. A row and a column are both eight pairs of adjacent words, so
 * either is loaded straight into eight vectors. `argon2_hash` runs the
 * lanes; `argon2_hash_scalar` the reference, for `tools/test_crypto.c` to
 * hold the two to each other and both to the RFC.
 *
 * **The memory is the caller's**: `argon2_memory` says how much, and the
 * keyring maps it for one check and gives it back (`docs/login.md`, *The
 * parameters*). It is zeroed before this returns, as RFC 9106 4's
 * memory-wiping option asks, and so is everything on the stack that held
 * the password or a block. Lanes are filled one after another on the
 * calling thread: the keyring uses one.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "bytes.h"
#include "crypto.h"
#include "argon2.h"

#define BLOCK_WORDS  128u           /* 1024 bytes */
#define SLICES       4u             /* SL, the sync points */
#define VERSION      0x13u

typedef void g_fn(const uint64_t *x, const uint64_t *y, uint64_t *out, int xor_into);

/*
 * ------------------------------------------------------------------------
 * G, a word at a time: the reference.
 * ------------------------------------------------------------------------
 */

static uint64_t ror64(uint64_t x, unsigned n)
{
    return (x >> n) | (x << (64u - n));
}

/* a + b + 2 * trunc(a) * trunc(b), mod 2^64 (3.6, Figure 19). */
static uint64_t blamka(uint64_t a, uint64_t b)
{
    return a + b + 2u * ((a & 0xffffffffu) * (b & 0xffffffffu));
}

#define GB(a, b, c, d)                                           \
    do {                                                         \
        a = blamka(a, b); d = ror64(d ^ a, 32);                  \
        c = blamka(c, d); b = ror64(b ^ c, 24);                  \
        a = blamka(a, b); d = ror64(d ^ a, 16);                  \
        c = blamka(c, d); b = ror64(b ^ c, 63);                  \
    } while (0)

/* P (3.6) over sixteen words, v_0 to v_15 as Figure 17 labels them. */
static void p_scalar(uint64_t v[16])
{
    GB(v[0], v[4], v[8],  v[12]);
    GB(v[1], v[5], v[9],  v[13]);
    GB(v[2], v[6], v[10], v[14]);
    GB(v[3], v[7], v[11], v[15]);

    GB(v[0], v[5], v[10], v[15]);
    GB(v[1], v[6], v[11], v[12]);
    GB(v[2], v[7], v[8],  v[13]);
    GB(v[3], v[4], v[9],  v[14]);
}

/*
 * G (3.5). A 16-byte register R_k is words 2k and 2k+1, so row i of the
 * 8x8 matrix is words 16i to 16i+15 in order, and column j is the pairs at
 * 2j, 2j+16, ... 2j+112. `out` may be `x` or `y`; with `xor_into` the old
 * `out` is XORed in too, which is how a pass after the first writes.
 */
static void g_scalar(const uint64_t *x, const uint64_t *y, uint64_t *out, int xor_into)
{
    uint64_t r[BLOCK_WORDS], keep[BLOCK_WORDS], v[16];
    unsigned i, k;

    for (i = 0; i < BLOCK_WORDS; i++) {
        r[i] = x[i] ^ y[i];
        keep[i] = xor_into ? r[i] ^ out[i] : r[i];
    }

    for (i = 0; i < 8; i++) {
        for (k = 0; k < 16; k++) v[k] = r[16 * i + k];
        p_scalar(v);
        for (k = 0; k < 16; k++) r[16 * i + k] = v[k];
    }

    for (i = 0; i < 8; i++) {
        for (k = 0; k < 8; k++) {
            v[2 * k]     = r[2 * i + 16 * k];
            v[2 * k + 1] = r[2 * i + 16 * k + 1];
        }
        p_scalar(v);
        for (k = 0; k < 8; k++) {
            r[2 * i + 16 * k]     = v[2 * k];
            r[2 * i + 16 * k + 1] = v[2 * k + 1];
        }
    }

    for (i = 0; i < BLOCK_WORDS; i++) {
        out[i] = r[i] ^ keep[i];
    }

    memset(r, 0, sizeof r);
    memset(keep, 0, sizeof keep);
    memset(v, 0, sizeof v);
}

/*
 * ------------------------------------------------------------------------
 * G, two words a lane.
 * ------------------------------------------------------------------------
 *
 * P's eight registers S_0 to S_7 are eight vectors: S_0 S_1 are the first
 * row of Figure 17 (v_0 v_1)(v_2 v_3), S_2 S_3 the second, and so on - the
 * layout `blake2b.c`'s lanes use, so the diagonal round turns the rows the
 * same way.
 */
typedef uint64_t u64x2 __attribute__((vector_size(16)));

#define ROR2(v, n) (((v) >> (n)) | ((v) << (64 - (n))))
#define LOW32      ((u64x2){0xffffffffu, 0xffffffffu})
#define BLAMKA2(a, b) ((a) + (b) + ((((a) & LOW32) * ((b) & LOW32)) << 1))

#define GB2(a, b, c, d)                                          \
    do {                                                         \
        a = BLAMKA2(a, b); d = ROR2(d ^ a, 32);                  \
        c = BLAMKA2(c, d); b = ROR2(b ^ c, 24);                  \
        a = BLAMKA2(a, b); d = ROR2(d ^ a, 16);                  \
        c = BLAMKA2(c, d); b = ROR2(b ^ c, 63);                  \
    } while (0)

static void p_lanes(u64x2 s[8])
{
    u64x2 t;

    GB2(s[0], s[2], s[4], s[6]);
    GB2(s[1], s[3], s[5], s[7]);

    /* Rows two, three and four turned left by one, two and three words. */
    t = s[2]; s[2] = (u64x2){s[2][1], s[3][0]}; s[3] = (u64x2){s[3][1], t[0]};
    t = s[4]; s[4] = s[5]; s[5] = t;
    t = s[6]; s[6] = (u64x2){s[7][1], s[6][0]}; s[7] = (u64x2){t[1], s[7][0]};

    GB2(s[0], s[2], s[4], s[6]);
    GB2(s[1], s[3], s[5], s[7]);

    t = s[2]; s[2] = (u64x2){s[3][1], s[2][0]}; s[3] = (u64x2){t[1], s[3][0]};
    t = s[4]; s[4] = s[5]; s[5] = t;
    t = s[6]; s[6] = (u64x2){s[6][1], s[7][0]}; s[7] = (u64x2){s[7][1], t[0]};
}

static void g_lanes(const uint64_t *x, const uint64_t *y, uint64_t *out, int xor_into)
{
    u64x2 r[BLOCK_WORDS / 2], keep[BLOCK_WORDS / 2], s[8];
    unsigned i, k;

    for (i = 0; i < BLOCK_WORDS / 2; i++) {
        u64x2 a, b;

        __builtin_memcpy(&a, x + 2 * i, 16);
        __builtin_memcpy(&b, y + 2 * i, 16);
        r[i] = a ^ b;
        keep[i] = r[i];

        if (xor_into) {
            __builtin_memcpy(&a, out + 2 * i, 16);
            keep[i] ^= a;
        }
    }

    /* Row i is pairs 8i to 8i+7; column j is pairs j, j+8, ... j+56. */
    for (i = 0; i < 8; i++) {
        for (k = 0; k < 8; k++) s[k] = r[8 * i + k];
        p_lanes(s);
        for (k = 0; k < 8; k++) r[8 * i + k] = s[k];
    }

    for (i = 0; i < 8; i++) {
        for (k = 0; k < 8; k++) s[k] = r[i + 8 * k];
        p_lanes(s);
        for (k = 0; k < 8; k++) r[i + 8 * k] = s[k];
    }

    for (i = 0; i < BLOCK_WORDS / 2; i++) {
        u64x2 o = r[i] ^ keep[i];

        __builtin_memcpy(out + 2 * i, &o, 16);
    }

    memset(r, 0, sizeof r);
    memset(keep, 0, sizeof keep);
    memset(s, 0, sizeof s);
}

void argon2_g(const uint64_t x[128], const uint64_t y[128], uint64_t out[128], int xor_into)
{
    g_lanes(x, y, out, xor_into);
}

void argon2_g_scalar(const uint64_t x[128], const uint64_t y[128], uint64_t out[128],
                     int xor_into)
{
    g_scalar(x, y, out, xor_into);
}

/*
 * ------------------------------------------------------------------------
 * The memory, and how it is filled.
 * ------------------------------------------------------------------------
 */

/* What a run of this shape is held to (3.1); and m' blocks (Figure 2). */
static uint64_t blocks_for(uint32_t memory_kib, uint32_t lanes)
{
    if (lanes == 0 || lanes > 0xffffffu || (uint64_t)memory_kib < 8u * (uint64_t)lanes) {
        return 0;
    }

    return 4u * (uint64_t)lanes * (memory_kib / (4u * (uint64_t)lanes));
}

size_t argon2_memory(uint32_t memory_kib, uint32_t lanes)
{
    return (size_t)(blocks_for(memory_kib, lanes) * BLOCK_WORDS * 8u);
}

struct run {
    const struct argon2 *a;
    uint64_t *memory;
    uint32_t lanes;
    uint32_t q;                     /* columns: blocks a lane */
    uint32_t segment;               /* q / SL */
    uint64_t blocks;                /* m' */
    g_fn *g;
};

static uint64_t *block(const struct run *run, uint32_t lane, uint32_t column)
{
    return run->memory + ((uint64_t)lane * run->q + column) * BLOCK_WORDS;
}

/* H_0 (Figure 1). Each string that is absent still has its length. */
static void h0(const struct argon2 *a, uint32_t tag_bytes, uint8_t out[64])
{
    struct blake2b s;
    uint8_t w[4];

#define LE32(v) do { put_le32(w, (uint32_t)(v)); blake2b_update(&s, w, 4); } while (0)

    (void)blake2b_init(&s, 64, NULL, 0);
    LE32(a->lanes);
    LE32(tag_bytes);
    LE32(a->memory_kib);
    LE32(a->passes);
    LE32(VERSION);
    LE32(a->type);
    LE32(a->password_bytes);
    blake2b_update(&s, a->password, a->password_bytes);
    LE32(a->salt_bytes);
    blake2b_update(&s, a->salt, a->salt_bytes);
    LE32(a->secret_bytes);
    blake2b_update(&s, a->secret, a->secret_bytes);
    LE32(a->ad_bytes);
    blake2b_update(&s, a->ad, a->ad_bytes);
    blake2b_final(&s, out);

#undef LE32
}

/* B[i][0] and B[i][1] (Figures 3 and 4): H' of H_0, the column, the lane. */
static void first_blocks(struct run *run, const uint8_t hash0[64])
{
    uint8_t tail[8], bytes[1024];
    uint32_t lane, column, i;

    for (lane = 0; lane < run->lanes; lane++) {
        for (column = 0; column < 2; column++) {
            uint64_t *b = block(run, lane, column);

            put_le32(tail, column);
            put_le32(tail + 4, lane);
            blake2b_long(bytes, sizeof bytes, hash0, 64, tail, 8);

            for (i = 0; i < BLOCK_WORDS; i++) {
                b[i] = get_le64(bytes + 8 * i);
            }
        }
    }

    memset(bytes, 0, sizeof bytes);
}

/*
 * Which block of a lane is the reference (3.4.2): |W| from the rules, the
 * square of J_1 bending the choice towards the newest, and the window
 * starting after the current segment - the oldest blocks still in it.
 */
static uint32_t reference_column(const struct run *run, uint32_t pass, uint32_t slice,
                                 uint32_t index, uint32_t j1, int same_lane)
{
    uint64_t area, x, start = 0;

    if (pass == 0) {
        if (slice == 0) {
            area = index - 1u;
        } else if (same_lane) {
            area = (uint64_t)slice * run->segment + index - 1u;
        } else {
            area = (uint64_t)slice * run->segment - (index == 0 ? 1u : 0u);
        }
    } else {
        if (same_lane) {
            area = (uint64_t)run->q - run->segment + index - 1u;
        } else {
            area = (uint64_t)run->q - run->segment - (index == 0 ? 1u : 0u);
        }
    }

    x = ((uint64_t)j1 * j1) >> 32;                  /* Figure 13 */
    x = area - 1u - ((area * x) >> 32);

    if (pass != 0 && slice != SLICES - 1) {
        start = (uint64_t)(slice + 1) * run->segment;
    }

    return (uint32_t)((start + x) % run->q);
}

/* The next 128 counters of Argon2i (3.4.1.2): G(0, G(0, Z || i || 0)). */
static void next_addresses(const struct run *run, uint64_t input[BLOCK_WORDS],
                           uint64_t addresses[BLOCK_WORDS])
{
    static const uint64_t zero[BLOCK_WORDS];

    input[6]++;
    run->g(zero, input, addresses, 0);
    run->g(zero, addresses, addresses, 0);
}

static void fill_segment(const struct run *run, uint32_t pass, uint32_t slice, uint32_t lane)
{
    uint64_t input[BLOCK_WORDS], addresses[BLOCK_WORDS];
    uint32_t index = 0;
    int independent = run->a->type == ARGON2_I
                   || (run->a->type == ARGON2_ID && pass == 0 && slice < SLICES / 2);

    if (independent) {
        memset(input, 0, sizeof input);
        input[0] = pass;
        input[1] = lane;
        input[2] = slice;
        input[3] = run->blocks;
        input[4] = run->a->passes;
        input[5] = run->a->type;
    }

    /* The first two blocks of the first pass are made from H_0. */
    if (pass == 0 && slice == 0) {
        index = 2;
        if (independent) {
            next_addresses(run, input, addresses);
        }
    }

    for (; index < run->segment; index++) {
        uint32_t column = slice * run->segment + index;
        uint32_t previous = column == 0 ? run->q - 1u : column - 1u;
        uint64_t pseudo;
        uint32_t ref_lane, ref_column;

        if (independent) {
            if (index % BLOCK_WORDS == 0) {
                next_addresses(run, input, addresses);
            }
            pseudo = addresses[index % BLOCK_WORDS];
        } else {
            pseudo = block(run, lane, previous)[0];
        }

        ref_lane = (uint32_t)((pseudo >> 32) % run->lanes);
        if (pass == 0 && slice == 0) {
            ref_lane = lane;
        }

        ref_column = reference_column(run, pass, slice, index, (uint32_t)pseudo,
                                      ref_lane == lane);

        run->g(block(run, lane, previous), block(run, ref_lane, ref_column),
               block(run, lane, column), pass != 0);
    }

    if (independent) {
        memset(input, 0, sizeof input);
        memset(addresses, 0, sizeof addresses);
    }
}

static int run_argon2(const struct argon2 *a, uint8_t *out, size_t out_bytes,
                      void *memory, size_t memory_bytes, g_fn *g)
{
    struct run run;
    uint8_t hash0[64], last[1024];
    uint64_t final[BLOCK_WORDS];
    uint32_t pass, slice, lane, i;

    run.blocks = blocks_for(a->memory_kib, a->lanes);

    if (run.blocks == 0 || a->type > ARGON2_ID || a->passes == 0
        || out_bytes < 4 || out_bytes > UINT32_MAX || memory == NULL
        || memory_bytes < run.blocks * BLOCK_WORDS * 8u
        || ((uintptr_t)memory & 7u) != 0) {
        return -1;
    }

    run.a = a;
    run.memory = memory;
    run.lanes = a->lanes;
    run.q = (uint32_t)(run.blocks / a->lanes);
    run.segment = run.q / SLICES;
    run.g = g;

    h0(a, (uint32_t)out_bytes, hash0);
    first_blocks(&run, hash0);

    /* Slice by slice, every lane's segment of a slice before the next
     * slice (Figure 5): a segment reads its own lane's newest blocks and
     * the other lanes' finished slices only. */
    for (pass = 0; pass < a->passes; pass++) {
        for (slice = 0; slice < SLICES; slice++) {
            for (lane = 0; lane < run.lanes; lane++) {
                fill_segment(&run, pass, slice, lane);
            }
        }
    }

    /* C, the last column XORed (Figure 7), and the tag H'^T(C). */
    memcpy(final, block(&run, 0, run.q - 1u), sizeof final);
    for (lane = 1; lane < run.lanes; lane++) {
        const uint64_t *b = block(&run, lane, run.q - 1u);

        for (i = 0; i < BLOCK_WORDS; i++) final[i] ^= b[i];
    }

    for (i = 0; i < BLOCK_WORDS; i++) {
        put_le64(last + 8 * i, final[i]);
    }

    blake2b_long(out, out_bytes, last, sizeof last, NULL, 0);

    memset(memory, 0, run.blocks * BLOCK_WORDS * 8u);
    memset(hash0, 0, sizeof hash0);
    memset(last, 0, sizeof last);
    memset(final, 0, sizeof final);
    return 0;
}

int argon2_hash(const struct argon2 *a, uint8_t *out, size_t out_bytes,
                void *memory, size_t memory_bytes)
{
    return run_argon2(a, out, out_bytes, memory, memory_bytes, g_lanes);
}

int argon2_hash_scalar(const struct argon2 *a, uint8_t *out, size_t out_bytes,
                       void *memory, size_t memory_bytes)
{
    return run_argon2(a, out, out_bytes, memory, memory_bytes, g_scalar);
}
