/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The XML Kit on the Mac** (`user/kits/xml/`, `docs/office.md`, *Opening
 * the other side's files*).
 *
 *   build/host/test_xml                  the core's checks
 *   build/host/test_xml script.lua ...   a Lua script, the kit its `XML_KIT`
 *
 * The first holds `xml.c` to what `xml.h` promises: names in the caller's
 * prefixes whatever the document wrote, text joined across entities and
 * CDATA, a malformed document refused with its line, an entity bomb
 * refused, and a handler's stop obeyed.
 *
 * The second is how the Lua that reads a DOCX - `ooxml.lua` and
 * `docxread.lua` - is held on the Mac (`tools/test_docxread.lua`): the
 * Lua door, `xml_kosmos.c`, exactly as the image links it, handed to the
 * script as the global `XML_KIT`, which the script's `use` answers
 * `/Kosmos/Kits/xml` with.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "xml.h"

void kosmos_xml_kit(lua_State *L);

static int checks, fails;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        fails++;
        printf("  FAIL: %s\n", what);
    }
}

/* What a parse said, as one line of text to compare. */
struct trace {
    char out[4096];
    size_t len;
    int stop_at;   /* stop on the nth open, or 0 */
    int opens;
};

static void say(struct trace *t, const char *s, size_t n)
{
    if (t->len + n < sizeof t->out) {
        memcpy(t->out + t->len, s, n);
        t->len += n;
        t->out[t->len] = '\0';
    }
}

static int t_open(void *ud, const char *name, size_t len,
                  const char *const *attrs, const size_t *lens, size_t n)
{
    struct trace *t = ud;
    size_t i;

    say(t, "<", 1);
    say(t, name, len);
    for (i = 0; i < n; i++) {
        say(t, " ", 1);
        say(t, attrs[2 * i], lens[2 * i]);
        say(t, "=", 1);
        say(t, attrs[2 * i + 1], lens[2 * i + 1]);
    }
    say(t, ">", 1);
    return t->stop_at && ++t->opens == t->stop_at;
}

static int t_text(void *ud, const char *s, size_t n)
{
    struct trace *t = ud;

    say(t, "[", 1);
    say(t, s, n);
    say(t, "]", 1);
    return 0;
}

static int t_close(void *ud, const char *name, size_t len)
{
    struct trace *t = ud;

    say(t, "</", 2);
    say(t, name, len);
    say(t, ">", 1);
    return 0;
}

#define W_URI "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

static int parse(const char *doc, struct trace *t, struct xml_kit_error *err)
{
    static const struct xml_kit_ns ns[] = {
        { "w", 1, W_URI, sizeof W_URI - 1 },
        { "r", 1, "urn:r", 5 },
    };
    struct xml_kit_handler h = { t, t_open, t_text, t_close };

    t->len = 0;
    t->out[0] = '\0';
    t->opens = 0;
    return xml_kit_parse(doc, strlen(doc), ns, 2, &h, err);
}

static void core_checks(void)
{
    struct trace t = { .stop_at = 0 };
    struct xml_kit_error err;
    int r;

    /* The document's prefix is not the caller's: `x:` becomes `w:`. */
    r = parse("<x:p xmlns:x='" W_URI "' x:val='1'><x:t>hi</x:t></x:p>", &t, &err);
    check(r == XML_KIT_OK && strcmp(t.out, "<w:p w:val=1><w:t>[hi]</w:t></w:p>") == 0,
          "a document's own prefix read as the caller's");

    /* A default namespace is the same vocabulary. */
    r = parse("<p xmlns='" W_URI "'><t>a</t></p>", &t, &err);
    check(r == XML_KIT_OK && strcmp(t.out, "<w:p><w:t>[a]</w:t></w:p>") == 0,
          "a default namespace read as the caller's prefix");

    /* A namespace nobody named, Clark's form; none, the bare name; xml:. */
    r = parse("<a xmlns:q='urn:q'><q:b xml:space='preserve'/></a>", &t, &err);
    check(r == XML_KIT_OK &&
          strcmp(t.out, "<a><{urn:q}b xml:space=preserve></{urn:q}b></a>") == 0,
          "unnamed, no and xml namespaces");

    /* Text joined across an entity, a character reference and CDATA. */
    r = parse("<a>x &amp; y &#x263A; <![CDATA[<z>]]> end</a>", &t, &err);
    check(r == XML_KIT_OK && strcmp(t.out, "<a>[x & y \xe2\x98\xba <z> end]</a>") == 0,
          "text joined into one call");

    /* Malformed: refused, with where. */
    r = parse("<a>\n<b></a>", &t, &err);
    check(r == XML_KIT_MALFORMED && err.line == 2 && err.message != NULL,
          "a mismatched tag refused with its line");

    /* An entity bomb is refused, never expanded. */
    {
        static const char bomb[] =
            "<?xml version='1.0'?><!DOCTYPE l [<!ENTITY a 'aaaaaaaaaa'>"
            "<!ENTITY b '&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;'>"
            "<!ENTITY c '&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;'>"
            "<!ENTITY d '&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;'>"
            "<!ENTITY e '&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;'>"
            "<!ENTITY f '&e;&e;&e;&e;&e;&e;&e;&e;&e;&e;'>"
            "<!ENTITY g '&f;&f;&f;&f;&f;&f;&f;&f;&f;&f;'>"
            "<!ENTITY h '&g;&g;&g;&g;&g;&g;&g;&g;&g;&g;'>"
            "<!ENTITY i '&h;&h;&h;&h;&h;&h;&h;&h;&h;&h;'>]><l>&i;</l>";
        struct xml_kit_handler h = { &t, NULL, NULL, NULL };

        r = xml_kit_parse(bomb, sizeof bomb - 1, NULL, 0, &h, &err);
        check(r == XML_KIT_MALFORMED, "a billion laughs refused");
    }

    /* An external entity is never fetched: it simply is not there. */
    r = parse("<!DOCTYPE a [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><a>&e;</a>", &t, &err);
    check(r == XML_KIT_OK && strcmp(t.out, "<a></a>") == 0, "an external entity not fetched");

    /* A handler that says stop is obeyed. */
    t.stop_at = 2;
    r = parse("<a><b/><c/></a>", &t, &err);
    check(r == XML_KIT_STOPPED && strcmp(t.out, "<a><b>") == 0, "a stop obeyed");
    t.stop_at = 0;

    /* Many attributes, more than any first guess at room. */
    {
        char doc[4096];
        size_t at = 0;
        int i;

        at += (size_t)snprintf(doc + at, sizeof doc - at, "<a");
        for (i = 0; i < 100; i++) {
            at += (size_t)snprintf(doc + at, sizeof doc - at, " k%d='%d'", i, i);
        }
        snprintf(doc + at, sizeof doc - at, "/>");
        r = parse(doc, &t, &err);
        check(r == XML_KIT_OK && strstr(t.out, " k99=99>") != NULL, "a hundred attributes");
    }
}

int main(int argc, char **argv)
{
    lua_State *L;
    int i;

    if (argc < 2) {
        core_checks();
        printf("xml: %d checks, %d failed\n", checks, fails);
        return fails != 0;
    }

    L = luaL_newstate();
    luaL_openlibs(L);
    kosmos_xml_kit(L);
    lua_setglobal(L, "XML_KIT");

    lua_newtable(L);
    for (i = 2; i < argc; i++) {
        lua_pushstring(L, argv[i]);
        lua_rawseti(L, -2, i - 1);
    }
    lua_setglobal(L, "arg");

    if (luaL_dofile(L, argv[1]) != LUA_OK) {
        fprintf(stderr, "%s\n", lua_tostring(L, -1));
        lua_close(L);
        return 1;
    }
    lua_close(L);
    return 0;
}
