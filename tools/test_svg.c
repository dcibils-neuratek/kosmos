/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SVG Kit's core on the Mac (`user/kits/svg/svg_core.h`).
 *
 *   test_svg FILE...                 every check, then each FILE drawn at four
 *                                    sizes, cut short, and damaged
 *   test_svg --render W H OUT FILE   FILE drawn on white, as raw 0xAARRGGBB
 *   test_svg --time FILE...          how long FILEs take to read and draw
 *
 * Small pictures are drawn and held to areas and colours worked out by hand.
 *
 * The kit is built with malloc, calloc, realloc and free renamed to the four
 * functions here, and this file is not, so the checks can count what is not given back and make
 * any one allocation fail.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "kits/svg/svg_core.h"

static long live;               /* allocations not given back */
static long until_failure = -1; /* allocations before one fails; -1 never */

static bool refuse(void)
{
    if (until_failure < 0) return false;
    if (until_failure == 0) return true;

    until_failure--;
    return false;
}

void *kit_malloc(size_t n);
void *kit_calloc(size_t n, size_t size);
void *kit_realloc(void *p, size_t n);
void kit_free(void *p);

void *kit_malloc(size_t n)
{
    void *p = refuse() ? NULL : malloc(n);

    live += p != NULL;
    return p;
}

void *kit_calloc(size_t n, size_t size)
{
    void *p = refuse() ? NULL : calloc(n, size);

    live += p != NULL;
    return p;
}

void *kit_realloc(void *p, size_t n)
{
    void *q = refuse() ? NULL : realloc(p, n);

    live += p == NULL && q != NULL;
    return q;
}

void kit_free(void *p)
{
    live -= p != NULL;
    free(p);
}

static int checks, failures;
static const char *current = "";

static void check(bool ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("  FAILED %s: %s\n", current, what);
    }
}

static double now_ms(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec * 1e3 + (double)t.tv_nsec * 1e-6;
}

#define SIDE 100

static uint32_t px[SIDE][SIDE];

/* `body` inside an <svg> 100 by 100, drawn over nothing. */
static int draw_with(const char *root, const char *body, uint32_t colour,
                     uint32_t *skipped)
{
    char *text = malloc(strlen(root) + strlen(body) + 32);
    struct svg_place place = { 0, 0, SIDE, SIDE, colour };
    struct svg_error err;
    struct svg *svg;
    int why;

    sprintf(text, "%s%s</svg>", root, body);
    memset(px, 0, sizeof px);
    why = svg_parse(text, strlen(text), &svg, &err);
    free(text);

    if (why != SVG_OK) return why;
    if (skipped != NULL) *skipped = svg_skipped(svg);

    why = svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place);
    svg_free(svg);
    return why;
}

#define ROOT "<svg xmlns='http://www.w3.org/2000/svg' " \
             "xmlns:xlink='http://www.w3.org/1999/xlink' " \
             "width='100' height='100' viewBox='0 0 100 100'>"

static void draw(const char *what, const char *body)
{
    current = what;
    check(draw_with(ROOT, body, 0xff000000u, NULL) == SVG_OK, "it draws");
}

/* The area covered, in pixels, from the alphas. */
static double area(void)
{
    double sum = 0.0;

    for (int y = 0; y < SIDE; y++) {
        for (int x = 0; x < SIDE; x++) sum += px[y][x] >> 24;
    }

    return sum / 255.0;
}

static void area_is(double want, double slack)
{
    char said[96];
    double got = area();

    snprintf(said, sizeof said, "area %.2f, wanted %.2f", got, want);
    check(fabs(got - want) <= slack, said);
}

static void colour_is(int x, int y, uint32_t want, int slack)
{
    uint32_t got = px[y][x];
    char said[96];
    bool ok = true;

    for (int s = 0; s < 32; s += 8) {
        int d = (int)((got >> s) & 0xff) - (int)((want >> s) & 0xff);

        /* A pixel with no alpha has no colour to compare. */
        if (want >> 24 == 0 && s < 24) continue;
        if (d > slack || d < -slack) ok = false;
    }

    snprintf(said, sizeof said, "pixel %d,%d is %08x, wanted %08x", x, y, got,
             want);
    check(ok, said);
}

#define RED   0xffff0000u
#define LIME  0xff00ff00u
#define BLUE  0xff0000ffu
#define BLACK 0xff000000u
#define NONE  0u
#define PI    3.14159265358979

/* ---- Shapes and paths ---- */

static void test_shapes(void)
{
    draw("rect", "<rect x='10' y='20' width='30' height='40' fill='red'/>");
    area_is(1200, 0.01);
    colour_is(10, 20, RED, 0);
    colour_is(39, 59, RED, 0);
    colour_is(40, 59, NONE, 0);

    draw("rect half a pixel off",
         "<rect x='10.5' y='20' width='30' height='40'/>");
    area_is(1200, 0.5);
    colour_is(10, 30, 0x80000000u, 1);

    draw("rounded rect",
         "<rect x='10' y='10' width='80' height='60' rx='20' ry='10'/>");
    area_is(4800 - (4 - PI) * 200, 1.5);
    colour_is(10, 10, NONE, 1);

    draw("rect with rx alone",
         "<rect x='10' y='10' width='40' height='40' rx='20'/>");
    area_is(PI * 400, 2.5);

    draw("rect with rx too large",
         "<rect x='10' y='10' width='40' height='20' rx='50' ry='50'/>");
    area_is(PI * 200, 1.5);

    draw("circle", "<circle cx='50' cy='50' r='30'/>");
    area_is(PI * 900, 3);
    draw("ellipse", "<ellipse cx='50' cy='50' rx='40' ry='10'/>");
    area_is(PI * 400, 2);
    draw("circle in percent", "<circle cx='50%' cy='50%' r='30%'/>");
    area_is(PI * 900, 3);

    draw("line", "<line x1='10' y1='50' x2='90' y2='50' stroke='red'"
                 " stroke-width='4'/>");
    area_is(320, 0.01);
    colour_is(10, 48, RED, 0);
    draw("polyline has a fill and no closing side",
         "<polyline points='10,10 90,10 90,90' fill='none' stroke='blue'"
         " stroke-width='2'/>");
    area_is(80 * 2 + 80 * 2, 0.1);
    draw("polygon", "<polygon points='10 10,90 10,90,90'/>");
    area_is(3200, 1);
    draw("points, an odd one left out",
         "<polygon points='10,10 90,10 90,90 5'/>");
    area_is(3200, 1);
    draw("no size, no shape",
         "<rect width='0' height='9'/><circle r='0'/><path d=''/>"
         "<rect width='-5' height='9'/><polygon/><path/>");
    area_is(0, 0);
}

static void test_paths(void)
{
    draw("M L H V Z", "<path d='M10 10H50V30L10,30Z'/>");
    area_is(800, 0.01);
    draw("relative, and pairs after m are lines",
         "<path d='m10 10 40 0 0 20-40 0z'/>");
    area_is(800, 0.01);
    draw("numbers run together",
         "<path d='M10,10h.5.5.5.5.5.5.5.5V20H10z'/>");
    area_is(40, 0.01);
    draw("after z the point is the start",
         "<path d='M10 10h10v10h-10zm20 0h10v10h-10z'/>");
    area_is(200, 0.01);
    colour_is(35, 15, BLACK, 0);

    /* A quadratic's area under its chord is 2/3 of its triangle's. */
    draw("Q", "<path d='M10 80Q50 0 90 80Z'/>");
    area_is(2.0 / 3.0 * 3200, 2);
    draw("T turns the last control point over",
         "<path d='M10 50Q30 10 50 50T90 50'/>");
    area_is(2.0 / 3.0 * 800 * 2, 2);
    colour_is(30, 40, BLACK, 0);
    colour_is(70, 60, BLACK, 0);

    /* C with these controls is the quadratic above, raised. */
    draw("C", "<path d='M10 80C36.6667 26.6667 63.3333 26.6667 90 80Z'/>");
    area_is(2.0 / 3.0 * 3200, 2);
    draw("S turns the last control point over",
         "<path d='M10 50C10 20 50 20 50 50S90 80 90 50'/>");
    area_is(2 * 0.6 * 40 * 30, 2);
    colour_is(70, 60, BLACK, 0);
    draw("relative c s q t",
         "<path d='M10 50c0-30 40-30 40 0s40 30 40 0'/>");
    area_is(2 * 0.6 * 40 * 30, 2);

    draw("A, a half circle over", "<path d='M20 50A30 30 0 0 1 80 50Z'/>");
    area_is(PI * 450, 2);
    colour_is(50, 30, BLACK, 0);
    draw("A, the other way", "<path d='M20 50A30 30 0 0 0 80 50Z'/>");
    colour_is(50, 70, BLACK, 0);
    draw("a, the large part, flags run together",
         "<path d='M80 50a30 30 0 11-30-30V50z'/>");
    area_is(PI * 900 * 0.75, 2);
    draw("A, radii too small grow", "<path d='M20 50A1 1 0 0 1 80 50Z'/>");
    area_is(PI * 450, 2);
    draw("A, turned", "<path d='M50 10A40 20 90 0 1 50 90A40 20 90 0 1 50 10'"
                      "/>");
    area_is(PI * 800, 3);
    colour_is(50, 12, BLACK, 0);
    draw("A with no radius is a line",
         "<path d='M10 10A0 5 0 0 1 90 10L90 90Z'/>");
    area_is(3200, 1);

    draw("a mistake ends a path and keeps its start",
         "<path d='M10 10H50V30H10ZM60 60 L 70 oops 90 90'/>");
    area_is(800, 0.01);
    draw("a path must start with a move", "<path d='L10 10 90 90 0 90z'/>");
    area_is(0, 0);
}

static void test_rules(void)
{
#define STAR "d='M10 10H90V90H10ZM30 30H70V70H30Z'"
    draw("nonzero", "<path " STAR "/>");
    area_is(6400, 0.01);
    draw("evenodd", "<path fill-rule='evenodd' " STAR "/>");
    area_is(6400 - 1600, 0.01);
    colour_is(50, 50, NONE, 0);
    draw("nonzero, wound the other way",
         "<path d='M10 10H90V90H10ZM30 30V70H70V30Z'/>");
    area_is(4800, 0.01);
}

/* ---- Strokes ---- */

static void test_strokes(void)
{
#define LINE(more) "<path d='M30 50H70' stroke='#000' stroke-width='20' " \
                   more "/>"
    draw("butt", LINE(""));
    area_is(800, 0.01);
    draw("square", LINE("stroke-linecap='square'"));
    area_is(1200, 0.01);
    draw("round cap", LINE("stroke-linecap='round'"));
    area_is(800 + PI * 100, 1.5);

#define ELL(more) "<path d='M20 80V20H80' fill='none' stroke='#000' " \
                  "stroke-width='20' " more "/>"
    draw("miter", ELL(""));
    area_is(2400, 0.1);
    colour_is(10, 10, BLACK, 0);
    draw("bevel", ELL("stroke-linejoin='bevel'"));
    area_is(2350, 0.5);
    draw("round join", ELL("stroke-linejoin='round'"));
    area_is(2300 + PI * 25, 1);
    draw("miter past its limit is a bevel", ELL("stroke-miterlimit='1.4'"));
    area_is(2350, 0.5);
    draw("miter within its limit", ELL("stroke-miterlimit='1.42'"));
    area_is(2400, 0.1);

    draw("closed", "<rect x='20' y='20' width='60' height='60' fill='none' "
                   "stroke='#000' stroke-width='10'/>");
    area_is(70 * 70 - 50 * 50, 0.01);
    colour_is(50, 50, NONE, 0);
    colour_is(15, 15, BLACK, 0);

    /* A ring's edges are covered once, so its area is exact. */
    draw("ring", "<circle cx='50' cy='50' r='30' fill='none' stroke='#000' "
                 "stroke-width='6'/>");
    area_is(PI * (33 * 33 - 27 * 27), 5);
    draw("a ring as thick as it is wide",
         "<circle cx='50' cy='50' r='10' fill='none' stroke='#000' "
         "stroke-width='20'/>");
    area_is(PI * 400, 3);
    draw("a ring thicker than that",
         "<circle cx='50' cy='50' r='10' fill='none' stroke='#000' "
         "stroke-width='40'/>");
    area_is(PI * 900, 6);
    colour_is(50, 50, BLACK, 0);

    draw("a thin line",
         "<path d='M10 50.5H90' stroke='#000' stroke-width='.5'/>");
    area_is(40, 0.3);
    draw("a line there and back",
         "<path d='M20 50H80H20' fill='none' stroke='#000' stroke-width='10'"
         " stroke-linejoin='round'/>");
    /* Drawn over itself, so its partly covered pixels count twice. */
    area_is(600 + PI * 12.5, 4);

    draw("a dot has a round cap",
         "<path d='M50 50h0' stroke='#000' stroke-width='20' "
         "stroke-linecap='round'/>");
    area_is(PI * 100, 1.5);
    draw("a dot has a square cap",
         "<path d='M50 50z' stroke='#000' stroke-width='20' "
         "stroke-linecap='square'/>");
    area_is(400, 0.01);
    draw("a dot has no butt cap",
         "<path d='M50 50h0' stroke='#000' stroke-width='20'/>");
    area_is(0, 0);

    draw("a stroke stretched with its shape",
         "<path transform='scale(1 4)' d='M10 10H90' stroke='#000' "
         "stroke-width='5'/>");
    area_is(1600, 0.01);
    draw("a stroke turned over",
         "<path transform='matrix(-1 0 0 1 100 0)' d='M20 80V20H80' "
         "fill='none' stroke='#000' stroke-width='20'/>");
    area_is(2400, 0.1);
    colour_is(89, 10, BLACK, 0);
}

static void test_dashes(void)
{
#define DASHED(more) "<path d='M10 50H90' stroke='#000' stroke-width='10' " \
                     more "/>"
    draw("dashes", DASHED("stroke-dasharray='10 10'"));
    area_is(400, 0.01);
    colour_is(15, 50, BLACK, 0);
    colour_is(25, 50, NONE, 0);
    draw("an odd list is used twice", DASHED("stroke-dasharray='10'"));
    area_is(400, 0.01);
    draw("three", DASHED("stroke-dasharray='20,10,10'"));
    area_is(400, 0.01);
    colour_is(55, 50, NONE, 0);
    colour_is(75, 50, BLACK, 0);
    draw("offset", DASHED("stroke-dasharray='10 10' stroke-dashoffset='10'"));
    colour_is(15, 50, NONE, 0);
    colour_is(25, 50, BLACK, 0);
    draw("an offset below nought",
         DASHED("stroke-dasharray='10 10' stroke-dashoffset='-5'"));
    colour_is(12, 50, NONE, 0);
    colour_is(17, 50, BLACK, 0);
    draw("dashes with round caps",
         DASHED("stroke-dasharray='0 20' stroke-linecap='round'"));
    area_is(PI * 25 * 4, 2);
    draw("all noughts is solid", DASHED("stroke-dasharray='0 0'"));
    area_is(800, 0.01);
    draw("a bad list is solid", DASHED("stroke-dasharray='5 -5'"));
    area_is(800, 0.01);
    draw("a closed shape's last dash meets its first",
         "<rect x='20' y='20' width='60' height='60' fill='none' "
         "stroke='#000' stroke-width='10' stroke-dasharray='30 30' "
         "stroke-dashoffset='15'/>");
    colour_is(16, 16, BLACK, 0);
    colour_is(83, 16, BLACK, 0);
    area_is(4 * 300, 0.1);
    draw("a dash longer than the shape",
         "<rect x='20' y='20' width='60' height='60' fill='none' "
         "stroke='#000' stroke-width='10' stroke-dasharray='500 10'/>");
    area_is(70 * 70 - 50 * 50, 0.01);
}

/* ---- Colours ---- */

static void test_colours(void)
{
    static const struct {
        const char *text;
        uint32_t    want;
    } all[] = {
        { "#f00", RED }, { "#ff0000", RED }, { "#F00f", RED },
        { "#ff000080", 0x80ff0000u }, { "#f008", 0x88ff0000u },
        { "rgb(255,0,0)", RED }, { "rgb( 255 0 0 )", RED },
        { "rgb(100%,0%,0%)", RED }, { "rgba(255,0,0,.5)", 0x80ff0000u },
        { "rgb(255 0 0 / 50%)", 0x80ff0000u }, { "hsl(0,100%,50%)", RED },
        { "hsl(120, 100%, 50%)", LIME }, { "hsl(240deg 100% 50%)", BLUE },
        { "hsla(-120,100%,50%,1)", BLUE }, { "red", RED }, { " Red ", RED },
        { "aliceblue", 0xfff0f8ffu }, { "yellowgreen", 0xff9acd32u },
        { "rebeccapurple", 0xff663399u }, { "none", NONE },
        { "transparent", NONE },
        /* What is not a colour leaves the one there was. */
        { "#ff", BLACK }, { "nosuch", BLACK }, { "rgb(1,2)", BLACK },
        { "", BLACK }, { "red blue", BLACK },
    };

    for (size_t i = 0; i < sizeof all / sizeof all[0]; i++) {
        char body[160];

        snprintf(body, sizeof body,
                 "<rect width='100' height='100' fill='%s'/>", all[i].text);
        draw(all[i].text, body);
        colour_is(50, 50, all[i].want, 1);
    }

    draw("fill-opacity and opacity multiply",
         "<rect width='100' height='100' fill='red' fill-opacity='.5' "
         "opacity='50%'/>");
    colour_is(50, 50, 0x40ff0000u, 1);
    draw("stroke-opacity",
         "<path d='M0 50H100' stroke='red' stroke-width='10' "
         "stroke-opacity='.5'/>");
    colour_is(50, 50, 0x80ff0000u, 1);

    current = "currentColor";
    check(draw_with(ROOT, "<g stroke='currentColor' stroke-width='10'>"
                          "<path d='M0 50H100'/></g>", BLUE, NULL) == SVG_OK,
          "it draws");
    colour_is(50, 50, BLUE, 0);
    check(draw_with(ROOT, "<g color='red'><rect width='100' height='100' "
                          "fill='currentColor'/></g>", BLUE, NULL) == SVG_OK,
          "it draws");
    colour_is(50, 50, RED, 0);
}

static void test_opacity(void)
{
    draw("a group fades as one",
         "<g opacity='.5'><rect width='60' height='100' fill='red'/>"
         "<rect x='40' width='60' height='100' fill='blue'/></g>");
    colour_is(20, 50, 0x80ff0000u, 1);
    colour_is(50, 50, 0x800000ffu, 1);
    colour_is(80, 50, 0x800000ffu, 1);

    draw("a shape's fill and stroke fade as one",
         "<rect x='20' y='20' width='60' height='60' fill='red' "
         "stroke='blue' stroke-width='20' opacity='.5'/>");
    colour_is(50, 50, 0x80ff0000u, 1);
    colour_is(25, 50, 0x800000ffu, 1);

    draw("groups inside groups",
         "<rect width='100' height='100' fill='#fff'/><g opacity='.5'>"
         "<g opacity='.5'><rect width='60' height='100'/>"
         "<rect width='50' height='100'/></g>"
         "<rect x='60' width='40' height='100'/></g>");
    colour_is(20, 50, 0xffbfbfbfu, 2);
    colour_is(80, 50, 0xff7f7f7fu, 2);
    draw("a group of nothing", "<g opacity='.5'><g/></g>");
    area_is(0, 0);
    draw("an unseen group", "<g opacity='0'><rect width='9' height='9'/></g>");
    area_is(0, 0);
}

/* ---- Gradients ---- */

#define STOPS "<stop offset='0' stop-color='red'/>" \
              "<stop offset='1' stop-color='blue'/>"

static uint32_t mixed(double t)
{
    return 0xff000000u | (uint32_t)(255 * (1 - t) + 0.5) << 16
           | (uint32_t)(255 * t + 0.5);
}

static void test_gradients(void)
{
#define FILLED "<rect width='100' height='100' fill='url(#g)'/>"
    draw("linear, by the box",
         "<linearGradient id='g'>" STOPS "</linearGradient>" FILLED);
    for (int x = 0; x < 100; x += 9) colour_is(x, 50, mixed((x + .5) / 100), 1);

    draw("down, declared after it is used",
         FILLED "<linearGradient id='g' x2='0' y2='1'>" STOPS
         "</linearGradient>");
    colour_is(0, 24, mixed(.245), 1);
    colour_is(99, 24, mixed(.245), 1);

    draw("userSpaceOnUse, padded",
         "<linearGradient id='g' gradientUnits='userSpaceOnUse' x1='25' "
         "x2='75'>" STOPS "</linearGradient>" FILLED);
    colour_is(10, 50, RED, 0);
    colour_is(49, 50, mixed(.49), 1);
    colour_is(90, 50, BLUE, 0);

    draw("reflect",
         "<linearGradient id='g' x2='.25' spreadMethod='reflect'>" STOPS
         "</linearGradient>" FILLED);
    colour_is(5, 50, mixed(.22), 1);
    colour_is(44, 50, mixed(.22), 1);
    colour_is(55, 50, mixed(.22), 1);
    draw("repeat",
         "<linearGradient id='g' x2='.25' spreadMethod='repeat'>" STOPS
         "</linearGradient>" FILLED);
    colour_is(5, 50, mixed(.22), 1);
    colour_is(30, 50, mixed(.22), 1);

    draw("gradientTransform",
         "<linearGradient id='g' gradientTransform='rotate(90)'>" STOPS
         "</linearGradient>" FILLED);
    colour_is(3, 24, mixed(.245), 1);

    /* By the box of a wide shape, the colours lean with the box. */
    draw("a slant in a box twice as wide",
         "<linearGradient id='g' x2='1' y2='1'>" STOPS "</linearGradient>"
         "<rect width='100' height='50' fill='url(#g)'/>");
    colour_is(50, 25, mixed((.505 + .51) / 2), 1);
    colour_is(99, 0, mixed((.995 + .01) / 2), 1);

    draw("stop-opacity",
         "<linearGradient id='g'><stop stop-color='red'/><stop offset='1' "
         "stop-color='red' stop-opacity='0'/></linearGradient>" FILLED);
    colour_is(50, 50, (uint32_t)(255 * .495 + .5) << 24 | 0xff0000u, 1);

    draw("a hard edge",
         "<linearGradient id='g'><stop offset='.5' stop-color='red'/>"
         "<stop offset='.5' stop-color='blue'/></linearGradient>" FILLED);
    colour_is(48, 50, RED, 0);
    colour_is(51, 50, BLUE, 0);

    draw("stops by reference, places its own",
         "<linearGradient id='a' x2='0' y2='1'>" STOPS "</linearGradient>"
         "<linearGradient id='g' xlink:href='#a'/>" FILLED);
    colour_is(5, 24, mixed(.245), 1);

    draw("one stop is a colour",
         "<linearGradient id='g'><stop stop-color='lime'/></linearGradient>"
         FILLED);
    colour_is(50, 50, LIME, 0);
    draw("no stops is nothing", "<linearGradient id='g'/>" FILLED);
    area_is(0, 0);
    draw("no gradient, and a colour in its place",
         "<rect width='100' height='100' fill='url(#no) lime'/>");
    colour_is(50, 50, LIME, 0);
    draw("no length is the last colour",
         "<linearGradient id='g' x2='0'>" STOPS "</linearGradient>" FILLED);
    colour_is(50, 50, BLUE, 0);
    draw("a line has no box for a gradient",
         "<linearGradient id='g'>" STOPS "</linearGradient>"
         "<path d='M10 50H90' stroke='url(#g)' stroke-width='9'/>");
    area_is(0, 0);

    draw("radial", "<radialGradient id='g'>" STOPS "</radialGradient>" FILLED);
    for (int x = 50; x < 100; x += 7) {
        colour_is(x, 50, mixed(hypot(x + .5 - 50, .5) / 50), 1);
    }
    colour_is(1, 1, BLUE, 0);
    colour_is(50, 90, mixed(hypot(.5, 40.5) / 50), 1);

    /* From a focus at 25 out to the circle's edge at 100 is 75 long. */
    draw("radial with a focus",
         "<radialGradient id='g' fx='.25'>" STOPS "</radialGradient>" FILLED);
    colour_is(25, 50, RED, 5);
    colour_is(62, 50, mixed(37.5 / 75), 2);
    colour_is(12, 50, mixed(12.5 / 25), 2);
    draw("radial from a circle",
         "<radialGradient id='g' fr='25%'>" STOPS "</radialGradient>" FILLED);
    colour_is(55, 50, RED, 0);
    colour_is(74, 50, mixed(0), 1);
    colour_is(87, 50, mixed(.5), 1);
    draw("radial with a focus outside is finite",
         "<radialGradient id='g' fx='3' r='.2'>" STOPS "</radialGradient>"
         FILLED);
    area_is(10000, 0.01);

    draw("a stop in currentColor",
         "<linearGradient id='g' color='lime'><stop "
         "stop-color='currentColor'/></linearGradient>" FILLED);
    colour_is(50, 50, LIME, 0);
    draw("a gradient on a stroke",
         "<linearGradient id='g'>" STOPS "</linearGradient><rect x='10' "
         "y='10' width='80' height='80' fill='none' stroke-width='10' "
         "stroke='url(#g)'/>");
    colour_is(50, 10, mixed((50.5 - 10) / 80), 1);
}

/* ---- Structure ---- */

static void test_transforms(void)
{
#define BOX(t) "<g transform='" t "'><rect width='10' height='10'/></g>"
    draw("translate", BOX("translate(20,30)"));
    colour_is(20, 30, BLACK, 0);
    area_is(100, 0.01);
    draw("scale", BOX("scale(3 2)"));
    area_is(600, 0.01);
    draw("in order", BOX("translate(20) scale(2)"));
    colour_is(39, 19, BLACK, 0);
    colour_is(41, 5, NONE, 0);
    draw("rotate about a point", BOX("rotate(180 25 25)"));
    colour_is(45, 45, BLACK, 1);
    area_is(100, 0.5);
    draw("skewX", BOX("skewX(45)"));
    colour_is(12, 8, BLACK, 0);
    area_is(100, 0.5);
    draw("skewY", BOX("skewY(45)"));
    colour_is(8, 12, BLACK, 0);
    draw("matrix", BOX("matrix(2,0,0,2,5,5)"));
    colour_is(24, 24, BLACK, 0);
    area_is(400, 0.01);
    draw("a bad list does nothing", BOX("translate(20) wobble(3)"));
    colour_is(5, 5, BLACK, 0);
    draw("no inverse draws nothing", BOX("scale(0)"));
    area_is(0, 0);
}

static void test_views(void)
{
    static const struct {
        const char *fit;
        int         x0, y0, x1, y1;     /* where the view's 20 by 10 lands */
    } fits[] = {
        { "xMidYMid meet", 0, 25, 100, 75 }, { "xMinYMin", 0, 0, 100, 50 },
        { "xMaxYMax meet", 0, 50, 100, 100 }, { "none", 0, 0, 100, 100 },
        { "xMidYMid slice", 0, 0, 100, 100 },
    };

    for (size_t i = 0; i < sizeof fits / sizeof fits[0]; i++) {
        char root[256];

        snprintf(root, sizeof root,
                 "<svg xmlns='http://www.w3.org/2000/svg' "
                 "viewBox='-10 -5 20 10' preserveAspectRatio='%s'>",
                 fits[i].fit);
        current = fits[i].fit;
        check(draw_with(root, "<rect x='-10' y='-5' width='20' height='10'/>",
                        BLACK, NULL) == SVG_OK, "it draws");
        area_is((fits[i].x1 - fits[i].x0) * (fits[i].y1 - fits[i].y0), 0.01);
        colour_is(fits[i].x0, fits[i].y0, BLACK, 0);
        colour_is(fits[i].x1 - 1, fits[i].y1 - 1, BLACK, 0);
    }

    draw("an svg inside, fitted and cut",
         "<svg x='20' y='20' width='40' height='40' viewBox='0 0 10 10'>"
         "<rect x='5' y='5' width='90' height='90'/></svg>");
    area_is(400, 0.01);
    colour_is(40, 40, BLACK, 0);
    draw("an svg inside, not cut",
         "<svg x='20' y='20' width='40' height='40' overflow='visible'>"
         "<rect x='20' y='20' width='40' height='40'/></svg>");
    area_is(1600, 0.01);
}

static void size_of(const char *root, float w, float h)
{
    char text[256];
    struct svg_error err;
    struct svg *svg;
    float gw = 0, gh = 0;

    current = root;
    snprintf(text, sizeof text, "<svg %s/>", root);

    if (svg_parse(text, strlen(text), &svg, &err) != SVG_OK) {
        check(false, "it is read");
        return;
    }

    svg_size(svg, &gw, &gh);
    check(fabsf(gw - w) < .01f && fabsf(gh - h) < .01f, "its size");
    svg_free(svg);
}

static void test_sizes(void)
{
    size_of("width='48' height='24'", 48, 24);
    size_of("viewBox='0 0 48 24'", 48, 24);
    size_of("width='100%' height='100%' viewBox='0 0 48 24'", 48, 24);
    size_of("width='96' viewBox='0 0 48 24'", 96, 48);
    size_of("height='1in' viewBox='0 0 48 24'", 192, 96);
    size_of("width='2.54cm' height='72pt'", 96, 96);
    size_of("", 300, 150);
}

static void test_use(void)
{
    draw("use, before what it uses",
         "<use href='#a' x='50' fill='red'/><defs><rect id='a' width='10' "
         "height='10'/></defs>");
    colour_is(55, 5, RED, 0);
    area_is(100, 0.01);
    draw("xlink:href, and what is used keeps its own colour",
         "<rect id='a' width='10' height='10' fill='blue'/>"
         "<use xlink:href='#a' y='50' fill='red'/>");
    colour_is(5, 55, BLUE, 0);
    draw("a symbol draws only when used",
         "<symbol id='s' viewBox='0 0 2 2'><rect width='1' height='1'/>"
         "<rect x='1' y='1' width='9' height='9'/></symbol>"
         "<use href='#s' x='20' y='20' width='40' height='40'/>");
    area_is(800, 0.01);
    colour_is(20, 20, BLACK, 0);
    colour_is(59, 59, BLACK, 0);
    draw("use inside use",
         "<defs><rect id='a' width='10' height='10'/><g id='b'>"
         "<use href='#a'/><use href='#a' x='20'/></g></defs>"
         "<use href='#b'/><use href='#b' y='20'/>");
    area_is(400, 0.01);
    draw("a use of itself draws nothing",
         "<g id='a'><use href='#a'/><rect width='10' height='10'/></g>");
    area_is(100, 0.01);
    draw("two uses of each other end",
         "<defs><g id='a'><use href='#b'/></g><g id='b'><use href='#a'/>"
         "<rect width='10' height='10'/></g></defs><use href='#a'/>");
    area_is(100, 0.01);
    draw("a use of nothing", "<use href='#no'/><use/>");
    area_is(0, 0);
    draw("switch draws its first",
         "<switch><foreignObject/><rect width='10' height='10'/>"
         "<rect width='50' height='50'/></switch>");
    area_is(100, 0.01);
}

static void test_clips(void)
{
#define ALL "<rect width='100' height='100' clip-path='url(#c)'/>"
    draw("a box along the pixels",
         "<clipPath id='c'><rect x='10' y='10' width='30' height='20'/>"
         "</clipPath>" ALL);
    area_is(600, 0.01);
    draw("a box between them",
         "<clipPath id='c'><rect x='10.5' y='10' width='30' height='20'/>"
         "</clipPath>" ALL);
    area_is(600, 0.5);
    draw("a circle",
         "<clipPath id='c'><circle cx='50' cy='50' r='30'/></clipPath>" ALL);
    area_is(PI * 900, 3);
    draw("two shapes are both let through",
         "<clipPath id='c'><rect width='20' height='20'/><rect x='10' "
         "width='20' height='20'/></clipPath>" ALL);
    area_is(600, 0.01);
    draw("on a group, moved with it",
         "<clipPath id='c'><circle cx='10' cy='10' r='10'/></clipPath>"
         "<g clip-path='url(#c)' transform='translate(30 30)'>"
         "<rect width='50' height='50'/></g>");
    area_is(PI * 100, 1.5);
    colour_is(40, 40, BLACK, 0);
    draw("a clip inside a clip",
         "<clipPath id='c'><circle cx='50' cy='50' r='30'/></clipPath>"
         "<clipPath id='d'><rect x='50.5' width='50' height='100'/>"
         "</clipPath><g clip-path='url(#d)'>" ALL "</g>");
    area_is(PI * 450 - 30, 3);
    draw("a clip that is clipped",
         "<clipPath id='c' clip-path='url(#d)'><rect width='50' "
         "height='50'/></clipPath><clipPath id='d'><rect x='25' width='50' "
         "height='50'/></clipPath>" ALL);
    area_is(1250, 0.01);
    draw("by the box of what it cuts",
         "<clipPath id='c' clipPathUnits='objectBoundingBox'><rect "
         "width='.5' height='1'/></clipPath><rect x='20' y='20' width='40' "
         "height='40' clip-path='url(#c)'/>");
    area_is(800, 0.01);
    draw("by the box of a group",
         "<clipPath id='c' clipPathUnits='objectBoundingBox'><rect "
         "width='.5' height='1'/></clipPath><g clip-path='url(#c)'>"
         "<rect x='20' y='20' width='10' height='40'/>"
         "<rect x='50' y='20' width='10' height='40'/></g>");
    area_is(400, 0.01);
    draw("clip-rule",
         "<clipPath id='c'><path clip-rule='evenodd' " STAR "/></clipPath>"
         ALL);
    area_is(4800, 0.01);
    draw("an empty clip lets nothing through", "<clipPath id='c'/>" ALL);
    area_is(0, 0);
    draw("no such clip cuts nothing", ALL);
    area_is(10000, 0.01);
    draw("a clip in a faded group",
         "<clipPath id='c'><circle cx='50' cy='50' r='30'/></clipPath>"
         "<g opacity='.5'><rect width='100' height='100' clip-path='url(#c)'"
         "/><rect width='5' height='5'/></g>");
    area_is((PI * 900 + 25) / 2, 8);
}

static void test_css(void)
{
    draw("by element, class and id",
         "<style>rect{fill:red} .b{fill:lime} #c{fill:blue}</style>"
         "<rect width='10' height='10'/>"
         "<rect class='a b' x='20' width='10' height='10' fill='red'/>"
         "<rect class='b' id='c' x='40' width='10' height='10'/>");
    colour_is(5, 5, RED, 0);
    colour_is(25, 5, LIME, 0);
    colour_is(45, 5, BLUE, 0);
    draw("together, in lists, in CDATA, with comments",
         "<rect class='x' width='10' height='10'/><circle class='x' cx='50' "
         "cy='50' r='9'/><style><![CDATA[ /* one { */ rect.x , #no\n"
         "{ fill : red !important ; } *{fill:blue}]]></style>");
    colour_is(5, 5, RED, 0);
    colour_is(50, 50, BLUE, 0);
    draw("the style attribute is over all",
         "<style>#a{fill:red}</style><rect id='a' width='10' height='10' "
         "fill='lime' style='; bad ; fill: blue'/>");
    colour_is(5, 5, BLUE, 0);
    draw("one rule used twice",
         "<style>.a{fill:none;stroke:red;stroke-width:10px}</style>"
         "<path class='a' d='M0 10H100'/><path class='a' d='M0 50H100'/>");
    area_is(2000, 0.01);
    draw("inherit", "<g fill='red'><rect fill='inherit' width='9' "
                    "height='9'/></g>");
    colour_is(5, 5, RED, 0);
    draw("display and visibility",
         "<g display='none'><rect width='9' height='9'/></g>"
         "<g visibility='hidden'><rect width='9' height='9'/>"
         "<rect x='20' width='10' height='10' visibility='visible'/></g>");
    area_is(100, 0.01);
}

static void skips(const char *body, uint32_t want)
{
    uint32_t got = 0;

    current = body;
    check(draw_with(ROOT, body, BLACK, &got) == SVG_OK, "it draws");
    check(got == want, "what it says was skipped");
}

static void test_skipped(void)
{
    skips("<rect width='9' height='9'/><title>x</title><metadata/>", 0);
    skips("<text>hello</text>", SVG_SKIP_TEXT);
    skips("<filter id='f'/><g filter='url(#f)'/>", SVG_SKIP_FILTER);
    skips("<rect mask='url(#m)' width='9' height='9'/>", SVG_SKIP_MASK);
    skips("<pattern id='p'/><rect width='9' height='9' fill='url(#p)'/>",
          SVG_SKIP_PATTERN);
    skips("<image href='x.png'/>", SVG_SKIP_IMAGE);
    skips("<path marker-end='url(#m)' d='M0 0H9'/>", SVG_SKIP_MARKER);
    skips("<foreignObject/>", SVG_SKIP_FOREIGN);
    skips("<rect width='9' height='9'><animate/></rect>", SVG_SKIP_ANIMATION);
    skips("<script>alert(1)</script>", SVG_SKIP_SCRIPT);
    skips("<use href='other.svg#a'/>", SVG_SKIP_EXTERNAL);
    skips("<rect width='9' height='9' fill='url(http://x/y#z)'/>",
          SVG_SKIP_EXTERNAL);
    skips("<g style='mix-blend-mode:multiply'/>", SVG_SKIP_BLEND);
    skips("<style>g > rect{} @import 'x';</style>", SVG_SKIP_CSS);
    skips("<path vector-effect='non-scaling-stroke' d=''/>",
          SVG_SKIP_PROPERTY);

    for (unsigned i = 0; i < SVG_SKIP_COUNT; i++) {
        check(svg_skip_name(i) != NULL, "each has a name");
    }

    check(svg_skip_name(SVG_SKIP_COUNT) == NULL, "and no more");
}

/* ---- Where it is drawn ---- */

static void test_places(void)
{
    static const char text[] = ROOT "<rect width='100' height='100' "
                               "fill='red'/><rect x='50' y='50' width='50' "
                               "height='50' fill='blue'/></svg>";
    struct svg_place place = { 20, 30, 40, 50, BLACK };
    struct svg_error err;
    struct svg *svg;

    current = "a place inside the pixels";
    memset(px, 0, sizeof px);
    check(svg_parse(text, sizeof text - 1, &svg, &err) == SVG_OK, "read");
    check(svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place) == SVG_OK,
          "drawn");
    area_is(1600, 0.01);        /* a square fitted into 40 by 50 */
    colour_is(20, 35, RED, 0);
    colour_is(59, 74, BLUE, 0);
    colour_is(60, 74, NONE, 0);

    current = "a place far larger than the pixels";
    memset(px, 0, sizeof px);
    place = (struct svg_place){ -50000, -50000, 100000, 100000, BLACK };
    check(svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place) == SVG_OK,
          "drawn");
    area_is(10000, 0.01);
    place = (struct svg_place){ 200, 0, 50, 50, BLACK };
    memset(px, 0, sizeof px);
    check(svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place) == SVG_OK,
          "a place outside them");
    area_is(0, 0);

    place.w = NAN;
    check(svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place) == SVG_OK,
          "a place that is not a number");
    svg_free(svg);

    /* Rows wider than the picture: what lies between is not touched. */
    current = "a pitch wider than the pixels";
    memset(px, 0, sizeof px);
    place = (struct svg_place){ 0, 0, 50, 50, BLACK };
    check(svg_parse(text, sizeof text - 1, &svg, &err) == SVG_OK, "read");
    check(svg_draw(svg, &px[0][0], SIDE * 4, 50, 50, &place) == SVG_OK,
          "drawn");
    area_is(2500, 0.01);
    svg_free(svg);
}

/* ---- Limits ---- */

struct text {
    char  *s;
    size_t len, cap;
};

static void add(struct text *t, const char *s)
{
    size_t n = strlen(s);

    while (t->len + n + 1 > t->cap) {
        t->cap = t->cap ? 2 * t->cap : 4096;
        t->s = realloc(t->s, t->cap);
    }

    memcpy(t->s + t->len, s, n + 1);
    t->len += n;
}

static void repeat(struct text *t, const char *s, long n)
{
    while (n-- > 0) add(t, s);
}

static uint32_t *big;           /* 1024 by 1024 */

/* The text read and drawn at 1024 by 1024: the answer it must give, within
 * three seconds. The text is given back. */
static void answers(const char *what, struct text *t, int want)
{
    struct svg_place place = { 0, 0, 1024, 1024, BLACK };
    double from = now_ms(), took;
    struct svg_error err;
    struct svg *svg;
    char said[128];
    int why = svg_parse(t->s, t->len, &svg, &err);

    current = what;

    if (why == SVG_OK) {
        why = svg_draw(svg, big, 4096, 1024, 1024, &place);
        svg_free(svg);
    } else {
        check(svg == NULL && err.message != NULL, "why it was refused");
    }

    took = now_ms() - from;
    snprintf(said, sizeof said, "answered %d in %.0f ms, wanted %d", why, took,
             want);
    check(why == want && took < 3000, said);
    printf("  %-44s %3d  %6.0f ms\n", what, why, took);
    free(t->s);
    *t = (struct text){ 0 };
}

static void test_limits(void)
{
    struct text t = { 0 };
    char line[256];

    printf("What is refused or bounded, and how soon:\n");

    add(&t, "");
    answers("nothing at all", &t, SVG_MALFORMED);
    add(&t, "\x89PNG\r\n");
    answers("not XML", &t, SVG_MALFORMED);
    add(&t, "<html><svg/></html>");
    answers("not SVG", &t, SVG_NOT_SVG);
    add(&t, "<svg><g></svg>");
    answers("tags that do not match", &t, SVG_MALFORMED);

    add(&t, "<svg>");
    repeat(&t, "<g>", 60);
    repeat(&t, "</g>", 60);
    add(&t, "</svg>");
    answers("60 deep", &t, SVG_OK);
    add(&t, "<svg>");
    repeat(&t, "<g>", 100000);
    answers("100,000 deep", &t, SVG_LIMIT);

    add(&t, "<svg>");
    repeat(&t, "<g/>", 100001);
    add(&t, "</svg>");
    answers("100,001 elements", &t, SVG_LIMIT);

    add(&t, "<svg><path d='M0 0");
    repeat(&t, " 1 1", 1000000);
    add(&t, "'/></svg>");
    answers("a path of a million points", &t, SVG_OK);
    add(&t, "<svg><path d='M0 0");
    repeat(&t, " 1 1", 2097000);
    add(&t, "'/></svg>");
    answers("a file past 8 MB", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 100 100'><path d='M0 0");
    repeat(&t, "V99V0", 400000);
    add(&t, "'/></svg>");
    answers("a path up and down 800,000 times", &t, SVG_LIMIT);
    add(&t, "<svg viewBox='0 0 100 100'><path fill='none' stroke='red' "
            "stroke-width='90' stroke-linejoin='round' d='M0 0");
    repeat(&t, "l50 90l-50-90", 200000);
    add(&t, "'/></svg>");
    answers("400,000 thick round corners", &t, SVG_LIMIT);

    /* Ten of ten of ten ... */
    add(&t, "<svg viewBox='0 0 9 9'><g id='a0'><rect width='1' height='1'/>"
            "</g>");
    for (int i = 1; i <= 12; i++) {
        snprintf(line, sizeof line, "<g id='a%d'>", i);
        add(&t, line);
        for (int k = 0; k < 10; k++) {
            snprintf(line, sizeof line, "<use href='#a%d'/>", i - 1);
            add(&t, line);
        }
        add(&t, "</g>");
    }
    add(&t, "</svg>");
    answers("uses that multiply", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 9 9'><g id='a0'/>");
    for (int i = 1; i <= 12; i++) {
        snprintf(line, sizeof line, "<g id='a%d'>", i);
        add(&t, line);
        for (int k = 0; k < 10; k++) {
            snprintf(line, sizeof line, "<use href='#a%d'/>", i - 1);
            add(&t, line);
        }
        add(&t, "</g>");
    }
    add(&t, "</svg>");
    answers("uses that multiply and draw nothing", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 9 9'><rect id='u0' width='9' height='9'/>");
    for (int i = 1; i <= 20; i++) {
        snprintf(line, sizeof line, "<use id='u%d' href='#u%d'/>", i, i - 1);
        add(&t, line);
    }
    add(&t, "</svg>");
    answers("a use of a use, 20 long", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 9 9'>");
    repeat(&t, "<g opacity='.9'><rect width='9' height='9'/>", 13);
    repeat(&t, "</g>", 13);
    add(&t, "</svg>");
    answers("13 faded groups, each in the last", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 9 9'>");
    repeat(&t, "<rect width='9' height='9' fill='#0001'/>", 90000);
    add(&t, "</svg>");
    answers("90,000 sheets over the whole picture", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 9 9'><clipPath id='c'><circle r='9'/>"
            "</clipPath>");
    repeat(&t, "<rect width='9' height='9' clip-path='url(#c)'/>", 60000);
    add(&t, "</svg>");
    answers("60,000 clips over the whole picture", &t, SVG_LIMIT);

    add(&t, "<svg><style>");
    repeat(&t, "g{fill:red}", 2000);
    add(&t, "</style></svg>");
    answers("2,000 rules", &t, SVG_LIMIT);
    add(&t, "<svg><style>");
    repeat(&t, ".aaaaaaaa{fill:red}", 1000);
    add(&t, "</style>");
    repeat(&t, "<g class='b'/>", 90000);
    add(&t, "</svg>");
    answers("1,000 rules over 90,000 elements", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 100 100'><path stroke='red' "
            "stroke-dasharray='.00001' d='M0 50H100'/></svg>");
    answers("dashes too small to count", &t, SVG_OK);
    add(&t, "<svg viewBox='0 0 100 100'><path stroke='red' "
            "stroke-dasharray='.0000001' d='M0 50H9999999'/></svg>");
    answers("dashes smaller than a float can step", &t, SVG_LIMIT);

    add(&t, "<svg viewBox='0 0 1e-7 1e-7'><circle r='1e7'/><path stroke='red'"
            " d='M-1e30 5e-8L1e30 5e-8A1e30 1e-30 7 1 1 0 0'/></svg>");
    answers("numbers past any use", &t, SVG_OK);
    add(&t, "<svg viewBox='0 0 9 9'>");
    repeat(&t, "<g transform='scale(9e6)'>", 30);
    add(&t, "<rect width='1' height='1'/>");
    repeat(&t, "</g>", 30);
    add(&t, "</svg>");
    answers("scales past what a float holds", &t, SVG_OK);

    add(&t, "<!DOCTYPE svg [<!ENTITY a 'aaaaaaaaaa'>");
    for (int i = 1; i < 12; i++) {
        snprintf(line, sizeof line, "<!ENTITY %c '", 'a' + i);
        add(&t, line);
        snprintf(line, sizeof line, "&%c;", 'a' + i - 1);
        repeat(&t, line, 10);
        add(&t, "'>");
    }
    add(&t, "]><svg><title>&l;</title></svg>");
    answers("entities that multiply", &t, SVG_MALFORMED);
    add(&t, "<!DOCTYPE svg [<!ENTITY ns 'http://www.w3.org/2000/svg'>]>"
            "<svg xmlns='&ns;'><g/></svg>");
    answers("an entity for the namespace", &t, SVG_OK);
    add(&t, "<!DOCTYPE svg [<!ENTITY x SYSTEM 'file:///etc/passwd'>]>"
            "<svg><style>&x;</style></svg>");
    answers("an entity in another file", &t, SVG_OK);
}

/* Each allocation made to fail in turn: a clean answer, nothing kept. */
static void test_no_memory(void)
{
    static const char text[] = ROOT
        "<style>.a{fill:red}</style><linearGradient id='g'>" STOPS
        "</linearGradient><clipPath id='c'><circle r='50'/></clipPath>"
        "<g opacity='.5' clip-path='url(#c)'><rect class='a' width='50' "
        "height='50' stroke='url(#g)' stroke-dasharray='3 1'/><circle r='9'/>"
        "</g></svg>";
    struct svg_place place = { 0, 0, SIDE, SIDE, BLACK };
    long before = live;
    int refused = 0;

    current = "no memory";

    for (long n = 0; n < 400; n++) {
        struct svg_error err;
        struct svg *svg;
        int why;

        until_failure = n;
        why = svg_parse(text, sizeof text - 1, &svg, &err);

        if (why == SVG_OK) {
            why = svg_draw(svg, &px[0][0], SIDE * 4, SIDE, SIDE, &place);
        }

        until_failure = -1;
        svg_free(svg);

        if (why == SVG_OK) break;

        refused++;
        if (why != SVG_MEMORY && why != SVG_MALFORMED) {
            check(false, "says there was none");
        }

        if (live != before) {
            check(false, "gives everything back");
            break;
        }
    }

    check(refused > 20 && refused < 400, "every allocation was refused once");
    check(live == before, "nothing is kept");
}

/* ---- Files ---- */

static char *read_file(const char *name, size_t *len)
{
    FILE *f = fopen(name, "rb");
    char *bytes;
    long n;

    if (f == NULL) {
        printf("cannot open %s\n", name);
        exit(1);
    }

    fseek(f, 0, SEEK_END);
    n = ftell(f);
    rewind(f);
    bytes = malloc((size_t)n + 1);
    *len = fread(bytes, 1, (size_t)n, f);
    bytes[*len] = '\0';
    fclose(f);
    return bytes;
}

static uint32_t seed = 0x5a17c0deu;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

/* Bytes read and, when they are a picture, drawn. Whether it was. */
static bool try_bytes(const char *bytes, size_t len, unsigned side)
{
    struct svg_place place = { 0, 0, (float)side, (float)side, BLACK };
    struct svg_error err;
    struct svg *svg;
    /* A copy of just this length, so reading past it is outside it. */
    char *copy = malloc(len ? len : 1);
    int why;

    memcpy(copy, bytes, len);
    why = svg_parse(copy, len, &svg, &err);
    free(copy);

    if (why != SVG_OK) return false;

    why = svg_draw(svg, big, side * 4, side, side, &place);
    svg_free(svg);
    return why == SVG_OK;
}

static void test_files(char **names, int count)
{
    static const unsigned sides[] = { 16, 32, 64, 256 };
    long before = live, cuts = 0, flips = 0, still = 0;
    double from = now_ms();
    int drawn = 0;

    for (int i = 0; i < count; i++) {
        size_t len;
        char *bytes = read_file(names[i], &len);
        struct svg_error err;
        struct svg *svg;

        current = names[i];

        if (svg_parse(bytes, len, &svg, &err) != SVG_OK) {
            check(false, err.message);
            free(bytes);
            continue;
        }

        if (svg_skipped(svg) != 0) {
            printf("  %s: without", names[i]);
            for (unsigned b = 0; b < SVG_SKIP_COUNT; b++) {
                if (svg_skipped(svg) >> b & 1) printf(" %s", svg_skip_name(b));
            }
            printf("\n");
        }

        for (int s = 0; s < 4; s++) {
            struct svg_place place = { 0, 0, (float)sides[s], (float)sides[s],
                                       BLACK };
            size_t area_px = (size_t)sides[s] * sides[s], inked = 0;

            memset(big, 0, area_px * 4);
            check(svg_draw(svg, big, sides[s] * 4, sides[s], sides[s], &place)
                  == SVG_OK, "it draws");
            for (size_t p = 0; p < area_px; p++) inked += big[p] >> 24 != 0;
            check(inked > 0, "something shows");
        }

        svg_free(svg);
        free(bytes);
        drawn++;
    }

    printf("%d of %d files drawn at 16, 32, 64 and 256 (%.1f s)\n", drawn,
           count, (now_ms() - from) / 1e3);
    from = now_ms();

    /* Cut short: never a whole document, so always refused. */
    current = "cut short";
    for (int i = 0; i < count; i++) {
        size_t len;
        char *bytes = read_file(names[i], &len);
        size_t end = len;
        int cuts_here = len < 4096 ? 24 : 12;

        while (end > 0 && bytes[end - 1] != '>') end--;

        for (int k = 0; k < cuts_here; k++) {
            size_t at = k < 4 ? end - 1 - (size_t)k : next() % (end - 1);

            if (try_bytes(bytes, at, 32)) {
                current = names[i];
                check(false, "part of a file is not a picture");
            }
            cuts++;
        }

        free(bytes);
    }

    printf("%ld files cut short (%.1f s)\n", cuts, (now_ms() - from) / 1e3);
    from = now_ms();

    /* Bytes changed at random: any answer will do, soon and with nothing
     * kept. Most changes inside a value leave a picture to draw. */
    current = "damaged";
    for (long n = 0; n < 6000 && count > 0; n++) {
        size_t len;
        char *bytes = read_file(names[next() % (unsigned)count], &len);
        int hits = 1 + (int)(next() % 8);

        for (int k = 0; k < hits; k++) {
            static const char likely[] = "0123456789.-eMLCAZz# %,\"<>/&;()";
            char *p = &bytes[next() % len];

            *p = next() % 3 ? likely[next() % (sizeof likely - 1)]
                            : (char)next();
        }

        still += try_bytes(bytes, len, 48);
        free(bytes);
        flips++;
    }

    printf("%ld files damaged, %ld of them still drawn (%.1f s)\n", flips,
           still, (now_ms() - from) / 1e3);
    from = now_ms();
    flips = still = 0;

    /* Changed only inside quoted values, so the XML stays whole and the
     * damage reaches the numbers, colours and paths. */
    for (long n = 0; n < 6000 && count > 0; n++) {
        static const char likely[] = "0123456789.-+eMLHVCSQTAZz# %,()urla";
        size_t len;
        char *bytes = read_file(names[next() % (unsigned)count], &len);
        size_t body = (size_t)(strstr(bytes, "viewBox") - bytes);
        int hits = 1 + (int)(next() % 12);

        for (int k = 0; k < hits; k++) {
            size_t at = body + next() % (len - body), quotes = 0;

            for (size_t i = body; i < at; i++) quotes += bytes[i] == '"';
            if (quotes % 2 == 0 || bytes[at] == '"') continue;

            bytes[at] = likely[next() % (sizeof likely - 1)];
        }

        still += try_bytes(bytes, len, 48);
        free(bytes);
        flips++;
    }

    printf("%ld files with damaged values, %ld of them still drawn (%.1f s)\n",
           flips, still, (now_ms() - from) / 1e3);
    check(live == before, "nothing is kept");
}

/* ---- The other two ways to run it ---- */

static int render(char **args)
{
    unsigned w = (unsigned)atoi(args[0]), h = (unsigned)atoi(args[1]);
    struct svg_place place = { 0, 0, (float)w, (float)h, BLACK };
    uint32_t *out = malloc((size_t)w * h * 4);
    struct svg_error err;
    struct svg *svg;
    size_t len;
    char *bytes = read_file(args[3], &len);
    FILE *f;

    for (size_t i = 0; i < (size_t)w * h; i++) out[i] = 0xffffffffu;

    if (svg_parse(bytes, len, &svg, &err) != SVG_OK
        || svg_draw(svg, out, w * 4, w, h, &place) != SVG_OK) {
        printf("%s: not drawn\n", args[3]);
        return 1;
    }

    f = fopen(args[2], "wb");
    if (f == NULL) return 1;
    fwrite(out, 4, (size_t)w * h, f);
    return fclose(f) != 0;
}

static void time_files(char **names, int count)
{
    static const unsigned sides[] = { 16, 32, 64, 256 };
    double parse = 0.0, draws[4] = { 0 }, worst[4] = { 0 };
    size_t bytes_in = 0, bytes_kept = 0;

    for (int i = 0; i < count; i++) {
        struct svg_error err;
        struct svg *svg = NULL;
        size_t len, commands, kept;
        char *bytes = read_file(names[i], &len);
        double from = now_ms();

        for (int k = 0; k < 20; k++) {
            svg_free(svg);
            svg_parse(bytes, len, &svg, &err);
        }

        parse += (now_ms() - from) / 20;
        svg_weight(svg, &commands, &kept);
        bytes_in += len;
        bytes_kept += kept;

        for (int s = 0; s < 4; s++) {
            struct svg_place place = { 0, 0, (float)sides[s], (float)sides[s],
                                       BLACK };
            double took;

            from = now_ms();
            for (int k = 0; k < 20; k++) {
                svg_draw(svg, big, sides[s] * 4, sides[s], sides[s], &place);
            }
            took = (now_ms() - from) / 20;
            draws[s] += took;
            if (took > worst[s]) worst[s] = took;
        }

        svg_free(svg);
        free(bytes);
    }

    printf("%d files, mean %zu bytes, %zu kept once read; read in %.1f us\n",
           count, bytes_in / (size_t)count, bytes_kept / (size_t)count,
           parse / count * 1e3);
    for (int s = 0; s < 4; s++) {
        printf("  %3u px: mean %6.1f us, slowest %7.1f us\n", sides[s],
               draws[s] / count * 1e3, worst[s] * 1e3);
    }
}

int main(int argc, char **argv)
{
    big = malloc(1024 * 1024 * 4);

    if (argc == 6 && strcmp(argv[1], "--render") == 0) return render(argv + 2);

    if (argc > 2 && strcmp(argv[1], "--time") == 0) {
        time_files(argv + 2, argc - 2);
        return 0;
    }

    test_shapes();
    test_paths();
    test_rules();
    test_strokes();
    test_dashes();
    test_colours();
    test_opacity();
    test_gradients();
    test_transforms();
    test_views();
    test_sizes();
    test_use();
    test_clips();
    test_css();
    test_skipped();
    test_places();
    test_no_memory();
    test_limits();
    test_files(argv + 1, argc - 1);
    current = "the end";
    check(live == 0, "every allocation was given back");
    free(big);

    printf("%s: %d checks on the SVG Kit, %d failed.\n",
           failures ? "FAIL" : "PASS", checks, failures);
    return failures != 0;
}
