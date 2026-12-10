/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Brush Kit's core, on the Mac (`docs/photoedit.md` P7a):
 *
 *   - a tip's cover: full at the centre, none at the corners, a hard tip
 *     full to its edge;
 *   - a stroke's dabs along a straight line of samples, on the line and a
 *     spacing apart, and along a curve, never further apart than a spacing
 *     and a half;
 *   - thirty random strokes, painting and erasing, at 8 and 16 bits, laid
 *     through the blend's lanes, held to the same strokes through its
 *     scalar reference, to the bit;
 *   - a full dab's centre exactly its colour, and erased exactly
 *     transparent;
 *   - a stroke at half opacity stays at half however many dabs overlap,
 *     and a second stroke over it builds to three quarters; a dab at low
 *     flow is weaker than several;
 *   - a stroke's step undone gives back the plane as it was.
 *
 * Control, `BRUSH_CONTROL_SHIFT`: the lanes' dab a pixel to the right must
 * fail the reference check.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "brush_core.h"
#include "canvas_core.h"

static int checks, failed;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("brush: FAIL: %s\n", what);
    }
}

static struct canvas *document(unsigned depth)
{
    struct canvas *c = canvas_new(400, 300, depth);
    struct canvas_entry e;

    canvas_plane_new(c, 1, 4, 0);
    memset(&e, 0, sizeof(e));
    e.id = 1;
    e.plane = 1;
    e.opacity = 65535;
    canvas_set(c, &e, 1);
    return c;
}

static void tips(void)
{
    struct brush_tip t;

    check(brush_tip_make(&t, 21, 0.5f) == CANVAS_OK, "a tip of 21 pixels was not made");
    check(t.cover[10 * 21 + 10] == 65535, "a tip is not full at its centre");
    check(t.cover[0] == 0, "a tip covers its corner");
    check(t.cover[10 * 21 + 0] < t.cover[10 * 21 + 5] && t.cover[10 * 21 + 5] <= 65535,
          "a soft tip does not rise towards its centre");
    brush_tip_free(&t);

    brush_tip_make(&t, 21, 1.0f);
    check(t.cover[10 * 21 + 1] == 65535, "a hard tip is not full near its edge");
    brush_tip_free(&t);
}

static void strokes(void)
{
    struct brush_stroke s;
    float out[2 * 256], all[2 * 1024];
    unsigned n = 0, k, i;
    int on_line = 1, apart = 1;

    brush_stroke_begin(&s, 10.0f);
    for (i = 0; i <= 10; i++) {
        k = brush_stroke_add(&s, 10.0f * i, 50.0f, out, 256);
        memcpy(all + 2 * n, out, k * 2 * sizeof(float));
        n += k;
    }
    k = brush_stroke_end(&s, out, 256);
    memcpy(all + 2 * n, out, k * 2 * sizeof(float));
    n += k;

    for (i = 0; i < n; i++) on_line &= fabsf(all[2 * i + 1] - 50.0f) < 0.01f;
    for (i = 1; i < n; i++) apart &= fabsf(all[2 * i] - all[2 * i - 2] - 10.0f) < 0.6f;
    check(n == 11, "a stroke of 100 pixels at a spacing of 10 did not make 11 dabs");
    check(on_line, "a straight stroke's dabs left its line");
    check(apart, "a straight stroke's dabs are not a spacing apart");

    /* A curve: samples round a circle, the dabs never far apart. */
    brush_stroke_begin(&s, 4.0f);
    n = 0;
    for (i = 0; i <= 24; i++) {
        float a = (float)i / 24.0f * 3.14159265f;

        k = brush_stroke_add(&s, 150.0f + 80.0f * cosf(a), 150.0f + 80.0f * sinf(a), out, 256);
        if (n + k <= 1024) memcpy(all + 2 * n, out, k * 2 * sizeof(float)), n += k;
    }
    k = brush_stroke_end(&s, out, 256);
    if (n + k <= 1024) memcpy(all + 2 * n, out, k * 2 * sizeof(float)), n += k;

    apart = 1;
    for (i = 1; i < n; i++) apart &= hypotf(all[2 * i] - all[2 * i - 2], all[2 * i + 1] - all[2 * i - 1]) < 6.0f;
    check(n > 55 && n < 70, "half a circle of radius 80 at a spacing of 4 did not make about 63 dabs");
    check(apart, "a curved stroke's dabs are more than a spacing and a half apart");
}

/* One stroke of `n` dabs from `x`, `y` stepping `dx`, `dy`. */
static void stroke(struct canvas *c, const struct brush_tip *t, const uint16_t colour[4],
                   uint32_t opacity, uint32_t flow, int erase, int scalar,
                   float x, float y, float dx, float dy, unsigned n)
{
    struct brush_paint p;
    unsigned i;

    brush_paint_begin(&p, c, 1, t, colour, opacity, flow, erase);
    p.scalar = scalar;
    for (i = 0; i < n; i++) brush_paint_dab(&p, x + dx * i, y + dy * i);
    brush_paint_end(&p);
}

static void against_reference(unsigned depth)
{
    struct canvas *a = document(depth), *b = document(depth);
    size_t bytes = 400u * 300u * 4u * (depth / 8u);
    uint8_t *pa = malloc(bytes), *pb = malloc(bytes);
    unsigned i;
    char what[120];

    srand(depth);
    for (i = 0; i < 30; i++) {
        struct brush_tip t;
        uint16_t colour[4];
        float x = (float)(rand() % 440) - 20.0f, y = (float)(rand() % 340) - 20.0f;
        float dx = (float)(rand() % 21) - 10.0f, dy = (float)(rand() % 21) - 10.0f;
        uint32_t opacity = (uint32_t)(rand() % 65536), flow = (uint32_t)(rand() % 65536);
        int erase = rand() % 4 == 0;
        unsigned alpha = (unsigned)(rand() % 65536), n = 1 + (unsigned)(rand() % 12);

        brush_tip_make(&t, 1 + (unsigned)(rand() % 90), (float)(rand() % 101) / 100.0f);
        colour[3] = (uint16_t)alpha;
        colour[0] = (uint16_t)((unsigned)(rand() % 65536) * alpha / 65535u);
        colour[1] = (uint16_t)((unsigned)(rand() % 65536) * alpha / 65535u);
        colour[2] = (uint16_t)((unsigned)(rand() % 65536) * alpha / 65535u);
        stroke(a, &t, colour, opacity, flow, erase, 0, x, y, dx, dy, n);
        stroke(b, &t, colour, opacity, flow, erase, 1, x, y, dx, dy, n);
        brush_tip_free(&t);
    }

    canvas_get(a, 1, 0, 0, 400, 300, pa, 400u * 4u * (depth / 8u));
    canvas_get(b, 1, 0, 0, 400, 300, pb, 400u * 4u * (depth / 8u));
    snprintf(what, sizeof(what), "thirty strokes at %u bits differ from the scalar reference", depth);
    check(memcmp(pa, pb, bytes) == 0, what);

    free(pa);
    free(pb);
    canvas_free(a);
    canvas_free(b);
}

static uint16_t alpha_at(struct canvas *c, long x, long y)
{
    uint16_t px[4];

    canvas_get(c, 1, x, y, 1, 1, px, 8);
    return px[3];
}

static void exact(void)
{
    struct canvas *c = document(16);
    struct brush_tip t;
    const uint16_t black[4] = { 0, 0, 0, 65535 }, none[4] = { 0, 0, 0, 0 };
    uint16_t px[4], before[4 * 64 * 64], after[4 * 64 * 64];
    uint16_t one, many, half, twice;
    uint32_t step;

    brush_tip_make(&t, 15, 0.5f);
    stroke(c, &t, black, 65535, 65535, 0, 0, 100.0f, 100.0f, 0, 0, 1);
    canvas_get(c, 1, 100, 100, 1, 1, px, 8);
    check(memcmp(px, black, 8) == 0, "a full dab's centre is not exactly its colour");
    canvas_get(c, 1, 140, 100, 1, 1, px, 8);
    check(memcmp(px, none, 8) == 0, "a dab reached past its tip");

    stroke(c, &t, black, 65535, 65535, 1, 0, 100.0f, 100.0f, 0, 0, 1);
    canvas_get(c, 1, 100, 100, 1, 1, px, 8);
    check(memcmp(px, none, 8) == 0, "erasing a dab's centre at full flow did not leave it transparent");

    /* Opacity caps a stroke; a second stroke builds on the first. */
    stroke(c, &t, black, 32768, 65535, 0, 0, 200.0f, 50.0f, 1.0f, 0, 10);
    half = alpha_at(c, 205, 50);
    stroke(c, &t, black, 32768, 65535, 0, 0, 200.0f, 50.0f, 1.0f, 0, 10);
    twice = alpha_at(c, 205, 50);
    check(half >= 32700 && half <= 32800, "ten overlapping dabs at half opacity are not half");
    check(twice >= 49100 && twice <= 49200, "a second stroke at half opacity did not reach three quarters");

    /* Flow builds within a stroke. */
    stroke(c, &t, black, 65535, 16384, 0, 0, 300.0f, 50.0f, 0, 0, 1);
    one = alpha_at(c, 300, 50);
    stroke(c, &t, black, 65535, 16384, 0, 0, 300.0f, 150.0f, 0, 0, 6);
    many = alpha_at(c, 300, 150);
    check(one >= 16300 && one <= 16500 && many > 2 * one, "a dab at a quarter flow did not build over six");

    /* A stroke across four tiles, undone. */
    stroke(c, &t, black, 30000, 65535, 0, 0, 120.0f, 120.0f, 0, 0, 1);
    canvas_get(c, 1, 96, 96, 64, 64, before, 64 * 8);
    step = canvas_step_begin(c);
    stroke(c, &t, black, 65535, 65535, 0, 0, 118.0f, 118.0f, 2.0f, 2.0f, 6);
    canvas_step_end(c);
    canvas_step_undo(c, step);
    canvas_get(c, 1, 96, 96, 64, 64, after, 64 * 8);
    check(memcmp(before, after, sizeof(before)) == 0, "a stroke's step undone did not give the plane back");

    brush_tip_free(&t);
    canvas_free(c);
}

int main(void)
{
    tips();
    strokes();
    against_reference(8);
    against_reference(16);
    exact();

    if (failed) {
        printf("FAIL: %d of %d checks on the Brush Kit\n", failed, checks);
        return 1;
    }

    printf("PASS: %d checks on the Brush Kit (tips, a stroke's dabs on a line and a curve, "
           "thirty strokes at 8 and 16 bits to the scalar reference, exact centres, "
           "erasing, opacity and flow, and undo)\n", checks);
    return 0;
}
