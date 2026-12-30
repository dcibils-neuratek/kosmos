/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* Which of the two Kosmoses on a stick to start: see `choice.h`. */
#include "choice.h"

#include "sums.h"

/* "KOSCHOIC", as the little-endian word its eight bytes make. */
#define CHOICE_MAGIC    0x43494f4843534f4bull

/* Where each field is in a record; the check covers all before it. */
#define AT_MAGIC        0u
#define AT_SEQUENCE     8u
#define AT_GOOD         12u
#define AT_TRYING       13u
#define AT_TRIED        14u
#define AT_BEGUN        15u     /* the place, and how many times above it */
#define AT_SIZES        16u
#define AT_CHECK        32u

static void put(uint8_t *p, uint64_t v, unsigned bytes)
{
    while (bytes-- > 0) {
        *p++ = (uint8_t)v;
        v >>= 8;
    }
}

static uint64_t get(const uint8_t *p, unsigned bytes)
{
    uint64_t v = 0;

    while (bytes-- > 0) {
        v = (v << 8) | p[bytes];
    }

    return v;
}

/* One sector's record. False when it is torn, or says what cannot be. */
static bool read_one(const uint8_t *s, struct choice *out)
{
    if (get(s + AT_MAGIC, 8) != CHOICE_MAGIC
        || get(s + AT_CHECK, 8) != sums_fnv(s, AT_CHECK)) {
        return false;
    }

    out->sequence = (uint32_t)get(s + AT_SEQUENCE, 4);
    out->good = s[AT_GOOD];
    out->trying = s[AT_TRYING];
    out->tried = s[AT_TRIED] != 0;
    out->begun = s[AT_BEGUN] & 15u;
    out->begins = s[AT_BEGUN] >> 4;
    out->size[0] = get(s + AT_SIZES, 8);
    out->size[1] = get(s + AT_SIZES + 8, 8);

    return (out->good == 1 || out->good == 2) && out->trying <= 2
           && out->trying != out->good && out->size[out->good - 1] != 0
           && (out->trying == 0 || out->size[out->trying - 1] != 0);
}

bool choice_read(const uint8_t *file, size_t bytes, struct choice *out)
{
    struct choice a, b;
    bool first, second;

    if (bytes < CHOICE_BYTES) {
        return false;
    }

    first = read_one(file, &a);
    second = read_one(file + CHOICE_SECTOR, &b);

    if (!first && !second) {
        return false;
    }

    /* Compared as a difference, so the count may wrap. */
    *out = !second || (first && (int32_t)(a.sequence - b.sequence) > 0) ? a : b;
    return true;
}

unsigned choice_write(struct choice *c, uint8_t sector[CHOICE_SECTOR])
{
    unsigned i;

    c->sequence++;

    for (i = 0; i < CHOICE_SECTOR; i++) {
        sector[i] = 0;
    }

    put(sector + AT_MAGIC, CHOICE_MAGIC, 8);
    put(sector + AT_SEQUENCE, c->sequence, 4);
    sector[AT_GOOD] = c->good;
    sector[AT_TRYING] = c->trying;
    sector[AT_TRIED] = c->tried;
    sector[AT_BEGUN] = (uint8_t)(c->begun | c->begins << 4);
    put(sector + AT_SIZES, c->size[0], 8);
    put(sector + AT_SIZES + 8, c->size[1], 8);
    put(sector + AT_CHECK, sums_fnv(sector, AT_CHECK), 8);

    return c->sequence & 1u;
}

unsigned choice_start(struct choice *c, bool *changed)
{
    *changed = c->trying != 0 && !c->tried;

    if (!*changed) {
        return c->good;
    }

    c->tried = true;
    return c->trying;
}

bool choice_begin(struct choice *c, unsigned place, bool *careful)
{
    uint8_t before = c->begun == place ? c->begins : 0;

    *careful = before == 1;

    if (before == 3) {
        return false;
    }

    c->begun = (uint8_t)place;
    c->begins = before + 1;
    return true;
}

bool choice_finished(struct choice *c)
{
    if (c->begun == 0) {
        return false;
    }

    c->begun = 0;
    c->begins = 0;
    return true;
}

unsigned choice_spare(const struct choice *c)
{
    return 3u - c->good;
}

void choice_offer(struct choice *c, uint64_t size)
{
    c->trying = (uint8_t)choice_spare(c);
    c->tried = false;
    c->size[c->trying - 1] = size;
}

void choice_keep(struct choice *c, unsigned place)
{
    c->good = (uint8_t)place;
    c->trying = 0;
    c->tried = false;
}
