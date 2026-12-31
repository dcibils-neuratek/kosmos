/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SVG Kit's reader (`svg_core.h`).
 *
 * The file is read into a tree of elements with the attributes this knows,
 * then the tree is walked once. The walk works out each shape's style and
 * place, expands every `<use>`, and writes the commands `svg_draw.c` draws.
 * The tree is then given back.
 */

#include "svg_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "kits/xml/xml.h"

/* Work the walk may do: an element visited, a byte of its attributes read, a
 * rule tried or a path's verb placed is one each. */
#define MAX_WORK 50000000u

/* Elements inside elements once every <use> is expanded. It bounds the
 * stack the walk needs. */
#define MAX_LEVEL 128

enum tag {
    TAG_OTHER, TAG_A, TAG_ANIMATE, TAG_CIRCLE, TAG_CLIP_PATH, TAG_DEFS,
    TAG_ELLIPSE, TAG_FOREIGN, TAG_G, TAG_IMAGE, TAG_LINE,
    TAG_LINEAR_GRADIENT, TAG_PATH, TAG_PATTERN, TAG_POLYGON, TAG_POLYLINE,
    TAG_RADIAL_GRADIENT, TAG_RECT, TAG_SCRIPT, TAG_STOP, TAG_STYLE, TAG_SVG,
    TAG_SWITCH, TAG_SYMBOL, TAG_TEXT, TAG_USE
};

/* Sorted by name, for `find_name`. */
static const struct name { const char *name; uint8_t value; } tags[] = {
    { "a", TAG_A }, { "animate", TAG_ANIMATE },
    { "animateMotion", TAG_ANIMATE }, { "animateTransform", TAG_ANIMATE },
    { "circle", TAG_CIRCLE }, { "clipPath", TAG_CLIP_PATH },
    { "defs", TAG_DEFS }, { "ellipse", TAG_ELLIPSE },
    { "foreignObject", TAG_FOREIGN }, { "g", TAG_G }, { "image", TAG_IMAGE },
    { "line", TAG_LINE }, { "linearGradient", TAG_LINEAR_GRADIENT },
    { "path", TAG_PATH }, { "pattern", TAG_PATTERN },
    { "polygon", TAG_POLYGON }, { "polyline", TAG_POLYLINE },
    { "radialGradient", TAG_RADIAL_GRADIENT }, { "rect", TAG_RECT },
    { "script", TAG_SCRIPT }, { "set", TAG_ANIMATE }, { "stop", TAG_STOP },
    { "style", TAG_STYLE }, { "svg", TAG_SVG }, { "switch", TAG_SWITCH },
    { "symbol", TAG_SYMBOL }, { "text", TAG_TEXT }, { "use", TAG_USE },
};

enum attribute {
    AT_NONE, AT_CLASS, AT_CLIP_PATH, AT_CLIP_RULE, AT_CLIP_UNITS, AT_COLOR,
    AT_CX, AT_CY, AT_D, AT_DISPLAY, AT_FILL, AT_FILL_OPACITY, AT_FILL_RULE,
    AT_FILTER, AT_FR, AT_FX, AT_FY, AT_GRADIENT_TRANSFORM, AT_GRADIENT_UNITS,
    AT_HEIGHT, AT_HREF, AT_ID, AT_MARKER, AT_MASK, AT_BLEND, AT_OFFSET,
    AT_OPACITY, AT_OVERFLOW, AT_PAINT_ORDER, AT_POINTS, AT_ASPECT, AT_R,
    AT_RX, AT_RY, AT_SPREAD, AT_STOP_COLOR, AT_STOP_OPACITY, AT_STROKE,
    AT_DASH_ARRAY, AT_DASH_OFFSET, AT_LINE_CAP, AT_LINE_JOIN, AT_MITER,
    AT_STROKE_OPACITY, AT_STROKE_WIDTH, AT_STYLE, AT_TRANSFORM, AT_ORIGIN,
    AT_VECTOR_EFFECT, AT_VIEW_BOX, AT_VISIBILITY, AT_WIDTH, AT_X, AT_X1,
    AT_X2, AT_Y, AT_Y1, AT_Y2
};

/* Sorted by name, for `find_name`. CSS properties are here too. */
static const struct name attributes[] = {
    { "class", AT_CLASS }, { "clip-path", AT_CLIP_PATH },
    { "clip-rule", AT_CLIP_RULE }, { "clipPathUnits", AT_CLIP_UNITS },
    { "color", AT_COLOR }, { "cx", AT_CX }, { "cy", AT_CY }, { "d", AT_D },
    { "display", AT_DISPLAY }, { "fill", AT_FILL },
    { "fill-opacity", AT_FILL_OPACITY }, { "fill-rule", AT_FILL_RULE },
    { "filter", AT_FILTER }, { "fr", AT_FR }, { "fx", AT_FX },
    { "fy", AT_FY }, { "gradientTransform", AT_GRADIENT_TRANSFORM },
    { "gradientUnits", AT_GRADIENT_UNITS }, { "height", AT_HEIGHT },
    { "href", AT_HREF }, { "id", AT_ID }, { "marker", AT_MARKER },
    { "marker-end", AT_MARKER }, { "marker-mid", AT_MARKER },
    { "marker-start", AT_MARKER }, { "mask", AT_MASK },
    { "mix-blend-mode", AT_BLEND }, { "offset", AT_OFFSET },
    { "opacity", AT_OPACITY }, { "overflow", AT_OVERFLOW },
    { "paint-order", AT_PAINT_ORDER }, { "points", AT_POINTS },
    { "preserveAspectRatio", AT_ASPECT }, { "r", AT_R }, { "rx", AT_RX },
    { "ry", AT_RY }, { "spreadMethod", AT_SPREAD },
    { "stop-color", AT_STOP_COLOR }, { "stop-opacity", AT_STOP_OPACITY },
    { "stroke", AT_STROKE }, { "stroke-dasharray", AT_DASH_ARRAY },
    { "stroke-dashoffset", AT_DASH_OFFSET }, { "stroke-linecap", AT_LINE_CAP },
    { "stroke-linejoin", AT_LINE_JOIN }, { "stroke-miterlimit", AT_MITER },
    { "stroke-opacity", AT_STROKE_OPACITY },
    { "stroke-width", AT_STROKE_WIDTH }, { "style", AT_STYLE },
    { "transform", AT_TRANSFORM }, { "transform-origin", AT_ORIGIN },
    { "vector-effect", AT_VECTOR_EFFECT }, { "viewBox", AT_VIEW_BOX },
    { "visibility", AT_VISIBILITY }, { "width", AT_WIDTH }, { "x", AT_X },
    { "x1", AT_X1 }, { "x2", AT_X2 }, { "xlink:href", AT_HREF },
    { "y", AT_Y }, { "y1", AT_Y1 }, { "y2", AT_Y2 },
};

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

/* One attribute: which, and where its value starts in the text. */
struct attr {
    uint32_t value;
    uint8_t  which;
};

/* One element. Element 0 is the root, so 0 also means "no element". */
struct node {
    uint32_t parent, child, last, next;
    uint32_t attr, attrs;
    uint32_t own, owns;         /* its `style` attribute, as attributes */
    uint32_t weight;            /* bytes of its attributes */
    uint32_t path, gradient;    /* what it became, plus one; 0 not yet */
    uint8_t  tag;
    bool     no_path;           /* it was read and draws nothing */
};

/* One selector of a CSS rule. Each name is an offset into the text, and 0
 * means any. */
struct rule {
    uint32_t element, class, id, strength;
    uint32_t attr, attrs, weight;   /* what it sets, as attributes */
};

struct ident {
    uint32_t text, node;
};

struct build {
    struct svg   *svg;
    struct node  *nodes;
    struct attr  *attrs;
    char         *text;
    struct rule  *rules;
    struct ident *ids;
    size_t node_count, node_cap, attr_count, attr_cap, text_count, text_cap;
    size_t rule_count, rule_cap, id_count, id_cap;
    char  *css;
    size_t css_count, css_cap;

    uint32_t open;              /* the element being read */
    int      depth;
    bool     started, in_style;

    int      why;
    uint32_t work;
    uint32_t active[SVG_MAX_USES];      /* what each <use> points at */
    int      uses, groups, clips, level;
    bool     clipping;          /* shapes are a clip's */
    float    view_w, view_h;    /* what a percentage is of */
};

static bool fail(struct build *b, int why)
{
    if (b->why == SVG_OK) b->why = why;
    return false;
}

static bool spend(struct build *b, size_t work)
{
    if (b->why != SVG_OK) return false;

    if (work > MAX_WORK - b->work) return fail(b, SVG_LIMIT);

    b->work += (uint32_t)work;
    return true;
}

/* Room for `more` after `count` in an array of `size` bytes each, up to
 * `most` in all. */
static bool grow(struct build *b, void **array, size_t *cap, size_t count,
                 size_t more, size_t size, size_t most)
{
    size_t want = *cap ? *cap : 16;
    void *grown;

    if (more > most || count > most - more) return fail(b, SVG_LIMIT);
    if (count + more <= *cap) return true;

    while (want < count + more) want *= 2;

    grown = realloc(*array, want * size);

    if (grown == NULL) return fail(b, SVG_MEMORY);

    *array = grown;
    *cap = want;
    return true;
}

#define GROW(b, array, cap, count, more, most) \
    grow(b, (void **)&(array), &(cap), count, more, sizeof *(array), most)

static uint8_t find_name(const struct name *names, size_t count,
                         const char *word)
{
    size_t lo = 0, hi = count;

    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        int order = strcmp(word, names[mid].name);

        if (order == 0) return names[mid].value;
        if (order < 0) hi = mid;
        else lo = mid + 1;
    }

    return 0;
}

/* ---- The tree ---- */

/* `len` bytes and a zero kept in the text. Returns where, or 0. */
static uint32_t keep(struct build *b, const char *s, size_t len)
{
    size_t at = b->text_count;

    if (!GROW(b, b->text, b->text_cap, at, len + 1, SVG_MAX_TEXT)) return 0;

    memcpy(b->text + at, s, len);
    b->text[at + len] = '\0';
    b->text_count += len + 1;
    return (uint32_t)at;
}

static int on_open(void *ud, const char *name, size_t len,
                   const char *const *attrs, const size_t *lens, size_t n)
{
    struct build *b = ud;
    struct node *node, *parent;
    uint32_t index = (uint32_t)b->node_count;

    (void)len;

    /* A name with no namespace is taken for SVG's. */
    if (strncmp(name, "svg:", 4) == 0) name += 4;

    if (!b->started && strcmp(name, "svg") != 0) return !fail(b, SVG_NOT_SVG);

    if (++b->depth > SVG_MAX_DEPTH) return !fail(b, SVG_LIMIT);

    if (!GROW(b, b->nodes, b->node_cap, b->node_count, 1, SVG_MAX_ELEMENTS)
        || !GROW(b, b->attrs, b->attr_cap, b->attr_count, n, SIZE_MAX / 64)) {
        return 1;
    }

    node = &b->nodes[b->node_count++];
    *node = (struct node){ .parent = b->open, .attr = (uint32_t)b->attr_count,
                           .tag = find_name(tags, COUNT(tags), name) };

    if (b->started) {
        parent = &b->nodes[b->open];
        if (parent->last != 0) b->nodes[parent->last].next = index;
        else parent->child = index;
        parent->last = index;
    }

    for (size_t i = 0; i < n; i++) {
        uint8_t which = find_name(attributes, COUNT(attributes), attrs[2 * i]);
        uint32_t value;

        if (which == AT_NONE) continue;

        value = keep(b, attrs[2 * i + 1], lens[2 * i + 1]);
        if (b->why != SVG_OK) return 1;

        b->attrs[b->attr_count++] = (struct attr){ value, which };
        node->attrs++;

        if (which == AT_ID) {
            if (!GROW(b, b->ids, b->id_cap, b->id_count, 1, SVG_MAX_ELEMENTS)) {
                return 1;
            }

            b->ids[b->id_count++] = (struct ident){ value, index };
        } else if (which != AT_D && which != AT_POINTS) {
            node->weight += (uint32_t)lens[2 * i + 1];
        }
    }

    b->started = true;
    b->open = index;
    b->in_style = node->tag == TAG_STYLE;
    return 0;
}

static int on_text(void *ud, const char *text, size_t len)
{
    struct build *b = ud;

    if (!b->in_style) return 0;
    if (!GROW(b, b->css, b->css_cap, b->css_count, len + 1, SVG_MAX_TEXT)) {
        return 1;
    }

    memcpy(b->css + b->css_count, text, len);
    b->css_count += len;
    b->css[b->css_count] = '\0';
    return 0;
}

static int on_close(void *ud, const char *name, size_t len)
{
    struct build *b = ud;

    (void)name;
    (void)len;
    b->open = b->nodes[b->open].parent;
    b->depth--;
    b->in_style = false;
    return 0;
}

/* The ids put in order, the first of two alike kept first. The merge keeps
 * the time bounded whatever the ids are. */
static bool sort_ids(struct build *b)
{
    size_t n = b->id_count;
    struct ident *from = b->ids, *to, *spare;

    if (n < 2) return true;

    spare = to = malloc(n * sizeof *to);
    if (to == NULL) return fail(b, SVG_MEMORY);

    for (size_t width = 1; width < n; width *= 2) {
        struct ident *t;

        for (size_t lo = 0; lo < n; lo += 2 * width) {
            size_t mid = lo + width < n ? lo + width : n;
            size_t hi = lo + 2 * width < n ? lo + 2 * width : n;
            size_t i = lo, j = mid;

            for (size_t k = lo; k < hi; k++) {
                bool left = j == hi
                            || (i < mid && strcmp(b->text + from[i].text,
                                                  b->text + from[j].text) <= 0);

                to[k] = left ? from[i++] : from[j++];
            }
        }

        t = from;
        from = to;
        to = t;
    }

    if (from != b->ids) memcpy(b->ids, from, n * sizeof *from);
    free(spare);
    return true;
}

/* The element an `#id` names, up to `end`. 0 when there is none. */
static uint32_t find_id(const struct build *b, const char *id, size_t len)
{
    size_t lo = 0, hi = b->id_count;

    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        const char *at = b->text + b->ids[mid].text;
        int order = strncmp(at, id, len);

        if (order == 0 && at[len] != '\0') order = 1;
        if (order < 0) lo = mid + 1;
        else hi = mid;
    }

    if (lo < b->id_count) {
        const char *at = b->text + b->ids[lo].text;

        if (strncmp(at, id, len) == 0 && at[len] == '\0') {
            return b->ids[lo].node;
        }
    }

    return 0;
}

/* The value of an attribute, or NULL. */
static const char *value_of(const struct build *b, uint32_t node, int which)
{
    const struct node *n = &b->nodes[node];

    for (uint32_t i = 0; i < n->attrs; i++) {
        if (b->attrs[n->attr + i].which == which) {
            return b->text + b->attrs[n->attr + i].value;
        }
    }

    return NULL;
}

/* An attribute's length, or `otherwise` when it is absent or not one. */
static float length_of(const struct build *b, uint32_t node, int which,
                       float whole, float otherwise)
{
    const char *s = value_of(b, node, which);
    float v;

    return s != NULL && svg_length(s, whole, &v) ? v : otherwise;
}

/* ---- CSS ---- */

static bool name_char(char c)
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
           || (c >= '0' && c <= '9') || c == '-' || c == '_'
           || (unsigned char)c >= 0x80;
}

/*
 * The declarations in `s`, `len` long, added to the attributes. Each value is
 * ended in place with a zero. Returns how many were added.
 */
static uint32_t add_declarations(struct build *b, char *s, size_t len)
{
    char *end = s + len;
    uint32_t added = 0;

    while (s < end) {
        char *stop = memchr(s, ';', (size_t)(end - s));
        char *colon, *mark, name[32];
        size_t n = 0;
        uint8_t which;

        if (stop == NULL) stop = end;
        *stop = '\0';
        colon = strchr(s, ':');
        s = (char *)svg_space(s);

        if (colon != NULL) {
            while (s < colon && n + 1 < sizeof name && name_char(*s)) {
                name[n++] = *s++;
            }

            name[n] = '\0';
            which = find_name(attributes, COUNT(attributes), name);
            mark = strchr(colon, '!');
            if (mark != NULL) *mark = '\0';

            if (which != AT_NONE && svg_space(s) == colon) {
                if (!GROW(b, b->attrs, b->attr_cap, b->attr_count, 1,
                          SIZE_MAX / 64)) {
                    return added;
                }

                b->attrs[b->attr_count++] = (struct attr){
                    (uint32_t)(colon + 1 - b->text), which
                };
                added++;
            }
        }

        s = stop + 1;
    }

    return added;
}

/*
 * One selector, `len` long: an element's name, `*`, `.class`, `#id`, or
 * several of them together. Anything else is passed over and noted. `made`
 * holds what the rule sets.
 */
static bool add_rule(struct build *b, const char *s, size_t len,
                     const struct rule *made)
{
    struct rule r = *made;
    size_t i = 0;

    while (len > 0 && svg_space(s) != s) s++, len--;
    while (len > 0 && svg_space(s + len - 1) != s + len - 1) len--;

    if (len == 0) return true;

    while (i < len) {
        char mark = s[i];
        size_t from;
        uint32_t *part = &r.element;
        uint32_t strength = 1;

        if (mark == '*' && i == 0) {
            i++;
            continue;
        }

        if (mark == '.') {
            part = &r.class;
            strength = 1u << 8;
        } else if (mark == '#') {
            part = &r.id;
            strength = 1u << 16;
        } else if (i != 0) {
            b->svg->skipped |= SVG_SKIP_CSS;
            return true;
        }

        if (part != &r.element) i++;
        for (from = i; i < len && name_char(s[i]); i++) {}

        if (i == from || *part != 0) {
            b->svg->skipped |= SVG_SKIP_CSS;
            return true;
        }

        *part = keep(b, s + from, i - from);
        if (*part == 0) return false;
        r.strength += strength;
    }

    if (!GROW(b, b->rules, b->rule_cap, b->rule_count, 1, SVG_MAX_RULES)) {
        return false;
    }

    /* Kept weakest first, and in the file's order within one strength. */
    i = b->rule_count++;
    for (; i > 0 && b->rules[i - 1].strength > r.strength; i--) {
        b->rules[i] = b->rules[i - 1];
    }

    b->rules[i] = r;
    return true;
}

/* Comments become spaces. */
static void blank_comments(char *s)
{
    while ((s = strstr(s, "/*")) != NULL) {
        char *end = strstr(s + 2, "*/");

        if (end == NULL) {
            *s = '\0';
            return;
        }

        memset(s, ' ', (size_t)(end + 2 - s));
        s = end + 2;
    }
}

/* Past an `@` rule: its `;`, or the whole of its braces. */
static const char *past_at_rule(const char *s)
{
    int deep = 0;

    for (; *s != '\0'; s++) {
        if (*s == '{') deep++;
        if (*s == '}' && --deep <= 0) return s + 1;
        if (*s == ';' && deep == 0) return s + 1;
    }

    return s;
}

static bool read_css(struct build *b)
{
    const char *s;

    if (b->css == NULL) return true;

    blank_comments(b->css);
    s = b->css;

    for (;;) {
        const char *open, *close;
        struct rule made = { 0 };
        uint32_t body;

        s = svg_space(s);
        if (*s == '\0') return true;

        if (*s == '@') {
            b->svg->skipped |= SVG_SKIP_CSS;
            s = past_at_rule(s);
            continue;
        }

        open = strchr(s, '{');
        close = open != NULL ? strchr(open, '}') : NULL;
        if (close == NULL) return true;

        body = keep(b, open + 1, (size_t)(close - open - 1));
        if (body == 0) return false;

        made.weight = (uint32_t)(close - open);
        made.attr = (uint32_t)b->attr_count;
        made.attrs = add_declarations(b, b->text + body, made.weight - 1);

        while (s < open) {
            const char *comma = memchr(s, ',', (size_t)(open - s));
            const char *end = comma != NULL ? comma : open;

            if (!add_rule(b, s, (size_t)(end - s), &made)) return false;
            s = end + 1;
        }

        s = close + 1;
    }
}

/* Every `style` attribute read into attributes of its own. */
static bool read_own_styles(struct build *b)
{
    for (size_t i = 0; i < b->node_count && b->why == SVG_OK; i++) {
        struct node *n = &b->nodes[i];

        for (uint32_t k = 0; k < n->attrs; k++) {
            struct attr a = b->attrs[n->attr + k];
            char *value = b->text + a.value;

            if (a.which != AT_STYLE) continue;

            n->own = (uint32_t)b->attr_count;
            n->owns = add_declarations(b, value, strlen(value));
        }
    }

    return b->why == SVG_OK;
}

/* ---- Style ---- */

/* A paint as the file writes it. `ref` is an element's number. */
struct paint {
    uint8_t  kind;          /* svg_paint_kind; GRADIENT is any reference */
    uint8_t  otherwise;     /* what to paint when the reference fails */
    uint32_t argb, ref;
};

struct style {
    /* These an element takes from the one it is in. */
    struct paint fill, stroke;
    uint32_t     color;             /* what `currentColor` is here */
    bool         color_given;
    bool         hidden, fill_even_odd, clip_even_odd;
    float        fill_opacity, stroke_opacity, width, miter, offset;
    uint8_t      cap, join;
    const char  *dash;

    /* These it does not. */
    float        opacity, stop_opacity;
    uint32_t     stop, clip;
    bool         none, stop_current, overflow;
    const char  *transform;
};

/* The style of the root's parent. */
static struct style first_style(void)
{
    return (struct style){
        .fill = { SVG_PAINT_COLOUR, SVG_PAINT_NONE, 0xff000000u, 0 },
        .fill_opacity = 1.0f, .stroke_opacity = 1.0f, .width = 1.0f,
        .miter = 4.0f, .cap = GFX_CAP_BUTT, .join = GFX_JOIN_MITER,
    };
}

/* `url(#id)` as an element's number, and `*rest` what follows it. False when
 * `s` is not a url. */
static bool read_url(struct build *b, const char *s, uint32_t *node,
                     const char **rest)
{
    const char *from, *end;
    char quote = 0;

    s = svg_space(s);
    if (strncmp(s, "url(", 4) != 0) return false;

    s = svg_space(s + 4);
    if (*s == '"' || *s == '\'') quote = *s++;

    end = strchr(s, quote ? quote : ')');
    *node = 0;
    *rest = "";
    if (end == NULL) return true;

    from = s + 1;

    if (*s != '#') {
        b->svg->skipped |= SVG_SKIP_EXTERNAL;
    } else {
        const char *stop = end;

        while (stop > from && svg_space(stop - 1) != stop - 1) stop--;
        *node = find_id(b, from, (size_t)(stop - from));
    }

    if (quote) end = strchr(end, ')');
    if (end != NULL) *rest = svg_space(end + 1);
    return true;
}

static void read_paint(struct build *b, const char *s, struct paint *paint)
{
    struct paint p = { SVG_PAINT_NONE, SVG_PAINT_NONE, 0, 0 };
    const char *rest;

    if (read_url(b, s, &p.ref, &rest)) {
        p.kind = SVG_PAINT_GRADIENT;

        if (svg_is(rest, "currentColor")) {
            p.otherwise = SVG_PAINT_CURRENT;
        } else if (svg_colour(rest, &p.argb)) {
            p.otherwise = SVG_PAINT_COLOUR;
        }
    } else if (svg_is(s, "currentColor") || svg_is(s, "currentcolor")) {
        p.kind = SVG_PAINT_CURRENT;
    } else if (svg_colour(s, &p.argb)) {
        p.kind = SVG_PAINT_COLOUR;
    } else if (!svg_is(s, "none")) {
        return;
    }

    *paint = p;
}

/* An opacity, as a number or a percentage, held to 0 and 1. */
static void read_opacity(const char *s, float *v)
{
    float n;

    if (svg_length(s, 1.0f, &n)) *v = fmaxf(0.0f, fminf(n, 1.0f));
}

static void read_length(const char *s, float whole, float *v)
{
    float n;

    if (svg_length(s, whole, &n)) *v = n;
}

static float diagonal(const struct build *b)
{
    return sqrtf(0.5f * (b->view_w * b->view_w + b->view_h * b->view_h));
}

/* Copies from the parent what `inherit` asks for. What an element inherits
 * without asking is already there. */
static void inherit(struct style *st, const struct style *parent, int which)
{
    switch (which) {
    case AT_FILL: st->fill = parent->fill; break;
    case AT_STROKE: st->stroke = parent->stroke; break;
    case AT_OPACITY: st->opacity = parent->opacity; break;
    case AT_FILL_OPACITY: st->fill_opacity = parent->fill_opacity; break;
    case AT_STROKE_OPACITY: st->stroke_opacity = parent->stroke_opacity; break;
    case AT_STROKE_WIDTH: st->width = parent->width; break;
    case AT_COLOR:
        st->color = parent->color;
        st->color_given = parent->color_given;
        break;
    default: break;
    }
}

/* One property's value put into a style. */
static void set_property(struct build *b, struct style *st,
                         const struct style *parent, int which, const char *s)
{
    uint32_t *skipped = &b->svg->skipped;
    const char *rest;

    if (svg_is(s, "inherit")) {
        inherit(st, parent, which);
        return;
    }

    switch (which) {
    case AT_COLOR:
        if (svg_colour(s, &st->color)) st->color_given = true;
        break;
    case AT_FILL: read_paint(b, s, &st->fill); break;
    case AT_STROKE: read_paint(b, s, &st->stroke); break;
    case AT_FILL_OPACITY: read_opacity(s, &st->fill_opacity); break;
    case AT_STROKE_OPACITY: read_opacity(s, &st->stroke_opacity); break;
    case AT_OPACITY: read_opacity(s, &st->opacity); break;
    case AT_STOP_OPACITY: read_opacity(s, &st->stop_opacity); break;
    case AT_STOP_COLOR:
        if (svg_is(s, "currentColor")) st->stop_current = true;
        else if (svg_colour(s, &st->stop)) st->stop_current = false;
        break;
    case AT_FILL_RULE: st->fill_even_odd = svg_is(s, "evenodd"); break;
    case AT_CLIP_RULE: st->clip_even_odd = svg_is(s, "evenodd"); break;
    case AT_STROKE_WIDTH: read_length(s, diagonal(b), &st->width); break;
    case AT_MITER: read_length(s, 1.0f, &st->miter); break;
    case AT_DASH_OFFSET: read_length(s, diagonal(b), &st->offset); break;
    case AT_DASH_ARRAY: st->dash = svg_is(s, "none") ? NULL : s; break;
    case AT_LINE_CAP:
        st->cap = svg_is(s, "round") ? GFX_CAP_ROUND
                  : svg_is(s, "square") ? GFX_CAP_SQUARE : GFX_CAP_BUTT;
        break;
    case AT_LINE_JOIN:
        st->join = svg_is(s, "round") ? GFX_JOIN_ROUND
                   : svg_is(s, "bevel") ? GFX_JOIN_BEVEL : GFX_JOIN_MITER;
        break;
    case AT_DISPLAY: st->none = svg_is(s, "none"); break;
    case AT_VISIBILITY: st->hidden = !svg_is(s, "visible"); break;
    case AT_OVERFLOW:
        st->overflow = svg_is(s, "visible") || svg_is(s, "auto");
        break;
    case AT_TRANSFORM: st->transform = s; break;
    case AT_CLIP_PATH:
        st->clip = 0;
        if (!read_url(b, s, &st->clip, &rest) && !svg_is(s, "none")) {
            *skipped |= SVG_SKIP_PROPERTY;
        }
        break;
    case AT_FILTER:
        if (!svg_is(s, "none")) *skipped |= SVG_SKIP_FILTER;
        break;
    case AT_MASK:
        if (!svg_is(s, "none")) *skipped |= SVG_SKIP_MASK;
        break;
    case AT_MARKER:
        if (!svg_is(s, "none")) *skipped |= SVG_SKIP_MARKER;
        break;
    case AT_BLEND:
        if (!svg_is(s, "normal")) *skipped |= SVG_SKIP_BLEND;
        break;
    case AT_VECTOR_EFFECT:
        if (!svg_is(s, "none")) *skipped |= SVG_SKIP_PROPERTY;
        break;
    case AT_PAINT_ORDER:
        if (!svg_is(s, "normal")) *skipped |= SVG_SKIP_PROPERTY;
        break;
    case AT_ORIGIN: *skipped |= SVG_SKIP_PROPERTY; break;
    default: break;
    }
}

/* `count` attributes from `first`, each put into a style. */
static void set_properties(struct build *b, struct style *st,
                           const struct style *parent, uint32_t first,
                           uint32_t count)
{
    for (uint32_t i = first; i < first + count; i++) {
        set_property(b, st, parent, b->attrs[i].which,
                     b->text + b->attrs[i].value);
    }
}

/* Whether a class list holds `class`. */
static bool has_class(const char *list, const char *class)
{
    size_t n = strlen(class);

    for (list = svg_space(list); *list != '\0'; list = svg_space(list)) {
        size_t len = strcspn(list, " \t\r\n\f");

        if (len == n && memcmp(list, class, n) == 0) return true;
        list += len;
    }

    return false;
}

static const char *tag_name(uint8_t tag)
{
    for (size_t i = 0; i < COUNT(tags); i++) {
        if (tags[i].value == tag) return tags[i].name;
    }

    return "";
}

static bool matches(const struct build *b, const struct rule *r,
                    const char *element, const char *class, const char *id)
{
    if (r->element != 0 && strcmp(b->text + r->element, element) != 0) {
        return false;
    }

    if (r->id != 0 && (id == NULL || strcmp(b->text + r->id, id) != 0)) {
        return false;
    }

    return r->class == 0
           || (class != NULL && has_class(class, b->text + r->class));
}

/* An element's style: its parent's, its attributes, the rules that match it,
 * and its `style` attribute, each over the one before. */
static bool read_style(struct build *b, uint32_t node,
                       const struct style *parent, struct style *st)
{
    const struct node *n = &b->nodes[node];

    if (!spend(b, 1 + n->weight + b->rule_count)) return false;

    *st = *parent;
    st->opacity = st->stop_opacity = 1.0f;
    st->stop = 0xff000000u;
    st->clip = 0;
    st->none = st->stop_current = st->overflow = false;
    st->transform = NULL;

    set_properties(b, st, parent, n->attr, n->attrs);

    if (b->rule_count > 0) {
        const char *class = value_of(b, node, AT_CLASS);
        const char *id = value_of(b, node, AT_ID);
        const char *element = tag_name(n->tag);

        for (size_t i = 0; i < b->rule_count; i++) {
            const struct rule *r = &b->rules[i];

            if (!matches(b, r, element, class, id)) continue;
            if (!spend(b, r->weight)) return false;
            set_properties(b, st, parent, r->attr, r->attrs);
        }
    }

    set_properties(b, st, parent, n->own, n->owns);
    return b->why == SVG_OK;
}

/* ---- Paths ---- */

/* A path being written. `x`, `y` is the current point. */
struct drawing {
    struct build    *b;
    struct svg_path *path;
    float            x, y, start_x, start_y;
};

/* Nothing more is written once something has failed. */
static bool put(struct drawing *d, enum svg_verb verb, const float *v, int n)
{
    struct build *b = d->b;
    struct svg *s = b->svg;

    if (b->why != SVG_OK
        || !GROW(b, s->verbs, s->verb_cap, s->verb_count, 1, SVG_MAX_NUMBERS)
        || !GROW(b, s->numbers, s->number_cap, s->number_count, (size_t)n,
                 SVG_MAX_NUMBERS)) {
        return false;
    }

    s->verbs[s->verb_count++] = (uint8_t)verb;
    memcpy(s->numbers + s->number_count, v, (size_t)n * sizeof *v);
    s->number_count += (size_t)n;
    d->path->verbs++;

    if (n > 0) {
        d->x = v[n - 2];
        d->y = v[n - 1];
    }

    return true;
}

static void move_to(struct drawing *d, float x, float y)
{
    const float v[2] = { x, y };

    put(d, SVG_VERB_MOVE, v, 2);
    d->start_x = x;
    d->start_y = y;
}

static void line_to(struct drawing *d, float x, float y)
{
    const float v[2] = { x, y };

    put(d, SVG_VERB_LINE, v, 2);
}

static void cubic_to(struct drawing *d, float x1, float y1, float x2, float y2,
                     float x, float y)
{
    const float v[6] = { x1, y1, x2, y2, x, y };

    put(d, SVG_VERB_CUBIC, v, 6);
}

static void quad_to(struct drawing *d, float x1, float y1, float x, float y)
{
    const float k = 2.0f / 3.0f;

    cubic_to(d, d->x + k * (x1 - d->x), d->y + k * (y1 - d->y),
             x + k * (x1 - x), y + k * (y1 - y), x, y);
}

static void arc_to(struct drawing *d, float rx, float ry, float turn,
                   bool large, bool sweep, float x, float y)
{
    float c[GFX_ARC_CUBICS][6];
    int n = gfx_arc_cubics(d->x, d->y, rx, ry, turn, large, sweep, x, y, c);

    if (n == 0) line_to(d, x, y);
    for (int i = 0; i < n; i++) put(d, SVG_VERB_CUBIC, c[i], 6);
}

static void close_path(struct drawing *d)
{
    put(d, SVG_VERB_CLOSE, NULL, 0);
    d->x = d->start_x;
    d->y = d->start_y;
}

static void ellipse_path(struct drawing *d, float cx, float cy, float rx,
                         float ry)
{
    move_to(d, cx + rx, cy);
    arc_to(d, rx, ry, 0.0f, false, true, cx - rx, cy);
    arc_to(d, rx, ry, 0.0f, false, true, cx + rx, cy);
    close_path(d);
}

static void rect_path(struct drawing *d, float x, float y, float w, float h,
                      float rx, float ry)
{
    bool round = rx > 0.0f && ry > 0.0f;

    if (!round) rx = ry = 0.0f;

    move_to(d, x + rx, y);
    line_to(d, x + w - rx, y);
    if (round) arc_to(d, rx, ry, 0.0f, false, true, x + w, y + ry);
    line_to(d, x + w, y + h - ry);
    if (round) arc_to(d, rx, ry, 0.0f, false, true, x + w - rx, y + h);
    line_to(d, x + rx, y + h);
    if (round) arc_to(d, rx, ry, 0.0f, false, true, x, y + h - ry);
    line_to(d, x, y + ry);
    if (round) arc_to(d, rx, ry, 0.0f, false, true, x + rx, y);
    close_path(d);
    d->path->rect = !round;
}

static void points_path(struct drawing *d, const char *s, bool closed)
{
    float x, y;

    for (bool first = true; d->b->why == SVG_OK; first = false) {
        s = svg_comma(s);
        if (!svg_number(&s, &x)) break;
        s = svg_comma(s);
        if (!svg_number(&s, &y)) break;

        if (first) move_to(d, x, y);
        else line_to(d, x, y);
    }

    if (closed && d->path->verbs > 0) close_path(d);
}

/* `n` numbers of a path command. An arc's fourth and fifth are flags, one
 * digit each, which may run into what follows them. */
static bool command_numbers(const char **at, char command, float *v, int n)
{
    const char *s = *at;

    for (int i = 0; i < n; i++) {
        if (i > 0) s = svg_comma(s);

        if (command == 'a' && (i == 3 || i == 4)) {
            s = svg_space(s);
            if (*s != '0' && *s != '1') return false;
            v[i] = (float)(*s++ - '0');
        } else if (!svg_number(&s, &v[i])) {
            return false;
        }
    }

    *at = s;
    return true;
}

/*
 * A path's `d`. A mistake ends the path, and what came before it is drawn,
 * as SVG asks.
 */
static void data_path(struct drawing *d, const char *s)
{
    /* The control point the last curve ended with, for S and T. */
    float cx = 0.0f, cy = 0.0f;
    char command = 0, before = 0;

    for (s = svg_space(s); *s != '\0' && d->b->why == SVG_OK;
         s = svg_comma(s)) {
        float v[7], x = d->x, y = d->y, ox, oy;
        bool letter = (*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z');
        bool relative;
        char c;
        int n;

        if (letter) command = *s++;

        relative = command >= 'a';
        c = relative ? command : (char)(command + 32);
        n = c == 'm' || c == 'l' || c == 't' ? 2 : c == 'h' || c == 'v' ? 1
            : c == 'c' ? 6 : c == 's' || c == 'q' ? 4 : c == 'a' ? 7
            : c == 'z' ? 0 : -1;

        if (n < 0 || (n == 0 && !letter) || (before == 0 && c != 'm')) return;
        if (!command_numbers(&s, c, v, n)) return;

        ox = relative ? x : 0.0f;
        oy = relative ? y : 0.0f;

        switch (c) {
        case 'm':
            move_to(d, ox + v[0], oy + v[1]);
            /* More pairs after a move are lines. */
            command = relative ? 'l' : 'L';
            break;
        case 'l': line_to(d, ox + v[0], oy + v[1]); break;
        case 'h': line_to(d, ox + v[0], y); break;
        case 'v': line_to(d, x, oy + v[0]); break;
        case 'c':
            cx = ox + v[2], cy = oy + v[3];
            cubic_to(d, ox + v[0], oy + v[1], cx, cy, ox + v[4], oy + v[5]);
            break;
        case 's': {
            bool on = before == 'c' || before == 's';
            float x1 = on ? 2.0f * x - cx : x, y1 = on ? 2.0f * y - cy : y;

            cx = ox + v[0], cy = oy + v[1];
            cubic_to(d, x1, y1, cx, cy, ox + v[2], oy + v[3]);
            break;
        }
        case 'q':
            cx = ox + v[0], cy = oy + v[1];
            quad_to(d, cx, cy, ox + v[2], oy + v[3]);
            break;
        case 't': {
            bool on = before == 'q' || before == 't';

            cx = on ? 2.0f * x - cx : x, cy = on ? 2.0f * y - cy : y;
            quad_to(d, cx, cy, ox + v[0], oy + v[1]);
            break;
        }
        case 'a':
            arc_to(d, v[0], v[1], v[2], v[3] != 0.0f, v[4] != 0.0f,
                   ox + v[5], oy + v[6]);
            break;
        default: close_path(d); break;
        }

        before = c;
    }
}

static void widen(float box[4], float x, float y)
{
    box[0] = fminf(box[0], x);
    box[1] = fminf(box[1], y);
    box[2] = fmaxf(box[2], x);
    box[3] = fmaxf(box[3], y);
}

static void join_box(float box[4], const float more[4])
{
    if (more[0] <= more[2] && more[1] <= more[3]) {
        widen(box, more[0], more[1]);
        widen(box, more[2], more[3]);
    }
}

#define NO_BOX { 1e30f, 1e30f, -1e30f, -1e30f }

/* The turning points of a cubic along one axis, added to a box. */
static void cubic_extremes(float box[4], const float p0[2], const float v[6],
                           int axis)
{
    double a0 = p0[axis], a1 = v[axis], a2 = v[2 + axis], a3 = v[4 + axis];
    double a = a3 - 3.0 * a2 + 3.0 * a1 - a0;
    double h = a2 - 2.0 * a1 + a0, c = a1 - a0;
    double under = h * h - a * c, root = sqrt(under > 0.0 ? under : 0.0);
    /* Both forms of the quadratic's roots, so a nought `a` is no trouble. */
    double q = -(h + (h < 0.0 ? -root : root));
    double t[2] = { a != 0.0 ? q / a : -1.0, q != 0.0 ? c / q : -1.0 };

    if (under < 0.0) return;

    for (int i = 0; i < 2; i++) {
        double u = 1.0 - t[i];

        if (!(t[i] > 0.0 && t[i] < 1.0)) continue;

        for (int k = 0; k < 2; k++) {
            float at = (float)(u * u * u * p0[k] + 3.0 * u * u * t[i] * v[k]
                               + 3.0 * u * t[i] * t[i] * v[2 + k]
                               + t[i] * t[i] * t[i] * v[4 + k]);

            box[k] = fminf(box[k], at);
            box[2 + k] = fmaxf(box[2 + k], at);
        }
    }
}

/* The box of a path's own curves. */
static void path_box(const struct svg *s, struct svg_path *path)
{
    const float *v = s->numbers + path->number;
    const float *last = v;
    float box[4] = NO_BOX;

    for (uint32_t i = 0; i < path->verbs; i++) {
        uint8_t verb = s->verbs[path->verb + i];

        if (verb == SVG_VERB_CLOSE) continue;

        if (verb == SVG_VERB_CUBIC) {
            cubic_extremes(box, last, v, 0);
            cubic_extremes(box, last, v, 1);
            v += 4;
        }

        widen(box, v[0], v[1]);
        last = v;
        v += 2;
    }

    memcpy(path->box, box, sizeof box);
}

/* A new, empty path to be written into. Its number is `svg->path_count - 1`. */
static bool begin_path(struct build *b, struct drawing *d)
{
    struct svg *s = b->svg;

    if (!GROW(b, s->paths, s->path_cap, s->path_count, 1, SVG_MAX_COMMANDS)) {
        return false;
    }

    *d = (struct drawing){ .b = b, .path = &s->paths[s->path_count++] };
    *d->path = (struct svg_path){ .verb = (uint32_t)s->verb_count,
                                  .number = (uint32_t)s->number_count };
    return true;
}

/* An element's shape as a path. Returns its number plus one, or 0 when it
 * draws nothing. It is read the first time it is asked for. */
static uint32_t path_of(struct build *b, uint32_t node)
{
    struct node *n = &b->nodes[node];
    float vw = b->view_w, vh = b->view_h, dia = diagonal(b);
    struct drawing d;
    const char *s;

    if (n->path != 0 || n->no_path) return n->path;

    n->no_path = true;
    if (!begin_path(b, &d)) return 0;

    switch (n->tag) {
    case TAG_PATH:
        s = value_of(b, node, AT_D);
        if (s != NULL) data_path(&d, s);
        break;
    case TAG_POLYGON:
    case TAG_POLYLINE:
        s = value_of(b, node, AT_POINTS);
        if (s != NULL) points_path(&d, s, n->tag == TAG_POLYGON);
        break;
    case TAG_LINE:
        move_to(&d, length_of(b, node, AT_X1, vw, 0.0f),
                length_of(b, node, AT_Y1, vh, 0.0f));
        line_to(&d, length_of(b, node, AT_X2, vw, 0.0f),
                length_of(b, node, AT_Y2, vh, 0.0f));
        break;
    case TAG_RECT: {
        float w = length_of(b, node, AT_WIDTH, vw, 0.0f);
        float h = length_of(b, node, AT_HEIGHT, vh, 0.0f);
        float rx = length_of(b, node, AT_RX, vw, -1.0f);
        float ry = length_of(b, node, AT_RY, vh, -1.0f);

        /* A corner's radius not given is the other one. */
        if (rx < 0.0f) rx = ry;
        if (ry < 0.0f) ry = rx;

        if (w > 0.0f && h > 0.0f) {
            rect_path(&d, length_of(b, node, AT_X, vw, 0.0f),
                      length_of(b, node, AT_Y, vh, 0.0f), w, h,
                      fminf(rx, 0.5f * w), fminf(ry, 0.5f * h));
        }

        break;
    }
    case TAG_CIRCLE:
    case TAG_ELLIPSE: {
        bool circle = n->tag == TAG_CIRCLE;
        float r = length_of(b, node, AT_R, dia, 0.0f);
        float rx = circle ? r : length_of(b, node, AT_RX, vw, -1.0f);
        float ry = circle ? r : length_of(b, node, AT_RY, vh, -1.0f);

        if (rx < 0.0f) rx = ry;
        if (ry < 0.0f) ry = rx;

        if (rx > 0.0f && ry > 0.0f) {
            ellipse_path(&d, length_of(b, node, AT_CX, vw, 0.0f),
                         length_of(b, node, AT_CY, vh, 0.0f), rx, ry);
        }

        break;
    }
    default: break;
    }

    if (b->why != SVG_OK) return 0;

    if (d.path->verbs == 0) {
        b->svg->path_count--;
        return 0;
    }

    path_box(b->svg, d.path);
    n->path = (uint32_t)b->svg->path_count;
    return n->path;
}

/* ---- Gradients ---- */

/* The element an `href` points at, or 0. */
static uint32_t href_of(struct build *b, uint32_t node)
{
    const char *s = value_of(b, node, AT_HREF);

    if (s == NULL) return 0;

    s = svg_space(s);

    if (*s != '#') {
        if (*s != '\0') b->svg->skipped |= SVG_SKIP_EXTERNAL;
        return 0;
    }

    return find_id(b, s + 1, strcspn(s + 1, " \t\r\n"));
}

/* An attribute of a gradient, or of one it takes after. */
static const char *gradient_value(struct build *b, const uint32_t *chain,
                                  int links, int which)
{
    for (int i = 0; i < links; i++) {
        const char *s = value_of(b, chain[i], which);

        if (s != NULL) return s;
    }

    return NULL;
}

/* The stops of the element `node`, added to the picture's. */
static bool read_stops(struct build *b, uint32_t node, struct svg_gradient *g)
{
    struct svg *s = b->svg;
    struct style base = first_style(), own, st;
    float last = 0.0f;

    if (!read_style(b, node, &base, &own)) return false;

    for (uint32_t c = b->nodes[node].child; c != 0; c = b->nodes[c].next) {
        const char *at;
        float v = 0.0f;

        if (b->nodes[c].tag != TAG_STOP) continue;
        if (!read_style(b, c, &own, &st)) return false;

        at = value_of(b, c, AT_OFFSET);
        if (at != NULL) read_opacity(at, &v);
        last = fmaxf(last, v);

        if (!GROW(b, s->stops, s->stop_cap, s->stop_count, 1,
                  SVG_MAX_ELEMENTS)) {
            return false;
        }

        s->stops[s->stop_count++] = (struct svg_stop){
            last, st.stop_opacity,
            st.stop_current ? st.color : st.stop,
            st.stop_current && !st.color_given
        };
        g->stops++;
    }

    return true;
}

/* A gradient element as a gradient. Returns its number plus one, or 0 when it
 * is not one, has no stops or there was a failure. */
static uint32_t gradient_of(struct build *b, uint32_t node)
{
    struct svg *s = b->svg;
    struct svg_gradient g = { .stop = (uint32_t)s->stop_count,
                              .transform = GFX_MATRIX_IDENTITY,
                              .box_units = true };
    uint8_t tag = b->nodes[node].tag;
    uint32_t chain[8];
    int links = 0;
    const char *v;
    float w, h, dia;

    if (tag != TAG_LINEAR_GRADIENT && tag != TAG_RADIAL_GRADIENT) return 0;
    if (b->nodes[node].gradient != 0) return b->nodes[node].gradient;

    /* A gradient takes what it does not say from the one it refers to. */
    for (uint32_t at = node; at != 0 && links < 8; at = href_of(b, at)) {
        uint8_t kind = b->nodes[at].tag;

        if (kind != TAG_LINEAR_GRADIENT && kind != TAG_RADIAL_GRADIENT) break;
        if (!spend(b, 1 + b->nodes[at].weight)) return 0;
        chain[links++] = at;
    }

    v = gradient_value(b, chain, links, AT_GRADIENT_UNITS);
    if (v != NULL && svg_is(v, "userSpaceOnUse")) g.box_units = false;

    v = gradient_value(b, chain, links, AT_GRADIENT_TRANSFORM);
    if (v != NULL) svg_transform(v, &g.transform);

    v = gradient_value(b, chain, links, AT_SPREAD);
    if (v != NULL && svg_is(v, "reflect")) g.spread = GFX_SPREAD_REFLECT;
    if (v != NULL && svg_is(v, "repeat")) g.spread = GFX_SPREAD_REPEAT;

    w = g.box_units ? 1.0f : b->view_w;
    h = g.box_units ? 1.0f : b->view_h;
    dia = g.box_units ? 1.0f : diagonal(b);
    g.radial = tag == TAG_RADIAL_GRADIENT;

    if (g.radial) {
        const int which[6] = { AT_CX, AT_CY, AT_R, AT_FX, AT_FY, AT_FR };
        const float whole[6] = { w, h, dia, w, h, dia };

        for (int i = 0; i < 6; i++) {
            g.v[i] = i < 3 ? 0.5f * whole[i] : i < 5 ? g.v[i - 3] : 0.0f;
            v = gradient_value(b, chain, links, which[i]);
            if (v != NULL) read_length(v, whole[i], &g.v[i]);
        }
    } else {
        const int which[4] = { AT_X1, AT_Y1, AT_X2, AT_Y2 };
        const float whole[4] = { w, h, w, h };

        for (int i = 0; i < 4; i++) {
            g.v[i] = i == 2 ? w : 0.0f;
            v = gradient_value(b, chain, links, which[i]);
            if (v != NULL) read_length(v, whole[i], &g.v[i]);
        }
    }

    for (int i = 0; i < links && g.stops == 0; i++) {
        if (!read_stops(b, chain[i], &g)) return 0;
    }

    if (g.stops == 0
        || !GROW(b, s->gradients, s->gradient_cap, s->gradient_count, 1,
                 SVG_MAX_ELEMENTS)) {
        return 0;
    }

    s->gradients[s->gradient_count++] = g;
    b->nodes[node].gradient = (uint32_t)s->gradient_count;
    return b->nodes[node].gradient;
}

/* ---- The walk ---- */

static bool matrix_usable(const struct gfx_matrix *m)
{
    const float v[6] = { m->a, m->b, m->c, m->d, m->e, m->f };

    for (int i = 0; i < 6; i++) {
        if (!(fabsf(v[i]) < 1e9f)) return false;
    }

    return true;
}

static struct svg_command *emit(struct build *b, enum svg_kind kind)
{
    struct svg *s = b->svg;
    struct svg_command *c;

    if (!GROW(b, s->commands, s->command_cap, s->command_count, 1,
              SVG_MAX_COMMANDS)) {
        return NULL;
    }

    c = &s->commands[s->command_count++];
    *c = (struct svg_command){ .kind = (uint8_t)kind, .opacity = 1.0f,
                               .box = NO_BOX };
    return c;
}

/* A paint as a command holds it. */
static struct svg_paint paint_of(struct build *b, const struct style *st,
                                 const struct paint *p, float alpha,
                                 const struct svg_path *path)
{
    struct svg_paint out = { p->kind, alpha, p->argb };

    if (p->kind == SVG_PAINT_GRADIENT) {
        uint32_t g = p->ref != 0 ? gradient_of(b, p->ref) : 0;

        out.kind = p->otherwise;

        if (p->ref != 0 && b->nodes[p->ref].tag == TAG_PATTERN) {
            b->svg->skipped |= SVG_SKIP_PATTERN;
        }

        if (g != 0) {
            /* Measured by a box with no area, a gradient paints nothing. */
            bool flat = b->svg->gradients[g - 1].box_units
                        && !(path->box[2] > path->box[0]
                             && path->box[3] > path->box[1]);

            out.kind = flat ? SVG_PAINT_NONE : SVG_PAINT_GRADIENT;
            out.value = g - 1;
        }
    }

    if (out.kind == SVG_PAINT_CURRENT && st->color_given) {
        out.kind = SVG_PAINT_COLOUR;
        out.value = st->color;
    }

    if (!(alpha > 0.0f)
        || (out.kind == SVG_PAINT_COLOUR && out.value >> 24 == 0)) {
        out.kind = SVG_PAINT_NONE;
    }

    return out;
}

/* A stroke's numbers, kept once for every shape in a row that shares them.
 * Returns which, or 0 with `why` set. */
static uint32_t stroke_of(struct build *b, const struct style *st)
{
    struct svg *s = b->svg;
    struct svg_stroke k = { st->width, fmaxf(st->miter, 1.0f), 0.0f,
                            (enum gfx_cap)st->cap, (enum gfx_join)st->join,
                            (uint32_t)s->dash_count, 0 };
    float sum = 0.0f;

    for (const char *at = st->dash; at != NULL;) {
        char word[40];
        size_t n;
        float v;

        at = svg_comma(at);
        n = strcspn(at, ", \t\r\n");
        if (n == 0 || !spend(b, n)) break;

        memcpy(word, at, n < sizeof word ? n : 0);
        word[n < sizeof word ? n : 0] = '\0';
        at += n;

        /* One bad length makes the whole list nothing. */
        if (!svg_length(word, diagonal(b), &v) || v < 0.0f) {
            sum = 0.0f;
            break;
        }

        if (!GROW(b, s->dashes, s->dash_cap, s->dash_count, 1,
                  SVG_MAX_NUMBERS)) {
            return 0;
        }

        s->dashes[s->dash_count++] = v;
        sum += v;
    }

    k.dashes = (uint32_t)(s->dash_count - k.dash);

    if (!(sum > 0.0f)) {
        s->dash_count = k.dash;
        k.dash = k.dashes = 0;
    } else {
        k.offset = st->offset;
    }

    if (k.dashes == 0 && s->stroke_count > 0) {
        const struct svg_stroke *last = &s->strokes[s->stroke_count - 1];

        if (last->dashes == 0 && last->width == k.width
            && last->miter == k.miter && last->cap == k.cap
            && last->join == k.join) {
            return (uint32_t)(s->stroke_count - 1);
        }
    }

    if (!GROW(b, s->strokes, s->stroke_cap, s->stroke_count, 1,
              SVG_MAX_COMMANDS)) {
        return 0;
    }

    s->strokes[s->stroke_count++] = k;
    return (uint32_t)(s->stroke_count - 1);
}

/* A path drawn by a style. Inside a clip it only adds to the clip. */
static bool emit_shape(struct build *b, const struct style *st, uint32_t path,
                       const struct gfx_matrix *m)
{
    struct svg *s = b->svg;
    const struct svg_path *p = &s->paths[path];
    struct svg_paint fill = { SVG_PAINT_COLOUR, 1.0f, 0xff000000u };
    struct svg_paint stroke = { SVG_PAINT_NONE, 0.0f, 0 };
    struct svg_command *c;
    uint32_t style = 0;
    float box[4];
    bool both;

    if (st->hidden || !matrix_usable(m)) return true;
    if (!spend(b, p->verbs)) return false;

    if (!b->clipping) {
        fill = paint_of(b, st, &st->fill, st->fill_opacity, p);
        stroke = paint_of(b, st, &st->stroke, st->stroke_opacity, p);
        if (!(st->width > 0.0f)) stroke.kind = SVG_PAINT_NONE;
    }

    if (stroke.kind != SVG_PAINT_NONE) style = stroke_of(b, st);
    if (b->why != SVG_OK) return false;

    if ((fill.kind == SVG_PAINT_NONE && stroke.kind == SVG_PAINT_NONE)
        || (!b->clipping && !(st->opacity > 0.0f))) {
        return true;
    }

    memcpy(box, p->box, sizeof box);

    if (stroke.kind != SVG_PAINT_NONE) {
        struct gfx_stroke k = { .width = st->width,
                                .cap = (enum gfx_cap)st->cap,
                                .join = (enum gfx_join)st->join,
                                .miter = fmaxf(st->miter, 1.0f) };
        float reach = gfx_stroke_reach(&k);

        box[0] -= reach, box[1] -= reach;
        box[2] += reach, box[3] += reach;
    }

    /* A fill and a stroke fade together, so they are drawn apart first. */
    both = !b->clipping && st->opacity < 1.0f && fill.kind != SVG_PAINT_NONE
           && stroke.kind != SVG_PAINT_NONE;

    if (both) {
        if (b->groups + 1 > SVG_MAX_GROUPS) return fail(b, SVG_LIMIT);
        c = emit(b, SVG_GROUP);
        if (c == NULL) return false;
        c->opacity = st->opacity;
        gfx_matrix_box(m, box, c->box);
    }

    c = emit(b, SVG_SHAPE);
    if (c == NULL) return false;

    c->path = path;
    c->m = *m;
    c->even_odd = b->clipping ? st->clip_even_odd : st->fill_even_odd;
    c->fill = fill;
    c->stroke = stroke;
    c->stroke_style = style;
    c->opacity = both || b->clipping ? 1.0f : st->opacity;
    gfx_matrix_box(m, box, c->box);

    return !both || emit(b, SVG_END) != NULL;
}

static bool visit(struct build *b, uint32_t node, const struct style *parent,
                  const struct gfx_matrix *m);

static bool visit_children(struct build *b, uint32_t node,
                           const struct style *st, const struct gfx_matrix *m)
{
    for (uint32_t c = b->nodes[node].child; c != 0; c = b->nodes[c].next) {
        if (!visit(b, c, st, m)) return false;
    }

    return true;
}

/* The transform an element has, over the place it is in. */
static struct gfx_matrix placed(const char *transform,
                                const struct gfx_matrix *m)
{
    struct gfx_matrix own = GFX_MATRIX_IDENTITY;

    if (transform != NULL) svg_transform(transform, &own);
    return gfx_matrix_mul(m, &own);
}

/* The box of an element and what is in it, unstroked, added to `box`. */
static bool measure(struct build *b, uint32_t node, const struct gfx_matrix *m,
                    float box[4], int level)
{
    const struct node *n = &b->nodes[node];
    uint32_t path;

    if (!spend(b, 1)) return false;
    if (level > MAX_LEVEL) return fail(b, SVG_LIMIT);

    switch (n->tag) {
    case TAG_G: case TAG_A: case TAG_SVG: case TAG_SWITCH: case TAG_SYMBOL:
        for (uint32_t c = n->child; c != 0; c = b->nodes[c].next) {
            struct gfx_matrix at = placed(value_of(b, c, AT_TRANSFORM), m);

            if (!measure(b, c, &at, box, level + 1)) return false;
        }

        return true;
    case TAG_USE: {
        uint32_t to = href_of(b, node);
        struct gfx_matrix at = *m, move = GFX_MATRIX_IDENTITY;

        if (to == 0) return true;

        move.e = length_of(b, node, AT_X, b->view_w, 0.0f);
        move.f = length_of(b, node, AT_Y, b->view_h, 0.0f);
        at = gfx_matrix_mul(&at, &move);
        at = placed(value_of(b, to, AT_TRANSFORM), &at);
        return measure(b, to, &at, box, level + 1);
    }
    default: break;
    }

    path = path_of(b, node);

    if (path != 0) {
        float own[4];

        gfx_matrix_box(m, b->svg->paths[path - 1].box, own);
        join_box(box, own);
    }

    return b->why == SVG_OK;
}

/* Takes 0 to 1 each way to a box. */
static struct gfx_matrix over_box(const float box[4])
{
    return (struct gfx_matrix){ box[2] - box[0], 0, 0, box[3] - box[1],
                                box[0], box[1] };
}

/*
 * Puts the clip `clip` in force for `node`, whose own place is `m`. A clip
 * that is itself clipped puts more than one in force. Returns how many, or
 * -1 for a failure.
 */
static int begin_clip(struct build *b, uint32_t clip, uint32_t node,
                      const struct gfx_matrix *m, int deep)
{
    struct style base = first_style(), st;
    struct gfx_matrix at;
    const char *units;
    size_t from;
    int count = 0;
    float all[4] = NO_BOX;

    /* A reference to nothing, or to something else, clips nothing. */
    if (clip == 0 || b->nodes[clip].tag != TAG_CLIP_PATH) return 0;

    if (b->clipping) {
        b->svg->skipped |= SVG_SKIP_PROPERTY;
        return 0;
    }

    if (b->clips >= SVG_MAX_CLIPS || deep >= SVG_MAX_CLIPS) {
        fail(b, SVG_LIMIT);
        return -1;
    }

    if (!read_style(b, clip, &base, &st)) return -1;

    if (st.clip != 0) {
        count = begin_clip(b, st.clip, node, m, deep + 1);
        if (count < 0) return -1;
        st.clip = 0;
    }

    at = placed(st.transform, m);
    units = value_of(b, clip, AT_CLIP_UNITS);

    if (units != NULL && svg_is(units, "objectBoundingBox")) {
        const struct gfx_matrix none = GFX_MATRIX_IDENTITY;
        struct gfx_matrix unit;
        float box[4] = NO_BOX;

        if (!measure(b, node, &none, box, b->level)) return -1;
        if (box[0] > box[2]) box[0] = box[1] = box[2] = box[3] = 0.0f;
        unit = over_box(box);
        at = gfx_matrix_mul(&at, &unit);
    }

    from = b->svg->command_count;
    if (emit(b, SVG_CLIP) == NULL) return -1;

    b->clipping = true;
    if (!visit_children(b, clip, &st, &at)) return -1;
    b->clipping = false;

    for (size_t i = from + 1; i < b->svg->command_count; i++) {
        join_box(all, b->svg->commands[i].box);
    }

    memcpy(b->svg->commands[from].box, all, sizeof all);
    if (emit(b, SVG_CLIPPED) == NULL) return -1;

    b->clips++;
    return count + 1;
}

/* A clip to a plain box. */
static bool begin_box_clip(struct build *b, float x, float y, float w, float h,
                           const struct gfx_matrix *m)
{
    struct style st = first_style();
    struct svg_command *c;
    struct drawing d;
    size_t from = b->svg->command_count;
    bool ok;

    if (b->clips >= SVG_MAX_CLIPS) return fail(b, SVG_LIMIT);

    c = emit(b, SVG_CLIP);
    if (c == NULL || !begin_path(b, &d)) return false;

    rect_path(&d, x, y, w, h, 0.0f, 0.0f);
    if (b->why != SVG_OK) return false;

    path_box(b->svg, d.path);
    b->clipping = true;
    ok = emit_shape(b, &st, (uint32_t)(b->svg->path_count - 1), m);
    b->clipping = false;

    if (!ok) return false;

    if (b->svg->command_count > from + 1) {
        memcpy(b->svg->commands[from].box, b->svg->commands[from + 1].box,
               sizeof c->box);
    }

    if (emit(b, SVG_CLIPPED) == NULL) return false;

    b->clips++;
    return true;
}

static bool end_clips(struct build *b, int count)
{
    for (; count > 0; count--) {
        if (emit(b, SVG_UNCLIP) == NULL) return false;
        b->clips--;
    }

    return true;
}

static bool read_view(const char *s, float view[4])
{
    for (int i = 0; i < 4; i++) {
        s = svg_comma(s);
        if (!svg_number(&s, &view[i])) return false;
    }

    return view[2] > 0.0f && view[3] > 0.0f;
}

/*
 * An `<svg>` inside another, or a `<symbol>`: its contents fitted to a box of
 * its own and cut to it. `use`, when it is not 0, may give the box's size.
 */
static bool visit_view(struct build *b, uint32_t node, uint32_t use,
                       const struct style *st, const struct gfx_matrix *m)
{
    float vw = b->view_w, vh = b->view_h, view[4];
    bool symbol = b->nodes[node].tag == TAG_SYMBOL;
    float x = symbol ? 0.0f : length_of(b, node, AT_X, vw, 0.0f);
    float y = symbol ? 0.0f : length_of(b, node, AT_Y, vh, 0.0f);
    float w = length_of(b, node, AT_WIDTH, vw, vw);
    float h = length_of(b, node, AT_HEIGHT, vh, vh);
    const char *s = value_of(b, node, AT_VIEW_BOX);
    struct gfx_matrix at = GFX_MATRIX_IDENTITY;
    bool ok;

    if (use != 0) {
        w = length_of(b, use, AT_WIDTH, vw, w);
        h = length_of(b, use, AT_HEIGHT, vh, h);
    }

    if (!(w > 0.0f && h > 0.0f)) return true;

    b->view_w = w;
    b->view_h = h;
    at.e = x;
    at.f = y;

    if (s != NULL && read_view(s, view)) {
        const char *fit = value_of(b, node, AT_ASPECT);

        at = svg_fit(view, svg_aspect(fit != NULL ? fit : ""), x, y, w, h);
        b->view_w = view[2];
        b->view_h = view[3];
    }

    at = gfx_matrix_mul(m, &at);

    /* A clip cannot hold another, so a view inside one is not cut. */
    if (st->overflow || b->clipping) {
        ok = visit_children(b, node, st, &at);
    } else {
        ok = begin_box_clip(b, x, y, w, h, m)
             && visit_children(b, node, st, &at) && end_clips(b, 1);
    }

    b->view_w = vw;
    b->view_h = vh;
    return ok;
}

static bool visit_use(struct build *b, uint32_t node, const struct style *st,
                      const struct gfx_matrix *m)
{
    uint32_t to = href_of(b, node);
    struct gfx_matrix move = GFX_MATRIX_IDENTITY, at;
    bool ok;

    if (to == 0) return true;

    /* One that leads back to itself draws nothing. */
    for (uint32_t up = node; up != 0; up = b->nodes[up].parent) {
        if (up == to) return true;
    }

    for (int i = 0; i < b->uses; i++) {
        if (b->active[i] == to) return true;
    }

    if (b->uses >= SVG_MAX_USES) return fail(b, SVG_LIMIT);

    move.e = length_of(b, node, AT_X, b->view_w, 0.0f);
    move.f = length_of(b, node, AT_Y, b->view_h, 0.0f);
    at = gfx_matrix_mul(m, &move);
    b->active[b->uses++] = to;

    if (b->nodes[to].tag == TAG_SYMBOL || b->nodes[to].tag == TAG_SVG) {
        struct style own;

        ok = read_style(b, to, st, &own);

        if (ok && !own.none) {
            at = placed(own.transform, &at);
            ok = visit_view(b, to, node, &own, &at);
        }
    } else {
        ok = visit(b, to, st, &at);
    }

    b->uses--;
    return ok;
}

/* What an element draws, once its style and place are known. */
static bool visit_inside(struct build *b, uint32_t node,
                         const struct style *st, const struct gfx_matrix *m)
{
    uint32_t path;

    switch (b->nodes[node].tag) {
    case TAG_G:
    case TAG_A:
        return visit_children(b, node, st, m);
    case TAG_SWITCH:
        /* The first child this knows how to draw. */
        for (uint32_t c = b->nodes[node].child; c != 0; c = b->nodes[c].next) {
            uint8_t tag = b->nodes[c].tag;

            if (tag != TAG_OTHER && tag != TAG_FOREIGN && tag != TAG_TEXT
                && tag != TAG_DEFS && tag != TAG_STYLE) {
                return visit(b, c, st, m);
            }
        }

        return true;
    case TAG_SVG:
        return node == 0 ? visit_children(b, node, st, m)
                         : visit_view(b, node, 0, st, m);
    case TAG_USE:
        return visit_use(b, node, st, m);
    default:
        path = path_of(b, node);
        if (b->why != SVG_OK) return false;
        return path == 0 || emit_shape(b, st, path - 1, m);
    }
}

/* The box of the commands from `from` on. */
static void box_commands(struct build *b, size_t from)
{
    float all[4] = NO_BOX;

    for (size_t i = from + 1; i < b->svg->command_count; i++) {
        if (b->svg->commands[i].kind == SVG_SHAPE) {
            join_box(all, b->svg->commands[i].box);
        }
    }

    memcpy(b->svg->commands[from].box, all, sizeof all);
}

/* Ends the group begun at `from`. One that holds a single shape becomes that
 * shape, faded. */
static bool end_group(struct build *b, size_t from)
{
    struct svg_command *c = b->svg->commands + from;

    if (b->svg->command_count == from + 1) {
        b->svg->command_count = from;
        return true;
    }

    if (b->svg->command_count == from + 2
        && (c[1].fill.kind == SVG_PAINT_NONE
            || c[1].stroke.kind == SVG_PAINT_NONE)) {
        c[1].opacity *= c[0].opacity;
        c[0] = c[1];
        b->svg->command_count = from + 1;
        return true;
    }

    box_commands(b, from);
    return emit(b, SVG_END) != NULL;
}

/* One element, in the style and the place of the one it is in. */
static bool visit_one(struct build *b, uint32_t node,
                      const struct style *parent, const struct gfx_matrix *m)
{
    size_t start = b->svg->command_count, group = 0;
    struct gfx_matrix at;
    struct style st;
    uint8_t tag = b->nodes[node].tag;
    bool holds = tag == TAG_G || tag == TAG_A || tag == TAG_SWITCH
                 || tag == TAG_SVG || tag == TAG_USE;
    bool grouped;
    int clips;

    if (!read_style(b, node, parent, &st)) return false;
    if (st.none) return true;

    at = placed(st.transform, m);
    clips = begin_clip(b, st.clip, node, &at, 0);
    if (clips < 0) return false;

    grouped = holds && st.opacity < 1.0f && !b->clipping;

    if (grouped) {
        struct svg_command *c;

        if (++b->groups > SVG_MAX_GROUPS) return fail(b, SVG_LIMIT);
        group = b->svg->command_count;
        c = emit(b, SVG_GROUP);
        if (c == NULL) return false;
        c->opacity = st.opacity;
    }

    if (!grouped || st.opacity > 0.0f) {
        size_t before = b->svg->command_count;

        if (!visit_inside(b, node, &st, &at)) return false;

        /* A clip round nothing is taken back. */
        if (clips > 0 && b->svg->command_count == before && !grouped) {
            b->svg->command_count = start;
            b->clips -= clips;
            return true;
        }
    }

    if (grouped) {
        b->groups--;
        if (!end_group(b, group)) return false;
    }

    return end_clips(b, clips);
}

/* Whether an element is drawn where it stands. One left out is noted. */
static bool is_drawn(struct build *b, uint8_t tag)
{
    switch (tag) {
    case TAG_G: case TAG_A: case TAG_SWITCH: case TAG_SVG: case TAG_USE:
    case TAG_PATH: case TAG_RECT: case TAG_CIRCLE: case TAG_ELLIPSE:
    case TAG_LINE: case TAG_POLYLINE: case TAG_POLYGON:
        return true;
    case TAG_TEXT: b->svg->skipped |= SVG_SKIP_TEXT; return false;
    case TAG_IMAGE: b->svg->skipped |= SVG_SKIP_IMAGE; return false;
    case TAG_FOREIGN: b->svg->skipped |= SVG_SKIP_FOREIGN; return false;
    default: return false;
    }
}

static bool visit(struct build *b, uint32_t node, const struct style *parent,
                  const struct gfx_matrix *m)
{
    bool ok;

    if (!is_drawn(b, b->nodes[node].tag)) return true;
    if (b->level >= MAX_LEVEL) return fail(b, SVG_LIMIT);

    b->level++;
    ok = visit_one(b, node, parent, m);
    b->level--;
    return ok;
}

/* The picture's own size and view, from the root element. */
static void read_root(struct build *b)
{
    struct svg *s = b->svg;
    const char *view = value_of(b, 0, AT_VIEW_BOX);
    const char *fit = value_of(b, 0, AT_ASPECT);
    const char *ws = value_of(b, 0, AT_WIDTH), *hs = value_of(b, 0, AT_HEIGHT);
    bool viewed = view != NULL && read_view(view, s->view);
    float w = 0.0f, h = 0.0f;

    /* A percentage is of a page there is none of, so it counts as absent. */
    if (ws != NULL && strchr(ws, '%') == NULL) read_length(ws, 0.0f, &w);
    if (hs != NULL && strchr(hs, '%') == NULL) read_length(hs, 0.0f, &h);

    if (viewed) {
        if (!(w > 0.0f) && !(h > 0.0f)) w = s->view[2], h = s->view[3];
        else if (!(w > 0.0f)) w = h * s->view[2] / s->view[3];
        else if (!(h > 0.0f)) h = w * s->view[3] / s->view[2];
    }

    /* What a browser gives a picture that asks for no size. */
    s->width = w > 0.0f ? w : 300.0f;
    s->height = h > 0.0f ? h : 150.0f;

    if (!viewed) {
        s->view[0] = s->view[1] = 0.0f;
        s->view[2] = s->width;
        s->view[3] = s->height;
    }

    s->aspect = svg_aspect(fit != NULL ? fit : "");
    b->view_w = s->view[2];
    b->view_h = s->view[3];
}

/* What the file holds that is never drawn, wherever it is. */
static void note_elements(struct build *b)
{
    for (size_t i = 0; i < b->node_count; i++) {
        if (b->nodes[i].tag == TAG_ANIMATE) {
            b->svg->skipped |= SVG_SKIP_ANIMATION;
        } else if (b->nodes[i].tag == TAG_SCRIPT) {
            b->svg->skipped |= SVG_SKIP_SCRIPT;
        }
    }
}

/* Whether the file declares entities, which could make it far larger. */
static bool has_entities(const char *bytes, size_t len)
{
    static const char word[] = "<!ENTITY";
    const char *end = bytes + len;

    while (bytes < end) {
        const char *at = memchr(bytes, '<', (size_t)(end - bytes));

        if (at == NULL || (size_t)(end - at) < sizeof word - 1) return false;
        if (memcmp(at, word, sizeof word - 1) == 0) return true;
        bytes = at + 1;
    }

    return false;
}

static const char *message_of(int why)
{
    switch (why) {
    case SVG_NOT_SVG: return "not an SVG picture";
    case SVG_LIMIT: return "larger or more complex than Kosmos can read";
    default: return "no memory for it";
    }
}

/* Memory a finished picture has no use for, given back. */
static void trim(void **array, size_t *cap, size_t count, size_t size)
{
    void *less;

    if (count == 0 || count == *cap) return;

    less = realloc(*array, count * size);

    if (less != NULL) {
        *array = less;
        *cap = count;
    }
}

#define TRIM(array, cap, count) \
    trim((void **)&(array), &(cap), count, sizeof *(array))

static void trim_all(struct svg *s)
{
    TRIM(s->commands, s->command_cap, s->command_count);
    TRIM(s->paths, s->path_cap, s->path_count);
    TRIM(s->verbs, s->verb_cap, s->verb_count);
    TRIM(s->numbers, s->number_cap, s->number_count);
    TRIM(s->gradients, s->gradient_cap, s->gradient_count);
    TRIM(s->stops, s->stop_cap, s->stop_count);
    TRIM(s->strokes, s->stroke_cap, s->stroke_count);
    TRIM(s->dashes, s->dash_cap, s->dash_count);
}

int svg_parse(const char *bytes, size_t len, struct svg **out,
              struct svg_error *err)
{
    static const struct xml_kit_ns ns[] = {
        { "svg", 3, "http://www.w3.org/2000/svg", 26 },
        { "xlink", 5, "http://www.w3.org/1999/xlink", 28 },
    };
    struct build b = { 0 };
    const struct xml_kit_handler h = { &b, on_open, on_text, on_close };
    const struct gfx_matrix here = GFX_MATRIX_IDENTITY;
    struct style base = first_style();
    struct xml_kit_error xml = { 0 };
    int read;

    *out = NULL;
    *err = (struct svg_error){ 0 };
    b.svg = calloc(1, sizeof *b.svg);

    if (b.svg == NULL) {
        b.why = SVG_MEMORY;
    } else if (len > SVG_MAX_BYTES
               || (len > SVG_MAX_ENTITY_BYTES && has_entities(bytes, len))) {
        b.why = SVG_LIMIT;
    } else {
        /* So that no value is at 0, which means there is none. */
        keep(&b, "", 0);
    }

    if (b.why == SVG_OK) {
        read = xml_kit_parse(bytes, len, ns, COUNT(ns), &h, &xml);

        if (read == XML_KIT_MALFORMED) {
            b.why = SVG_MALFORMED;
            err->line = xml.line;
            err->column = xml.column;
            err->message = xml.message;
        } else if (read != XML_KIT_OK) {
            fail(&b, SVG_MEMORY);
        }
    }

    if (b.why == SVG_OK && sort_ids(&b) && read_css(&b)
        && read_own_styles(&b)) {
        note_elements(&b);
        read_root(&b);
        visit(&b, 0, &base, &here);
    }

    free(b.nodes);
    free(b.attrs);
    free(b.text);
    free(b.rules);
    free(b.ids);
    free(b.css);

    if (b.why != SVG_OK) {
        if (err->message == NULL) err->message = message_of(b.why);
        svg_free(b.svg);
        return b.why;
    }

    trim_all(b.svg);
    *out = b.svg;
    return SVG_OK;
}

void svg_free(struct svg *s)
{
    if (s == NULL) return;

    free(s->commands);
    free(s->paths);
    free(s->verbs);
    free(s->numbers);
    free(s->gradients);
    free(s->stops);
    free(s->strokes);
    free(s->dashes);
    free(s);
}

void svg_size(const struct svg *s, float *w, float *h)
{
    *w = s->width;
    *h = s->height;
}

uint32_t svg_skipped(const struct svg *s)
{
    return s->skipped;
}

const char *svg_skip_name(unsigned bit)
{
    static const char *const names[SVG_SKIP_COUNT] = {
        "text", "filter", "mask", "pattern", "image", "marker",
        "foreignObject", "animation", "script", "external reference",
        "blend mode", "CSS selector", "property",
    };

    return bit < SVG_SKIP_COUNT ? names[bit] : NULL;
}

void svg_weight(const struct svg *s, size_t *commands, size_t *bytes)
{
    *commands = s->command_count;
    *bytes = sizeof *s + s->command_cap * sizeof *s->commands
             + s->path_cap * sizeof *s->paths + s->verb_cap
             + s->number_cap * sizeof *s->numbers
             + s->gradient_cap * sizeof *s->gradients
             + s->stop_cap * sizeof *s->stops
             + s->stroke_cap * sizeof *s->strokes
             + s->dash_cap * sizeof *s->dashes;
}
