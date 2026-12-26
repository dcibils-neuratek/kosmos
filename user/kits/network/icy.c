/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Separates a radio station's sound from the names it sends inside it.
 * The text comes from a stranger: every copy is bounded by its buffer.
 */

#include <string.h>

#include "icy.h"

void icy_begin(struct icy *s, size_t every)
{
    memset(s, 0, sizeof(*s));
    s->every = s->sound_left = every;
}

/* The length of the UTF-8 character at `p`, or 0 when it is not one. */
static size_t utf8_length(const uint8_t *p, size_t n)
{
    size_t len = p[0] < 0x80 ? 1 : p[0] >= 0xC2 && p[0] < 0xE0 ? 2
               : (p[0] & 0xF0) == 0xE0 ? 3 : p[0] >= 0xF0 && p[0] < 0xF5 ? 4 : 0;

    if (len == 0 || len > n) return 0;

    for (size_t i = 1; i < len; i++) {
        if ((p[i] & 0xC0) != 0x80) return 0;
    }

    if ((p[0] == 0xE0 && p[1] < 0xA0) || (p[0] == 0xED && p[1] >= 0xA0)
        || (p[0] == 0xF0 && p[1] < 0x90) || (p[0] == 0xF4 && p[1] >= 0x90)) {
        return 0;
    }

    return len;
}

static int is_utf8(const uint8_t *p, size_t n)
{
    for (size_t len; n > 0; p += len, n -= len) {
        if ((len = utf8_length(p, n)) == 0) return 0;
    }

    return 1;
}

/* Keeps a title. One that is not UTF-8 is read as Latin-1, which older
 * stations send. Control characters become spaces. */
static void keep_title(struct icy *s, const uint8_t *p, size_t n)
{
    int utf8 = is_utf8(p, n);
    size_t out = 0;

    for (size_t i = 0; i < n;) {
        size_t len = utf8 ? utf8_length(p + i, n - i) : 1;
        size_t need = !utf8 && p[i] >= 0x80 ? 2 : len;

        if (out + need >= sizeof(s->title)) break;

        if (need != len) {
            s->title[out] = (char)(0xC0 | p[i] >> 6);
            s->title[out + 1] = (char)(0x80 | (p[i] & 0x3F));
        } else if (len == 1) {
            s->title[out] = p[i] < 0x20 || p[i] == 0x7F ? ' ' : (char)p[i];
        } else {
            memcpy(s->title + out, p + i, len);
        }

        out += need;
        i += len;
    }

    s->title[out] = '\0';
    s->titles++;
}

/* Finds StreamTitle in a whole text. Its value ends at the first quote with
 * a semicolon after it, since a title may hold a quote of its own. */
static void read_text(struct icy *s)
{
    static const char name[] = "StreamTitle='";
    const char *from, *to;

    s->text[s->text_len] = '\0';

    if ((from = strstr(s->text, name)) == NULL) return;

    from += sizeof(name) - 1;

    if ((to = strstr(from, "';")) == NULL && (to = strrchr(from, '\'')) == NULL) return;

    keep_title(s, (const uint8_t *)from, (size_t)(to - from));
}

size_t icy_take(struct icy *s, const uint8_t *in, size_t n, uint8_t *out)
{
    size_t sound = 0;

    if (s->every == 0) {
        memcpy(out, in, n);
        return n;
    }

    while (n > 0) {
        size_t some;

        if (s->text_left > 0) {
            some = n < s->text_left ? n : s->text_left;
            memcpy(s->text + s->text_len, in, some);
            s->text_len += some;

            if ((s->text_left -= some) == 0) {
                read_text(s);
                s->sound_left = s->every;
            }
        } else if (s->sound_left > 0) {
            some = n < s->sound_left ? n : s->sound_left;
            memcpy(out + sound, in, some);
            sound += some;
            s->sound_left -= some;
        } else {
            some = 1;
            s->text_left = (size_t)in[0] * 16;
            s->text_len = 0;

            if (s->text_left == 0) s->sound_left = s->every;
        }

        in += some;
        n -= some;
    }

    return sound;
}
