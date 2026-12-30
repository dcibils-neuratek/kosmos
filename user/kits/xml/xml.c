/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The XML Kit's core: expat's events, names resolved to the caller's
 * prefixes and text joined between tags (`xml.h` says what and why).
 */

#include <stdlib.h>
#include <string.h>

#include "expat.h"
#include "xml.h"

#ifndef __APPLE__
#include "kosmos.h"
#endif

/* What expat puts between a namespace's URI and the local name. A URI
 * cannot hold a control character, so it cannot be mistaken for one. */
#define SEP '\x1f'

#define XML_NS_URI "http://www.w3.org/XML/1998/namespace"

/* A buffer that grows. */
struct buf {
    char  *bytes;
    size_t len, cap;
};

struct parse {
    XML_Parser                    parser;
    const struct xml_kit_handler *h;
    const struct xml_kit_ns      *ns;
    size_t                        nns;
    size_t                        last;     /* the prefix that matched last */
    struct buf                    text;     /* text since the last tag */
    struct buf                    names;    /* resolved names, one element's */
    const char                  **attrs;
    size_t                       *lens;
    size_t                        attr_cap;
    int                           result;
};

static int room(struct buf *b, size_t more)
{
    char  *grown;
    size_t cap = b->cap ? b->cap : 256;

    if (b->len + more <= b->cap) {
        return 1;
    }
    while (cap < b->len + more) {
        cap *= 2;
    }
    grown = realloc(b->bytes, cap);
    if (grown == NULL) {
        return 0;
    }
    b->bytes = grown;
    b->cap = cap;
    return 1;
}

static int put(struct buf *b, const char *s, size_t n)
{
    if (!room(b, n)) {
        return 0;
    }
    memcpy(b->bytes + b->len, s, n);
    b->len += n;
    return 1;
}

/* A failure inside a handler: remembered, and the parse stopped. */
static void stop(struct parse *ps, int why)
{
    if (ps->result == XML_KIT_OK) {
        ps->result = why;
    }
    XML_StopParser(ps->parser, XML_FALSE);
}

/*
 * `name` as expat gave it - `uri SEP local`, or `local` - appended to
 * `out` in the caller's spelling, NUL-terminated. False when out of room.
 */
static int resolve(struct parse *ps, struct buf *out, const char *name)
{
    const char *sep = strchr(name, SEP);
    size_t      ulen, i, k;

    if (sep == NULL) {
        return put(out, name, strlen(name) + 1);
    }

    ulen = (size_t)(sep - name);

    for (k = 0; k < ps->nns; k++) {
        /* The last match first: a vocabulary's names come in runs. */
        i = (ps->last + k) % ps->nns;
        if (ps->ns[i].uri_len == ulen && memcmp(ps->ns[i].uri, name, ulen) == 0) {
            ps->last = i;
            return put(out, ps->ns[i].prefix, ps->ns[i].prefix_len) &&
                   put(out, ":", 1) && put(out, sep + 1, strlen(sep + 1) + 1);
        }
    }

    if (ulen == sizeof XML_NS_URI - 1 && memcmp(name, XML_NS_URI, ulen) == 0) {
        return put(out, "xml:", 4) && put(out, sep + 1, strlen(sep + 1) + 1);
    }

    return put(out, "{", 1) && put(out, name, ulen) && put(out, "}", 1) &&
           put(out, sep + 1, strlen(sep + 1) + 1);
}

/* The text gathered since the last tag, handed over in one call. */
static int flush(struct parse *ps)
{
    int r = 0;

    if (ps->text.len == 0) {
        return 1;
    }
    if (ps->h->text != NULL) {
        r = ps->h->text(ps->h->ud, ps->text.bytes, ps->text.len);
    }
    ps->text.len = 0;
    if (r != 0) {
        stop(ps, XML_KIT_STOPPED);
        return 0;
    }
    return 1;
}

static void XMLCALL on_text(void *ud, const XML_Char *s, int len)
{
    struct parse *ps = ud;

    /* expat may report an event or two after a stop: none reach the caller. */
    if (ps->result != XML_KIT_OK) {
        return;
    }
    if (ps->h->text != NULL && len > 0 && !put(&ps->text, s, (size_t)len)) {
        stop(ps, XML_KIT_MEMORY);
    }
}

static void XMLCALL on_open(void *ud, const XML_Char *name, const XML_Char **atts)
{
    struct parse *ps = ud;
    size_t        n = 0, i, at, *offs;

    if (ps->result != XML_KIT_OK || !flush(ps) || ps->h->open == NULL) {
        return;
    }

    while (atts[2 * n] != NULL) {
        n++;
    }

    if (n > ps->attr_cap) {
        const char **a = realloc(ps->attrs, 2 * n * sizeof *a);
        size_t      *l;

        if (a == NULL) {
            stop(ps, XML_KIT_MEMORY);
            return;
        }
        ps->attrs = a;
        l = realloc(ps->lens, 2 * n * sizeof *l);
        if (l == NULL) {
            stop(ps, XML_KIT_MEMORY);
            return;
        }
        ps->lens = l;
        ps->attr_cap = n;
    }

    /*
     * The element's name and its attributes' names resolved into one
     * buffer, by offset - the buffer may move as it grows - and only then
     * made pointers. `lens` holds the offsets until then.
     */
    ps->names.len = 0;
    offs = ps->lens;
    if (!resolve(ps, &ps->names, name)) {
        stop(ps, XML_KIT_MEMORY);
        return;
    }
    for (i = 0; i < n; i++) {
        offs[2 * i] = ps->names.len;
        if (!resolve(ps, &ps->names, atts[2 * i])) {
            stop(ps, XML_KIT_MEMORY);
            return;
        }
    }
    for (i = 0; i < n; i++) {
        at = offs[2 * i];
        ps->attrs[2 * i] = ps->names.bytes + at;
        ps->lens[2 * i] = strlen(ps->names.bytes + at);
        ps->attrs[2 * i + 1] = atts[2 * i + 1];
        ps->lens[2 * i + 1] = strlen(atts[2 * i + 1]);
    }

    if (ps->h->open(ps->h->ud, ps->names.bytes, strlen(ps->names.bytes),
                    ps->attrs, ps->lens, n) != 0) {
        stop(ps, XML_KIT_STOPPED);
    }
}

static void XMLCALL on_close(void *ud, const XML_Char *name)
{
    struct parse *ps = ud;

    if (ps->result != XML_KIT_OK || !flush(ps) || ps->h->close == NULL) {
        return;
    }
    ps->names.len = 0;
    if (!resolve(ps, &ps->names, name)) {
        stop(ps, XML_KIT_MEMORY);
        return;
    }
    if (ps->h->close(ps->h->ud, ps->names.bytes, ps->names.len - 1) != 0) {
        stop(ps, XML_KIT_STOPPED);
    }
}

/*
 * Seeds the parser's hash tables, so that a document cannot be written to
 * fill one slot of them. On a machine with no source of randomness the seed
 * is made from the counter: left alone, expat would end the program there.
 */
static void salt(XML_Parser parser)
{
#ifndef __APPLE__
    uint64_t seed[2] = { 0, 0 };

    if (kosmos_entropy(seed, sizeof seed) != (long)sizeof seed) {
        seed[0] = kosmos_ticks() * 0x9e3779b97f4a7c15ull;
        seed[1] = (seed[0] ^ (uintptr_t)parser) * 0xbf58476d1ce4e5b9ull;
    }

    (void)XML_SetHashSalt16Bytes(parser, (const uint8_t *)seed);
#else
    (void)parser;
#endif
}

int xml_kit_parse(const char *bytes, size_t len,
                  const struct xml_kit_ns *ns, size_t nns,
                  const struct xml_kit_handler *h, struct xml_kit_error *err)
{
    struct parse ps;
    enum XML_Status status;

    memset(&ps, 0, sizeof ps);
    err->line = err->column = 0;
    err->message = NULL;

    if (len > 0x7fffffffu) {
        err->message = "the document is larger than 2 GB";
        return XML_KIT_TOO_BIG;
    }
    if (nns > XML_KIT_MAX_NS) {
        nns = XML_KIT_MAX_NS;
    }

    ps.h = h;
    ps.ns = ns;
    ps.nns = nns;
    ps.parser = XML_ParserCreateNS(NULL, SEP);
    if (ps.parser == NULL) {
        err->message = "no room for the parser";
        return XML_KIT_MEMORY;
    }

    salt(ps.parser);
    XML_SetUserData(ps.parser, &ps);
    XML_SetElementHandler(ps.parser, on_open, on_close);
    XML_SetCharacterDataHandler(ps.parser, on_text);

    status = XML_Parse(ps.parser, bytes, (int)len, XML_TRUE);

    if (status == XML_STATUS_ERROR && ps.result == XML_KIT_OK) {
        ps.result = XML_KIT_MALFORMED;
        err->line = (unsigned long)XML_GetCurrentLineNumber(ps.parser);
        err->column = (unsigned long)XML_GetCurrentColumnNumber(ps.parser) + 1;
        err->message = XML_ErrorString(XML_GetErrorCode(ps.parser));
    } else if (ps.result == XML_KIT_MEMORY) {
        err->message = "no room for what the document holds";
    } else if (ps.result == XML_KIT_STOPPED) {
        err->message = "stopped";
    }

    XML_ParserFree(ps.parser);
    free(ps.text.bytes);
    free(ps.names.bytes);
    free(ps.attrs);
    free(ps.lens);
    return ps.result;
}
