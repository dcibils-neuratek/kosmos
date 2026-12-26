/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The names inside a radio station's sound (`user/kits/network/icy.c`): the
 * sound comes out whole however the stream is cut, and the titles are read.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "icy.h"

#define EVERY 100

static int fails, checks;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        fails++;
        printf("FAIL: %s\n", what);
    }
}

static uint8_t stream[400000], sound[200000], heard[400000];
static size_t stream_n, sound_n;

/* `EVERY` bytes of sound and a text after them; NULL sends an empty one. */
static void send_block(const char *text)
{
    size_t len = text ? strlen(text) : 0, sixteens = (len + 15) / 16;

    for (int i = 0; i < EVERY; i++) {
        stream[stream_n++] = sound[sound_n] = (uint8_t)(sound_n * 7 + 3);
        sound_n++;
    }

    stream[stream_n++] = (uint8_t)sixteens;
    memset(stream + stream_n, 0, sixteens * 16);
    if (text) memcpy(stream + stream_n, text, len);
    stream_n += sixteens * 16;
}

/* The stream taken in pieces of `piece` bytes, or of random sizes for 0. */
static void take(struct icy *s, size_t piece)
{
    size_t got = 0;

    icy_begin(s, EVERY);

    for (size_t at = 0; at < stream_n;) {
        size_t n = piece ? piece : (size_t)(rand() % 300) + 1;

        if (n > stream_n - at) n = stream_n - at;
        got += icy_take(s, stream + at, n, heard + got);
        at += n;
    }

    check(got == sound_n && memcmp(heard, sound, sound_n) == 0, "the sound came out changed");
}

static const char *title_of(const char *text)
{
    static struct icy s;

    stream_n = sound_n = 0;
    send_block(text);
    take(&s, 0);
    return s.title;
}

int main(void)
{
    struct icy s;
    char long_text[ICY_TEXT_MAX + 1];
    static const size_t pieces[] = { 1, 2, 7, 99, 100, 101, 117, 4096, 0 };

    for (size_t i = 0; i < sizeof(pieces) / sizeof(pieces[0]); i++) {
        stream_n = sound_n = 0;
        send_block("StreamTitle='First - One';StreamUrl='http://x/';");
        send_block(NULL);
        send_block("StreamTitle='Second - It's Two';");
        send_block(NULL);
        take(&s, pieces[i]);
        check(strcmp(s.title, "Second - It's Two") == 0, "the last title was not read");
        check(s.titles == 2, "two titles were not counted");
    }

    check(strcmp(title_of("StreamTitle='';"), "") == 0, "an empty title was not empty");
    check(strcmp(title_of("StreamTitle='Caf\xC3\xA9';"), "Caf\xC3\xA9") == 0, "UTF-8 was changed");
    check(strcmp(title_of("StreamTitle='Caf\xE9';"), "Caf\xC3\xA9") == 0, "Latin-1 was not read");
    check(strcmp(title_of("StreamTitle='a\nb\x01';"), "a b ") == 0, "control characters were kept");
    check(strcmp(title_of("StreamTitle='no semicolon'"), "no semicolon") == 0, "a bare end was refused");
    check(strcmp(title_of("StreamTitle='never ended"), "") == 0, "a title with no end was taken");
    check(strcmp(title_of("StreamUrl='http://x/';"), "") == 0, "a text with no title gave one");

    /* The longest text, in Latin-1, where each character grows to two bytes. */
    memset(long_text, 0xE9, ICY_TEXT_MAX);
    memcpy(long_text, "StreamTitle='", 13);
    memcpy(long_text + ICY_TEXT_MAX - 2, "';", 2);
    long_text[ICY_TEXT_MAX] = '\0';
    check(strlen(title_of(long_text)) == ICY_TITLE_MAX - 2, "a long title was not cut to fit");

    /* No texts asked for: every byte is sound. */
    icy_begin(&s, 0);
    check(icy_take(&s, stream, 1000, heard) == 1000 && memcmp(heard, stream, 1000) == 0,
          "a stream with no texts was changed");

    /* Noise, for the sanitiser. */
    for (int round = 0; round < 300; round++) {
        size_t got = 0;

        for (size_t i = 0; i < 20000; i++) stream[i] = (uint8_t)rand();
        icy_begin(&s, (size_t)(rand() % 500) + 1);
        for (size_t at = 0; at < 20000; at += 500) got += icy_take(&s, stream + at, 500, heard + got);
        check(got <= 20000 && strlen(s.title) < ICY_TITLE_MAX, "noise overran");
    }

    printf("%s: icy - %d checks, %d failed\n", fails ? "FAIL" : "PASS", checks, fails);
    return fails != 0;
}
