/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SPELL_H
#define KOSMOS_SPELL_H

/*
 * **The Spelling Kit's arithmetic** (`docs/office.md` O3): is a word in a
 * language, which words of a paragraph are not, and what was probably
 * meant.
 *
 * A language is a word graph `tools/dic2kd.py` made at build time from
 * Hunspell's dictionaries, every form the affix rules make written out and
 * packed into a DAWG, words that share an ending sharing its nodes. The kit
 * reads it **where it lies**: `spell_open` is handed the bytes, checks
 * them once, and keeps a pointer. In the system those bytes are the
 * image's read-only copy (`spell_kosmos.c`), so every process checking
 * spelling shares one set of pages, and nothing is copied or allocated.
 *
 * **The file**, all integers little-endian:
 *
 *   offset  size
 *    0       4    magic "KD01"
 *    4       4    edge count E, edge 0 included (it is unused)
 *    8       4    root: the index of the root node's first edge
 *   12       4    how many word forms the graph holds
 *   16       4    alphabet size A, 1..255
 *   20      12    the language tag, NUL-padded ("en-US", "es")
 *   32      4*A   the alphabet: code points, ascending; symbol s (1..A)
 *                 is alphabet[s - 1]
 *   32+4A   4*E   the edges, one 32-bit word each:
 *                   bits  0-7   symbol, 1..A
 *                   bit   8     LAST: the last edge of its node
 *                   bit   9     END: a word ends after this edge
 *                   bit  10     NOSUGGEST: accepted, never offered
 *                   bits 11-31  first edge of the node it leads to, or 0
 *
 * A node is a run of edges in ascending symbol order ending with a LAST.
 *
 * **What counts as a word** in a paragraph: letters (Latin, with every
 * accent Latin-1 and Latin Extended-A and -B have, Greek and Cyrillic),
 * with an apostrophe (' or U+2019) between two letters kept inside it, and
 * a hyphen between two letters joining two words into one compound. A run
 * holding a digit is not checked (1st, MP3, 2026). A compound is accepted
 * whole if the graph has it, or else each part is checked on its own and
 * the parts that are wrong are reported.
 *
 * **Case**: a word is accepted as written; one whose first letter alone is
 * capital (a sentence's first word) also as its lower-case form; one in
 * capitals throughout also as its lower-case or capitalised form - so
 * "Walked", "WALKED" and "PARIS" are right, and "paris" and "wAlked" are
 * not.
 *
 * Text is UTF-8. A byte that does not start a valid character ends a word
 * and is never part of one, so malformed input is read safely.
 */

#include <stddef.h>
#include <stdint.h>

#define SPELL_MAX_WORD   64u     /* characters; a longer run is misspelled */
#define SPELL_MAX_SUGGEST 16u
#define SPELL_TAG_MAX    12u

/* `spell_open`'s answers. */
#define SPELL_OK          0
#define SPELL_ESHORT     -1      /* fewer bytes than the header says */
#define SPELL_EMAGIC     -2      /* not a word graph, or another version */
#define SPELL_EBROKEN    -3      /* an edge points outside, or a node never ends */

struct spell_dict {
    const uint8_t *alphabet;     /* A little-endian code points */
    const uint8_t *edges;        /* E little-endian edges */
    uint32_t       nalpha;
    uint32_t       nedges;
    uint32_t       root;
    uint32_t       words;
    char           tag[SPELL_TAG_MAX + 1];
};

/* A word of a paragraph that is not in the graph: its first byte (from 0)
 * and its length in bytes. */
struct spell_span {
    size_t at;
    size_t len;
};

struct spell_suggestion {
    char     word[SPELL_MAX_WORD * 4 + 1];   /* UTF-8, NUL-terminated */
    unsigned cost;               /* what its edits cost, 0 to 4 */
};

/* Read a graph where it lies. Every edge is checked once here, so that
 * nothing after can walk outside `bytes`; they must outlive `d`. */
int spell_open(struct spell_dict *d, const void *bytes, size_t length);

/* Whether `word` (UTF-8, `len` bytes, one word) is right, by the rules of
 * case above. A word holding a digit is right: it is not checked. */
int spell_check(const struct spell_dict *d, const char *word, size_t len);

/* Each word of `text` that is not right, in order, handed to `found`;
 * returns how many there were. */
typedef void (*spell_found_fn)(void *ctx, const struct spell_span *span);
size_t spell_words(const struct spell_dict *d, const char *text, size_t len,
                   spell_found_fn found, void *ctx);

/*
 * Up to `max` words within two edits of `word`, nearest first. An edit is
 * a letter added, dropped, changed, or swapped with its neighbour. Adding,
 * dropping or changing costs 2; what one slip of a finger makes costs 1:
 * two neighbours swapped (caminadno, caminando), a doubled letter typed
 * once or a letter typed twice (ocurred, occurred), a letter changed for
 * one beside it on the keyboard, or for the same letter with or without an
 * accent (cancion, canción), or a small letter typed for a capital (paris,
 * Paris); a capital typed for a small letter costs nothing. A suggestion
 * costs at most 4 - two edits, or more of the cheap ones.
 *
 * Ties go to the typed letters rearranged or accented (teh: the before
 * ten; exito: éxito before edito), then to the word as long as the one
 * typed, then to one with the same first letter, then to the order of the
 * alphabet. A word marked NOSUGGEST is never offered. A capitalised word
 * gets capitalised suggestions and a word in capitals gets them in
 * capitals. Returns how many were written.
 */
size_t spell_suggest(const struct spell_dict *d, const char *word, size_t len,
                     struct spell_suggestion *out, size_t max);

#endif /* KOSMOS_SPELL_H */
