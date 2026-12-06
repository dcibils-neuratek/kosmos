/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * HFS+'s bytes, a field at a time (`user/servers/hfsplus_decode.c`,
 * `docs/hfsplus.md` H1): names in and out, the HFS wrapper's offset, and
 * the headers and nodes the reader must refuse. `tools/test_hfsplus.py`
 * holds the same code to volumes this Mac made; this asks what those
 * volumes never show - a lone surrogate, a name that will not fit, a node
 * whose offsets point outside it.
 */
#include <stdio.h>
#include <string.h>

#include "../user/servers/hfsplus_decode.h"

static int checks, failures;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

/* A name as UTF-16BE, from code units. */
static unsigned be(uint8_t *out, const uint16_t *units, unsigned n)
{
    unsigned i;

    for (i = 0; i < n; i++) {
        out[2 * i] = (uint8_t)(units[i] >> 8);
        out[2 * i + 1] = (uint8_t)units[i];
    }

    return n;
}

static void name_is(const uint16_t *units, unsigned n, const char *want, const char *what)
{
    uint8_t raw[600];
    char out[HFSPLUS_NAME_BYTES];

    be(raw, units, n);
    hfsplus_name_utf8(raw, n, out, sizeof(out));
    check(strcmp(out, want) == 0, what);
}

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v;
}

static void put16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v;
}

static void names(void)
{
    static const uint16_t cafe[] = { 'C', 'a', 'f', 'e', 0x0301 };
    static const uint16_t vietnamese[] = { 'V', 'i', 'e', 0x0302, 0x0301, 't' };
    static const uint16_t slash[] = { 'a', '/', 'b' };
    static const uint16_t sun[] = { 0xD83C, 0xDF05 };
    static const uint16_t lone[] = { 'x', 0xD83C, 'y' };
    static const uint16_t mark_first[] = { 0x0301, 'a' };
    static const uint16_t greek[] = { 0x03B1, 0x0301 };
    uint8_t raw[600];
    char small[5];

    name_is(cafe, 5, "Caf\xc3\xa9", "e and a combining acute make one é");
    name_is(vietnamese, 6, "Vi\xe1\xba\xbft",
            "e, circumflex and acute make ế, two marks composed in turn");
    name_is(slash, 3, "a:b", "a '/' in a Mac name is shown as ':'");
    name_is(sun, 2, "\xf0\x9f\x8c\x85", "a surrogate pair is one character");
    name_is(lone, 3, "x\xef\xbf\xbdy", "a lone high surrogate is U+FFFD");
    name_is(mark_first, 2, "\xcc\x81" "a", "a mark with nothing before it stays a mark");
    name_is(greek, 2, "\xce\xac", "Greek alpha and acute compose");

    /* Cut at a character's edge, never inside one. */
    be(raw, cafe, 5);
    hfsplus_name_utf8(raw, 5, small, sizeof(small));
    check(strcmp(small, "Caf") == 0, "a name cut to fit stops before é rather than in it");

    check(hfsplus_name_same("Música", "MÚSICA", true), "folded, Ú is ú");
    check(!hfsplus_name_same("Música", "MÚSICA", false), "exact, Ú is not ú");
    check(hfsplus_name_same("ΑΒΓ", "αβγ", true), "Greek folds");
    check(hfsplus_name_same("Привет", "ПРИВЕТ", true), "Cyrillic folds");
    check(!hfsplus_name_same("a", "ab", true), "a prefix is not the name");
    check(!hfsplus_name_same("a\xff", "a\xfe", true), "two broken bytes are not the same");
}

static void wrapper(void)
{
    uint8_t mdb[512];
    uint64_t at = 0;

    memset(mdb, 0, sizeof(mdb));
    put16(mdb, 0x4244);                 /* "BD" */
    put32(mdb + 20, 4096);              /* drAlBlkSiz */
    put16(mdb + 28, 6);                 /* drAlBlSt, in sectors */
    put16(mdb + 124, 0x482B);           /* drEmbedSigWord "H+" */
    put16(mdb + 126, 10);               /* drEmbedExtent.startBlock */
    check(hfsplus_wrapped_at(mdb, &at) && at == 6u * 512u + 10u * 4096u,
          "the wrapped volume starts at drAlBlSt sectors plus its first block");

    put16(mdb + 124, 0);
    check(!hfsplus_wrapped_at(mdb, &at), "plain HFS, nothing wrapped, is not a wrapper");
    put16(mdb + 124, 0x482B);
    put32(mdb + 20, 1000);
    check(!hfsplus_wrapped_at(mdb, &at), "a block that is not whole sectors is refused");
}

static void header(void)
{
    uint8_t h[512];
    struct hfsplus_volume v;
    const char *why = NULL;

    memset(h, 0, sizeof(h));
    put16(h, 0x482B);
    put16(h + 2, 4);
    put32(h + 4, 0x2100);               /* journaled, unmounted cleanly */
    put32(h + 40, 4096);
    put32(h + 44, 1000);
    put32(h + 48, 400);
    put32(h + 272, 0); put32(h + 276, 4096 * 4);   /* catalog logicalSize */
    put32(h + 272 + 16, 10); put32(h + 272 + 20, 4);
    check(hfsplus_volume_from(h, &v, &why) && v.journaled && v.clean && !v.hfsx
          && v.block_size == 4096 && v.free_blocks == 400,
          "a plain HFS+ header reads");

    put16(h + 2, 5);
    check(!hfsplus_volume_from(h, &v, &why), "H+ with HFSX's version 5 is refused");
    put16(h, 0x4858);
    check(hfsplus_volume_from(h, &v, &why) && v.hfsx, "HX with version 5 is HFSX");
    put32(h + 40, 3000);
    check(!hfsplus_volume_from(h, &v, &why), "a block size not a power of two is refused");
    put32(h + 40, 4096);
    put32(h + 48, 2000);
    check(!hfsplus_volume_from(h, &v, &why), "more free blocks than blocks is refused");
    put32(h + 48, 400);
    put32(h + 272 + 20, 0);
    check(!hfsplus_volume_from(h, &v, &why), "a volume with no catalog is refused");
}

static void nodes(void)
{
    uint8_t n[512];
    struct hfsplus_node nd;
    const uint8_t *at;
    unsigned length;

    memset(n, 0, sizeof(n));
    n[8] = 0xFF;                        /* a leaf */
    put16(n + 10, 2);
    put16(n + 510, 14);                 /* record 0 */
    put16(n + 508, 40);                 /* record 1 */
    put16(n + 506, 60);                 /* free space */
    check(hfsplus_node_from(n, 512, &nd) && nd.kind == HFSPLUS_NODE_LEAF && nd.records == 2,
          "a leaf's descriptor reads");
    check(hfsplus_record(n, 512, 1, &at, &length) && at == n + 40 && length == 20,
          "a record's place and length come from the offsets at the node's end");
    check(!hfsplus_record(n, 512, 2, &at, &length), "a record past the count is refused");

    put16(n + 508, 600);
    check(!hfsplus_record(n, 512, 0, &at, &length) && !hfsplus_record(n, 512, 1, &at, &length),
          "offsets pointing outside the node are refused");
    put16(n + 508, 10);
    check(!hfsplus_record(n, 512, 0, &at, &length), "a record before its predecessor is refused");

    put16(n + 10, 300);
    check(!hfsplus_node_from(n, 512, &nd), "more records than the node has room for");
    n[8] = 7;
    put16(n + 10, 1);
    check(!hfsplus_node_from(n, 512, &nd), "a node kind that does not exist");
}

int main(void)
{
    names();
    wrapper();
    header();
    nodes();

    if (failures) {
        printf("FAIL: %d of %d checks on HFS+'s bytes\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on HFS+'s bytes\n", checks);
    return 0;
}
