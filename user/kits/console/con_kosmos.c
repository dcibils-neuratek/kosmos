/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Console Kit: the console's wire format, in the language that defines
 * it.
 *
 * `/Devices/console` is the one protocol in this system with **two
 * implementations**, and that is what this kit exists for. Usually a server
 * is the only thing that answers its own protocol, so the shape can live in
 * the server's C and nobody else needs it. Not here: a terminal window
 * mounts *itself* as its child's `/Devices/console`, so a program running in a
 * terminal prints to an application and cannot tell. That is the namespace
 * working exactly as intended - and it means the console ABI has an
 * application on one end of it.
 *
 * The alternative was `string.pack` in `terminal.lua` against a format
 * string copied from `conproto.h`, which is what the namespace does for
 * `/Devices`, `/bin` and `/Running`. It works, and it puts a second copy of the
 * layout in a second language, where nothing but an `assert` on the total
 * size notices when the two drift.
 *
 * So the layout is compiled once, here, against the header itself. The
 * namespace encodes requests with it, the console server and any terminal
 * decode them with it, and there is one definition rather than a definition
 * and a description of it.
 *
 * **A kit rather than a global**, so the rule the rest of the system runs on
 * still holds: `use("/Kosmos/Kits/console")` comes through the namespace, and a
 * program that was not given `use` has no kits.
 */

#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "kosmos.h"
#include "conproto.h"
#include "keymap.h"

/*
 * Reading a field out of a Lua table, with a default.
 *
 * `luaL_optinteger` on a field would need the value on the stack first, and
 * every one of these is the same four lines otherwise.
 */
static void key_fields(lua_State *L, const struct con_key *k);

static uint32_t field_u32(lua_State *L, int idx, const char *name,
                          uint32_t fallback)
{
    uint32_t out = fallback;

    lua_getfield(L, idx, name);

    if (lua_isnumber(L, -1)) {
        lua_Integer v = lua_tointeger(L, -1);

        out = (v < 0) ? 0u : (uint32_t)v;
    } else if (lua_isboolean(L, -1)) {
        out = lua_toboolean(L, -1) ? 1u : 0u;
    }

    lua_pop(L, 1);
    return out;
}

/*
 * Copying a string into a fixed field, truncated rather than refused.
 *
 * Truncation is the right answer for `write`, which is a stream: the caller
 * splits what does not fit and sends the rest, and `ns.write` already does.
 * Returning the length written is what lets it.
 */
static uint32_t copy_text(char *dst, size_t cap, const char *src, size_t n)
{
    if (n > cap) {
        n = cap;
    }

    memcpy(dst, src, n);
    return (uint32_t)n;
}

/*------------------------------------------------------------------------
 * The client's half: a request out, a reply in.
 *----------------------------------------------------------------------*/

static int l_encode_request(lua_State *L)
{
    struct con_request req;
    const char *text = NULL;
    size_t n = 0;

    luaL_checktype(L, 1, LUA_TTABLE);
    memset(&req, 0, sizeof(req));

    req.op     = field_u32(L, 1, "op", 0);
    req.ticks  = field_u32(L, 1, "ticks", 0);
    req.colour = field_u32(L, 1, "colour", 0);

    lua_getfield(L, 1, "text");

    if (lua_isstring(L, -1)) {
        text = lua_tolstring(L, -1, &n);
        req.length = copy_text(req.text, CON_TEXT_MAX, text, n);
    }

    lua_pop(L, 1);

    lua_pushlstring(L, (const char *)&req, sizeof(req));

    /*
     * **One value, and the second one cost an evening.**
     *
     * This used to return the bytes *and* how much of the string was taken,
     * on the grounds that a caller splitting a long write would want to know
     * where to carry on from. No caller ever did - `con_request` chunks by
     * `TEXT_MAX` and advances by `#piece` - so it was an unused return.
     *
     * It was not harmless. Lua expands a call in final argument position to
     * *all* its return values, so
     *
     *     sys.call_raw(capability, con.encode_request{ ... })
     *
     * was really `sys.call_raw(capability, bytes, length)` - and `call_raw`'s
     * third argument is `pass`, the capability to send along with the
     * message. Every console write whose text was short enough to be a valid
     * index handed one of the writer's own capabilities to whatever was
     * behind `/Devices/console`.
     *
     * A terminal ran out of capability slots after about eighty short writes
     * and could no longer start a program. That is the visible half; the
     * other half is that a program was giving its authority away, chosen by
     * the length of what it printed.
     *
     * So: one value. The caller below also binds it to a local, because a
     * function that returns one value today can return two tomorrow and
     * nothing would complain.
     */
    return 1;
}

static int l_decode_reply(lua_State *L)
{
    size_t n = 0;
    const char *bytes = luaL_checklstring(L, 1, &n);
    struct con_reply rep;
    uint32_t i;

    if (n < sizeof(rep)) {
        lua_pushnil(L);
        lua_pushliteral(L, "a console reply of the wrong size");
        return 2;
    }

    memcpy(&rep, bytes, sizeof(rep));

    lua_createtable(L, 0, 8);

    lua_pushinteger(L, (lua_Integer)rep.error);
    lua_setfield(L, -2, "error");

    lua_pushboolean(L, rep.seen != 0);
    lua_setfield(L, -2, "seen");

    lua_pushinteger(L, (lua_Integer)rep.rows);
    lua_setfield(L, -2, "rows");
    lua_pushinteger(L, (lua_Integer)rep.cols);
    lua_setfield(L, -2, "cols");
    lua_pushboolean(L, rep.resized != 0);
    lua_setfield(L, -2, "resized");

    /* Clamped on the way out as well as on the way in. The struct arrived
     * from another process, and a length longer than the field it describes
     * is exactly the thing a declared shape is here to stop. */
    lua_pushlstring(L, rep.line,
                    (rep.length > CON_TEXT_MAX) ? CON_TEXT_MAX : rep.length);
    lua_setfield(L, -2, "line");

    /* The bytes typed, as an array of numbers - which is what the line
     * editor and the window manager both already expect. */
    lua_createtable(L, (int)((rep.nkeys > CON_KEYS_MAX)
                             ? CON_KEYS_MAX : rep.nkeys), 0);

    for (i = 0; i < rep.nkeys && i < CON_KEYS_MAX; i++) {
        lua_pushinteger(L, (lua_Integer)rep.keys[i]);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "keys");

    /* And the transitions, which are a different question from the bytes:
     * `keys` is what they meant, this is which key moved. */
    lua_createtable(L, (int)((rep.nevents > CON_EVENTS_MAX)
                             ? CON_EVENTS_MAX : rep.nevents), 0);

    for (i = 0; i < rep.nevents && i < CON_EVENTS_MAX; i++) {
        lua_createtable(L, 0, 6);
        key_fields(L, &rep.events[i]);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "events");

    lua_createtable(L, 0, 8);
    lua_pushinteger(L, (lua_Integer)rep.x);       lua_setfield(L, -2, "x");
    lua_pushinteger(L, (lua_Integer)rep.y);       lua_setfield(L, -2, "y");
    lua_pushinteger(L, (lua_Integer)rep.min_x);   lua_setfield(L, -2, "min_x");
    lua_pushinteger(L, (lua_Integer)rep.max_x);   lua_setfield(L, -2, "max_x");
    lua_pushinteger(L, (lua_Integer)rep.min_y);   lua_setfield(L, -2, "min_y");
    lua_pushinteger(L, (lua_Integer)rep.max_y);   lua_setfield(L, -2, "max_y");
    lua_pushinteger(L, (lua_Integer)rep.buttons); lua_setfield(L, -2, "buttons");
    lua_pushboolean(L, rep.moved != 0);           lua_setfield(L, -2, "moved");
    lua_setfield(L, -2, "pointer");

    return 1;
}

/*------------------------------------------------------------------------
 * The server's half: a request in, a reply out.
 *
 * This is the side a terminal uses, and it is why this is a kit at all.
 *----------------------------------------------------------------------*/

static int l_decode_request(lua_State *L)
{
    size_t n = 0;
    const char *bytes = luaL_checklstring(L, 1, &n);
    struct con_request req;

    if (n < sizeof(req)) {
        lua_pushnil(L);
        lua_pushliteral(L, "a console request of the wrong size");
        return 2;
    }

    memcpy(&req, bytes, sizeof(req));

    lua_createtable(L, 0, 4);

    lua_pushinteger(L, (lua_Integer)req.op);
    lua_setfield(L, -2, "op");

    lua_pushinteger(L, (lua_Integer)req.ticks);
    lua_setfield(L, -2, "ticks");

    /* Zero when the caller had no opinion, which is what a terminal draws
     * its ordinary output in. */
    lua_pushinteger(L, (lua_Integer)req.colour);
    lua_setfield(L, -2, "colour");

    /* Clamped: `length` is a number another process chose. */
    lua_pushlstring(L, req.text,
                    (req.length > CON_TEXT_MAX) ? CON_TEXT_MAX : req.length);
    lua_setfield(L, -2, "text");

    return 1;
}

static int l_encode_reply(lua_State *L)
{
    struct con_reply rep;

    luaL_checktype(L, 1, LUA_TTABLE);
    memset(&rep, 0, sizeof(rep));

    rep.error = field_u32(L, 1, "error", CON_OK);
    rep.seen  = field_u32(L, 1, "seen", 0);
    rep.rows  = field_u32(L, 1, "rows", 0);
    rep.cols  = field_u32(L, 1, "cols", 0);
    rep.resized = field_u32(L, 1, "resized", 0);

    lua_getfield(L, 1, "line");

    if (lua_isstring(L, -1)) {
        size_t n = 0;
        const char *s = lua_tolstring(L, -1, &n);

        rep.length = copy_text(rep.line, CON_TEXT_MAX, s, n);
    }

    lua_pop(L, 1);

    /* The bytes typed. An absent or empty table is none, which is what a
     * terminal answering `keys` says. */
    lua_getfield(L, 1, "keys");

    if (lua_istable(L, -1)) {
        lua_Integer n = (lua_Integer)lua_rawlen(L, -1);
        lua_Integer i;

        for (i = 1; i <= n && rep.nkeys < CON_KEYS_MAX; i++) {
            lua_rawgeti(L, -1, i);

            if (lua_isnumber(L, -1)) {
                rep.keys[rep.nkeys++] = (uint8_t)lua_tointeger(L, -1);
            }

            lua_pop(L, 1);
        }
    }

    lua_pop(L, 1);

    lua_getfield(L, 1, "events");

    if (lua_istable(L, -1)) {
        lua_Integer n = (lua_Integer)lua_rawlen(L, -1);
        lua_Integer i;

        for (i = 1; i <= n && rep.nevents < CON_EVENTS_MAX; i++) {
            lua_rawgeti(L, -1, i);

            if (lua_istable(L, -1)) {
                struct con_key *k = &rep.events[rep.nevents++];

                size_t n = 0;
                const char *text;

                k->code = (uint16_t)field_u32(L, -1, "code", 0);
                k->flags = (uint8_t)((field_u32(L, -1, "down", 0) ? CON_KEY_DOWN : 0u)
                                     | (field_u32(L, -1, "repeat", 0) ? CON_KEY_REPEAT : 0u));
                k->mods = (uint8_t)field_u32(L, -1, "mods", 0);
                k->base = field_u32(L, -1, "base", 0);

                lua_getfield(L, -1, "text");
                text = lua_isstring(L, -1) ? lua_tolstring(L, -1, &n) : NULL;

                for (size_t t = 0; text != NULL && t < n && t < sizeof k->text; t++) {
                    k->text[t] = text[t];
                }

                lua_pop(L, 1);
            }

            lua_pop(L, 1);
        }
    }

    lua_pop(L, 1);

    lua_getfield(L, 1, "pointer");

    if (lua_istable(L, -1)) {
        rep.x       = field_u32(L, -1, "x", 0);
        rep.y       = field_u32(L, -1, "y", 0);
        rep.min_x   = field_u32(L, -1, "min_x", 0);
        rep.max_x   = field_u32(L, -1, "max_x", 0);
        rep.min_y   = field_u32(L, -1, "min_y", 0);
        rep.max_y   = field_u32(L, -1, "max_y", 0);
        rep.buttons = field_u32(L, -1, "buttons", 0);
        rep.moved   = field_u32(L, -1, "moved", 0);
    }

    lua_pop(L, 1);

    lua_pushlstring(L, (const char *)&rep, sizeof(rep));
    return 1;
}

/*------------------------------------------------------------------------
 * The frame path, which does not go through Lua strings.
 *----------------------------------------------------------------------*/

/*
 * Empty a table's array part without freeing it.
 *
 * `lua_createtable` on every call is the thing this whole function exists
 * to avoid, so the caller's tables are reused and this is what makes that
 * safe: an old sixth key left behind when only five arrived would be read
 * as a sixth key.
 */
/*
 * A key event's fields into the table on top (`struct con_key`, K2): `code`
 * and `down` as before, and now `repeat`, `mods`, `base` and `text` - what
 * the console's Keymap Kit made of it. `text` is clamped to its 8 bytes,
 * since the struct came from another process.
 */
static void key_fields(lua_State *L, const struct con_key *k)
{
    size_t n = 0;

    while (n < sizeof k->text && k->text[n] != '\0') {
        n++;
    }

    lua_pushinteger(L, (lua_Integer)k->code);
    lua_setfield(L, -2, "code");
    lua_pushboolean(L, (k->flags & CON_KEY_DOWN) != 0);
    lua_setfield(L, -2, "down");
    lua_pushboolean(L, (k->flags & CON_KEY_REPEAT) != 0);
    lua_setfield(L, -2, "repeat");
    lua_pushboolean(L, (k->flags & CON_KEY_DEAD) != 0);
    lua_setfield(L, -2, "dead");
    lua_pushinteger(L, (lua_Integer)k->mods);
    lua_setfield(L, -2, "mods");
    lua_pushinteger(L, (lua_Integer)k->base);
    lua_setfield(L, -2, "base");
    lua_pushlstring(L, k->text, n);
    lua_setfield(L, -2, "text");
}

static void clear_array(lua_State *L, int idx, unsigned keep)
{
    lua_Integer n = (lua_Integer)lua_rawlen(L, idx);
    lua_Integer i;

    for (i = (lua_Integer)keep + 1; i <= n; i++) {
        lua_pushnil(L);
        lua_rawseti(L, idx, i);
    }
}

/* The sub-table at `field`, made once and reused afterwards. */
static void subtable(lua_State *L, int out, const char *field)
{
    lua_getfield(L, out, field);

    if (!lua_istable(L, -1)) {
        lua_pop(L, 1);
        lua_newtable(L);
        lua_pushvalue(L, -1);
        lua_setfield(L, out, field);
    }
}

/*
 * One `wait` exchange, start to finish, allocating nothing.
 *
 * **This exists because of a measurement.** `frames` said the window
 * manager allocates 4.2 KB a pass and that 3.63 KB of it - eighty-six per
 * cent - is in `wait_input`, the call it makes every pass whether or not
 * anything happened. Composing, which is eighty-eight per cent of the time,
 * allocates 0.02 KB.
 *
 * The garbage was the marshalling. A request is 1036 bytes and a reply
 * about 1400, and going through `sys.call_raw` means a Lua string for each,
 * plus a table to describe the request and four more to hold the answer -
 * built and dropped sixty times a second. Moving the console to a declared
 * struct took the collector out of the console *server* and put this into
 * every client on the frame path, which is the opposite of the point.
 *
 * So the whole exchange happens here: the request is built in a stack
 * buffer, the reply is decoded straight into tables the caller keeps, and
 * no Lua string is created at any point.
 *
 * `con.wait(cap, ticks, out)` - `out` is reused across calls, so whatever
 * reads it must be finished before the next call. The window manager is:
 * it uses `input` inside the pass that fetched it.
 */
static int l_wait(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    unsigned long ticks = (unsigned long)luaL_optinteger(L, 2, 0);
    int out;
    struct message msg, rep;
    struct con_request *req = (struct con_request *)msg.data;
    struct con_reply *r = (struct con_reply *)rep.data;
    uint32_t i;
    long status;

    luaL_checktype(L, 3, LUA_TTABLE);
    out = 3;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    req->op = CON_OP_WAIT;
    req->ticks = (uint32_t)ticks;

    status = kosmos_call(cap, &msg, &rep);

    if (status != 0 || rep.length < sizeof(*r)) {
        lua_pushnil(L);
        lua_pushliteral(L, "the console did not answer");
        return 2;
    }

    if (r->error != CON_OK) {
        lua_pushnil(L);
        lua_pushinteger(L, (lua_Integer)r->error);
        return 2;
    }

    /* The bytes typed. */
    subtable(L, out, "keys");

    for (i = 0; i < r->nkeys && i < CON_KEYS_MAX; i++) {
        lua_pushinteger(L, (lua_Integer)r->keys[i]);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    clear_array(L, lua_gettop(L), i);
    lua_pop(L, 1);

    /*
     * The transitions. Each is a table of its own, and those are reused as
     * well - a burst of key events would otherwise allocate one per event,
     * per pass, which is the same bug one level down.
     */
    subtable(L, out, "events");

    for (i = 0; i < r->nevents && i < CON_EVENTS_MAX; i++) {
        lua_rawgeti(L, -1, (lua_Integer)i + 1);

        if (!lua_istable(L, -1)) {
            lua_pop(L, 1);
            lua_newtable(L);
            lua_pushvalue(L, -1);
            lua_rawseti(L, -3, (lua_Integer)i + 1);
        }

        key_fields(L, &r->events[i]);
        lua_pop(L, 1);
    }

    clear_array(L, lua_gettop(L), i);
    lua_pop(L, 1);

    /*
     * The button transitions, in the same reused-table shape and for the
     * same reason: a click a pass, allocating a table each, is the
     * collector back on the frame path.
     *
     * These are what makes a click reliable. The pointer's `buttons`
     * below says what is held *now*, and a press and a release that both
     * happened since the last pass leave it saying nothing happened -
     * which is the bug a ThinkPad found (`hal/pointer_edges.c`).
     */
    subtable(L, out, "clicks");

    for (i = 0; i < r->nclicks && i < CON_CLICKS_MAX; i++) {
        lua_rawgeti(L, -1, (lua_Integer)i + 1);

        if (!lua_istable(L, -1)) {
            lua_pop(L, 1);
            lua_newtable(L);
            lua_pushvalue(L, -1);
            lua_rawseti(L, -3, (lua_Integer)i + 1);
        }

        lua_pushinteger(L, (lua_Integer)r->clicks[i].x);
        lua_setfield(L, -2, "x");
        lua_pushinteger(L, (lua_Integer)r->clicks[i].y);
        lua_setfield(L, -2, "y");
        lua_pushinteger(L, (lua_Integer)r->clicks[i].buttons);
        lua_setfield(L, -2, "buttons");
        lua_pop(L, 1);
    }

    clear_array(L, lua_gettop(L), i);
    lua_pop(L, 1);

    subtable(L, out, "pointer");
    lua_pushinteger(L, (lua_Integer)r->clicks_lost);
    lua_setfield(L, -2, "clicks_lost");
    lua_pushinteger(L, (lua_Integer)r->x);       lua_setfield(L, -2, "x");
    lua_pushinteger(L, (lua_Integer)r->y);       lua_setfield(L, -2, "y");
    lua_pushinteger(L, (lua_Integer)r->min_x);   lua_setfield(L, -2, "min_x");
    lua_pushinteger(L, (lua_Integer)r->max_x);   lua_setfield(L, -2, "max_x");
    lua_pushinteger(L, (lua_Integer)r->min_y);   lua_setfield(L, -2, "min_y");
    lua_pushinteger(L, (lua_Integer)r->max_y);   lua_setfield(L, -2, "max_y");
    lua_pushinteger(L, (lua_Integer)r->buttons); lua_setfield(L, -2, "buttons");
    lua_pushboolean(L, r->moved != 0);           lua_setfield(L, -2, "moved");
    lua_pushinteger(L, (lua_Integer)r->wheel);   lua_setfield(L, -2, "wheel");
    lua_pushinteger(L, (lua_Integer)r->dx);      lua_setfield(L, -2, "dx");
    lua_pushinteger(L, (lua_Integer)r->dy);      lua_setfield(L, -2, "dy");
    lua_pop(L, 1);

    lua_pushvalue(L, out);
    return 1;
}

/*
 * The sentence for a number.
 *
 * The protocol carries the number and this composes the sentence, which is
 * `CLAUDE.md`'s division: a server says which of a fixed set of things went
 * wrong, and whoever puts it in front of a person decides how to say it.
 * Here rather than in each caller so that two callers do not word the same
 * failure differently.
 */
static int l_message(lua_State *L)
{
    lua_Integer code = luaL_checkinteger(L, 1);
    const char *s;

    switch (code) {
    case CON_OK:             s = "no error"; break;
    case CON_ERR_BUSY:       s = "the console already has a reader"; break;
    case CON_ERR_NO_POINTER: s = "this machine has no pointer"; break;
    case CON_ERR_BAD_OP:     s = "the console did not understand that"; break;
    case CON_ERR_NO_READER:  s = "this cannot be read from"; break;
    case CON_ERR_END:        s = "the input has ended"; break;
    default:                 s = "console error"; break;
    }

    lua_pushstring(L, s);
    return 1;
}

static void set_int(lua_State *L, const char *name, lua_Integer v)
{
    lua_pushinteger(L, v);
    lua_setfield(L, -2, name);
}

/*
 * con.watch(console, endpoint) - true, or nil and a sentence.
 *
 * Asks the console to end its `CON_OP_WAIT` sleep when a caller arrives on
 * `endpoint` as well. The capability goes with the message and the kernel
 * copies it into the console's table, so the caller keeps its own.
 */
static int l_watch(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    long endpoint = (long)luaL_checkinteger(L, 2);
    struct message msg, rep;
    struct con_request *req = (struct con_request *)msg.data;
    struct con_reply *r = (struct con_reply *)rep.data;
    long status;

    if (endpoint < 0) {
        return luaL_argerror(L, 2, "an endpoint capability");
    }

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    msg.cap_plus_one = (uint32_t)(endpoint + 1) | CAP_SERVE;     /* to wait on it */
    req->op = CON_OP_WATCH;

    status = kosmos_call(cap, &msg, &rep);

    if (status != 0 || rep.length < sizeof(*r) || r->error != CON_OK) {
        lua_pushnil(L);
        lua_pushliteral(L, "the console would not watch it");
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * con.layout(console, text) - the layout's name, or nil and a sentence.
 *
 * `text` is a `.keys` file (`docs/keys.md`). The Keymap Kit reads it here,
 * in the caller's process, into a region of its own, and the region goes to
 * the console with `CON_OP_LAYOUT`; the console checks it and types with it
 * from the next key. A file that does not parse says which line and why,
 * and is never sent.
 */
static int l_layout(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    size_t len;
    const char *text = luaL_checklstring(L, 2, &len);
    unsigned long pages = (sizeof(struct keymap) + 4095u) / 4096u;
    struct message msg, rep;
    struct con_request *req = (struct con_request *)msg.data;
    struct con_reply *r = (struct con_reply *)rep.data;
    struct keymap_error err;
    struct keymap *km;
    char name[KEYMAP_NAME];
    long region, at, status;

    region = kosmos_mem_create(pages);
    at = region >= 0 ? kosmos_mem_map(region) : -1;

    if (at < 0) {
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }

        lua_pushnil(L);
        lua_pushliteral(L, "no memory for a layout");
        return 2;
    }

    km = (struct keymap *)(uintptr_t)at;

    if (keymap_parse(text, len, km, &err) != 0) {
        (void)kosmos_share_unmap((unsigned long)at, pages);
        (void)kosmos_cap_drop(region);
        lua_pushnil(L);

        if (err.line > 0) {
            lua_pushfstring(L, "line %d: %s", (int)err.line, err.message);
        } else {
            lua_pushstring(L, err.message);
        }

        return 2;
    }

    memcpy(name, km->name, sizeof(name));
    name[sizeof(name) - 1] = 0;
    (void)kosmos_share_unmap((unsigned long)at, pages);

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    msg.cap_plus_one = (uint32_t)(region + 1);
    req->op = CON_OP_LAYOUT;
    req->length = (uint32_t)sizeof(struct keymap);

    status = kosmos_call(cap, &msg, &rep);
    (void)kosmos_cap_drop(region);

    if (status != 0 || rep.length < sizeof(*r) || r->error != CON_OK) {
        lua_pushnil(L);
        lua_pushliteral(L, "the console would not take the layout");
        return 2;
    }

    lua_pushstring(L, name);
    return 1;
}

/* A code point as a Lua string, or "" for none. */
static void push_cp(lua_State *L, uint32_t cp)
{
    if (cp == 0 || cp > 0x10ffffu) {
        lua_pushliteral(L, "");
    } else {
        lua_pushfstring(L, "%U", (long)cp);
    }
}

/*
 * con.layout_keys(text) - what each key of a `.keys` file types, for a
 * picture of the keyboard; or nil and why. Returns
 *   { name = "Spanish (Latin American)",
 *     keys = { AD01 = { "q", "Q", "@", "", dead = { [3] = true } }, ... },
 *     dead = { { name = "acute", alone = "´", makes = { { "e", "é" }, ... } } } }
 * A dead level holds what the dead key types alone. Each key also holds
 * `code`, its evdev number.
 */
static int l_layout_keys(lua_State *L)
{
    size_t len;
    const char *text = luaL_checklstring(L, 1, &len);
    struct keymap *km = lua_newuserdatauv(L, sizeof(*km), 0);
    struct keymap_error err;

    if (keymap_parse(text, len, km, &err) != 0) {
        lua_pushnil(L);
        lua_pushfstring(L, "line %d: %s", (int)err.line, err.message);
        return 2;
    }

    lua_createtable(L, 0, 3);
    lua_pushstring(L, km->name);
    lua_setfield(L, -2, "name");

    lua_newtable(L);
    for (unsigned code = 0; code < KEYMAP_KEYS; code++) {
        const char *name = keymap_key_name(code);
        bool any = false;

        for (unsigned l = 0; l < KEYMAP_LEVELS; l++) {
            any = any || km->sym[code][l] != 0;
        }
        if (name == NULL || !any) {
            continue;
        }

        lua_createtable(L, KEYMAP_LEVELS, 1);
        lua_newtable(L);                                /* dead levels */
        for (unsigned l = 0; l < KEYMAP_LEVELS; l++) {
            uint32_t sym = km->sym[code][l];

            if ((sym & KEYMAP_DEAD) && (sym & ~KEYMAP_DEAD) < km->ndead) {
                push_cp(L, km->dead_alone[sym & ~KEYMAP_DEAD]);
                lua_pushboolean(L, 1);
                lua_rawseti(L, -3, (lua_Integer)l + 1);
            } else {
                push_cp(L, sym);
            }
            lua_rawseti(L, -3, (lua_Integer)l + 1);
        }
        lua_setfield(L, -2, "dead");
        lua_pushinteger(L, (lua_Integer)code);
        lua_setfield(L, -2, "code");
        lua_setfield(L, -2, name);
    }
    lua_setfield(L, -2, "keys");

    lua_createtable(L, (int)km->ndead, 0);
    for (uint32_t d = 0; d < km->ndead && d < KEYMAP_DEADS; d++) {
        lua_Integer n = 0;

        lua_createtable(L, 0, 3);
        lua_pushlstring(L, km->dead_name[d],
                        strnlen(km->dead_name[d], KEYMAP_DEADNAME));
        lua_setfield(L, -2, "name");
        push_cp(L, km->dead_alone[d]);
        lua_setfield(L, -2, "alone");
        lua_newtable(L);
        for (uint32_t c = 0; c < km->ncombo && c < KEYMAP_COMBOS; c++) {
            if (km->combo[c].dead != d) {
                continue;
            }
            lua_createtable(L, 2, 0);
            push_cp(L, km->combo[c].base);
            lua_rawseti(L, -2, 1);
            push_cp(L, km->combo[c].result);
            lua_rawseti(L, -2, 2);
            lua_rawseti(L, -2, ++n);
        }
        lua_setfield(L, -2, "makes");
        lua_rawseti(L, -2, (lua_Integer)d + 1);
    }
    lua_setfield(L, -2, "dead");
    return 1;
}

/*
 * con.set_repeat(console, delay_ms, interval_ms) - how a held key repeats, for
 * every keyboard. True, or nil and why.
 */
static int l_repeat(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer delay = luaL_checkinteger(L, 2);
    lua_Integer interval = luaL_checkinteger(L, 3);
    struct message msg, rep;
    struct con_request *req = (struct con_request *)msg.data;
    struct con_reply *r = (struct con_reply *)rep.data;

    if (delay < CON_REPEAT_DELAY_MIN || delay > CON_REPEAT_DELAY_MAX ||
        interval < CON_REPEAT_INTERVAL_MIN || interval > CON_REPEAT_INTERVAL_MAX) {
        lua_pushnil(L);
        lua_pushliteral(L, "a repeat out of range");
        return 2;
    }

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    req->op = CON_OP_REPEAT;
    req->delay_ms = (uint32_t)delay;
    req->interval_ms = (uint32_t)interval;

    if (kosmos_call(cap, &msg, &rep) != 0 || rep.length < sizeof(*r) ||
        r->error != CON_OK) {
        lua_pushnil(L);
        lua_pushliteral(L, "the console would not take the repeat");
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

void kosmos_console_kit(lua_State *L)
{
    static const luaL_Reg api[] = {
        { "encode_request", l_encode_request },
        { "decode_request", l_decode_request },
        { "encode_reply",   l_encode_reply },
        { "decode_reply",   l_decode_reply },
        { "message",        l_message },
        { "wait",           l_wait },
        { "watch",          l_watch },
        { "layout",         l_layout },
        { "layout_keys",    l_layout_keys },
        { "set_repeat",     l_repeat },
        { NULL, NULL }
    };

    luaL_newlib(L, api);

    /* The operations, by the names the namespace already uses for them, so
     * a caller writes `con.WRITE` rather than remembering that it is 1. */
    set_int(L, "WRITE",   CON_OP_WRITE);
    set_int(L, "WATCH",   CON_OP_WATCH);
    set_int(L, "READ",    CON_OP_READ);
    set_int(L, "KEYS",    CON_OP_KEYS);
    set_int(L, "WAIT",    CON_OP_WAIT);
    set_int(L, "POINTER", CON_OP_POINTER);
    set_int(L, "POLL",    CON_OP_POLL);
    set_int(L, "RAW",     CON_OP_RAW);
    set_int(L, "SIZE",    CON_OP_SIZE);
    set_int(L, "GRID",    CON_OP_GRID);
    set_int(L, "LAYOUT",  CON_OP_LAYOUT);
    set_int(L, "REPEAT",  CON_OP_REPEAT);

    set_int(L, "OK",             CON_OK);
    set_int(L, "ERR_BUSY",       CON_ERR_BUSY);
    set_int(L, "ERR_NO_POINTER", CON_ERR_NO_POINTER);
    set_int(L, "ERR_BAD_OP",     CON_ERR_BAD_OP);
    set_int(L, "ERR_NO_READER",  CON_ERR_NO_READER);
    set_int(L, "ERR_END",        CON_ERR_END);
    set_int(L, "ERR_LAYOUT",     CON_ERR_LAYOUT);

    /* What a `write` may carry, so a caller can split to it rather than
     * discovering the limit by having its text truncated. */
    set_int(L, "TEXT_MAX", CON_TEXT_MAX);
}
