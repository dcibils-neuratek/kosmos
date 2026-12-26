/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The names a radio station sends inside its sound (`icy.c`). After every
 * `every` bytes of sound comes one byte, a length in sixteens, and that many
 * bytes of text such as StreamTitle='Artist - Song';
 */

#ifndef KOSMOS_ICY_H
#define KOSMOS_ICY_H

#include <stddef.h>
#include <stdint.h>

#define ICY_TEXT_MAX  (255 * 16)
#define ICY_TITLE_MAX 512

struct icy {
    size_t   every;                 /* sound between two texts; 0: no texts */
    size_t   sound_left;
    size_t   text_left, text_len;
    unsigned titles;                /* how many times the title was sent */
    char     title[ICY_TITLE_MAX];  /* UTF-8, ended by a zero */
    char     text[ICY_TEXT_MAX + 1];
};

/* Ready for a stream with a text after every `every` bytes of sound. */
void icy_begin(struct icy *s, size_t every);

/* Takes `n` bytes of the stream and writes the sound among them at `out`,
 * which holds at least `n`. Returns how many bytes of sound that was. */
size_t icy_take(struct icy *s, const uint8_t *in, size_t n, uint8_t *out);

#endif
