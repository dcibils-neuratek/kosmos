/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Keymap Kit (keymap.h, docs/keys.md). Three parts: the names of the
 * keys a layout file may set, the parser, and the key path.
 */
#include "keymap.h"

/* The keys a layout file sets, by xkb's names, and their evdev numbers -
 * xkb's keycodes/evdev less 8, which test_keymap reads to hold this table
 * to. Escape, Tab, Backspace, Return, Delete and Space come from xkb's
 * pc(pc105), which xkb2keys puts under every layout. The keypad types the
 * same on every layout, and is below; the arrows, the function keys and the
 * modifiers type nothing. */
static const struct { char name[5]; uint8_t code; } NAMES[] = {
    {"ESC", 1}, {"BKSP", 14}, {"TAB", 15}, {"RTRN", 28}, {"DELE", 111},
    {"TLDE", 41},
    {"AE01", 2},  {"AE02", 3},  {"AE03", 4},  {"AE04", 5},  {"AE05", 6},
    {"AE06", 7},  {"AE07", 8},  {"AE08", 9},  {"AE09", 10}, {"AE10", 11},
    {"AE11", 12}, {"AE12", 13},
    {"AD01", 16}, {"AD02", 17}, {"AD03", 18}, {"AD04", 19}, {"AD05", 20},
    {"AD06", 21}, {"AD07", 22}, {"AD08", 23}, {"AD09", 24}, {"AD10", 25},
    {"AD11", 26}, {"AD12", 27},
    {"AC01", 30}, {"AC02", 31}, {"AC03", 32}, {"AC04", 33}, {"AC05", 34},
    {"AC06", 35}, {"AC07", 36}, {"AC08", 37}, {"AC09", 38}, {"AC10", 39},
    {"AC11", 40},
    {"BKSL", 43},
    {"AB01", 44}, {"AB02", 45}, {"AB03", 46}, {"AB04", 47}, {"AB05", 48},
    {"AB06", 49}, {"AB07", 50}, {"AB08", 51}, {"AB09", 52}, {"AB10", 53},
    {"LSGT", 86},
    {"SPCE", 57},
    {"RALT", 100},
};

#define NNAMES (sizeof NAMES / sizeof NAMES[0])

/* Evdev's numbers for the keys the kit knows without a layout. */
enum {
    K_LEFTCTRL = 29,
    K_LEFTSHIFT = 42, K_RIGHTSHIFT = 54, K_KPASTERISK = 55, K_LEFTALT = 56,
    K_CAPSLOCK = 58, K_KP7 = 71, K_KP8, K_KP9, K_KPMINUS, K_KP4, K_KP5,
    K_KP6, K_KPPLUS, K_KP1, K_KP2, K_KP3, K_KP0, K_KPDOT,
    K_KPENTER = 96, K_RIGHTCTRL = 97, K_KPSLASH = 98, K_RIGHTALT = 100,
    K_LEFTMETA = 125, K_RIGHTMETA = 126,
};

/* What the keypad types: the same on every layout, its digits whatever Num
 * Lock says, as the kernel's table did. */
static uint32_t fixed_char(unsigned code)
{
    switch (code) {
    case K_KPENTER:    return 0x0d;
    case K_KPASTERISK: return '*';
    case K_KPSLASH:    return '/';
    case K_KPMINUS:    return '-';
    case K_KPPLUS:     return '+';
    case K_KPDOT:      return '.';
    case K_KP7: return '7';
    case K_KP8: return '8';
    case K_KP9: return '9';
    case K_KP4: return '4';
    case K_KP5: return '5';
    case K_KP6: return '6';
    case K_KP1: return '1';
    case K_KP2: return '2';
    case K_KP3: return '3';
    case K_KP0: return '0';
    default:    return 0;
    }
}

/* The modifier keys, a bit each in `held`. Right Alt is Alt unless the
 * layout makes it AltGr (`level3 RALT`). */
enum {
    H_LSHIFT = 1 << 0, H_RSHIFT = 1 << 1, H_LCTRL = 1 << 2,
    H_RCTRL = 1 << 3, H_LALT = 1 << 4, H_RALT = 1 << 5,
    H_LMETA = 1 << 6, H_RMETA = 1 << 7, H_LEVEL3 = 1 << 8,
};

static unsigned modifier_bit(const struct keymap *km, unsigned code)
{
    if (km->level3 != 0 && code == km->level3)
        return H_LEVEL3;
    switch (code) {
    case K_LEFTSHIFT:  return H_LSHIFT;
    case K_RIGHTSHIFT: return H_RSHIFT;
    case K_LEFTCTRL:   return H_LCTRL;
    case K_RIGHTCTRL:  return H_RCTRL;
    case K_LEFTALT:    return H_LALT;
    case K_RIGHTALT:   return H_RALT;
    case K_LEFTMETA:   return H_LMETA;
    case K_RIGHTMETA:  return H_RMETA;
    default:           return 0;
    }
}

int keymap_code(const char *name, size_t len)
{
    for (size_t i = 0; i < NNAMES; i++) {
        const char *n = NAMES[i].name;
        size_t k = 0;
        while (k < len && n[k] != '\0' && n[k] == name[k])
            k++;
        if (k == len && n[k] == '\0')
            return NAMES[i].code;
    }
    return -1;
}

const char *keymap_key_name(unsigned code)
{
    for (size_t i = 0; i < NNAMES; i++)
        if (NAMES[i].code == code)
            return NAMES[i].name;
    return NULL;
}

/* UTF-8 ------------------------------------------------------------------ */

static bool valid_cp(uint32_t cp)
{
    return cp != 0 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff);
}

/* The one code point `len` bytes at `s` spell, or 0 if they spell anything
 * else - fewer, more, or bytes that are not UTF-8. */
static uint32_t utf8_one(const char *s, size_t len)
{
    const unsigned char *u = (const unsigned char *)s;
    uint32_t cp;
    size_t need;

    if (len == 0)
        return 0;
    if (u[0] < 0x80) {
        cp = u[0];
        need = 1;
    } else if ((u[0] & 0xe0) == 0xc0) {
        cp = u[0] & 0x1f;
        need = 2;
    } else if ((u[0] & 0xf0) == 0xe0) {
        cp = u[0] & 0x0f;
        need = 3;
    } else if ((u[0] & 0xf8) == 0xf0) {
        cp = u[0] & 0x07;
        need = 4;
    } else {
        return 0;
    }
    if (len != need)
        return 0;
    for (size_t i = 1; i < need; i++) {
        if ((u[i] & 0xc0) != 0x80)
            return 0;
        cp = (cp << 6) | (u[i] & 0x3f);
    }
    /* The shortest form only: an overlong one is refused. */
    if ((need == 2 && cp < 0x80) || (need == 3 && cp < 0x800) ||
        (need == 4 && cp < 0x10000))
        return 0;
    return valid_cp(cp) ? cp : 0;
}

/* Append `cp` to `out`, which holds `*at` bytes of `cap`; false if it would
 * not fit. */
static bool utf8_put(char *out, size_t cap, size_t *at, uint32_t cp)
{
    char b[4];
    size_t n;

    if (cp < 0x80) {
        b[0] = (char)cp;
        n = 1;
    } else if (cp < 0x800) {
        b[0] = (char)(0xc0 | (cp >> 6));
        b[1] = (char)(0x80 | (cp & 0x3f));
        n = 2;
    } else if (cp < 0x10000) {
        b[0] = (char)(0xe0 | (cp >> 12));
        b[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
        b[2] = (char)(0x80 | (cp & 0x3f));
        n = 3;
    } else {
        b[0] = (char)(0xf0 | (cp >> 18));
        b[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
        b[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
        b[3] = (char)(0x80 | (cp & 0x3f));
        n = 4;
    }
    if (*at + n > cap)
        return false;
    for (size_t i = 0; i < n; i++)
        out[(*at)++] = b[i];
    return true;
}

/* The parser -------------------------------------------------------------- */

struct cursor {
    const char *p;      /* the line                     */
    const char *end;    /* its end, not included        */
};

static bool blank(char c)
{
    return c == ' ' || c == '\t' || c == '\r';
}

/* The next word of the line: false at its end. */
static bool word(struct cursor *c, const char **w, size_t *n)
{
    while (c->p < c->end && blank(*c->p))
        c->p++;
    if (c->p >= c->end)
        return false;
    *w = c->p;
    while (c->p < c->end && !blank(*c->p))
        c->p++;
    *n = (size_t)(c->p - *w);
    return true;
}

static bool same(const char *w, size_t n, const char *lit)
{
    size_t i = 0;
    for (; i < n; i++)
        if (lit[i] == '\0' || lit[i] != w[i])
            return false;
    return lit[i] == '\0';
}

static void say(struct keymap_error *err, unsigned line, const char *what)
{
    size_t i = 0;
    if (err == NULL)
        return;
    err->line = line;
    for (; what[i] != '\0' && i + 1 < sizeof err->message; i++)
        err->message[i] = what[i];
    err->message[i] = '\0';
}

static void zero(void *p, size_t n)
{
    volatile unsigned char *b = p;
    for (size_t i = 0; i < n; i++)
        b[i] = 0;
}

/* A dead key by name: its index, made if it is new; -1 if the layout has
 * as many as it may. */
static int dead_index(struct keymap *km, const char *w, size_t n)
{
    for (uint32_t i = 0; i < km->ndead; i++)
        if (same(w, n, km->dead_name[i]))
            return (int)i;
    if (km->ndead >= KEYMAP_DEADS || n + 1 > KEYMAP_DEADNAME)
        return -1;
    for (size_t i = 0; i < n; i++)
        km->dead_name[km->ndead][i] = w[i];
    km->dead_name[km->ndead][n] = '\0';
    return (int)km->ndead++;
}

static int hexdigit(char c)
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'A' && c <= 'F')
        return c - 'A' + 10;
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    return -1;
}

/* A character: itself, or U+XXXX. 0 if it is neither. */
static uint32_t character(const char *w, size_t n)
{
    if (n >= 6 && n <= 8 && w[0] == 'U' && w[1] == '+') {
        uint32_t cp = 0;
        for (size_t i = 2; i < n; i++) {
            int d = hexdigit(w[i]);
            if (d < 0)
                return 0;
            cp = cp * 16 + (uint32_t)d;
        }
        return valid_cp(cp) ? cp : 0;
    }
    return utf8_one(w, n);
}

/* A level: a character, a dead key, or `none`. False if it is none of
 * them. */
static bool level(struct keymap *km, const char *w, size_t n, uint32_t *out)
{
    if (same(w, n, "none")) {
        *out = 0;
        return true;
    }
    if (n > 5 && same(w, 5, "dead_")) {
        int d = dead_index(km, w, n);
        if (d < 0)
            return false;
        *out = KEYMAP_DEAD | (uint32_t)d;
        return true;
    }
    *out = character(w, n);
    return *out != 0;
}

static int key_line(struct keymap *km, struct cursor *c, int code,
                    struct keymap_error *err, unsigned line)
{
    const char *w;
    size_t n;
    bool any = false;

    for (int i = 0; i < KEYMAP_LEVELS; i++) {
        if (!word(c, &w, &n)) {
            say(err, line, "a key needs four levels");
            return -1;
        }
        if (!level(km, w, n, &km->sym[code][i])) {
            say(err, line, "a level is not a character, a dead key or none");
            return -1;
        }
        any |= km->sym[code][i] != 0;
    }
    if (!any) {
        say(err, line, "a key types nothing at every level");
        return -1;
    }
    if (word(c, &w, &n)) {
        if (same(w, n, "caps"))
            km->caps[code] = KEYMAP_CAPS12;
        else if (same(w, n, "caps4"))
            km->caps[code] = KEYMAP_CAPS12 | KEYMAP_CAPS34;
        else {
            say(err, line, "after the levels, only caps or caps4");
            return -1;
        }
        if (word(c, &w, &n)) {
            say(err, line, "more on the line than a key takes");
            return -1;
        }
    }
    return 0;
}

int keymap_parse(const char *text, size_t len, struct keymap *km,
                 struct keymap_error *err)
{
    const char *p = text, *end = text + len;
    unsigned line = 0;
    bool seen[KEYMAP_KEYS];

    zero(km, sizeof *km);
    zero(seen, sizeof seen);
    km->magic = KEYMAP_MAGIC;
    km->version = KEYMAP_VERSION;
    say(err, 0, "");

    while (p < end) {
        const char *eol = p;
        struct cursor c;
        const char *w;
        size_t n;

        while (eol < end && *eol != '\n')
            eol++;
        line++;
        c.p = p;
        c.end = eol;
        p = eol < end ? eol + 1 : end;

        if (!word(&c, &w, &n) || w[0] == '#')
            continue;

        if (same(w, n, "name")) {
            const char *s, *e = c.end;
            size_t k = 0;
            while (c.p < e && blank(*c.p))
                c.p++;
            s = c.p;
            while (e > s && blank(e[-1]))
                e--;
            if ((size_t)(e - s) + 1 > KEYMAP_NAME) {
                say(err, line, "the name is longer than 63 bytes");
                return -1;
            }
            for (; s < e; s++)
                km->name[k++] = *s;
            km->name[k] = '\0';
            c.p = c.end;
        } else if (same(w, n, "level3")) {
            int code;
            if (!word(&c, &w, &n) || (code = keymap_code(w, n)) < 0) {
                say(err, line, "level3 names no key the kit knows");
                return -1;
            }
            km->level3 = (uint32_t)code;
        } else if (same(w, n, "dead")) {
            int d;
            uint32_t alone;
            if (!word(&c, &w, &n) || n <= 5 || !same(w, 5, "dead_") ||
                (d = dead_index(km, w, n)) < 0) {
                say(err, line, "dead names no dead key, or one too many");
                return -1;
            }
            if (!word(&c, &w, &n) || (alone = character(w, n)) == 0) {
                say(err, line, "a dead key needs what it types alone");
                return -1;
            }
            km->dead_alone[d] = alone;
        } else if (same(w, n, "combine")) {
            struct keymap_combo *k;
            int d;
            if (km->ncombo >= KEYMAP_COMBOS) {
                say(err, line, "more combinations than a layout may have");
                return -1;
            }
            if (!word(&c, &w, &n) || n <= 5 || !same(w, 5, "dead_") ||
                (d = dead_index(km, w, n)) < 0) {
                say(err, line, "combine names no dead key");
                return -1;
            }
            k = &km->combo[km->ncombo];
            k->dead = (uint16_t)d;
            if (!word(&c, &w, &n) || (k->base = character(w, n)) == 0 ||
                !word(&c, &w, &n) || (k->result = character(w, n)) == 0) {
                say(err, line, "combine needs a character and a result");
                return -1;
            }
            if (km->ncombo > 0) {
                const struct keymap_combo *b = k - 1;
                if (b->dead > k->dead ||
                    (b->dead == k->dead && b->base >= k->base)) {
                    say(err, line, "combinations out of order");
                    return -1;
                }
            }
            km->ncombo++;
        } else {
            int code = keymap_code(w, n);
            if (code < 0) {
                say(err, line, "a line names no key the kit knows");
                return -1;
            }
            if (seen[code]) {
                say(err, line, "a key set twice");
                return -1;
            }
            seen[code] = true;
            if (key_line(km, &c, code, err, line) < 0)
                return -1;
        }
        if (word(&c, &w, &n)) {
            /* `name` takes the rest of its line; the others take a fixed
             * number of words, and key_line has checked its own. */
            say(err, line, "more on the line than it takes");
            return -1;
        }
    }

    for (uint32_t i = 0; i < km->ndead; i++)
        if (km->dead_alone[i] == 0) {
            say(err, 0, "a dead key with no dead line");
            return -1;
        }
    return keymap_check(km);
}

int keymap_check(const struct keymap *km)
{
    if (km->magic != KEYMAP_MAGIC || km->version != KEYMAP_VERSION)
        return -1;
    if (km->ndead > KEYMAP_DEADS || km->ncombo > KEYMAP_COMBOS ||
        km->level3 >= KEYMAP_KEYS)
        return -1;
    if (km->name[KEYMAP_NAME - 1] != '\0')
        return -1;
    for (unsigned k = 0; k < KEYMAP_KEYS; k++)
        for (unsigned l = 0; l < KEYMAP_LEVELS; l++) {
            uint32_t s = km->sym[k][l];
            if (s & KEYMAP_DEAD) {
                if ((s & ~KEYMAP_DEAD) >= km->ndead)
                    return -1;
            } else if (s != 0 && !valid_cp(s)) {
                return -1;
            }
        }
    for (uint32_t i = 0; i < km->ndead; i++)
        if (!valid_cp(km->dead_alone[i]) ||
            km->dead_name[i][KEYMAP_DEADNAME - 1] != '\0')
            return -1;
    for (uint32_t i = 0; i < km->ncombo; i++) {
        const struct keymap_combo *k = &km->combo[i];
        if (k->dead >= km->ndead || !valid_cp(k->base) ||
            !valid_cp(k->result))
            return -1;
        if (i > 0 && (k[-1].dead > k->dead ||
                      (k[-1].dead == k->dead && k[-1].base >= k->base)))
            return -1;
    }
    return 0;
}

/* The key path -------------------------------------------------------------- */

void keymap_reset(struct keymap_state *st)
{
    zero(st, sizeof *st);
    st->delay_ms = 500;
    st->interval_ms = 33;
}

void keymap_set_repeat(struct keymap_state *st, uint32_t delay_ms,
                       uint32_t interval_ms)
{
    st->delay_ms = delay_ms;
    st->interval_ms = interval_ms ? interval_ms : 1;
}

void keymap_cancel(struct keymap_state *st)
{
    st->dead = 0;
}

static uint8_t mods_of(const struct keymap_state *st)
{
    uint8_t m = 0;
    if (st->held & (H_LSHIFT | H_RSHIFT))
        m |= KEYMAP_SHIFT;
    if (st->held & (H_LCTRL | H_RCTRL))
        m |= KEYMAP_CONTROL;
    if (st->held & (H_LALT | H_RALT))
        m |= KEYMAP_ALT;
    if (st->held & (H_LMETA | H_RMETA))
        m |= KEYMAP_SUPER;
    if (st->held & H_LEVEL3)
        m |= KEYMAP_ALTGR;
    if (st->caps)
        m |= KEYMAP_CAPS;
    return m;
}

/* What the key types with these modifiers, before dead keys: a code point,
 * a dead key, or 0. */
static uint32_t typed(const struct keymap *km, unsigned code, uint8_t mods)
{
    const uint32_t *s;
    bool shift = (mods & KEYMAP_SHIFT) != 0;
    unsigned lv;

    if (code >= KEYMAP_KEYS)
        return 0;
    s = km->sym[code];
    if (s[0] == 0 && s[1] == 0 && s[2] == 0 && s[3] == 0)
        return fixed_char(code);

    /* A key that sets one level types it with any modifier, as xkb's
     * ONE_LEVEL type does (Space, Return); one that sets two ignores AltGr,
     * as TWO_LEVEL and ALPHABETIC do. */
    if (s[1] == 0 && s[2] == 0 && s[3] == 0)
        return s[0];
    lv = ((mods & KEYMAP_ALTGR) && (s[2] != 0 || s[3] != 0)) ? 2 : 0;
    if (mods & KEYMAP_CAPS) {
        uint8_t c = km->caps[code];
        if ((lv == 0 && (c & KEYMAP_CAPS12)) ||
            (lv == 2 && (c & KEYMAP_CAPS34)))
            shift = !shift;
    }
    return s[lv + (shift ? 1u : 0u)];
}

static uint32_t base_of(const struct keymap *km, unsigned code)
{
    uint32_t b = typed(km, code, 0);
    if (b & KEYMAP_DEAD)
        b = km->dead_alone[b & ~KEYMAP_DEAD];
    return b;
}

static uint32_t combine(const struct keymap *km, unsigned dead, uint32_t c)
{
    uint32_t lo = 0, hi = km->ncombo;
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        const struct keymap_combo *k = &km->combo[mid];
        if (k->dead < dead || (k->dead == dead && k->base < c))
            lo = mid + 1;
        else
            hi = mid;
    }
    if (lo < km->ncombo && km->combo[lo].dead == dead &&
        km->combo[lo].base == c)
        return km->combo[lo].result;
    return 0;
}

static void begin(struct keymap_event *ev, unsigned code, uint8_t flags,
                  uint8_t mods, uint32_t base)
{
    zero(ev, sizeof *ev);
    ev->code = (uint16_t)code;
    ev->flags = flags;
    ev->mods = mods;
    ev->base = base;
}

static void put(struct keymap_event *ev, uint32_t cp)
{
    size_t at = 0;
    while (at < sizeof ev->text && ev->text[at] != '\0')
        at++;
    utf8_put(ev->text, sizeof ev->text, &at, cp);
}

static bool printable(uint32_t cp)
{
    return cp >= 0x20 && cp != 0x7f && !(cp >= 0x80 && cp < 0xa0);
}

void keymap_key(struct keymap_state *st, const struct keymap *km,
                unsigned code, bool down, uint64_t now_ms,
                struct keymap_event *out)
{
    unsigned bit = code < KEYMAP_KEYS ? modifier_bit(km, code) : 0;
    uint32_t v;
    uint8_t mods;

    if (bit != 0) {
        if (down)
            st->held |= (uint16_t)bit;
        else
            st->held &= (uint16_t)~bit;
        begin(out, code, down ? KEYMAP_DOWN : 0, mods_of(st), 0);
        return;
    }
    if (code == K_CAPSLOCK) {
        if (down)
            st->caps = !st->caps;
        begin(out, code, down ? KEYMAP_DOWN : 0, mods_of(st), 0);
        return;
    }

    mods = mods_of(st);
    if (!down) {
        if (st->repeat_code == code)
            st->repeat_code = 0;
        begin(out, code, 0, mods, base_of(km, code));
        return;
    }

    begin(out, code, KEYMAP_DOWN, mods, base_of(km, code));
    v = typed(km, code, mods);

    st->repeat_code = (uint16_t)code;
    st->repeat_at = now_ms + st->delay_ms;

    if (mods & (KEYMAP_CONTROL | KEYMAP_ALT | KEYMAP_SUPER)) {
        /* A chord: the key is in `code` and `base`, and types nothing. */
        st->dead = 0;
        return;
    }

    if (v & KEYMAP_DEAD) {
        unsigned d = v & ~KEYMAP_DEAD;
        st->repeat_code = 0;
        if (st->dead == d + 1) {
            put(out, km->dead_alone[d]);    /* twice: the accent alone */
            st->dead = 0;
        } else {
            if (st->dead != 0)              /* another: the first alone */
                put(out, km->dead_alone[st->dead - 1]);
            st->dead = (uint8_t)(d + 1);
            out->flags |= KEYMAP_DEADWAIT;
            out->base = km->dead_alone[d];  /* the accent that waits */
        }
        return;
    }

    if (v != 0 && printable(v) && st->dead != 0) {
        unsigned d = st->dead - 1u;
        uint32_t made = combine(km, d, v);
        st->dead = 0;
        if (made != 0) {
            put(out, made);
        } else if (v == ' ') {
            put(out, km->dead_alone[d]);
        } else {
            put(out, km->dead_alone[d]);
            put(out, v);
        }
        return;
    }

    st->dead = 0;           /* Escape, Backspace, an arrow: dropped */
    if (v != 0)
        put(out, v);
}

int keymap_repeat(struct keymap_state *st, const struct keymap *km,
                  uint64_t now_ms, struct keymap_event *out)
{
    unsigned code = st->repeat_code;
    uint8_t mods;
    uint32_t v;

    if (code == 0 || now_ms < st->repeat_at)
        return 0;
    st->repeat_at += st->interval_ms;
    if (st->repeat_at <= now_ms)
        st->repeat_at = now_ms + st->interval_ms;

    mods = mods_of(st);
    begin(out, code, KEYMAP_DOWN | KEYMAP_REPEAT, mods, base_of(km, code));
    v = typed(km, code, mods);
    if (!(mods & (KEYMAP_CONTROL | KEYMAP_ALT | KEYMAP_SUPER)) && v != 0 &&
        !(v & KEYMAP_DEAD))
        put(out, v);
    return 1;
}

uint32_t keymap_typed(const struct keymap *km, unsigned code, uint8_t mods)
{
    return typed(km, code, mods & (KEYMAP_SHIFT | KEYMAP_ALTGR | KEYMAP_CAPS));
}

/* The bytes ---------------------------------------------------------------- */

/*
 * What `hal/keys.c` made of a key, made from the event. The shapes and the
 * reasons for each are that file's, kept here as they were:
 *
 *   an arrow, Home, End            ESC [ A        ESC [ 1 ; m A
 *   Insert, Delete, the page keys  ESC [ 5 ~      ESC [ 5 ; m ~
 *   F1 to F4                       ESC O P        ESC [ 1 ; m P
 *   F5 to F12                      ESC [ 15 ~     ESC [ 15 ; m ~
 *   Shift+Tab                      ESC [ Z
 *   Control with a key that is     ESC [ c ; m u, `c` what the key types
 *   not a letter, or with Shift    alone - 47 for /, 13 for Return
 *   and a letter; Shift+Return;
 *   Control+I, which is not Tab
 *   a character with Super, or     ESC [ 27 ; m ; c ~
 *   with Control and Alt
 *   Super tapped alone             ESC [ 1 ; 9 ~
 *
 * `m` is xterm's modifier number: 1, and 1 for Shift, 2 for Alt, 4 for
 * Control and 8 for Super. AltGr is not in it - it chooses a character, as
 * Shift does without being a command.
 */
enum {
    K_GRAVE = 41,
    K_TAB = 15,
    K_F1 = 59, K_F10 = 68, K_F11 = 87, K_F12 = 88,
    K_HOME = 102, K_UP, K_PAGEUP, K_LEFT, K_RIGHT, K_END, K_DOWN, K_PAGEDOWN,
    K_INSERT, K_DELETE,
};

static size_t put_number(char *out, size_t at, uint32_t n)
{
    char digits[10];
    size_t d = 0;

    do {
        digits[d++] = (char)('0' + n % 10u);
        n /= 10u;
    } while (n > 0 && d < sizeof digits);
    while (d > 0)
        out[at++] = digits[--d];
    return at;
}

static size_t csi(char *out, uint32_t number, unsigned m, char final, bool ss3)
{
    size_t at = 0;

    out[at++] = 0x1b;
    if (ss3 && m == 1) {                /* F1 to F4, unmodified: ESC O P */
        out[at++] = 'O';
        out[at++] = final;
        return at;
    }
    out[at++] = '[';
    if (number == 0 && m > 1)
        number = 1;
    if (number > 0)
        at = put_number(out, at, number);
    if (m > 1) {
        out[at++] = ';';
        at = put_number(out, at, m);
    }
    out[at++] = final;
    return at;
}

static size_t chord(char *out, uint32_t c, unsigned m)
{
    size_t at = 0;

    out[at++] = 0x1b;
    out[at++] = '[';
    out[at++] = '2';
    out[at++] = '7';
    out[at++] = ';';
    at = put_number(out, at, m);
    out[at++] = ';';
    at = put_number(out, at, c);
    out[at++] = '~';
    return at;
}

/* A key whose character is the kit's own rather than the layout's: the
 * keypad, which the kernel's tables never gave a Control sequence. */
static bool keypad(const struct keymap *km, unsigned code)
{
    const uint32_t *s = km->sym[code];

    return s[0] == 0 && s[1] == 0 && s[2] == 0 && s[3] == 0
           && fixed_char(code) != 0;
}

static uint32_t alone(const struct keymap *km, uint32_t v)
{
    return (v & KEYMAP_DEAD) ? km->dead_alone[(v & ~KEYMAP_DEAD) % KEYMAP_DEADS]
                             : v;
}

/* The sequence a key makes, or 0 bytes for a key that is a character. */
static size_t sequence(const struct keymap *km, unsigned code, uint8_t mods,
                       unsigned m, char *out)
{
    bool shift = (mods & KEYMAP_SHIFT) != 0, ctrl = (mods & KEYMAP_CONTROL) != 0;
    uint32_t base;

    switch (code) {
    case K_UP:       return csi(out, 0, m, 'A', false);
    case K_DOWN:     return csi(out, 0, m, 'B', false);
    case K_RIGHT:    return csi(out, 0, m, 'C', false);
    case K_LEFT:     return csi(out, 0, m, 'D', false);
    case K_HOME:     return csi(out, 0, m, 'H', false);
    case K_END:      return csi(out, 0, m, 'F', false);
    case K_INSERT:   return csi(out, 2, m, '~', false);
    case K_DELETE:   return csi(out, 3, m, '~', false);
    case K_PAGEUP:   return csi(out, 5, m, '~', false);
    case K_PAGEDOWN: return csi(out, 6, m, '~', false);
    case K_F11:      return csi(out, 23, m, '~', false);
    case K_F12:      return csi(out, 24, m, '~', false);
    default:         break;
    }

    /* F1 to F10: consecutive codes, not consecutive numbers - xterm skipped
     * 16 and 22, as the VT220 did. */
    if (code >= K_F1 && code <= K_F10) {
        static const unsigned char numbers[] = { 0, 0, 0, 0, 15, 17, 18, 19, 20, 21 };
        unsigned i = code - K_F1;

        if (i < 4u)
            return csi(out, 0, m, (char)('P' + i), true);
        return csi(out, numbers[i], m, '~', false);
    }

    /* Alt does not change it: Alt+Shift+Tab is back round the windows. */
    if (code == K_TAB
        && (mods & (KEYMAP_SHIFT | KEYMAP_CONTROL | KEYMAP_SUPER)) == KEYMAP_SHIFT)
        return csi(out, 0, 1, 'Z', false);

    if (keypad(km, code))
        return 0;

    base = alone(km, typed(km, code, 0));

    if (ctrl && base != 0) {
        if (!(base >= 'a' && base <= 'z'))
            return csi(out, base == 0x0d ? 13u : base, m, 'u', false);
        /* Control-I's control character is Tab's, so it is sent as itself. */
        if (shift || (base == 'i' && !(mods & (KEYMAP_ALT | KEYMAP_SUPER))))
            return csi(out, base, m, 'u', false);
    }

    /* Shift-Return, a key of its own: Shift only. */
    if (base == 0x0d
        && (mods & (KEYMAP_SHIFT | KEYMAP_ALT | KEYMAP_CONTROL | KEYMAP_SUPER)) == KEYMAP_SHIFT)
        return csi(out, 13, m, 'u', false);

    return 0;
}

size_t keymap_bytes(struct keymap_bytes_state *st, const struct keymap *km,
                    const struct keymap_event *ev, char out[KEYMAP_BYTES_MAX])
{
    unsigned code = ev->code;
    uint8_t mods = ev->mods;
    bool down = (ev->flags & KEYMAP_DOWN) != 0;
    bool repeat = (ev->flags & KEYMAP_REPEAT) != 0;
    bool ctrl = (mods & KEYMAP_CONTROL) != 0, alt = (mods & KEYMAP_ALT) != 0;
    bool super = (mods & KEYMAP_SUPER) != 0;
    unsigned m = 1u + ((mods & KEYMAP_SHIFT) ? 1u : 0u) + (alt ? 2u : 0u)
                 + (ctrl ? 4u : 0u) + (super ? 8u : 0u);
    uint32_t base, ch, c;
    size_t n, at = 0;

    if (code >= KEYMAP_KEYS)
        return 0;

    /* Super: a fresh press is a fresh chance to be tapped, and a release
     * with nothing pressed since is the tap - the menu. */
    if (code == K_LEFTMETA || code == K_RIGHTMETA) {
        if (down) {
            if (!repeat)
                st->super_used = 0;
            return 0;
        }
        if (st->super_used)
            return 0;
        st->super_used = 1;
        return csi(out, 1, 9, '~', false);
    }

    if (!down || modifier_bit(km, code) != 0 || code == K_CAPSLOCK)
        return 0;

    if (super)
        st->super_used = 1;

    /* A held command does not repeat: Super and Q held would close one
     * window after another. */
    if (repeat && (super || (ctrl && alt)))
        return 0;

    n = sequence(km, code, mods, m, out);
    if (n > 0)
        return n;

    base = alone(km, typed(km, code, 0));
    ch = alone(km, keymap_typed(km, code, mods));

    /* Control turns a letter into the control character it names, and
     * anything else that was not a sequence above into nothing. */
    if (ctrl)
        c = (base >= 'a' && base <= 'z') ? base - 'a' + 1u : 0;
    else
        c = ch;
    /* With Super, the key left of 1 is the grave accent whatever the
     * layout prints on it, so the desktop binds one key (keys.md). */
    if (super && !ctrl && code == K_GRAVE)
        c = '`';

    if (c == 0)
        return 0;

    if (super)
        return chord(out, c, 1u + 8u + (alt ? 2u : 0u));
    if (alt && ctrl)
        return (ch != 0) ? chord(out, ch, 7) : 0;

    /* Plain, or with Shift or AltGr: what the event typed, dead keys and
     * all - nothing while one waits. */
    if (!ctrl && !alt) {
        for (n = 0; n < sizeof ev->text && ev->text[n] != '\0'; n++)
            out[at++] = (ev->text[n] == '\r') ? '\n' : ev->text[n];
        return at;
    }

    if (c == 0x0d)
        c = '\n';
    utf8_put(out, KEYMAP_BYTES_MAX, &at, c);
    return at;
}
