/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Spelling Kit's Lua door** - `use("/Kosmos/Kits/spell")`
 * (`docs/office.md` O3). The arithmetic is `spell.c`; this finds a
 * language's graph in the image and hands its answers to Lua.
 *
 *   local spell = use("/Kosmos/Kits/spell")
 *
 *   spell.languages()          { "en-US", "es" }: every graph the image
 *                              carries, by its tag
 *   local d = spell.open(lang) a language, or nil and why; "en" finds
 *                              "en-US" when there is no "en"
 *   d:check(word)              true when the word is right (or holds a
 *                              digit, which is not checked)
 *   d:words(text)              { { at =, len = } ... }: the words of a
 *                              paragraph that are not right, `at` the byte
 *                              they start at counted from 1, so
 *                              text:sub(at, at + len - 1) is the word
 *   d:suggest(word[, n])       up to n words (6 if not said, at most 16),
 *                              nearest first
 *   d:language()               its tag
 *   d:size()                   how many word forms it holds
 *
 * **The graph is read where it lies.** It is `dictionaries/<tag>.kd` in the
 * image's table of files (`assets.h`), built by `tools/dic2kd.py`; the
 * image is mapped read-only into every process from one copy, so `open`
 * keeps a pointer into it and copies nothing. Two applications checking
 * Spanish share one set of pages. `spell_open` checks every edge once, so
 * a damaged graph is refused before anything walks it.
 *
 * The person's own words are not here: `user/lib/spelling.lua` keeps them,
 * a few tens of them in a Lua table, and drops their spans from `words`.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "assets.h"
#include "spell.h"

#define DICT   "kosmos.spell.dict"
#define PREFIX "dictionaries/"
#define SUFFIX ".kd"

/* The tag of a graph's file name, or NULL when it is not one: "es" of
 * "dictionaries/es.kd", in `tag`. */
static const char *tag_of(const char *name, char *tag, size_t room)
{
    size_t p = sizeof PREFIX - 1, s = sizeof SUFFIX - 1, n = strlen(name);

    if (n <= p + s || strncmp(name, PREFIX, p) != 0 ||
        strcmp(name + n - s, SUFFIX) != 0 || n - p - s >= room) {
        return NULL;
    }
    memcpy(tag, name + p, n - p - s);
    tag[n - p - s] = '\0';
    return tag;
}

static const struct kosmos_asset *find(const char *lang)
{
    const struct kosmos_asset *loose = NULL;
    size_t i, want = strlen(lang);
    char tag[SPELL_TAG_MAX + 1];

    for (i = 0; assets_table[i].name != NULL; i++) {
        if (tag_of(assets_table[i].name, tag, sizeof tag) == NULL) {
            continue;
        }
        if (strcmp(tag, lang) == 0) {
            return &assets_table[i];
        }
        if (loose == NULL && strncmp(tag, lang, want) == 0 && tag[want] == '-') {
            loose = &assets_table[i];
        }
    }
    return loose;
}

static int l_languages(lua_State *L)
{
    char tag[SPELL_TAG_MAX + 1];
    size_t i;
    int n = 0;

    lua_newtable(L);
    for (i = 0; assets_table[i].name != NULL; i++) {
        if (tag_of(assets_table[i].name, tag, sizeof tag) != NULL) {
            lua_pushstring(L, tag);
            lua_rawseti(L, -2, ++n);
        }
    }
    return 1;
}

static int l_open(lua_State *L)
{
    const char *lang = luaL_checkstring(L, 1);
    const struct kosmos_asset *a = find(lang);
    struct spell_dict *d;
    int r;

    if (a == NULL) {
        lua_pushnil(L);
        lua_pushfstring(L, "there is no dictionary for %s", lang);
        return 2;
    }
    d = lua_newuserdatauv(L, sizeof *d, 0);
    r = spell_open(d, a->bytes, a->length);
    if (r != SPELL_OK) {
        lua_pushnil(L);
        lua_pushfstring(L, "the dictionary for %s is damaged (%d)", lang, r);
        return 2;
    }
    luaL_setmetatable(L, DICT);
    return 1;
}

static int l_check(lua_State *L)
{
    const struct spell_dict *d = luaL_checkudata(L, 1, DICT);
    size_t len;
    const char *w = luaL_checklstring(L, 2, &len);

    lua_pushboolean(L, spell_check(d, w, len));
    return 1;
}

struct found {
    lua_State *L;
    int        n;
};

static void one_found(void *ctx, const struct spell_span *sp)
{
    struct found *f = ctx;

    lua_createtable(f->L, 0, 2);
    lua_pushinteger(f->L, (lua_Integer)sp->at + 1);
    lua_setfield(f->L, -2, "at");
    lua_pushinteger(f->L, (lua_Integer)sp->len);
    lua_setfield(f->L, -2, "len");
    lua_rawseti(f->L, -2, ++f->n);
}

static int l_words(lua_State *L)
{
    const struct spell_dict *d = luaL_checkudata(L, 1, DICT);
    size_t len;
    const char *text = luaL_checklstring(L, 2, &len);
    struct found f = { L, 0 };

    lua_newtable(L);
    spell_words(d, text, len, one_found, &f);
    return 1;
}

static int l_suggest(lua_State *L)
{
    const struct spell_dict *d = luaL_checkudata(L, 1, DICT);
    size_t len, i, n;
    const char *w = luaL_checklstring(L, 2, &len);
    lua_Integer want = luaL_optinteger(L, 3, 6);
    struct spell_suggestion out[SPELL_MAX_SUGGEST];

    if (want < 0) {
        want = 0;
    }
    if (want > (lua_Integer)SPELL_MAX_SUGGEST) {
        want = SPELL_MAX_SUGGEST;
    }
    n = spell_suggest(d, w, len, out, (size_t)want);
    lua_createtable(L, (int)n, 0);
    for (i = 0; i < n; i++) {
        lua_pushstring(L, out[i].word);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }
    return 1;
}

static int l_language(lua_State *L)
{
    const struct spell_dict *d = luaL_checkudata(L, 1, DICT);

    lua_pushstring(L, d->tag);
    return 1;
}

static int l_size(lua_State *L)
{
    const struct spell_dict *d = luaL_checkudata(L, 1, DICT);

    lua_pushinteger(L, (lua_Integer)d->words);
    return 1;
}

void kosmos_spell_kit(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "check",    l_check },
        { "words",    l_words },
        { "suggest",  l_suggest },
        { "language", l_language },
        { "size",     l_size },
        { NULL, NULL },
    };
    static const luaL_Reg functions[] = {
        { "open",      l_open },
        { "languages", l_languages },
        { NULL, NULL },
    };

    if (luaL_newmetatable(L, DICT)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
    }
    lua_pop(L, 1);

    luaL_newlib(L, functions);
}
