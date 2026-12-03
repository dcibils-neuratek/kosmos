/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_XML_H
#define KOSMOS_XML_H

/*
 * **The XML Kit's core** (`docs/office.md`, *Opening the other side's
 * files*): expat (`runtime/upstream/expat/`) read through to three calls -
 * an element opened with its attributes, its text, the element closed.
 * `xml_kosmos.c` is its Lua door; `tools/test_xml.c` holds it on the Mac.
 *
 * **Names are the caller's, never the document's.** A document may call
 * WordprocessingML `w:` or `x:` or make it the default namespace; what
 * says which vocabulary an element is in is its namespace's URI. So the
 * caller hands a table of prefixes it chose and the URIs they stand for,
 * and every name arrives as `prefix:local` in the caller's prefix,
 * whatever the document wrote:
 *
 *   - in a namespace the caller named:    `w:p`
 *   - in one it did not (Clark's form):   `{http://example.com/x}p`
 *   - in no namespace at all:             `p`
 *
 * `xml` is always XML's own namespace (`xml:space`), as XML says.
 *
 * **Text is joined** between two tags, however expat delivered it, so a
 * run's words are one call, never one per buffer refill or entity.
 *
 * **What a document cannot do here**: reach outside itself - external
 * entities and DTDs are never fetched, there being no handler for them -
 * or amplify itself without bound: expat's own limits (the "billion
 * laughs" protection, on by default since 2.4) refuse it.
 *
 * It allocates with `malloc`, the parser's and a few scratch buffers, and
 * gives everything back before it returns.
 */

#include <stddef.h>

#define XML_KIT_OK        0
#define XML_KIT_MALFORMED -1  /* expat refused it: `line`, `column`, `message` say */
#define XML_KIT_STOPPED   -2  /* a handler said stop */
#define XML_KIT_MEMORY    -3  /* no room for the parser or its scratch */
#define XML_KIT_TOO_BIG   -4  /* more bytes than expat takes in one call (2 GB) */

/* At most this many prefixes in one parse; a vocabulary needs a handful. */
#define XML_KIT_MAX_NS 64

/* One prefix the caller chose, and the namespace it stands for. */
struct xml_kit_ns {
    const char *prefix;
    size_t      prefix_len;
    const char *uri;
    size_t      uri_len;
};

/*
 * The calls. Each returns 0 to go on and anything else to stop the parse,
 * which then returns `XML_KIT_STOPPED`. `attrs` is `n` pairs, a resolved
 * name then its value, each NUL-terminated, with their lengths in `lens`;
 * all of it is the core's, valid until the call returns.
 */
struct xml_kit_handler {
    void *ud;
    int (*open)(void *ud, const char *name, size_t len,
                const char *const *attrs, const size_t *lens, size_t n);
    int (*text)(void *ud, const char *text, size_t len);
    int (*close)(void *ud, const char *name, size_t len);
};

struct xml_kit_error {
    unsigned long line, column;
    const char   *message;   /* static text, expat's or the core's */
};

/*
 * Parse `len` bytes at `bytes`, calling `h` for each element and each
 * stretch of text. Any handler may be NULL. `XML_KIT_OK`, or why not, with
 * `err` filled when it is not.
 */
int xml_kit_parse(const char *bytes, size_t len,
                  const struct xml_kit_ns *ns, size_t nns,
                  const struct xml_kit_handler *h, struct xml_kit_error *err);

#endif
