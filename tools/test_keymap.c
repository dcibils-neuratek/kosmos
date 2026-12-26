/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Keymap Kit on the Mac (docs/keys.md, K1).
 *
 *   test_keymap assets/xkb/keycodes/evdev build/keys latam es us us-intl
 *
 * For each layout it parses `<layout>.keys`, which tools/xkb2keys.py made,
 * and types every key of it at four levels with Caps Lock off and on, and
 * every dead-key combination - holding what came out to `<layout>.ref`,
 * which tools/xkbref.py made from the same xkb files without sharing a line
 * of xkb2keys.py's code. Then: the kit's names held to xkb's keycodes/evdev,
 * the five dead-key rules, chords, repeat as a function of time, a layout
 * handed over whole and checked, the parser's refusals, and twenty thousand
 * mangled `.keys` files, which must never make it read past its input:
 * each is placed to end where a page mapped with no access begins, so a
 * read one byte over stops the test. (AddressSanitizer would say the same,
 * and hangs before main on this Mac; the tree builds its tests with
 * UndefinedBehaviorSanitizer only.)
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "keymap.h"

static int passed, failed;

#define CHECK(cond, ...)                                    \
    do {                                                    \
        if (cond) {                                         \
            passed++;                                       \
        } else {                                            \
            failed++;                                       \
            if (failed <= 40) {                             \
                printf("FAIL: ");                           \
                printf(__VA_ARGS__);                        \
                printf("\n");                               \
            }                                               \
        }                                                   \
    } while (0)

enum { LSHIFT = 42, LCTRL = 29, LALT = 56, RALT = 100, CAPS = 58,
       SPACE = 57, ESC = 1, BKSP = 14, LEFT = 105, LMETA = 125 };

static char *slurp(const char *path, size_t *len)
{
    FILE *f = fopen(path, "rb");
    char *buf;
    long n;
    if (f == NULL)
        return NULL;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    buf = malloc((size_t)n + 1);
    if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        free(buf);
        return NULL;
    }
    fclose(f);
    buf[n] = '\0';
    *len = (size_t)n;
    return buf;
}

static void hex(const char *s, char *out)
{
    static const char digits[] = "0123456789abcdef";
    size_t at = 0;
    for (; *s; s++) {
        out[at++] = digits[(unsigned char)*s >> 4];
        out[at++] = digits[(unsigned char)*s & 15];
    }
    out[at] = '\0';
}

/* The code point of a UTF-8 text of one character, up to three bytes. */
static uint32_t point_of(const char *s)
{
    const unsigned char *b = (const unsigned char *)s;

    if (b[0] < 0x80) return b[0];
    if (b[0] < 0xe0) return (b[0] & 0x1fu) << 6 | (b[1] & 0x3fu);
    return (b[0] & 0x0fu) << 12 | (b[1] & 0x3fu) << 6 | (b[2] & 0x3fu);
}

static uint64_t now;

static void press(struct keymap_state *st, const struct keymap *km,
                  unsigned code, struct keymap_event *ev)
{
    keymap_key(st, km, code, true, now, ev);
}

static void release(struct keymap_state *st, const struct keymap *km,
                    unsigned code)
{
    struct keymap_event ev;
    keymap_key(st, km, code, false, now, &ev);
}

/* Hold the modifiers for a level: 1 Shift, 2 AltGr. */
static void hold(struct keymap_state *st, const struct keymap *km,
                 unsigned mods, unsigned level3)
{
    struct keymap_event ev;
    if (mods & 2)
        press(st, km, level3, &ev);
    if (mods & 1)
        press(st, km, LSHIFT, &ev);
}

static void let_go(struct keymap_state *st, const struct keymap *km,
                   unsigned mods, unsigned level3)
{
    if (mods & 1)
        release(st, km, LSHIFT);
    if (mods & 2)
        release(st, km, level3);
}

/* The kit's names, held to xkb's keycodes/evdev. */
static void names(const char *evdev_path)
{
    size_t len;
    char *text = slurp(evdev_path, &len);
    int matched = 0, named = 0;

    CHECK(text != NULL, "read %s", evdev_path);
    if (text == NULL)
        return;
    for (unsigned code = 0; code < KEYMAP_KEYS; code++) {
        const char *name = keymap_key_name(code);
        char want[16];
        char *at;
        if (name == NULL)
            continue;
        named++;
        snprintf(want, sizeof want, "<%s>", name);
        at = strstr(text, want);
        while (at != NULL) {
            int num;
            if (sscanf(at + strlen(want), " = %d", &num) == 1) {
                CHECK(num - 8 == (int)code, "%s is evdev %d in xkb, %u in the kit",
                      name, num - 8, code);
                matched++;
                break;
            }
            at = strstr(at + 1, want);
        }
        CHECK(at != NULL, "keycodes/evdev names %s", name);
        CHECK(keymap_code(name, strlen(name)) == (int)code, "%s both ways", name);
    }
    CHECK(named == 55 && matched == named, "every name of the kit's 55 in xkb: %d of %d",
          matched, named);
    free(text);
}

/* Everything a layout's `.ref` says it types. */
static void layout(const char *dir, const char *name, struct keymap *km)
{
    char path[512];
    size_t len, rlen;
    char *text, *ref, *line, *save = NULL;
    struct keymap_error err;
    struct keymap_state st;
    struct keymap_event ev;
    unsigned level3 = RALT;
    int keys = 0, combos = 0, deads = 0;
    int keys_ok = 0, combos_ok = 0;

    snprintf(path, sizeof path, "%s/%s.keys", dir, name);
    text = slurp(path, &len);
    CHECK(text != NULL, "read %s", path);
    if (text == NULL)
        return;
    CHECK(keymap_parse(text, len, km, &err) == 0, "%s parses: line %u, %s",
          name, err.line, err.message);
    free(text);

    snprintf(path, sizeof path, "%s/%s.ref", dir, name);
    ref = slurp(path, &rlen);
    CHECK(ref != NULL, "read %s", path);
    if (ref == NULL)
        return;

    for (line = strtok_r(ref, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        unsigned code, mods, caps, bcode, bmods;
        char want[64], got[64];

        if (sscanf(line, "level3 %u", &code) == 1) {
            level3 = code;
            CHECK(km->level3 == code, "%s: AltGr is key %u, the kit says %u",
                  name, code, km->level3);
        } else if (sscanf(line, "key %u %u %u %63s", &code, &mods, &caps, want) == 4) {
            keymap_reset(&st);
            if (caps) {
                press(&st, km, CAPS, &ev);
                release(&st, km, CAPS);
            }
            hold(&st, km, mods, level3);
            press(&st, km, code, &ev);
            hex(ev.text, got);
            keys++;
            if (strncmp(want, "dead:", 5) == 0) {
                struct keymap_event sp;
                let_go(&st, km, mods, level3);
                press(&st, km, SPACE, &sp);
                hex(sp.text, got);
                deads++;
                CHECK((ev.flags & KEYMAP_DEADWAIT) && ev.text[0] == '\0' &&
                      strcmp(got, want + 5) == 0,
                      "%s: key %u, modifiers %u, Caps %u: a dead key then Space "
                      "should be %s, is %s", name, code, mods, caps, want + 5, got);
                CHECK(ev.base != 0 && ev.base == point_of(sp.text),
                      "%s: key %u, modifiers %u: the accent waiting should be U+%04X, is U+%04X",
                      name, code, mods, (unsigned)point_of(sp.text), (unsigned)ev.base);
                keys_ok += (ev.flags & KEYMAP_DEADWAIT) && strcmp(got, want + 5) == 0;
            } else if (strcmp(want, "none") == 0) {
                CHECK(ev.text[0] == '\0' && !(ev.flags & KEYMAP_DEADWAIT),
                      "%s: key %u, modifiers %u, Caps %u should type nothing, typed %s",
                      name, code, mods, caps, got);
                keys_ok += ev.text[0] == '\0';
            } else {
                CHECK(strcmp(got, want) == 0,
                      "%s: key %u, modifiers %u, Caps %u should type %s, typed %s",
                      name, code, mods, caps, want, got);
                keys_ok += strcmp(got, want) == 0;
            }
        } else if (sscanf(line, "combine %u %u %u %u %63s", &code, &mods, &bcode,
                          &bmods, want) == 5) {
            keymap_reset(&st);
            hold(&st, km, mods, level3);
            press(&st, km, code, &ev);
            let_go(&st, km, mods, level3);
            hold(&st, km, bmods, level3);
            press(&st, km, bcode, &ev);
            hex(ev.text, got);
            combos++;
            CHECK(strcmp(got, want) == 0,
                  "%s: dead key %u/%u then %u/%u should make %s, made %s",
                  name, code, mods, bcode, bmods, want, got);
            combos_ok += strcmp(got, want) == 0;
        }
    }
    printf("  %s: %s - %d keys typed (%d of them dead), %d of %d as xkb; "
           "%d combinations, %d as Compose\n", name, km->name, keys, deads,
           keys_ok, keys, combos, combos_ok);
    CHECK(keys >= 54 * 2 * 2, "%s: the reference has every key (%d)", name, keys);
    free(ref);
}

static void type(struct keymap_state *st, const struct keymap *km, unsigned code,
                 char *out)
{
    struct keymap_event ev;
    press(st, km, code, &ev);
    release(st, km, code);
    strcat(out, ev.text);
}

/* The five rules (docs/keys.md, *Dead keys*), on Latin American, whose
 * dead acute is AD11, evdev 26. */
static void rules(const struct keymap *latam)
{
    struct keymap_state st;
    struct keymap_event ev;
    char out[64];
    enum { ACUTE = 26, E = 18, X = 45 };

    keymap_reset(&st);
    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    CHECK(out[0] == '\0' && st.dead != 0, "´ alone waits, typing nothing");
    type(&st, latam, E, out);
    CHECK(strcmp(out, "é") == 0, "´ e is é: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, SPACE, out);
    CHECK(strcmp(out, "´") == 0, "´ Space is ´: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, ACUTE, out);
    CHECK(strcmp(out, "´") == 0 && st.dead == 0, "´ ´ is ´: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, X, out);
    CHECK(strcmp(out, "´x") == 0, "´ x is ´x: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, ESC, out);
    type(&st, latam, E, out);
    CHECK(strcmp(out, "\x1b" "e") == 0, "´ Escape is Escape, and nothing waits");

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, BKSP, out);
    type(&st, latam, E, out);
    CHECK(strcmp(out, "\b" "e") == 0, "´ Backspace is Backspace, and nothing waits");

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    type(&st, latam, LEFT, out);
    type(&st, latam, E, out);
    CHECK(strcmp(out, "e") == 0, "´ Left is Left, and nothing waits: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    keymap_cancel(&st);
    type(&st, latam, E, out);
    CHECK(strcmp(out, "e") == 0, "´, a click elsewhere, then e is e: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    press(&st, latam, LSHIFT, &ev);
    type(&st, latam, E, out);
    release(&st, latam, LSHIFT);
    CHECK(strcmp(out, "É") == 0, "´ then Shift and e is É: Shift does not end it: %s", out);

    /* Shift ´ is the diaeresis: ¨ u is ü; another dead key types the first. */
    out[0] = '\0';
    press(&st, latam, LSHIFT, &ev);
    type(&st, latam, ACUTE, out);
    release(&st, latam, LSHIFT);
    type(&st, latam, 22, out);
    CHECK(strcmp(out, "ü") == 0, "¨ u is ü: %s", out);

    out[0] = '\0';
    type(&st, latam, ACUTE, out);
    press(&st, latam, LSHIFT, &ev);
    type(&st, latam, ACUTE, out);
    release(&st, latam, LSHIFT);
    type(&st, latam, 22, out);
    CHECK(strcmp(out, "´ü") == 0, "´ then ¨ then u is ´ü: %s", out);

    /* The line K3 types, on Latin American, by key. */
    {
        static const struct { unsigned code, shift, altgr; } line[] = {
            {13, 0, 0},                               /* ¿ */
            {16, 1, 0}, {22, 0, 0}, {26, 0, 0}, {18, 0, 0}, /* Qué */
            {57, 0, 0},
            {30, 0, 0}, {39, 0, 0}, {24, 0, 0},       /* año */
            {12, 1, 0},                               /* ? */
            {57, 0, 0},
            {13, 1, 0},                               /* ¡ */
            {25, 1, 0}, {23, 0, 0}, {49, 0, 0}, {34, 0, 0},
            {26, 1, 0}, {22, 0, 0}, {23, 0, 0}, {49, 0, 0}, {24, 0, 0}, /* Pingüino */
            {2, 1, 0},                                /* ! */
            {57, 0, 0},
            {86, 0, 0}, {30, 0, 0}, {16, 0, 1}, {48, 0, 0}, /* <a@b */
            {52, 0, 0}, {46, 0, 0}, {24, 0, 0}, {50, 0, 0}, /* .com */
            {86, 1, 0},                               /* > */
            {57, 0, 0},
            {40, 0, 0}, {45, 0, 0}, {43, 0, 0},       /* {x} */
        };
        out[0] = '\0';
        keymap_reset(&st);
        for (size_t i = 0; i < sizeof line / sizeof line[0]; i++) {
            if (line[i].altgr)
                press(&st, latam, RALT, &ev);
            if (line[i].shift)
                press(&st, latam, LSHIFT, &ev);
            type(&st, latam, line[i].code, out);
            if (line[i].shift)
                release(&st, latam, LSHIFT);
            if (line[i].altgr)
                release(&st, latam, RALT);
        }
        CHECK(strcmp(out, "¿Qué año? ¡Pingüino! <a@b.com> {x}") == 0,
              "K3's line by key on Latin American: %s", out);
    }
}

static void chords(const struct keymap *latam, const struct keymap *us)
{
    struct keymap_state st;
    struct keymap_event ev;

    keymap_reset(&st);
    press(&st, latam, LCTRL, &ev);
    CHECK(ev.flags == KEYMAP_DOWN && ev.mods == KEYMAP_CONTROL && ev.text[0] == 0,
          "Control down is an event with no text");
    press(&st, latam, 16, &ev);
    CHECK(ev.text[0] == '\0' && ev.base == 'q' && ev.mods == KEYMAP_CONTROL,
          "Control q types nothing, with q as its base");
    release(&st, latam, LCTRL);

    press(&st, latam, LMETA, &ev);
    press(&st, latam, 26, &ev);
    CHECK(ev.text[0] == '\0' && ev.base == 0xb4 && st.dead == 0 &&
          (ev.mods & KEYMAP_SUPER),
          "Super ´ types nothing, its base the accent, nothing waits");
    release(&st, latam, LMETA);

    keymap_key(&st, latam, 16, false, now, &ev);
    CHECK(ev.flags == 0 && ev.text[0] == '\0' && ev.base == 'q',
          "a release has no text, and its base");

    keymap_reset(&st);
    press(&st, latam, RALT, &ev);
    CHECK(ev.mods == KEYMAP_ALTGR, "Right Alt on Latin American is AltGr");
    press(&st, latam, 16, &ev);
    CHECK(strcmp(ev.text, "@") == 0, "AltGr q is @: %s", ev.text);
    release(&st, latam, RALT);

    keymap_reset(&st);
    press(&st, us, RALT, &ev);
    CHECK(ev.mods == KEYMAP_ALT, "Right Alt on US is Alt");
    press(&st, us, 16, &ev);
    CHECK(ev.text[0] == '\0', "Alt q on US types nothing");
    release(&st, us, RALT);

    keymap_reset(&st);
    press(&st, us, LALT, &ev);
    press(&st, us, LSHIFT, &ev);
    keymap_key(&st, us, LALT, false, now, &ev);
    CHECK(ev.flags == 0 && ev.mods == KEYMAP_SHIFT,
          "Alt let go with Shift held: its event says Shift alone");
    release(&st, us, LSHIFT);
    press(&st, us, LSHIFT, &ev);
    press(&st, us, 54, &ev);
    release(&st, us, LSHIFT);
    press(&st, us, 30, &ev);
    CHECK(strcmp(ev.text, "A") == 0, "one Shift let go while the other is held: still A");

    keymap_reset(&st);
    press(&st, us, 28, &ev);
    CHECK(strcmp(ev.text, "\r") == 0, "Return types a carriage return");
    press(&st, us, 76, &ev);
    CHECK(strcmp(ev.text, "5") == 0, "the keypad's 5 types 5");
    press(&st, us, 59, &ev);
    CHECK(ev.text[0] == '\0' && ev.code == 59, "F1 types nothing and says it is 59");
    CHECK(sizeof(struct keymap_event) == 16, "an event is 16 bytes: %zu",
          sizeof(struct keymap_event));
}

static void repeat(const struct keymap *km)
{
    struct keymap_state st;
    struct keymap_event ev;
    int n;

    keymap_reset(&st);
    keymap_set_repeat(&st, 500, 33);
    now = 1000;
    press(&st, km, 30, &ev);
    now = 1499;
    CHECK(keymap_repeat(&st, km, now, &ev) == 0, "no repeat before 500 ms");
    now = 1500;
    n = keymap_repeat(&st, km, now, &ev);
    CHECK(n == 1 && (ev.flags & KEYMAP_REPEAT) && strcmp(ev.text, "a") == 0,
          "a repeat at 500 ms");
    CHECK(keymap_repeat(&st, km, 1532, &ev) == 0 &&
          keymap_repeat(&st, km, 1533, &ev) == 1, "the next 33 ms after");
    press(&st, km, LSHIFT, &ev);
    keymap_repeat(&st, km, 1566, &ev);
    CHECK(strcmp(ev.text, "A") == 0, "Shift pressed while it repeats: A");
    release(&st, km, LSHIFT);
    CHECK(keymap_repeat(&st, km, 5000, &ev) == 1 &&
          keymap_repeat(&st, km, 5001, &ev) == 0 &&
          keymap_repeat(&st, km, 5033, &ev) == 1,
          "a caller late by seconds gets one repeat, not a burst");
    release(&st, km, 30);
    CHECK(keymap_repeat(&st, km, 9000, &ev) == 0, "released, it stops");

    press(&st, km, 26, &ev);    /* the dead acute */
    CHECK(keymap_repeat(&st, km, 20000, &ev) == 0, "a dead key does not repeat");
    keymap_cancel(&st);
    press(&st, km, LSHIFT, &ev);
    CHECK(keymap_repeat(&st, km, 30000, &ev) == 0, "a modifier does not repeat");
    now = 0;
}

static void handed_over(const struct keymap *latam)
{
    static struct keymap copy;

    CHECK(keymap_check(latam) == 0, "a parsed layout checks");
    copy = *latam;
    copy.sym[30][0] = KEYMAP_DEAD | 31;
    CHECK(keymap_check(&copy) != 0, "a dead key it does not have is refused");
    copy = *latam;
    copy.ncombo = KEYMAP_COMBOS + 1;
    CHECK(keymap_check(&copy) != 0, "too many combinations is refused");
    copy = *latam;
    copy.sym[30][0] = 0xd800;
    CHECK(keymap_check(&copy) != 0, "a surrogate is refused");
    copy = *latam;
    copy.name[KEYMAP_NAME - 1] = 'x';
    CHECK(keymap_check(&copy) != 0, "a name with no end is refused");
    copy = *latam;
    if (copy.ncombo > 1) {
        struct keymap_combo t = copy.combo[0];
        copy.combo[0] = copy.combo[1];
        copy.combo[1] = t;
    }
    CHECK(keymap_check(&copy) != 0, "combinations out of order are refused");
    copy = *latam;
    copy.magic = 0;
    CHECK(keymap_check(&copy) != 0, "no magic, refused");
}

static void refusals(void)
{
    static const struct { const char *text; unsigned line; } bad[] = {
        {"AD01 q Q @\n", 1},                    /* three levels */
        {"name x\nZZZZ a b c d\n", 2},          /* a key the kit has no name for */
        {"AD01 q Q @ x caps9\n", 1},
        {"AD01 q Q @ x caps x\n", 1},
        {"AD01 none none none none\n", 1},
        {"AD01 qq Q @ x\n", 1},                 /* two characters */
        {"AD01 \xc3 Q @ x\n", 1},               /* cut UTF-8 */
        {"AD01 \xc0\xb1 Q @ x\n", 1},           /* overlong */
        {"AD01 U+D800 Q @ x\n", 1},             /* a surrogate */
        {"AD01 U+110000 Q @ x\n", 1},
        {"AD01 q Q @ x\nAD01 q Q @ x\n", 2},    /* set twice */
        {"AD01 dead_acute Q @ x\n", 0},         /* no dead line */
        {"dead dead_acute ´\ncombine dead_acute e é\ncombine dead_acute a á\n", 3},
        {"level3 LVL3\n", 1},
        {"dead dead_acute\n", 1},
        {"combine dead_acute e\n", 1},
        {"level3 RALT extra\n", 1},
        {"name 0123456789012345678901234567890123456789012345678901234567890123\n", 1},
    };
    static struct keymap km;
    struct keymap_error err;

    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        int r = keymap_parse(bad[i].text, strlen(bad[i].text), &km, &err);
        CHECK(r != 0 && err.line == bad[i].line,
              "refused at line %u: \"%.30s\" (%d, line %u: %s)", bad[i].line,
              bad[i].text, r, err.line, err.message);
    }
    CHECK(keymap_parse("", 0, &km, &err) == 0, "an empty file is a layout of nothing");
    CHECK(keymap_parse("# x\r\n\r\nAD01 q Q none none caps\r\n", 31, &km, &err) == 0 &&
          km.sym[16][1] == 'Q' && km.caps[16] == KEYMAP_CAPS12,
          "CR LF line ends: %s", err.message);
}

static uint32_t rng = 0x2545f491;
static uint32_t next(void)
{
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

static void fuzz(const char *dir)
{
    char path[512];
    size_t len;
    char *src;
    static struct keymap km;
    struct keymap_error err;
    int accepted = 0, refused = 0;
    size_t page = (size_t)sysconf(_SC_PAGESIZE), span;
    char *guard;

    snprintf(path, sizeof path, "%s/latam.keys", dir);
    src = slurp(path, &len);
    if (src == NULL)
        return;
    span = (len + page - 1) / page * page + page;
    guard = mmap(NULL, span, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(guard != MAP_FAILED && mprotect(guard + span - page, page, PROT_NONE) == 0,
          "a guard page after the buffer");
    if (guard == MAP_FAILED)
        return;
    for (int i = 0; i < 20000; i++) {
        size_t n = len;
        char *buf;
        int edits = 1 + (int)(next() % 8);

        if (i % 4 == 0)
            n = next() % (len + 1);         /* cut anywhere */
        if (n > span - page)
            n = span - page;
        buf = guard + (span - page) - n;    /* ends at the guard page */
        memcpy(buf, src, n);
        for (int e = 0; e < edits && n > 0; e++) {
            size_t at = next() % n;
            switch (next() % 4) {
            case 0: buf[at] = (char)next(); break;
            case 1: buf[at] = ' '; break;
            case 2: buf[at] = '\n'; break;
            default: buf[at] = (char)(0x80 | (next() & 0x7f)); break;
            }
        }
        /* The buffer is exactly `n` bytes and the next is unmapped. */
        if (keymap_parse(buf, n, &km, &err) == 0) {
            accepted++;
            CHECK(keymap_check(&km) == 0, "an accepted file checks");
        } else {
            refused++;
        }
    }
    munmap(guard, span);
    printf("  fuzz: 20000 mangled files, %d accepted, %d refused, no read past one\n",
           accepted, refused);
    CHECK(refused > 1000, "most mangled files are refused: %d", refused);
    free(src);
}

/*
 * The bytes a key makes (`keymap_bytes`, K2): the strings the kernel's
 * `hal/keys.c` made until Nebula stopped making them, held here to the
 * same table tests.c held the kernel to - so every window that reads
 * `key` sees what it saw before - and then what only a layout can say.
 */
enum { F1 = 59, F10 = 68, F11 = 87, F12 = 88, TAB = 15, RET = 28, UP = 103,
       DOWN = 108, RIGHT = 106, HOME = 102, END = 107, PGUP = 104, PGDN = 109,
       INS = 110, DEL = 111, KP7 = 71, KPENTER = 96, RCTRL = 97 };
enum { S = 1, C = 2, A = 4, W = 8 };    /* Shift, Control, Alt, Super */

static size_t typing(const struct keymap *km, unsigned mods, unsigned code,
                    char *out)
{
    struct keymap_state st;
    struct keymap_bytes_state bs;
    struct keymap_event ev;
    char junk[KEYMAP_BYTES_MAX];
    size_t n;

    keymap_reset(&st);
    memset(&bs, 0, sizeof bs);
    if (mods & S) { keymap_key(&st, km, LSHIFT, true, 0, &ev); (void)keymap_bytes(&bs, km, &ev, junk); }
    if (mods & C) { keymap_key(&st, km, LCTRL, true, 0, &ev); (void)keymap_bytes(&bs, km, &ev, junk); }
    if (mods & A) { keymap_key(&st, km, LALT, true, 0, &ev); (void)keymap_bytes(&bs, km, &ev, junk); }
    if (mods & W) { keymap_key(&st, km, LMETA, true, 0, &ev); (void)keymap_bytes(&bs, km, &ev, junk); }
    keymap_key(&st, km, code, true, 0, &ev);
    n = keymap_bytes(&bs, km, &ev, out);
    out[n] = '\0';
    return n;
}

static void bytes(const struct keymap *us, const struct keymap *latam)
{
    static const struct { unsigned code, mods; const char *want; } cases[] = {
        { UP, 0, "\x1b[A" },          { UP, S, "\x1b[1;2A" },
        { LEFT, C, "\x1b[1;5D" },     { RIGHT, S | C, "\x1b[1;6C" },
        { HOME, 0, "\x1b[H" },        { END, S, "\x1b[1;2F" },
        { PGUP, 0, "\x1b[5~" },       { PGDN, S, "\x1b[6;2~" },
        { DEL, C, "\x1b[3;5~" },      { INS, 0, "\x1b[2~" },
        { F1, 0, "\x1bOP" },          { F1 + 3, S, "\x1b[1;2S" },
        { F1 + 4, 0, "\x1b[15~" },    { F1 + 4, S, "\x1b[15;2~" },
        { F1 + 5, 0, "\x1b[17~" },    { F1 + 6, 0, "\x1b[18~" },
        { F10, 0, "\x1b[21~" },       { F11, 0, "\x1b[23~" },
        { F12, S | C, "\x1b[24;6~" }, { TAB, S, "\x1b[Z" },
        { TAB, C, "\x1b[9;5u" },      { SPACE, C, "\x1b[32;5u" },
        { RET, C, "\x1b[13;5u" },     { RET, S, "\x1b[13;2u" },
        { 53, C, "\x1b[47;5u" },      { 41, S | C, "\x1b[96;6u" },
        { 33, S | C, "\x1b[102;6u" },
        { RIGHT, W, "\x1b[1;9C" },    { LEFT, W, "\x1b[1;9D" },
        { UP, S | W, "\x1b[1;10A" },  { DOWN, W | A, "\x1b[1;11B" },
        { RIGHT, A, "\x1b[1;3C" },    { F12, S | C | W | A, "\x1b[24;16~" },
        /* And what must stay a character stays one. */
        { 30, 0, "a" },               { 30, S, "A" },
        { 30, C, "\x01" },            { 46, C, "\x03" },
        { 23, C, "\x1b[105;5u" },
        { TAB, 0, "\t" },             { SPACE, S, " " },
        { RET, 0, "\n" },             { RET, S | A, "\n" },
        { ESC, 0, "\x1b" },           { BKSP, 0, "\x08" },
        { 2, 0, "1" },                { 2, S, "!" },
        { KP7, 0, "7" },              { KPENTER, 0, "\n" },
        { KP7, C, "" },               { 30, A, "a" },
        /* Super with a character, and Control with Alt. */
        { 46, W, "\x1b[27;9;99~" },   { 2, W | A, "\x1b[27;11;49~" },
        { 20, W | S, "\x1b[27;9;84~" },
        { 23, C | A, "\x1b[27;7;105~" }, { 23, C | A | S, "\x1b[105;8u" },
        /* A modifier alone types nothing. */
        { LSHIFT, 0, "" },            { RCTRL, 0, "" },
    };
    char out[KEYMAP_BYTES_MAX + 1], a[64], b[64];
    struct keymap_state st;
    struct keymap_bytes_state bs;
    struct keymap_event ev;
    size_t n;

    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        (void)typing(us, cases[i].mods, cases[i].code, out);
        hex(out, a);
        hex(cases[i].want, b);
        CHECK(strcmp(out, cases[i].want) == 0,
              "bytes: key %u with %u made %s, not %s", cases[i].code,
              cases[i].mods, a, b);
    }

    /* Super tapped alone is the menu, on its release; used, it is nothing. */
    keymap_reset(&st);
    memset(&bs, 0, sizeof bs);
    keymap_key(&st, us, LMETA, true, 0, &ev);
    CHECK(keymap_bytes(&bs, us, &ev, out) == 0, "bytes: Super down typed");
    keymap_key(&st, us, LMETA, false, 0, &ev);
    n = keymap_bytes(&bs, us, &ev, out);
    out[n] = '\0';
    CHECK(strcmp(out, "\x1b[1;9~") == 0, "bytes: Super tapped was not the menu");
    keymap_key(&st, us, LMETA, true, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    keymap_key(&st, us, 16, true, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    keymap_key(&st, us, 16, false, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    keymap_key(&st, us, LMETA, false, 0, &ev);
    CHECK(keymap_bytes(&bs, us, &ev, out) == 0, "bytes: Super and Q also opened the menu");

    /* A held letter repeats; a held command does not. */
    keymap_reset(&st);
    memset(&bs, 0, sizeof bs);
    keymap_key(&st, us, 30, true, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    CHECK(keymap_repeat(&st, us, 600, &ev) == 1
          && keymap_bytes(&bs, us, &ev, out) == 1 && out[0] == 'a',
          "bytes: a held a did not repeat as a");
    keymap_reset(&st);
    keymap_key(&st, us, LMETA, true, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    keymap_key(&st, us, 16, true, 0, &ev);
    (void)keymap_bytes(&bs, us, &ev, out);
    CHECK(keymap_repeat(&st, us, 600, &ev) == 1
          && keymap_bytes(&bs, us, &ev, out) == 0,
          "bytes: Super and Q held repeated");

    /* What only a layout can say: the < > key, ñ in UTF-8, a dead key. */
    (void)typing(us, 0, 86, out);
    CHECK(strcmp(out, "<") == 0, "bytes: the key beside Left Shift typed nothing on us");
    (void)typing(latam, 0, 39, out);
    CHECK(strcmp(out, "\xc3\xb1") == 0, "bytes: latam's n with a tilde was not UTF-8");
    keymap_reset(&st);
    memset(&bs, 0, sizeof bs);
    keymap_key(&st, latam, 26, true, 0, &ev);          /* dead acute */
    CHECK(keymap_bytes(&bs, latam, &ev, out) == 0, "bytes: a waiting dead key typed");
    keymap_key(&st, latam, 26, false, 0, &ev);
    keymap_key(&st, latam, 18, true, 0, &ev);          /* e */
    n = keymap_bytes(&bs, latam, &ev, out);
    out[n] = '\0';
    CHECK(strcmp(out, "\xc3\xa9") == 0, "bytes: dead acute and e did not make e acute");
    (void)typing(latam, C, 39, out);
    CHECK(strcmp(out, "\x1b[241;5u") == 0, "bytes: Control and n tilde was not CSI u");

    /* Super and the key left of 1 is one chord, whatever it prints (K5). */
    (void)typing(latam, W, 41, out);
    CHECK(strcmp(out, "\x1b[27;9;96~") == 0, "bytes: Super and latam's | key was not Super+º");
    (void)typing(us, W, 41, out);
    CHECK(strcmp(out, "\x1b[27;9;96~") == 0, "bytes: Super and us's ` key was not Super+º");
}

int main(int argc, char **argv)
{
    static struct keymap maps[8];

    if (argc < 4) {
        printf("usage: test_keymap EVDEV DIR LAYOUT...\n");
        return 2;
    }
    names(argv[1]);
    for (int i = 3; i < argc && i - 3 < 8; i++)
        layout(argv[2], argv[i], &maps[i - 3]);

    /* The checks below need latam first and us third, as `make` passes them. */
    if (argc >= 6) {
        rules(&maps[0]);
        chords(&maps[0], &maps[2]);
        repeat(&maps[0]);
        handed_over(&maps[0]);
        bytes(&maps[2], &maps[0]);
    }
    refusals();
    fuzz(argv[2]);

    if (failed) {
        printf("FAIL: %d of %d checks on the Keymap Kit\n", failed, passed + failed);
        return 1;
    }
    printf("PASS: %d checks on the Keymap Kit (four layouts typed at four levels, "
           "Caps off and on, every combination, the dead keys' rules, repeat, "
           "the bytes each key makes, the parser fuzzed)\n", passed);
    return 0;
}
