/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The IRC Kit's Lua door** - `use("/Kosmos/Kits/irc")` (`docs/irc.md`,
 * C1). The arithmetic is `irc.c`; this hands its answers to Lua.
 *
 *   local irc = use("/Kosmos/Kits/irc")
 *
 *   local r = irc.reader()            lines out of a connection's bytes
 *   local msgs, refused, why = r:feed(bytes)
 *                                     every whole line that arrived, read:
 *                                     { command =, source =, nick =, user =,
 *                                       host =, params = { ... },
 *                                       tags = { key = value } or nil };
 *                                     how many lines were refused (too long,
 *                                     the wrong shape) and why the first was
 *   irc.parse(line)                   one line: the same table, or nil, why
 *
 *   irc.line(command, ...)            a line written, CR LF and all; nil and
 *                                     why when a parameter holds CR, LF or
 *                                     NUL, or would not fit
 *   irc.tagged(tags, command, ...)    the same, with tags in front
 *   irc.say(target, text[, opts])     a message to `target`, split into as
 *                                     many PRIVMSG lines as it takes - at
 *                                     spaces, never inside a character -
 *                                     counting the prefix the server adds;
 *                                     opts = { notice =, action =,
 *                                     source = "nick!user@host", nicklen = }
 *
 *   irc.source(src)                   nick, user, host
 *   irc.fold(name[, casemapping])     lower case by the server's rules
 *   irc.isupport(token)               key, value, removed - one 005 token
 *   irc.prefix(value)                 modes, symbols - 005's PREFIX
 *   irc.caps(list)                    { name = value or true } - CAP's list
 *   irc.runs(text)                    the text without mIRC's codes, and its
 *                                     runs { { from =, to =, style =,
 *                                     fg =, bg = } } (`style` is irc.BOLD | ...)
 *   irc.strip(text)                   the text without mIRC's codes
 *   irc.utf8(text)                    UTF-8, Latin-1 read as such
 *   irc.ctcp(text)                    command, argument - or nil
 *   irc.sasl_plain(name, password)    AUTHENTICATE lines; `password` a string
 *                                     or a `crypto.secret()`, whose bytes
 *                                     then never become a Lua string
 *   irc.flood(cost, ahead)            RFC 1459's timer: f:take(now) is 0 when
 *                                     a line may go, or how long to wait
 *
 * **Every parameter a message carries is UTF-8 when it reaches Lua**: one
 * that is not is read as Latin-1, which is what old clients send, so a
 * window never draws a broken character. A line that is malformed never
 * reaches Lua at all; it is counted and said once.
 *
 * The kit does no I/O. Chat's `chatd` reads its connection and hands the
 * bytes here; a server would do the same.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "irc.h"
#include "../crypto/secret.h"

#define READER "kosmos.irc.reader"
#define FLOOD  "kosmos.irc.flood"
#define SECRET "kosmos.secret"      /* the Crypto Kit's, `crypto_kosmos.c` */

/* What reading a line needs, kept in one userdata: a reader's, or the
 * door's own for `irc.parse`. */
struct scratch {
    struct irc_msg msg;
    char           line[IRC_WIRE_MAX + 1];
    char           conv[2 * IRC_WIRE_MAX + 1];
};

struct reader {
    struct irc_reader r;
    struct scratch    s;
};

/* `s` as a Lua string, in UTF-8. */
static void push_text(lua_State *L, const char *s, char *conv)
{
    size_t n = strlen(s);

    if (irc_valid_utf8(s, n)) {
        lua_pushlstring(L, s, n);
    } else {
        lua_pushlstring(L, conv, irc_to_utf8(s, n, conv));
    }
}

static void push_msg(lua_State *L, const struct irc_msg *m, char *conv)
{
    size_t i;

    lua_createtable(L, 0, 6);

    lua_pushstring(L, m->command);
    lua_setfield(L, -2, "command");

    if (m->source) {
        const char *n, *u, *h;
        size_t nl, ul, hl;

        push_text(L, m->source, conv);
        lua_setfield(L, -2, "source");

        irc_source(m->source, strlen(m->source), &n, &nl, &u, &ul, &h, &hl);
        lua_pushlstring(L, n, nl);
        lua_setfield(L, -2, "nick");

        if (ul) {
            lua_pushlstring(L, u, ul);
            lua_setfield(L, -2, "user");
        }

        if (hl) {
            lua_pushlstring(L, h, hl);
            lua_setfield(L, -2, "host");
        }
    }

    lua_createtable(L, (int)m->nparams, 0);

    for (i = 0; i < m->nparams; i++) {
        push_text(L, m->params[i], conv);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "params");

    if (m->ntags > 0) {
        lua_createtable(L, 0, (int)m->ntags);

        for (i = 0; i < m->ntags; i++) {
            push_text(L, m->tags[i].value, conv);
            lua_setfield(L, -2, m->tags[i].key);
        }

        lua_setfield(L, -2, "tags");
    }
}

/*--------------------------------------------------------------------------
 * Reading.
 *------------------------------------------------------------------------*/

static int l_reader(lua_State *L)
{
    struct reader *rd = lua_newuserdatauv(L, sizeof *rd, 0);

    irc_reader_init(&rd->r);
    luaL_setmetatable(L, READER);
    return 1;
}

/* `r:feed(bytes)` -> messages, refused, why */
static int l_feed(lua_State *L)
{
    struct reader *rd = luaL_checkudata(L, 1, READER);
    size_t n, at = 0;
    const char *bytes = luaL_optlstring(L, 2, "", &n);
    uint64_t refused_before = rd->r.refused;
    lua_Integer count = 0, refused = 0;
    int first_why = IRC_OK;

    lua_newtable(L);

    for (;;) {
        long len;

        at += irc_reader_feed(&rd->r, bytes + at, n - at);

        while ((len = irc_reader_line(&rd->r, rd->s.line)) >= 0) {
            int r = irc_parse(rd->s.line, (size_t)len, &rd->s.msg);

            if (r != IRC_OK) {
                refused++;
                if (first_why == IRC_OK) first_why = r;
                continue;
            }

            push_msg(L, &rd->s.msg, rd->s.conv);
            lua_rawseti(L, -2, ++count);
        }

        if (at >= n) break;
    }

    refused += (lua_Integer)(rd->r.refused - refused_before);
    if (rd->r.refused != refused_before && first_why == IRC_OK) first_why = IRC_E_TOO_LONG;

    lua_pushinteger(L, refused);

    if (refused) {
        lua_pushstring(L, irc_error(first_why));
        return 3;
    }

    return 2;
}

/* `irc.parse(line)` -> message, or nil and why */
static int l_parse(lua_State *L)
{
    size_t n;
    const char *line = luaL_checklstring(L, 1, &n);
    struct scratch *s = lua_touserdata(L, lua_upvalueindex(1));
    int r = irc_parse(line, n, &s->msg);

    if (r != IRC_OK) {
        lua_pushnil(L);
        lua_pushstring(L, irc_error(r));
        return 2;
    }

    push_msg(L, &s->msg, s->conv);
    return 1;
}

/*--------------------------------------------------------------------------
 * Writing.
 *------------------------------------------------------------------------*/

/* A Lua string that may not hold NUL: it is a C string past here. */
static const char *check_cstring(lua_State *L, int arg)
{
    size_t n;
    const char *s = luaL_checklstring(L, arg, &n);

    if (strlen(s) != n) return NULL;
    return s;
}

static int write_from(lua_State *L, int tags_at, int command_at)
{
    struct irc_tag tags[IRC_MAX_TAGS];
    const char *params[IRC_MAX_PARAMS];
    char out[IRC_TAGS_OUT_MAX + IRC_LINE_MAX + 4];
    size_t ntags = 0, nparams = 0;
    int top = lua_gettop(L), i;
    const char *command = check_cstring(L, command_at);
    long n;

    if (tags_at) {
        luaL_checktype(L, tags_at, LUA_TTABLE);
        lua_pushnil(L);

        while (lua_next(L, tags_at)) {
            if (ntags == IRC_MAX_TAGS) return luaL_error(L, "irc: too many tags");

            /* The table holds both strings, so their pointers stay good
             * until the line is written. A key is a string already: never
             * converted, which would upset `lua_next`. */
            if (lua_type(L, -2) != LUA_TSTRING) return luaL_error(L, "irc: a tag's name is a string");

            tags[ntags].key = lua_tostring(L, -2);
            tags[ntags].value = lua_type(L, -1) == LUA_TSTRING ? lua_tostring(L, -1) : "";

            if (strlen(tags[ntags].key) != lua_rawlen(L, -2)
                || (lua_type(L, -1) == LUA_TSTRING && strlen(tags[ntags].value) != lua_rawlen(L, -1))) {
                lua_pushnil(L);
                lua_pushstring(L, irc_error(IRC_E_FORBIDDEN));
                return 2;
            }

            ntags++;
            lua_pop(L, 1);
        }
    }

    for (i = command_at + 1; i <= top; i++) {
        if (nparams == IRC_MAX_PARAMS) return luaL_error(L, "irc: too many parameters");

        params[nparams] = check_cstring(L, i);

        if (!params[nparams]) {
            lua_pushnil(L);
            lua_pushstring(L, irc_error(IRC_E_FORBIDDEN));
            return 2;
        }

        nparams++;
    }

    if (!command) {
        lua_pushnil(L);
        lua_pushstring(L, irc_error(IRC_E_BAD_COMMAND));
        return 2;
    }

    n = irc_write(out, sizeof out, tags, ntags, command, params, nparams);

    if (n < 0) {
        lua_pushnil(L);
        lua_pushstring(L, irc_error((int)n));
        return 2;
    }

    lua_pushlstring(L, out, (size_t)n);
    return 1;
}

static int l_line(lua_State *L)   { return write_from(L, 0, 1); }
static int l_tagged(lua_State *L) { return write_from(L, 1, 2); }

/* `irc.say(target, text[, opts])` -> { lines } */
static int l_say(lua_State *L)
{
    const char *target = check_cstring(L, 1);
    size_t len, at = 0, source_len = 0, room;
    const char *text = luaL_checklstring(L, 2, &len);
    int notice = 0, action = 0;
    lua_Integer nicklen = 30, count = 0;
    char piece[IRC_LINE_MAX + 16], out[IRC_LINE_MAX + 4];
    const char *command;

    if (!target) return luaL_error(L, "irc: a target with NUL in it");

    if (lua_istable(L, 3)) {
        lua_getfield(L, 3, "notice");
        notice = lua_toboolean(L, -1);
        lua_getfield(L, 3, "action");
        action = lua_toboolean(L, -1);
        lua_getfield(L, 3, "source");
        if (lua_isstring(L, -1)) source_len = lua_rawlen(L, -1);
        lua_getfield(L, 3, "nicklen");
        nicklen = luaL_optinteger(L, -1, 30);
        lua_pop(L, 4);
    }

    command = notice ? "NOTICE" : "PRIVMSG";
    room = irc_text_room(command, target, source_len, nicklen > 0 ? (size_t)nicklen : 30);

    /* An action is the text inside `\1ACTION ` and `\1`, and they count. */
    if (action) room = room > 9 ? room - 9 : 0;
    if (room < 16) return luaL_error(L, "irc: no room for text to %s", target);

    lua_newtable(L);

    /* Each line of a paste is a message of its own; CR and LF never reach
     * the wire. */
    while (at < len) {
        size_t eol = at, skip, n;

        while (eol < len && text[eol] != '\n' && text[eol] != '\r') eol++;

        while (at < eol) {
            const char *params[2];
            long w;
            size_t o = 0;

            n = irc_split(text + at, eol - at, room, &skip);

            if (memchr(text + at, 0, n)) return luaL_error(L, "irc: text with NUL in it");

            if (action) {
                memcpy(piece, "\001ACTION ", 8);
                o = 8;
            }

            memcpy(piece + o, text + at, n);
            o += n;
            if (action) piece[o++] = '\001';
            piece[o] = '\0';

            params[0] = target;
            params[1] = piece;
            w = irc_write(out, sizeof out, NULL, 0, command, params, 2);

            if (w < 0) {
                lua_pushnil(L);
                lua_pushstring(L, irc_error((int)w));
                return 2;
            }

            lua_pushlstring(L, out, (size_t)w);
            lua_rawseti(L, -2, ++count);
            at += skip;
        }

        at = eol;
        while (at < len && (text[at] == '\n' || text[at] == '\r')) at++;
    }

    return 1;
}

/*--------------------------------------------------------------------------
 * Names, 005 and CAP.
 *------------------------------------------------------------------------*/

static int l_source(lua_State *L)
{
    size_t len, nl, ul, hl;
    const char *src = luaL_checklstring(L, 1, &len), *n, *u, *h;

    irc_source(src, len, &n, &nl, &u, &ul, &h, &hl);
    lua_pushlstring(L, n, nl);
    if (ul) lua_pushlstring(L, u, ul); else lua_pushnil(L);
    if (hl) lua_pushlstring(L, h, hl); else lua_pushnil(L);
    return 3;
}

static int l_fold(lua_State *L)
{
    size_t len;
    const char *s = luaL_checklstring(L, 1, &len);
    int mapping = irc_casemapping(luaL_optstring(L, 2, "rfc1459"));
    luaL_Buffer b;
    char *p = luaL_buffinitsize(L, &b, len);

    memcpy(p, s, len);
    irc_casefold(p, len, mapping);
    luaL_pushresultsize(&b, len);
    return 1;
}

static int l_isupport(lua_State *L)
{
    size_t len;
    const char *token = luaL_checklstring(L, 1, &len);
    char key[64], value[IRC_LINE_MAX];
    int r = irc_isupport(token, len, key, value, sizeof value);

    if (r < 0) return 0;

    lua_pushstring(L, key);
    lua_pushstring(L, value);
    lua_pushboolean(L, r == 1);
    return 3;
}

static int l_prefix(lua_State *L)
{
    char modes[33], symbols[33];

    if (irc_prefix(luaL_checkstring(L, 1), modes, symbols) < 0) return 0;

    lua_pushstring(L, modes);
    lua_pushstring(L, symbols);
    return 2;
}

static int l_caps(lua_State *L)
{
    size_t len, at = 0, nl, vl;
    const char *list = luaL_checklstring(L, 1, &len), *name, *value;

    lua_newtable(L);

    while (irc_cap_next(list, len, &at, &name, &nl, &value, &vl)) {
        lua_pushlstring(L, name, nl);
        if (vl) lua_pushlstring(L, value, vl); else lua_pushboolean(L, 1);
        lua_rawset(L, -3);
    }

    return 1;
}

/*--------------------------------------------------------------------------
 * Text.
 *------------------------------------------------------------------------*/

#define MAX_RUNS 64

static int format_into(lua_State *L, int with_runs)
{
    size_t len, n, nr, i;
    const char *text = luaL_checklstring(L, 1, &len);
    struct irc_run runs[MAX_RUNS];
    luaL_Buffer b;
    char *out = luaL_buffinitsize(L, &b, len > 0 ? len : 1);

    n = irc_format(text, len, out, runs, MAX_RUNS, &nr);
    luaL_pushresultsize(&b, n);

    if (!with_runs) return 1;

    lua_createtable(L, (int)nr, 0);

    for (i = 0; i < nr; i++) {
        lua_createtable(L, 0, 5);
        lua_pushinteger(L, (lua_Integer)runs[i].start + 1);
        lua_setfield(L, -2, "from");
        lua_pushinteger(L, (lua_Integer)(runs[i].start + runs[i].len));
        lua_setfield(L, -2, "to");
        lua_pushinteger(L, runs[i].style);
        lua_setfield(L, -2, "style");

        if (runs[i].fg != IRC_COLOUR_NONE) {
            lua_pushinteger(L, runs[i].fg);
            lua_setfield(L, -2, "fg");
        }

        if (runs[i].bg != IRC_COLOUR_NONE) {
            lua_pushinteger(L, runs[i].bg);
            lua_setfield(L, -2, "bg");
        }

        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    return 2;
}

static int l_runs(lua_State *L)  { return format_into(L, 1); }
static int l_strip(lua_State *L) { return format_into(L, 0); }

static int l_utf8(lua_State *L)
{
    size_t len;
    const char *s = luaL_checklstring(L, 1, &len);
    luaL_Buffer b;
    char *out;

    if (irc_valid_utf8(s, len)) {
        lua_settop(L, 1);
        return 1;
    }

    out = luaL_buffinitsize(L, &b, 2 * len);
    luaL_pushresultsize(&b, irc_to_utf8(s, len, out));
    return 1;
}

static int l_ctcp(lua_State *L)
{
    size_t len, cl, al;
    const char *text = luaL_checklstring(L, 1, &len), *cmd, *arg;

    if (!irc_ctcp(text, len, &cmd, &cl, &arg, &al)) return 0;

    lua_pushlstring(L, cmd, cl);
    lua_pushlstring(L, arg, al);
    return 2;
}

/* `irc.sasl_plain(name, password)` -> { "AUTHENTICATE ...\r\n", ... } */
static int l_sasl_plain(lua_State *L)
{
    size_t nl, pl;
    const char *name = luaL_checklstring(L, 1, &nl);
    const uint8_t *password;
    char pieces[IRC_SASL_PIECES][IRC_SASL_PIECE + 1];
    char out[IRC_SASL_PIECE + 32];
    struct crypto_secret *secret = luaL_testudata(L, 2, SECRET);
    int n, i;

    if (secret) {
        password = secret->b;
        pl = secret->bytes;
    } else {
        password = (const uint8_t *)luaL_checklstring(L, 2, &pl);
    }

    n = irc_sasl_plain(name, nl, password, pl, pieces);

    if (n < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "a name or password too long for SASL PLAIN, or with NUL in it");
        return 2;
    }

    lua_createtable(L, n, 0);

    for (i = 0; i < n; i++) {
        size_t k = strlen(pieces[i]);

        memcpy(out, "AUTHENTICATE ", 13);
        memcpy(out + 13, pieces[i], k);
        memcpy(out + 13 + k, "\r\n", 2);
        lua_pushlstring(L, out, 13 + k + 2);
        lua_rawseti(L, -2, i + 1);
    }

    /* What held the password in base64 is not left on the stack. */
    {
        volatile char *v = (volatile char *)pieces;
        size_t k;

        for (k = 0; k < sizeof pieces; k++) v[k] = 0;
        v = (volatile char *)out;
        for (k = 0; k < sizeof out; k++) v[k] = 0;
    }

    return 1;
}

/*--------------------------------------------------------------------------
 * The flood timer.
 *------------------------------------------------------------------------*/

static int l_flood(lua_State *L)
{
    lua_Integer cost = luaL_checkinteger(L, 1), ahead = luaL_checkinteger(L, 2);
    struct irc_flood *f;

    luaL_argcheck(L, cost > 0, 1, "a line costs something");
    luaL_argcheck(L, ahead >= 0, 2, "how far ahead is not negative");

    f = lua_newuserdatauv(L, sizeof *f, 0);
    irc_flood_init(f, (uint64_t)cost, (uint64_t)ahead);
    luaL_setmetatable(L, FLOOD);
    return 1;
}

static int l_flood_take(lua_State *L)
{
    struct irc_flood *f = luaL_checkudata(L, 1, FLOOD);
    lua_Integer now = luaL_checkinteger(L, 2);

    luaL_argcheck(L, now >= 0, 2, "a time is not negative");
    lua_pushinteger(L, (lua_Integer)irc_flood_take(f, (uint64_t)now));
    return 1;
}

void kosmos_irc_kit(lua_State *L)
{
    static const luaL_Reg reader_methods[] = {
        { "feed", l_feed },
        { NULL, NULL },
    };
    static const luaL_Reg flood_methods[] = {
        { "take", l_flood_take },
        { NULL, NULL },
    };
    static const luaL_Reg functions[] = {
        { "reader",     l_reader },
        { "line",       l_line },
        { "tagged",     l_tagged },
        { "say",        l_say },
        { "source",     l_source },
        { "fold",       l_fold },
        { "isupport",   l_isupport },
        { "prefix",     l_prefix },
        { "caps",       l_caps },
        { "runs",       l_runs },
        { "strip",      l_strip },
        { "utf8",       l_utf8 },
        { "ctcp",       l_ctcp },
        { "sasl_plain", l_sasl_plain },
        { "flood",      l_flood },
        { NULL, NULL },
    };
    static const struct { const char *name; unsigned v; } styles[] = {
        { "BOLD", IRC_BOLD }, { "ITALIC", IRC_ITALIC }, { "UNDERLINE", IRC_UNDERLINE },
        { "STRIKE", IRC_STRIKE }, { "MONO", IRC_MONO }, { "REVERSE", IRC_REVERSE },
    };
    size_t i;

    if (luaL_newmetatable(L, READER)) {
        luaL_newlib(L, reader_methods);
        lua_setfield(L, -2, "__index");
    }

    lua_pop(L, 1);

    if (luaL_newmetatable(L, FLOOD)) {
        luaL_newlib(L, flood_methods);
        lua_setfield(L, -2, "__index");
    }

    lua_pop(L, 1);

    luaL_newlib(L, functions);

    /* `irc.parse` keeps its scratch as an upvalue: one, made once. */
    lua_newuserdatauv(L, sizeof(struct scratch), 0);
    lua_pushcclosure(L, l_parse, 1);
    lua_setfield(L, -2, "parse");

    for (i = 0; i < sizeof styles / sizeof styles[0]; i++) {
        lua_pushinteger(L, styles[i].v);
        lua_setfield(L, -2, styles[i].name);
    }

    lua_pushinteger(L, IRC_COLOUR_HEX);
    lua_setfield(L, -2, "HEX");
}
