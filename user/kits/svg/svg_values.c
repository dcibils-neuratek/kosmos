/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The values in SVG's attributes: numbers, lengths, colours, transforms and
 * how a view fits its box (`svg_internal.h`).
 */

#include "svg_internal.h"

#include <math.h>
#include <string.h>

#define MOST 1e7f

static bool is_space(char c)
{
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

static bool is_digit(char c)
{
    return c >= '0' && c <= '9';
}

static char lower(char c)
{
    return c >= 'A' && c <= 'Z' ? (char)(c + 32) : c;
}

const char *svg_space(const char *s)
{
    while (is_space(*s)) s++;
    return s;
}

const char *svg_comma(const char *s)
{
    s = svg_space(s);
    return *s == ',' ? svg_space(s + 1) : s;
}

bool svg_is(const char *s, const char *word)
{
    size_t n = strlen(word);

    s = svg_space(s);
    return strncmp(s, word, n) == 0 && *svg_space(s + n) == '\0';
}

static double power_of_ten(int e)
{
    double r = 1.0, k = 10.0;

    for (; e > 0; e >>= 1, k *= k) {
        if (e & 1) r *= k;
    }

    return r;
}

bool svg_number(const char **at, float *v)
{
    const char *s = svg_space(*at);
    double value = 0.0;
    int places = 0, digits = 0, e = 0;
    bool minus = *s == '-';

    if (*s == '+' || *s == '-') s++;

    /* Digits past the eighteenth change nothing a float holds. */
    for (; is_digit(*s); s++, digits++) {
        if (digits < 18) value = value * 10.0 + (*s - '0');
        else if (places > -64) places--;
    }

    if (*s == '.' && is_digit(s[1])) {
        for (s++; is_digit(*s); s++, digits++) {
            if (digits < 18) {
                value = value * 10.0 + (*s - '0');
                places++;
            }
        }
    } else if (*s == '.' && digits > 0) {
        s++;
    }

    if (digits == 0) return false;

    /* An `e` is an exponent only before a number: `1em` is a length. */
    if (*s == 'e' || *s == 'E') {
        const char *x = s + 1;
        bool less = *x == '-';

        if (*x == '+' || *x == '-') x++;

        if (is_digit(*x)) {
            for (; is_digit(*x); x++) {
                if (e < 100) e = e * 10 + (*x - '0');
            }

            if (less) e = -e;
            s = x;
        }
    }

    e -= places;
    if (e > 0) value *= power_of_ten(e < 100 ? e : 100);
    if (e < 0) value /= power_of_ten(e > -100 ? -e : 100);
    if (value > (double)MOST) value = (double)MOST;

    *v = (float)(minus ? -value : value);
    *at = s;
    return true;
}

bool svg_length(const char *s, float whole, float *v)
{
    /* Pixels to a unit, and a font's size taken as 16. */
    static const struct {
        const char *name;
        float       pixels;
    } units[] = {
        { "", 1.0f }, { "px", 1.0f }, { "pt", 4.0f / 3.0f }, { "pc", 16.0f },
        { "in", 96.0f }, { "cm", 96.0f / 2.54f }, { "mm", 96.0f / 25.4f },
        { "em", 16.0f }, { "rem", 16.0f }, { "ex", 8.0f },
    };
    float n;

    if (!svg_number(&s, &n)) return false;

    if (svg_is(s, "%")) {
        *v = n * 0.01f * whole;
        return true;
    }

    for (size_t i = 0; i < sizeof units / sizeof units[0]; i++) {
        if (svg_is(s, units[i].name)) {
            *v = n * units[i].pixels;
            return true;
        }
    }

    return false;
}

static const struct {
    const char *name;
    uint32_t    rgb;
} names[] = {
    { "aliceblue", 0xf0f8ff }, { "antiquewhite", 0xfaebd7 },
    { "aqua", 0x00ffff }, { "aquamarine", 0x7fffd4 }, { "azure", 0xf0ffff },
    { "beige", 0xf5f5dc }, { "bisque", 0xffe4c4 }, { "black", 0x000000 },
    { "blanchedalmond", 0xffebcd }, { "blue", 0x0000ff },
    { "blueviolet", 0x8a2be2 }, { "brown", 0xa52a2a },
    { "burlywood", 0xdeb887 }, { "cadetblue", 0x5f9ea0 },
    { "chartreuse", 0x7fff00 }, { "chocolate", 0xd2691e },
    { "coral", 0xff7f50 }, { "cornflowerblue", 0x6495ed },
    { "cornsilk", 0xfff8dc }, { "crimson", 0xdc143c }, { "cyan", 0x00ffff },
    { "darkblue", 0x00008b }, { "darkcyan", 0x008b8b },
    { "darkgoldenrod", 0xb8860b }, { "darkgray", 0xa9a9a9 },
    { "darkgreen", 0x006400 }, { "darkgrey", 0xa9a9a9 },
    { "darkkhaki", 0xbdb76b }, { "darkmagenta", 0x8b008b },
    { "darkolivegreen", 0x556b2f }, { "darkorange", 0xff8c00 },
    { "darkorchid", 0x9932cc }, { "darkred", 0x8b0000 },
    { "darksalmon", 0xe9967a }, { "darkseagreen", 0x8fbc8f },
    { "darkslateblue", 0x483d8b }, { "darkslategray", 0x2f4f4f },
    { "darkslategrey", 0x2f4f4f }, { "darkturquoise", 0x00ced1 },
    { "darkviolet", 0x9400d3 }, { "deeppink", 0xff1493 },
    { "deepskyblue", 0x00bfff }, { "dimgray", 0x696969 },
    { "dimgrey", 0x696969 }, { "dodgerblue", 0x1e90ff },
    { "firebrick", 0xb22222 }, { "floralwhite", 0xfffaf0 },
    { "forestgreen", 0x228b22 }, { "fuchsia", 0xff00ff },
    { "gainsboro", 0xdcdcdc }, { "ghostwhite", 0xf8f8ff },
    { "gold", 0xffd700 }, { "goldenrod", 0xdaa520 }, { "gray", 0x808080 },
    { "green", 0x008000 }, { "greenyellow", 0xadff2f }, { "grey", 0x808080 },
    { "honeydew", 0xf0fff0 }, { "hotpink", 0xff69b4 },
    { "indianred", 0xcd5c5c }, { "indigo", 0x4b0082 }, { "ivory", 0xfffff0 },
    { "khaki", 0xf0e68c }, { "lavender", 0xe6e6fa },
    { "lavenderblush", 0xfff0f5 }, { "lawngreen", 0x7cfc00 },
    { "lemonchiffon", 0xfffacd }, { "lightblue", 0xadd8e6 },
    { "lightcoral", 0xf08080 }, { "lightcyan", 0xe0ffff },
    { "lightgoldenrodyellow", 0xfafad2 }, { "lightgray", 0xd3d3d3 },
    { "lightgreen", 0x90ee90 }, { "lightgrey", 0xd3d3d3 },
    { "lightpink", 0xffb6c1 }, { "lightsalmon", 0xffa07a },
    { "lightseagreen", 0x20b2aa }, { "lightskyblue", 0x87cefa },
    { "lightslategray", 0x778899 }, { "lightslategrey", 0x778899 },
    { "lightsteelblue", 0xb0c4de }, { "lightyellow", 0xffffe0 },
    { "lime", 0x00ff00 }, { "limegreen", 0x32cd32 }, { "linen", 0xfaf0e6 },
    { "magenta", 0xff00ff }, { "maroon", 0x800000 },
    { "mediumaquamarine", 0x66cdaa }, { "mediumblue", 0x0000cd },
    { "mediumorchid", 0xba55d3 }, { "mediumpurple", 0x9370db },
    { "mediumseagreen", 0x3cb371 }, { "mediumslateblue", 0x7b68ee },
    { "mediumspringgreen", 0x00fa9a }, { "mediumturquoise", 0x48d1cc },
    { "mediumvioletred", 0xc71585 }, { "midnightblue", 0x191970 },
    { "mintcream", 0xf5fffa }, { "mistyrose", 0xffe4e1 },
    { "moccasin", 0xffe4b5 }, { "navajowhite", 0xffdead },
    { "navy", 0x000080 }, { "oldlace", 0xfdf5e6 }, { "olive", 0x808000 },
    { "olivedrab", 0x6b8e23 }, { "orange", 0xffa500 },
    { "orangered", 0xff4500 }, { "orchid", 0xda70d6 },
    { "palegoldenrod", 0xeee8aa }, { "palegreen", 0x98fb98 },
    { "paleturquoise", 0xafeeee }, { "palevioletred", 0xdb7093 },
    { "papayawhip", 0xffefd5 }, { "peachpuff", 0xffdab9 },
    { "peru", 0xcd853f }, { "pink", 0xffc0cb }, { "plum", 0xdda0dd },
    { "powderblue", 0xb0e0e6 }, { "purple", 0x800080 },
    { "rebeccapurple", 0x663399 }, { "red", 0xff0000 },
    { "rosybrown", 0xbc8f8f }, { "royalblue", 0x4169e1 },
    { "saddlebrown", 0x8b4513 }, { "salmon", 0xfa8072 },
    { "sandybrown", 0xf4a460 }, { "seagreen", 0x2e8b57 },
    { "seashell", 0xfff5ee }, { "sienna", 0xa0522d }, { "silver", 0xc0c0c0 },
    { "skyblue", 0x87ceeb }, { "slateblue", 0x6a5acd },
    { "slategray", 0x708090 }, { "slategrey", 0x708090 }, { "snow", 0xfffafa },
    { "springgreen", 0x00ff7f }, { "steelblue", 0x4682b4 },
    { "tan", 0xd2b48c }, { "teal", 0x008080 }, { "thistle", 0xd8bfd8 },
    { "tomato", 0xff6347 }, { "turquoise", 0x40e0d0 }, { "violet", 0xee82ee },
    { "wheat", 0xf5deb3 }, { "white", 0xffffff }, { "whitesmoke", 0xf5f5f5 },
    { "yellow", 0xffff00 }, { "yellowgreen", 0x9acd32 },
};

static int hex(char c)
{
    c = lower(c);
    if (is_digit(c)) return c - '0';
    return c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* #rgb, #rgba, #rrggbb and #rrggbbaa. */
static bool hex_colour(const char *s, uint32_t *argb)
{
    int d[8], n = 0;
    uint32_t v = 0;

    for (; n < 8 && hex(s[n]) >= 0; n++) d[n] = hex(s[n]);

    if (*svg_space(s + n) != '\0') return false;

    if (n == 3 || n == 4) {
        for (int i = 0; i < n; i++) v = v << 8 | (uint32_t)(d[i] * 17);
    } else if (n == 6 || n == 8) {
        for (int i = 0; i < n; i++) v = v << 4 | (uint32_t)d[i];
    } else {
        return false;
    }

    *argb = n == 4 || n == 8 ? v >> 8 | v << 24 : v | 0xff000000u;
    return true;
}

/* 0 to 1 as a byte. */
static uint32_t byte_of(float v)
{
    if (!(v > 0.0f)) return 0;
    return v < 1.0f ? (uint32_t)(v * 255.0f + 0.5f) : 255u;
}

/* One of hsl()'s three channels, by where it lies on the wheel. */
static float wheel(float hue, float sat, float light, float at)
{
    float k = fmodf(at + hue / 30.0f, 12.0f);
    float a = sat * fminf(light, 1.0f - light);

    return light - a * fmaxf(-1.0f, fminf(k - 3.0f, fminf(9.0f - k, 1.0f)));
}

/* The inside of rgb(), rgba(), hsl() or hsla(). */
static bool function_colour(const char *s, bool hsl, uint32_t *argb)
{
    float v[4] = { 0, 0, 0, 1 };

    for (int i = 0; i < 4; i++) {
        if (i > 0) s = svg_comma(s);
        if (*s == '/') s++;
        if (i == 3 && *svg_space(s) == ')') break;
        if (!svg_number(&s, &v[i])) return false;

        if (*s == '%') {
            v[i] *= 0.01f;
            s++;
        } else if (hsl && i == 0) {
            if (strncmp(s, "deg", 3) == 0) s += 3;
        } else if (i < 3) {
            v[i] *= 1.0f / 255.0f;
        }
    }

    s = svg_space(s);
    if (*s != ')' || *svg_space(s + 1) != '\0') return false;

    if (hsl) {
        float hue = fmodf(v[0], 360.0f);
        float sat = fmaxf(0.0f, fminf(v[1], 1.0f));
        float light = fmaxf(0.0f, fminf(v[2], 1.0f));

        if (hue < 0.0f) hue += 360.0f;
        v[0] = wheel(hue, sat, light, 0.0f);
        v[1] = wheel(hue, sat, light, 8.0f);
        v[2] = wheel(hue, sat, light, 4.0f);
    }

    *argb = byte_of(v[3]) << 24 | byte_of(v[0]) << 16 | byte_of(v[1]) << 8
          | byte_of(v[2]);
    return true;
}

bool svg_colour(const char *s, uint32_t *argb)
{
    char word[24];
    size_t n = 0, lo = 0, hi = sizeof names / sizeof names[0];

    s = svg_space(s);
    if (*s == '#') return hex_colour(s + 1, argb);

    for (; n + 1 < sizeof word && s[n] != '\0' && s[n] != '('
           && !is_space(s[n]); n++) {
        word[n] = lower(s[n]);
    }

    word[n] = '\0';

    if (s[n] == '(') {
        bool hsl = strcmp(word, "hsl") == 0 || strcmp(word, "hsla") == 0;

        if (!hsl && strcmp(word, "rgb") != 0 && strcmp(word, "rgba") != 0) {
            return false;
        }

        return function_colour(s + n + 1, hsl, argb);
    }

    if (*svg_space(s + n) != '\0') return false;

    if (strcmp(word, "transparent") == 0) {
        *argb = 0;
        return true;
    }

    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        int order = strcmp(word, names[mid].name);

        if (order == 0) {
            *argb = names[mid].rgb | 0xff000000u;
            return true;
        }

        if (order < 0) hi = mid;
        else lo = mid + 1;
    }

    return false;
}

/* The transform a function's name and `n` numbers make. */
static bool one_transform(const char *name, size_t len, const float *v, int n,
                          struct gfx_matrix *out)
{
    const double degree = 3.14159265358979323846 / 180.0;
    struct gfx_matrix m = GFX_MATRIX_IDENTITY;

#define NAMED(word) (len == sizeof word - 1 && memcmp(name, word, len) == 0)
    if (NAMED("matrix") && n == 6) {
        m = (struct gfx_matrix){ v[0], v[1], v[2], v[3], v[4], v[5] };
    } else if (NAMED("translate") && (n == 1 || n == 2)) {
        m.e = v[0];
        m.f = n == 2 ? v[1] : 0.0f;
    } else if (NAMED("scale") && (n == 1 || n == 2)) {
        m.a = v[0];
        m.d = n == 2 ? v[1] : v[0];
    } else if (NAMED("rotate") && (n == 1 || n == 3)) {
        double t = fmod((double)v[0], 360.0) * degree;

        m.a = m.d = (float)cos(t);
        m.b = (float)sin(t);
        m.c = -m.b;

        if (n == 3) {
            m.e = v[1] - m.a * v[1] - m.c * v[2];
            m.f = v[2] - m.b * v[1] - m.d * v[2];
        }
    } else if (NAMED("skewX") && n == 1) {
        m.c = (float)tan((double)v[0] * degree);
    } else if (NAMED("skewY") && n == 1) {
        m.b = (float)tan((double)v[0] * degree);
    } else {
        return false;
    }
#undef NAMED

    *out = m;
    return true;
}

bool svg_transform(const char *s, struct gfx_matrix *m)
{
    struct gfx_matrix all = *m;

    for (s = svg_comma(s); *s != '\0'; s = svg_comma(s)) {
        const char *name = s;
        struct gfx_matrix one;
        float v[6];
        size_t len;
        int n = 0;

        while (lower(*s) >= 'a' && lower(*s) <= 'z') s++;

        len = (size_t)(s - name);
        s = svg_space(s);
        if (*s++ != '(') return false;

        for (s = svg_space(s); *s != ')' && n < 6; n++) {
            if (!svg_number(&s, &v[n])) return false;

            /* CSS writes units, and only these two change nothing. */
            if (strncmp(s, "px", 2) == 0) s += 2;
            else if (strncmp(s, "deg", 3) == 0) s += 3;

            s = svg_comma(s);
        }

        if (*s++ != ')' || !one_transform(name, len, v, n, &one)) return false;

        all = gfx_matrix_mul(&all, &one);
    }

    *m = all;
    return true;
}

struct svg_aspect svg_aspect(const char *s)
{
    struct svg_aspect a = { false, false, 0.5f, 0.5f };

    s = svg_space(s);

    if (strncmp(s, "none", 4) == 0) {
        a.stretch = true;
        return a;
    }

    if (strncmp(s, "xMin", 4) == 0) a.x = 0.0f;
    else if (strncmp(s, "xMax", 4) == 0) a.x = 1.0f;
    else if (strncmp(s, "xMid", 4) != 0) return a;

    if (strncmp(s + 4, "YMin", 4) == 0) a.y = 0.0f;
    else if (strncmp(s + 4, "YMax", 4) == 0) a.y = 1.0f;
    else if (strncmp(s + 4, "YMid", 4) != 0) return a;

    a.slice = svg_is(s + 8, "slice");
    return a;
}

struct gfx_matrix svg_fit(const float view[4], struct svg_aspect aspect,
                          float x, float y, float w, float h)
{
    float sx = w / view[2], sy = h / view[3];
    struct gfx_matrix m = GFX_MATRIX_IDENTITY;

    if (!aspect.stretch) {
        sx = sy = aspect.slice ? fmaxf(sx, sy) : fminf(sx, sy);
    }

    m.a = sx;
    m.d = sy;
    m.e = x - view[0] * sx + aspect.x * (w - view[2] * sx);
    m.f = y - view[1] * sy + aspect.y * (h - view[3] * sy);
    return m;
}
