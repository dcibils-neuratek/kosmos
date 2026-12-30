/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The network kit: `use("/Kosmos/Kits/network")`.
 *
 * `/Network` speaks a declared shape - `netproto.h` - and this is the side that
 * builds it. One place that knows the layout, so a program says
 * `net.ping(where, 1)` and never writes a byte offset.
 *
 * **A kit rather than a global**, so the rule the rest of the system runs on
 * still holds: this comes through the namespace, and a program that was not
 * given `use` has no kits. It is also why the capability is a *parameter* to
 * every call here rather than something this file finds for itself - what
 * you were not handed, you cannot reach, and a kit that resolved `/Network`
 * itself would be a back door around whoever decided not to mount it.
 *
 * **In C for the reason the console kit is**: a struct on the wire has one
 * layout, and two implementations of it in two languages is two chances to
 * disagree about padding. Not for speed - a ping happens when somebody
 * types.
 *
 * The addresses cross into Lua as strings of four bytes rather than as
 * `"10.0.2.15"`, and back the same way. Text is a *presentation* and
 * `ping.lua` is where it belongs; a kit that parsed dotted quads would be
 * deciding how somebody else writes an address, which is the same argument
 * `hal_pointer_poll` makes about device units.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "netproto.h"
#include "tcpring.h"

#include "lua.h"
#include "lauxlib.h"

static void set_int(lua_State *L, const char *name, lua_Integer v)
{
    lua_pushinteger(L, v);
    lua_setfield(L, -2, name);
}

/* An address out of Lua: four bytes, exactly. Anything else is a caller
 * that built one wrong, and saying so beats sending to 0.0.0.0. */
static void take_addr(lua_State *L, int at, struct net_addr *out)
{
    size_t len = 0;
    const char *s = lua_isnoneornil(L, at) ? NULL
                                           : luaL_checklstring(L, at, &len);

    memset(out, 0, sizeof(*out));

    if (s == NULL) {
        return;
    }

    if (len != 4) {
        luaL_error(L, "an address is four bytes, not %d", (int)len);
        return;
    }

    memcpy(out->byte, s, 4);
}

static void push_addr(lua_State *L, const struct net_addr *a)
{
    lua_pushlstring(L, (const char *)a->byte, 4);
}

/* An interface, between its number (`NET_IFACE_*`) and its word. */
static const char *iface_word(unsigned iface)
{
    return iface == NET_IFACE_WIRED ? "wired" : iface == NET_IFACE_RADIO ? "radio" : "none";
}

static unsigned check_iface(lua_State *L, int at)
{
    const char *word = luaL_checkstring(L, at);

    if (strcmp(word, "wired") == 0) return NET_IFACE_WIRED;
    if (strcmp(word, "radio") == 0) return NET_IFACE_RADIO;

    return (unsigned)luaL_error(L, "an interface is \"wired\" or \"radio\", not %s", word);
}

/* A field of a settings table that is an address, if it is there. */
static void opt_addr(lua_State *L, int t, const char *name, struct net_addr *out)
{
    if (lua_getfield(L, t, name) != LUA_TNIL) {
        take_addr(L, -1, out);
    }

    lua_pop(L, 1);
}

/* An interface's settings, as `net.ifconfig` takes them; false when none
 * have been said. */
static void push_ifconf(lua_State *L, const struct net_ifconf *c)
{
    if ((c->flags & NET_IF_SET) == 0) {
        lua_pushboolean(L, 0);
        return;
    }

    lua_createtable(L, 0, 6);
    lua_pushboolean(L, (c->flags & NET_IF_MANUAL) != 0);
    lua_setfield(L, -2, "manual");
    lua_pushboolean(L, (c->flags & NET_IF_OWN_GATEWAY) != 0);
    lua_setfield(L, -2, "own_gateway");
    lua_pushlstring(L, (const char *)c->address, 4);
    lua_setfield(L, -2, "address");
    lua_pushlstring(L, (const char *)c->netmask, 4);
    lua_setfield(L, -2, "netmask");
    lua_pushlstring(L, (const char *)c->gateway, 4);
    lua_setfield(L, -2, "gateway");

    if ((c->flags & NET_IF_OWN_DNS) != 0) {
        unsigned n = c->dns_count < NET_DNS_MAX ? c->dns_count : NET_DNS_MAX;

        lua_createtable(L, (int)n, 0);

        for (unsigned i = 0; i < n; i++) {
            lua_pushlstring(L, (const char *)c->dns[i], 4);
            lua_rawseti(L, -2, (lua_Integer)i + 1);
        }

        lua_setfield(L, -2, "dns");
    }
}

/*
 * A failure, as its number and as a sentence.
 *
 * The number is what a program compares - `net.ERR_NO_ROUTE` - and the
 * sentence what it shows a person. Every program that showed one kept its
 * own table of them, and three of those tables - `fetch`, `telnet` and the
 * browser's - called 4 "no route", which is 3; so the browser said "could
 * not connect: 3" for the one failure everybody meets, a page asked for
 * before the machine had its address. Said once, here, beside the numbers
 * `netproto.h` gives them.
 */
static const char *sentence(uint32_t status)
{
    switch (status) {
    case NET_ERR_BAD_OP:      return "the network stack did not understand the request";
    case NET_ERR_NO_CARD:     return "this machine has no network";
    case NET_ERR_NO_ROUTE:    return "no route to it: this machine has no address, "
                                     "or nothing here knows the way";
    case NET_ERR_UNREACHABLE: return "nobody answered for that address";
    case NET_ERR_FULL:        return "too many at once";
    case NET_ERR_BAD_ADDRESS: return "that is not an address";
    case NET_ERR_REFUSED:     return "connection refused";
    case NET_ERR_CLOSED:      return "the connection is over";
    case NET_ERR_TIMEOUT:     return "nobody answered in time";
    case NET_ERR_NO_HANDLE:   return "no such connection";
    case NET_ERR_NO_RESOLVER: return "no DNS server is configured";
    case NET_ERR_NO_NAME:     return "there is no such name";
    case NET_ERR_IN_USE:      return "that port is bound already";
    default:                  return "the network stack did not answer";
    }
}

/* nil, the number, and the sentence. */
static int failed(lua_State *L, uint32_t status)
{
    lua_pushnil(L);
    lua_pushinteger(L, (lua_Integer)status);
    lua_pushstring(L, sentence(status));
    return 3;
}

/*
 * One exchange with the stack, in C.
 *
 * The request and the reply are structs on this stack and never Lua
 * strings: `frames` found that a request going out through `sys.call_raw`
 * costs a Lua string each way. What a caller is handed is still a fresh
 * table where it is handed one - `l_info` and `l_ping` make theirs - since
 * these are calls made when somebody types, and a connection's bytes go
 * through its ring rather than through here.
 */
static long exchange(lua_State *L, long cap, const struct net_request *req,
                     struct net_reply *out)
{
    struct message msg, rep;
    long status;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*req);
    memcpy(msg.data, req, sizeof(*req));

    status = kosmos_call(cap, &msg, &rep);

    if (status != 0 || rep.length < sizeof(*out)) {
        out->status = ~0u;              /* no answer: a number, not garbage */
        return -1;
    }

    memcpy(out, rep.data, sizeof(*out));

    (void)L;
    return 0;
}

/*
 * `net.info(cap)` - what this stack is.
 *
 * A table, or nil and a reason. `has_card` false is not an error: a machine
 * with no network is a machine, and a program that asks should be told
 * rather than raised at.
 */
static int l_info(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_INFO;

    if (exchange(L, cap, &req, &rep) != 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    lua_createtable(L, 0, 6);

    lua_pushboolean(L, rep.has_card != 0);
    lua_setfield(L, -2, "card");

    lua_pushlstring(L, (const char *)rep.mac, sizeof(rep.mac));
    lua_setfield(L, -2, "mac");

    set_int(L, "mtu", (lua_Integer)rep.mtu);

    push_addr(L, &rep.address);
    lua_setfield(L, -2, "address");
    push_addr(L, &rep.netmask);
    lua_setfield(L, -2, "netmask");
    push_addr(L, &rep.gateway);
    lua_setfield(L, -2, "gateway");
    push_addr(L, &rep.dns);
    lua_setfield(L, -2, "dns");

    /* How the address was come by, as a word. */
    lua_pushstring(L, rep.addressed_by == NET_ADDRESS_GIVEN  ? "given"
                    : rep.addressed_by == NET_ADDRESS_ASKING ? "asking"
                    : rep.addressed_by == NET_ADDRESS_LEASED ? "dhcp" : "none");
    lua_setfield(L, -2, "addressed_by");

    /* A lease: for how long, how long it has left, and who gave it. */
    set_int(L, "lease_seconds", (lua_Integer)rep.lease_seconds);
    set_int(L, "lease_left", (lua_Integer)rep.lease_left_seconds);
    push_addr(L, &rep.lease_from);
    lua_setfield(L, -2, "lease_from");

    /* Which interface frames go through, whether the cable is turned off,
     * and each interface's own settings (`NET_OP_IFCONFIG`). */
    lua_pushstring(L, iface_word(rep.iface));
    lua_setfield(L, -2, "iface");
    lua_pushboolean(L, (rep.off & (1u << (NET_IFACE_WIRED - 1u))) != 0);
    lua_setfield(L, -2, "wired_off");

    /* The cable's link: "up", "down", "unsaid" or "none", and its speed
     * in Mb/s and its duplex, "full" or "half", where its driver says. */
    lua_createtable(L, 0, 3);
    lua_pushstring(L, rep.wired_link == NET_WIRED_UP ? "up"
                    : rep.wired_link == NET_WIRED_DOWN ? "down"
                    : rep.wired_link == NET_WIRED_UNSAID ? "unsaid" : "none");
    lua_setfield(L, -2, "state");
    set_int(L, "mbps", (lua_Integer)rep.wired_mbps);

    if (rep.wired_duplex != NET_DUPLEX_UNSAID) {
        lua_pushstring(L, rep.wired_duplex == NET_DUPLEX_FULL ? "full" : "half");
        lua_setfield(L, -2, "duplex");
    }

    lua_setfield(L, -2, "wired_link");

    lua_createtable(L, 0, NET_IFACES);

    for (unsigned k = 1; k <= NET_IFACES; k++) {
        push_ifconf(L, &rep.conf[k - 1u]);
        lua_setfield(L, -2, iface_word(k));
    }

    lua_setfield(L, -2, "settings");

    return 1;
}

/*
 * `net.link(cap, "wired", on)` - the cable turned off or on
 * (`NET_OP_LINK`). Answered at once; `net.info` says what came of it.
 */
static int l_link(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    unsigned iface = check_iface(L, 2);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_LINK;
    req.handle = iface;
    req.flags = lua_toboolean(L, 3) ? NET_LINK_ON : 0u;

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* The kinds' words, by `NET_ADAPTER_*`. */
static const char *const adapter_words[NET_ADAPTER_KINDS + 1u] = {
    NULL, "ethernet", "usb", "wifi",
};

/*
 * `net.adapters(cap)` - every adapter, the first used first
 * (`NET_OP_ADAPTERS`): `kind` is "ethernet", "usb" or "wifi", `link` "up",
 * "down" or "unsaid", and `changed` the seconds since its link changed, nil
 * when it has not. `gone` is one unplugged, or whose driver is not answering.
 * And after them the order of the kinds, `{ "ethernet", "usb", "wifi" }`.
 */
static int l_adapters(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct net_adapters all;
    unsigned i;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_ADAPTERS;

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK || rep.length != sizeof(all)) {
        return failed(L, rep.status);
    }

    memcpy(&all, rep.payload, sizeof(all));
    lua_createtable(L, NET_ADAPTERS_MOST, 0);

    for (i = 0; i < all.count && i < NET_ADAPTERS_MOST; i++) {
        struct net_adapter a = all.at[i];

        if (a.kind == 0 || a.kind > NET_ADAPTER_KINDS) {
            break;
        }

        lua_createtable(L, 0, 7);
        lua_pushstring(L, adapter_words[a.kind]);
        lua_setfield(L, -2, "kind");
        lua_pushstring(L, a.link == NET_WIRED_UP ? "up" : a.link == NET_WIRED_DOWN ? "down" : "unsaid");
        lua_setfield(L, -2, "link");
        lua_pushinteger(L, a.mbps);
        lua_setfield(L, -2, "mbps");
        lua_pushboolean(L, (a.state & NET_ADAPTER_IN_USE) != 0);
        lua_setfield(L, -2, "in_use");
        lua_pushboolean(L, (a.state & NET_ADAPTER_OFF) != 0);
        lua_setfield(L, -2, "off");
        lua_pushboolean(L, (a.state & NET_ADAPTER_GONE) != 0);
        lua_setfield(L, -2, "gone");
        lua_pushboolean(L, (a.state & NET_ADAPTER_SILENT) != 0);
        lua_setfield(L, -2, "silent");
        lua_pushlstring(L, (const char *)a.mac, sizeof(a.mac));
        lua_setfield(L, -2, "mac");

        if ((a.state & NET_ADAPTER_CHANGED) != 0) {
            lua_pushinteger(L, a.changed_seconds);
            lua_setfield(L, -2, "changed");
        }

        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_createtable(L, NET_ADAPTER_KINDS, 0);

    for (i = 0; i < NET_ADAPTER_KINDS && all.order[i] <= NET_ADAPTER_KINDS; i++) {
        lua_pushstring(L, adapter_words[all.order[i]]);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    return 2;
}

/* `net.order(cap, { "usb", "ethernet", "wifi" })` - which is used first
 * (`NET_OP_ORDER`). A word that is no kind is an error. */
static int l_order(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    unsigned k;

    luaL_checktype(L, 2, LUA_TTABLE);
    memset(&req, 0, sizeof(req));
    req.op = NET_OP_ORDER;

    while (req.length < NET_ADAPTER_KINDS
           && lua_rawgeti(L, 2, (lua_Integer)req.length + 1) == LUA_TSTRING) {
        const char *word = lua_tostring(L, -1);

        for (k = 1; k <= NET_ADAPTER_KINDS && strcmp(word, adapter_words[k]) != 0; k++) {
        }

        luaL_argcheck(L, k <= NET_ADAPTER_KINDS, 2, "an adapter is \"ethernet\", \"usb\" or \"wifi\"");
        req.payload[req.length++] = (uint8_t)k;
        lua_pop(L, 1);
    }

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `net.ifconfig(cap, "wired" | "radio", settings)` - an interface's own
 * settings (`NET_OP_IFCONFIG`), or nil to forget them:
 *
 *   { manual = true, address = A, netmask = M, gateway = G,   -- by hand
 *     dns = { D1, D2 },                                        -- own DNS
 *     own_gateway = true }                                     -- over a lease's
 *
 * each address four bytes. Without `manual`, DHCP; without `dns`, the
 * network's DNS servers.
 *
 * A fourth argument names a Wi-Fi network, with "radio": the settings are
 * that network's own, used whenever the radio is joined to it.
 */
static int l_ifconfig(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    unsigned iface = check_iface(L, 2);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_IFCONFIG;
    req.handle = iface;

    if (!lua_isnoneornil(L, 4)) {
        size_t length;
        const char *name = luaL_checklstring(L, 4, &length);

        if (iface != NET_IFACE_RADIO || length == 0 || length > NET_NETWORK_MAX) {
            return luaL_error(L, "a network's name is 1 to %d bytes, with \"radio\"",
                              (int)NET_NETWORK_MAX);
        }

        req.flags = NET_IF_NAMED;
        memcpy(req.payload, name, length);
        req.length = NET_NETWORK_MAX;
    }

    if (lua_istable(L, 3)) {
        req.flags |= NET_IF_SET;

        if (lua_getfield(L, 3, "manual") != LUA_TNIL && lua_toboolean(L, -1)) {
            req.flags |= NET_IF_MANUAL;
        }
        lua_pop(L, 1);

        if (lua_getfield(L, 3, "own_gateway") != LUA_TNIL && lua_toboolean(L, -1)) {
            req.flags |= NET_IF_OWN_GATEWAY;
        }
        lua_pop(L, 1);

        opt_addr(L, 3, "address", &req.address);
        opt_addr(L, 3, "netmask", &req.netmask);
        opt_addr(L, 3, "gateway", &req.gateway);

        if (lua_getfield(L, 3, "dns") == LUA_TTABLE) {
            lua_Integer n = luaL_len(L, -1);

            if (n < 1 || n > (lua_Integer)NET_DNS_MAX) {
                return luaL_error(L, "between 1 and %d DNS servers, not %d", (int)NET_DNS_MAX, (int)n);
            }

            req.flags |= NET_IF_OWN_DNS;

            for (lua_Integer i = 1; i <= n; i++) {
                struct net_addr a;

                lua_geti(L, -1, i);
                take_addr(L, -1, &a);
                lua_pop(L, 1);
                memcpy(req.payload + req.length, a.byte, 4);
                req.length += 4u;
            }
        }
        lua_pop(L, 1);
    } else if (!lua_isnoneornil(L, 3)) {
        return luaL_error(L, "an interface's settings are a table, or nil to forget them");
    }

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `net.dhcp(cap)` - ask the network for an address. Answered at once;
 * `net.info` says when there is one.
 */
static int l_dhcp(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_DHCP;

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `net.resolve(cap, name [, ticks])` - a name, as four numbers.
 *
 * Blocks until the resolver answers or the stack gives up, which is what a
 * lookup is. The stack itself does not block: it parks this caller and goes
 * on serving everybody else, the same way `ping` and `accept` do.
 */
static int l_resolve(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    size_t len = 0;
    const char *name = luaL_checklstring(L, 2, &len);
    struct net_request req;
    struct net_reply rep;

    if (len == 0 || len > NET_PAYLOAD_MAX) {
        lua_pushnil(L);
        lua_pushliteral(L, "that is not a name");
        return 2;
    }

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_RESOLVE;
    req.length = (uint32_t)len;
    req.wait_ticks = (uint32_t)luaL_optinteger(L, 3, 0);
    memcpy(req.payload, name, len);

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushlstring(L, (const char *)rep.address.byte, 4);
    return 1;
}

/* `net.configure(cap, address, netmask, gateway [, dns])` */
static int l_configure(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_CONFIG;

    take_addr(L, 2, &req.address);
    take_addr(L, 3, &req.netmask);
    take_addr(L, 4, &req.gateway);
    take_addr(L, 5, &req.dns);

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `net.ping(cap, address, seq [, payload])` - one echo, and the answer.
 *
 * **This blocks until the reply comes back or the stack gives up on it**,
 * which is what a ping is. The stack does not block: it parks this caller
 * and goes on serving, so one program waiting on a host that is not there
 * does not stop another from reading a file. That is the whole reason the
 * stack is a server rather than this kit doing the work.
 *
 * Returns a table with the round trip in *counter ticks*, undecoded. The
 * caller divides by `counter_hz` from `/Devices/cpu`, because that is 62.5 MHz
 * under QEMU's TCG and 24 MHz when the same machine runs under `hvf`, and a
 * kit that converted here would bake one of them in.
 */
static int l_ping(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    size_t len = 0;
    const char *payload = luaL_optlstring(L, 4, "", &len);

    memset(&req, 0, sizeof(req));
    req.op  = NET_OP_PING;
    req.seq = (uint32_t)luaL_checkinteger(L, 3);

    take_addr(L, 2, &req.to);

    if (len > NET_PAYLOAD_MAX) {
        len = NET_PAYLOAD_MAX;
    }

    req.length = (uint32_t)len;
    memcpy(req.payload, payload, len);

    if (exchange(L, cap, &req, &rep) != 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    if (rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_createtable(L, 0, 5);

    set_int(L, "seq",   (lua_Integer)rep.seq);
    set_int(L, "ttl",   (lua_Integer)rep.ttl);
    set_int(L, "ticks", (lua_Integer)rep.ticks);
    set_int(L, "bytes", (lua_Integer)rep.length);

    push_addr(L, &rep.from);
    lua_setfield(L, -2, "from");

    return 1;
}

/*------------------------------------------------------------------------
 * Connections.
 *
 * The bytes are in a region both sides hold, so what these do is arithmetic
 * on two indices and a `memcpy`. Nothing here builds a message per byte, and
 * `tcpring.h` says why that matters before the first one moved.
 *----------------------------------------------------------------------*/

/*
 * The region a connection's rings live in, mapped in this process. Held in
 * a Lua userdata so it goes when the handle does - which this comment said
 * for months with nothing to make it true: there was no `__gc`, so every
 * connection a program ever made stayed mapped in it, 36 KB and a
 * capability each. `l_gc` below is that.
 */
struct ring_handle {
    struct tcp_ring *ring;
    long             cap;
    uint64_t         handle;
    long             net_cap;
    int              closed;        /* `close` was asked for */
    int              datagram;      /* a port bound (`net.udp`), not a stream */
    int              tun;           /* and of those, the tunnel's (`net.tun`) */
    uint32_t         port;          /* and which */

    /* Where it is in the poll set this call is building, and which call
     * that is, so a connection named for reading and for writing is one
     * entry with both wants. */
    uint32_t         poll_round;
    uint32_t         poll_index;
};

/*
 * **Made with nothing in it.** A handle is Lua userdata, and Lua does not
 * clear the memory it hands out: every field not set is what the memory
 * held before. `closed`, `poll_round` and `poll_index` were not set, so a
 * stale round that equalled a poll's own made a stale index a place in the
 * set - and the shell died of a page fault in `x86-network` under the
 * gate's load on 30 September, once the allocator reused memory
 * differently. Both constructors clear the whole handle first
 * (`tools/run_network.py`, FRESH POLL, reproduces it on purpose).
 */

static struct ring_handle *checkring(lua_State *L, int at)
{
    return (struct ring_handle *)luaL_checkudata(L, at, "kosmos.tcp");
}

/*
 * `net.connect(cap, address, port [, at_once [, ring_bytes]])` - open one,
 * and get a handle; with `at_once`, while it is still opening
 * (`NET_CONNECT_AT_ONCE`); with `ring_bytes`, a ring each way of at least
 * that (`netproto.h`).
 *
 * **This blocks until the far end answers or the stack gives up.** The stack
 * does not: it parks this caller in `call` and goes on serving, the same
 * arrangement `ping` uses. What comes back is a capability to the region
 * holding the two rings, which is mapped here and never travels again.
 */
static int l_connect(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;
    struct ring_handle *h;
    long at;
    long region;

    memset(&req, 0, sizeof(req));
    req.op   = NET_OP_CONNECT;
    req.port = (uint32_t)luaL_checkinteger(L, 3);

    /* `at_once`: the connection back while it is still opening. */
    if (lua_toboolean(L, 4)) {
        req.flags = NET_CONNECT_AT_ONCE;
    }

    {
        lua_Integer ask = luaL_optinteger(L, 5, 0);

        req.ring_bytes = ask > 0 && ask < 0x40000000 ? (uint32_t)ask : 0u;
    }

    take_addr(L, 2, &req.to);

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    memcpy(&rep, out.data, sizeof(rep));

    if (rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    if (out.cap_plus_one == 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the stack opened it but sent no rings");
        return 2;
    }

    region = (long)out.cap_plus_one - 1;
    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        lua_pushnil(L);
        lua_pushliteral(L, "the rings could not be mapped");
        return 2;
    }

    h = (struct ring_handle *)lua_newuserdatauv(L, sizeof(*h), 0);
    memset(h, 0, sizeof(*h));           /* userdata is not cleared: see above */
    h->ring    = (struct tcp_ring *)(uintptr_t)at;
    h->cap     = region;
    h->handle  = rep.handle;
    h->net_cap = cap;

    luaL_setmetatable(L, "kosmos.tcp");

    return 1;
}

/*
 * `conn:write(text)` - into the ring, then tell the stack.
 *
 * Returns how many bytes were taken, which may be fewer than were offered:
 * the ring is finite and a caller that is faster than the network has to
 * find that out. Silently dropping the rest would be a connection that
 * loses data with no error anywhere.
 */
static int l_write(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    luaL_argcheck(L, !h->datagram, 1, "a port for datagrams is written with send");

    size_t len = 0;
    const char *text = luaL_checklstring(L, 2, &len);
    struct net_request req;
    struct message msg, out;
    uint32_t write = h->ring->out_write;
    uint32_t space = tcp_ring_space(h->ring->bytes, write,
                                    tcp_ring_acquire(&h->ring->out_read));
    size_t take = (len > space) ? space : len;
    size_t i;

    for (i = 0; i < take; i++) {
        tcp_ring_out(h->ring)[(write + i) % h->ring->bytes]
            = (uint8_t)text[i];
    }

    tcp_ring_publish(&h->ring->out_write, write + (uint32_t)take);

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_PUSH;
    req.handle = h->handle;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    (void)kosmos_call(h->net_cap, &msg, &out);

    lua_pushinteger(L, (lua_Integer)take);
    return 1;
}

/*
 * `conn:read([most])` - whatever has arrived, or at most `most` of it; nil
 * when nothing has.
 *
 * Nil means nothing is waiting, which is not an error and not the end: a
 * closed connection is `conn:closed()`, and the bytes already in the ring
 * are readable after it. A far end that sent a line and hung up sent that
 * line.
 */
static int l_read(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    luaL_argcheck(L, !h->datagram, 1, "a port for datagrams is read with receive");

    uint32_t read = h->ring->in_read;
    uint32_t ready = tcp_ring_ready(tcp_ring_acquire(&h->ring->in_write),
                                    read);
    lua_Integer most = luaL_optinteger(L, 2, 0);
    luaL_Buffer b;
    uint32_t i;

    if (ready == 0) {
        lua_pushnil(L);
        return 1;
    }

    /* At most `most`, when asked: the rest stays in the ring for the next
     * read. A caller with a buffer of its own size says so - the TLS kit's
     * is 16 KB, and it kept the first 16 KB of whatever came and dropped
     * the rest while the ring was no bigger than that (10 October 2026). */
    if (most > 0 && (lua_Integer)ready > most) {
        ready = (uint32_t)most;
    }

    luaL_buffinit(L, &b);

    for (i = 0; i < ready; i++) {
        luaL_addchar(&b, (char)tcp_ring_in(h->ring)[(read + i)
                                                    % h->ring->bytes]);
    }

    tcp_ring_publish(&h->ring->in_read, read + ready);
    luaL_pushresult(&b);

    return 1;
}

/*
 * `conn:read_into(at, cap)` - whatever has arrived, at most `cap` bytes of
 * it, copied to `at` in a mapped region of this process's; how many, or nil
 * when nothing has (`docs/screens.md` step 2).
 *
 * `read` makes a Lua string of what it takes, which is right for a line and
 * wrong for a picture: Remote Screen takes a VNC server's rectangles, which
 * are a screen's worth of bytes when a window is dragged across it, and
 * whose next reader is C - the inflater, then the tile reader. So this is
 * the ring to the region with two copies, its end and its start when it has
 * wrapped, and the bytes are never a Lua value. A closed connection reads
 * what was left, as `read` does.
 */
static int l_read_into(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    luaL_argcheck(L, !h->datagram, 1, "a port for datagrams is read with receive");

    uint8_t *at = (uint8_t *)(uintptr_t)luaL_checkinteger(L, 2);
    lua_Integer cap = luaL_checkinteger(L, 3);
    uint32_t read = h->ring->in_read;
    uint32_t ready = tcp_ring_ready(tcp_ring_acquire(&h->ring->in_write), read);
    uint32_t bytes = h->ring->bytes, from, first;

    if (at == NULL || cap < 0) {
        return luaL_error(L, "read_into: needs a mapped region and its room");
    }

    if (ready == 0 || cap == 0) {
        lua_pushnil(L);
        return 1;
    }

    if ((lua_Integer)ready > cap) {
        ready = (uint32_t)cap;
    }

    from = read % bytes;
    first = bytes - from < ready ? bytes - from : ready;

    memcpy(at, tcp_ring_in(h->ring) + from, first);
    memcpy(at + first, tcp_ring_in(h->ring), ready - first);

    tcp_ring_publish(&h->ring->in_read, read + ready);
    lua_pushinteger(L, (lua_Integer)ready);
    return 1;
}

/*
 * `conn:wait(ticks)` - block until something arrives or it closes.
 *
 * The alternative is a loop calling `read`, which is a process that never
 * blocks and a core that is gone - the same measurement that put a deadline
 * in every other server's receive.
 */
static int l_wait(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_WAIT;
    req.handle = h->handle;
    req.wait_ticks = (uint32_t)luaL_optinteger(L, 2, 0);

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(h->net_cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        lua_pushboolean(L, 0);
        return 1;
    }

    memcpy(&rep, out.data, sizeof(rep));
    lua_pushboolean(L, rep.status == NET_OK);

    return 1;
}

static int l_closed(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    lua_pushboolean(L, h->ring->closed != 0);
    return 1;
}

/* One operation on this connection that needs nothing but its handle. */
static void tell(struct ring_handle *h, uint32_t op)
{
    struct net_request req;
    struct message msg, out;

    memset(&req, 0, sizeof(req));
    req.op     = op;
    req.handle = h->handle;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    (void)kosmos_call(h->net_cap, &msg, &out);
}

/* This end is done sending: the FIN, once the ring has gone. */
static void send_close(struct ring_handle *h)
{
    h->closed = 1;
    tell(h, NET_OP_CLOSE);
}

/* `conn:wrong_password()`: the firewall counts one from the other end. */
static int l_wrong_password(lua_State *L)
{
    tell(checkring(L, 1), NET_OP_WRONG_PASSWORD);
    return 0;
}

static int l_close(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    if (h->ring != NULL) {
        send_close(h);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `conn:abort()`: done both ways, now. The far end is told to stop. */
static int l_abort(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    h->closed = 1;
    tell(h, NET_OP_ABORT);
    return 0;
}

/*
 * The connection gone from Lua: closed, if its program never said so, and
 * its ring let go - unmapped first and the capability dropped after, since
 * a region's pages live as long as a capability does and not a mapping.
 * The stack gives its slot back once TCP is finished with it too.
 */
static int l_gc(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    if (h->ring == NULL) {
        return 0;
    }

    if (!h->closed) {
        send_close(h);
    }

    /* The share window's call: `kosmos_unmap` refuses a region's address,
     * and dropping the capability of a region still mapped is how its pages
     * come to be freed under a mapping (`net.c`, `conn_free`). */
    if (kosmos_share_unmap((unsigned long)(uintptr_t)h->ring,
                           tcp_ring_pages(h->ring->bytes)) == 0) {
        (void)kosmos_cap_drop(h->cap);
    }

    h->ring = NULL;
    return 0;
}

/*
 * `net.listen(cap, port)` - answer on a port.
 *
 * Returns a plain handle rather than a userdata, because a listener has no
 * ring: there is nothing to map and nothing to free but the slot. What comes
 * out of `accept` is the connection, and that is a userdata like any other.
 */
static int l_listen(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op   = NET_OP_LISTEN;
    req.port = (uint32_t)luaL_checkinteger(L, 2);

    if (exchange(L, cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushinteger(L, (lua_Integer)rep.handle);
    return 1;
}

/*
 * `net.accept(cap, listener)` - park until somebody connects.
 *
 * **This blocks and the stack does not.** The caller sits inside `call`
 * while the stack goes on answering everything else, which is the same
 * arrangement `connect` and `ping` use and the reason a server written on
 * this does not need threads to stay responsive to its own other requests.
 */
static int l_accept(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;
    struct ring_handle *h;
    long region, at;

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_ACCEPT;
    req.handle = (uint64_t)luaL_checkinteger(L, 2);

    /* How long to wait for somebody, in scheduler ticks; nothing means for
     * ever, which is what a program with only one thing to do wants. An
     * event loop passes a deadline - see NET_OP_ACCEPT in `net.c` for the
     * race that makes it necessary. */
    req.wait_ticks = (uint32_t)luaL_optinteger(L, 3, 0);

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    memcpy(&rep, out.data, sizeof(rep));

    if (rep.status != NET_OK || out.cap_plus_one == 0) {
        return failed(L, rep.status);
    }

    region = (long)out.cap_plus_one - 1;
    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        lua_pushnil(L);
        lua_pushliteral(L, "the rings could not be mapped");
        return 2;
    }

    h = (struct ring_handle *)lua_newuserdatauv(L, sizeof(*h), 0);
    memset(h, 0, sizeof(*h));           /* userdata is not cleared: see above */
    h->ring    = (struct tcp_ring *)(uintptr_t)at;
    h->cap     = region;
    h->handle  = rep.handle;
    h->net_cap = cap;

    luaL_setmetatable(L, "kosmos.tcp");

    /* And who it is from, because a server that cannot say who connected
     * cannot keep a log worth reading. */
    push_addr(L, &rep.from);

    return 2;
}

/*
 * `net.poll(cap, reading, writing, listener, ticks)` - wait on several at
 * once, and hear which are ready and whether somebody has arrived.
 *
 * **This is the `select` the system has wanted six times** and the reason a
 * server can serve more than one request at a time here: with it, `httpd`
 * runs a coroutine per connection and resumes whichever is ready. Without
 * it, everything that needed to watch two things settled for a timer.
 *
 * **The set goes in a region, which this process keeps and sends with each
 * call** (`netproto.h`, `NET_OP_POLL`): an entry a connection - its handle
 * and what is wanted of it - and the stack writes back what is so. It was a
 * bitmask in the request, which held a machine to sixteen connections. The
 * region grows when a call needs more room and is otherwise the same one,
 * so a server's loop makes no garbage and no region per pass.
 */
static struct {
    long                   region;
    struct net_poll_entry *set;
    unsigned long          pages;
    uint32_t               capacity;
    uint32_t               round;
} pollset = { -1, NULL, 0, 0, 0 };

/* Room for `want` entries, the region made larger when it has not. */
static bool pollset_room(uint32_t want)
{
    unsigned long pages;
    long region, at;

    if (pollset.set != NULL && want <= pollset.capacity) {
        return true;
    }

    pages = ((unsigned long)want * sizeof(struct net_poll_entry) + 4095u) / 4096u;
    pages = pages < 1 ? 1 : pages;

    if (pages < pollset.pages * 2) {
        pages = pollset.pages * 2;
    }

    region = kosmos_mem_create(pages);

    if (region < 0) {
        return false;
    }

    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        return false;
    }

    if (pollset.set != NULL
        && kosmos_share_unmap((unsigned long)(uintptr_t)pollset.set, pollset.pages) == 0) {
        (void)kosmos_cap_drop(pollset.region);
    }

    pollset.region   = region;
    pollset.set      = (struct net_poll_entry *)(uintptr_t)at;
    pollset.pages    = pages;
    pollset.capacity = (uint32_t)(pages * 4096u / sizeof(struct net_poll_entry));
    return true;
}

/* The connections a list names, into the set: a new entry each, or the
 * want added to the entry the other list made. Returns the count so far. */
static uint32_t pollset_add(lua_State *L, int index, uint32_t want, uint32_t n)
{
    lua_Integer len, i;

    if (lua_isnoneornil(L, index)) {
        return n;
    }

    luaL_checktype(L, index, LUA_TTABLE);
    len = (lua_Integer)lua_rawlen(L, index);

    for (i = 1; i <= len; i++) {
        struct ring_handle *h;

        lua_rawgeti(L, index, i);
        h = (struct ring_handle *)luaL_testudata(L, -1, "kosmos.tcp");
        lua_pop(L, 1);

        if (h == NULL || h->ring == NULL) {
            continue;
        }

        if (h->poll_round == pollset.round) {
            pollset.set[h->poll_index].want |= want;
            continue;
        }

        h->poll_round = pollset.round;
        h->poll_index = n;
        pollset.set[n].handle = h->handle;
        pollset.set[n].want   = want;
        pollset.set[n].got    = 0;
        n++;
    }

    return n;
}

/*
 * The ones of a list that are ready - what was asked of each, or over - into
 * the result on top of the stack, once each however many lists named it.
 */
static int pollset_collect(lua_State *L, int index, uint32_t want, int at)
{
    lua_Integer len, i;

    if (lua_isnoneornil(L, index)) {
        return at;
    }

    len = (lua_Integer)lua_rawlen(L, index);

    for (i = 1; i <= len; i++) {
        struct ring_handle *h;
        struct net_poll_entry *e;

        lua_rawgeti(L, index, i);
        h = (struct ring_handle *)luaL_testudata(L, -1, "kosmos.tcp");

        if (h == NULL || h->ring == NULL || h->poll_round != pollset.round) {
            lua_pop(L, 1);
            continue;
        }

        e = &pollset.set[h->poll_index];

        if ((e->got & (want | NET_GOT_OVER)) != 0 && (e->want & 0x80000000u) == 0) {
            e->want |= 0x80000000u;     /* taken: once in the result */
            lua_rawseti(L, -2, at++);
        } else {
            lua_pop(L, 1);
        }
    }

    return at;
}

/*
 * poll(cap, reading, writing, listener, ticks) -> ready, arrived, over
 *
 * Two lists because they are two questions - see `NET_OP_POLL` in
 * `netproto.h`. What comes back is one list of whichever connections are
 * ready, in the order they were asked about, and whether somebody is
 * waiting on the listener.
 */
static int l_poll(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;
    uint32_t want = 0, n = 0, listener_at = 0;
    bool listening = !lua_isnoneornil(L, 4);

    if (!lua_isnoneornil(L, 2)) want += (uint32_t)lua_rawlen(L, 2);
    if (!lua_isnoneornil(L, 3)) want += (uint32_t)lua_rawlen(L, 3);
    if (listening) want++;

    if (!pollset_room(want > 0 ? want : 1)) {
        return failed(L, NET_ERR_FULL);
    }

    pollset.round++;
    n = pollset_add(L, 2, NET_WANT_READ, n);
    n = pollset_add(L, 3, NET_WANT_WRITE, n);

    if (listening) {
        listener_at = n;
        pollset.set[n].handle = (uint64_t)luaL_checkinteger(L, 4);
        pollset.set[n].want   = NET_WANT_ACCEPT;
        pollset.set[n].got    = 0;
        n++;
    }

    memset(&req, 0, sizeof(req));
    req.op         = NET_OP_POLL;
    req.wait_ticks = (uint32_t)luaL_optinteger(L, 5, 0);
    req.length     = n;

    /* Nothing to wait on is a wait for the deadline and no more. */
    if (n == 0) {
        req.length = 1;
        pollset.set[0].handle = 0;
        pollset.set[0].want   = 0;
        pollset.set[0].got    = 0;
    }

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    msg.cap_plus_one = (uint32_t)(pollset.region + 1);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        return failed(L, ~0u);
    }

    memcpy(&rep, out.data, sizeof(rep));

    if (rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_newtable(L);

    {
        int at = pollset_collect(L, 2, NET_WANT_READ, 1);

        (void)pollset_collect(L, 3, NET_WANT_WRITE, at);
    }

    lua_pushboolean(L, listening && n > 0
                       && (pollset.set[listener_at].got & NET_WANT_ACCEPT) != 0);

    /* And whether the listener is over: a stack that started again knows
     * nothing of it, and a listener it does not know is never going to
     * have anybody arrive (`docs/restart.md`). */
    lua_pushboolean(L, listening && n > 0
                       && (pollset.set[listener_at].got & NET_GOT_OVER) != 0);
    return 3;
}


/*
 * **Datagrams** (`docs/sharing.md` N11a): `net.udp(cap, port [, group])` -
 * a port bound, `0` for any free one, and a multicast group joined when
 * one is named (four bytes, 224.0.0.0 to 239.255.255.255). The handle is a
 * connection's - `wait`, `close` and `net.poll` work on it - with `send`
 * and `receive` in place of `write` and `read`, since what travels is
 * whole datagrams, each a `struct net_datagram` and its bytes in the ring.
 */
static int l_udp(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;
    struct ring_handle *h;
    long region, at;

    memset(&req, 0, sizeof(req));
    req.op   = NET_OP_UDP_BIND;
    req.port = (uint32_t)luaL_optinteger(L, 2, 0);
    take_addr(L, 3, &req.to);

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    memcpy(&rep, out.data, sizeof(rep));

    if (rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    if (out.cap_plus_one == 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the stack bound it but sent no rings");
        return 2;
    }

    region = (long)out.cap_plus_one - 1;
    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        lua_pushnil(L);
        lua_pushliteral(L, "the rings could not be mapped");
        return 2;
    }

    h = (struct ring_handle *)lua_newuserdatauv(L, sizeof(*h), 0);
    memset(h, 0, sizeof(*h));
    h->ring     = (struct tcp_ring *)(uintptr_t)at;
    h->cap      = region;
    h->handle   = rep.handle;
    h->net_cap  = cap;
    h->datagram = 1;
    h->port     = rep.state;

    luaL_setmetatable(L, "kosmos.tcp");
    return 1;
}

/* An address from a field of the table at `at`, or zeros without one. */
static void field_addr(lua_State *L, int at, const char *name, struct net_addr *out)
{
    lua_getfield(L, at, name);
    take_addr(L, -1, out);
    lua_pop(L, 1);
}

/*
 * **The tunnel** (`docs/vpn.md` V3): `net.tun(cap, spec)` - `tun0` opened,
 * and a handle whose ring carries IP packets each way: `send(packet)` one
 * out of the tunnel into the stack, `receive()` the next one the stack
 * routed into it, `state(up, kill_switch)` what is known of the session.
 * `spec` is `{ address, server, dns, mtu, up, kill_switch, routes = {
 * { address, prefix }, ... } }`, addresses as four bytes. One tunnel at a
 * time; `close` takes it down. For `wgd`, and for `tun check`.
 */
static int l_tun(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct net_tun t;
    struct message msg, out;
    struct ring_handle *h;
    long region, at;
    lua_Integer n;

    luaL_checktype(L, 2, LUA_TTABLE);
    memset(&t, 0, sizeof(t));
    field_addr(L, 2, "address", &t.address);
    field_addr(L, 2, "server", &t.server);
    field_addr(L, 2, "dns", &t.dns);

    lua_getfield(L, 2, "mtu");
    t.mtu = (uint16_t)luaL_optinteger(L, -1, 0);
    lua_pop(L, 1);

    lua_getfield(L, 2, "up");
    t.flags |= lua_toboolean(L, -1) ? NET_TUN_UP : 0u;
    lua_pop(L, 1);

    lua_getfield(L, 2, "kill_switch");
    t.flags |= lua_toboolean(L, -1) ? NET_TUN_KILL_SWITCH : 0u;
    lua_pop(L, 1);

    lua_getfield(L, 2, "routes");

    if (lua_istable(L, -1)) {
        n = (lua_Integer)lua_rawlen(L, -1);
        luaL_argcheck(L, n <= NET_TUN_ROUTES, 2, "more routes than a tunnel holds");

        for (lua_Integer i = 1; i <= n; i++) {
            lua_rawgeti(L, -1, i);
            luaL_argcheck(L, lua_istable(L, -1), 2, "a route is { address, prefix }");
            lua_rawgeti(L, -1, 1);
            take_addr(L, -1, &t.route[t.routes].addr);
            lua_pop(L, 1);
            lua_rawgeti(L, -1, 2);
            t.route[t.routes].prefix = (uint8_t)luaL_checkinteger(L, -1);
            lua_pop(L, 2);
            t.routes++;
        }
    }

    lua_pop(L, 1);

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_TUN;
    req.length = sizeof(t);
    memcpy(req.payload, &t, sizeof(t));

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));

    if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
        lua_pushnil(L);
        lua_pushliteral(L, "the network stack did not answer");
        return 2;
    }

    memcpy(&rep, out.data, sizeof(rep));

    if (rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    if (out.cap_plus_one == 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the stack opened it but sent no rings");
        return 2;
    }

    region = (long)out.cap_plus_one - 1;
    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        lua_pushnil(L);
        lua_pushliteral(L, "the rings could not be mapped");
        return 2;
    }

    h = (struct ring_handle *)lua_newuserdatauv(L, sizeof(*h), 0);
    memset(h, 0, sizeof(*h));
    h->ring     = (struct tcp_ring *)(uintptr_t)at;
    h->cap      = region;
    h->handle   = rep.handle;
    h->net_cap  = cap;
    h->datagram = 1;
    h->tun      = 1;
    h->port     = rep.state;            /* the MTU */

    luaL_setmetatable(L, "kosmos.tcp");
    return 1;
}

static struct ring_handle *checkdatagram(lua_State *L)
{
    struct ring_handle *h = checkring(L, 1);

    luaL_argcheck(L, h->datagram, 1, "a connection is a stream: write and read");
    luaL_argcheck(L, h->ring != NULL, 1, "that port has been let go");
    return h;
}

/* `port:send(address, port, bytes)` - true, or false when the ring has no
 * room for it now; a datagram too large for one frame is an error. */
static int l_send(lua_State *L)
{
    struct ring_handle *h = checkdatagram(L);
    struct net_datagram d;
    struct net_request req;
    struct message msg, out;
    size_t len = 0;
    const char *bytes;
    uint32_t write, space, i;

    memset(&d, 0, sizeof(d));

    if (h->tun) {
        /* `tun:send(packet)`: an IP packet, no address beside it. */
        bytes = luaL_checklstring(L, 2, &len);
        luaL_argcheck(L, len <= NET_TUN_PACKET_MAX, 2, "more than one packet carries");
    } else {
        take_addr(L, 2, &d.addr);
        d.port = (uint16_t)luaL_checkinteger(L, 3);
        bytes = luaL_checklstring(L, 4, &len);
        luaL_argcheck(L, len <= NET_DATAGRAM_MAX, 4, "more than one datagram carries");
    }

    d.length = (uint16_t)len;

    write = h->ring->out_write;
    space = tcp_ring_space(h->ring->bytes, write, tcp_ring_acquire(&h->ring->out_read));

    if (space < sizeof(d) + len) {
        lua_pushboolean(L, 0);
        return 1;
    }

    for (i = 0; i < sizeof(d); i++) {
        tcp_ring_out(h->ring)[(write + i) % h->ring->bytes] = ((const uint8_t *)&d)[i];
    }

    for (i = 0; i < len; i++) {
        tcp_ring_out(h->ring)[(write + (uint32_t)sizeof(d) + i) % h->ring->bytes]
            = (uint8_t)bytes[i];
    }

    tcp_ring_publish(&h->ring->out_write, write + (uint32_t)sizeof(d) + (uint32_t)len);

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_PUSH;
    req.handle = h->handle;
    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    memcpy(msg.data, &req, sizeof(req));
    (void)kosmos_call(h->net_cap, &msg, &out);

    lua_pushboolean(L, 1);
    return 1;
}

/* `port:receive()` - the next datagram, who sent it and from which port;
 * nil when none is waiting. */
static int l_receive(lua_State *L)
{
    struct ring_handle *h = checkdatagram(L);
    uint32_t read = h->ring->in_read;
    uint32_t ready = tcp_ring_ready(tcp_ring_acquire(&h->ring->in_write), read);
    struct net_datagram d;
    luaL_Buffer b;
    uint32_t i;

    if (ready < sizeof(d)) {
        lua_pushnil(L);
        return 1;
    }

    for (i = 0; i < sizeof(d); i++) {
        ((uint8_t *)&d)[i] = tcp_ring_in(h->ring)[(read + i) % h->ring->bytes];
    }

    if (sizeof(d) + d.length > ready) {
        lua_pushnil(L);                 /* not all there: the stack publishes whole ones */
        return 1;
    }

    luaL_buffinit(L, &b);

    for (i = 0; i < d.length; i++) {
        luaL_addchar(&b, (char)tcp_ring_in(h->ring)[(read + (uint32_t)sizeof(d) + i)
                                                    % h->ring->bytes]);
    }

    tcp_ring_publish(&h->ring->in_read, read + (uint32_t)sizeof(d) + d.length);
    luaL_pushresult(&b);

    if (h->tun) {
        return 1;                       /* a packet says where it is from itself */
    }

    push_addr(L, &d.addr);
    lua_pushinteger(L, d.port);
    return 3;
}

/* `tun:state(up, kill_switch)` - what is known of the tunnel's session,
 * said to the stack; the packets the kill switch has dropped, back. */
static int l_state(lua_State *L)
{
    struct ring_handle *h = checkdatagram(L);
    struct net_request req;
    struct net_reply rep;

    luaL_argcheck(L, h->tun, 1, "only a tunnel has a state to say");

    memset(&req, 0, sizeof(req));
    req.op     = NET_OP_TUN_STATE;
    req.handle = h->handle;
    req.flags  = (lua_toboolean(L, 2) ? NET_TUN_UP : 0u)
               | (lua_toboolean(L, 3) ? NET_TUN_KILL_SWITCH : 0u);

    if (exchange(L, h->net_cap, &req, &rep) != 0 || rep.status != NET_OK) {
        return failed(L, rep.status);
    }

    lua_pushinteger(L, (lua_Integer)rep.state);
    return 1;
}

/* `port:port()` - which port it is, the one asked for or the one given. */
static int l_port(lua_State *L)
{
    struct ring_handle *h = checkdatagram(L);

    lua_pushinteger(L, (lua_Integer)h->port);
    return 1;
}

/*
 * **`net.stats(cap)` - what has gone in and out, and over what**
 * (`netproto.h`, `NET_OP_STATS`; `docs/netmonitor.md` N1): the totals since
 * the stack started - `bytes_in`, `bytes_out`, `frames_in`, `frames_out`,
 * `dropped_in`, `dropped_out` - and `connections`, a list of `{ handle,
 * process, kind ("tcp", "listener", "udp"), state ("opening", "open",
 * "closed"), remote, local_port, remote_port, bytes_in, bytes_out }`.
 * Running totals, never rates: a rate is two readings' difference, and only
 * the caller knows how far apart it wants them.
 *
 * The answer comes back in a region this process keeps, as the poll set's
 * does, made larger and asked again when there were more connections than
 * it held - so a monitor asking once a second makes no region a second.
 */
static struct {
    long          region;
    uint8_t      *at;
    unsigned long pages;
} statsroom = { -1, NULL, 0 };

static bool statsroom_make(unsigned long pages)
{
    long region = kosmos_mem_create(pages), at;

    if (region < 0) {
        return false;
    }

    at = kosmos_mem_map(region);

    if (at < 0) {
        (void)kosmos_cap_drop(region);
        return false;
    }

    if (statsroom.at != NULL
        && kosmos_share_unmap((unsigned long)(uintptr_t)statsroom.at, statsroom.pages) == 0) {
        (void)kosmos_cap_drop(statsroom.region);
    }

    statsroom.region = region;
    statsroom.at     = (uint8_t *)(uintptr_t)at;
    statsroom.pages  = pages;
    return true;
}

static int l_stats(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct net_request req;
    struct net_reply rep;
    struct message msg, out;
    struct net_stats totals;

    for (int tries = 0; ; tries++) {
        if (statsroom.at == NULL && !statsroom_make(1)) {
            return failed(L, NET_ERR_FULL);
        }

        memset(&req, 0, sizeof(req));
        req.op = NET_OP_STATS;

        memset(&msg, 0, sizeof(msg));
        msg.length = sizeof(req);
        msg.cap_plus_one = (uint32_t)(statsroom.region + 1);
        memcpy(msg.data, &req, sizeof(req));

        if (kosmos_call(cap, &msg, &out) != 0 || out.length < sizeof(rep)) {
            return failed(L, ~0u);
        }

        memcpy(&rep, out.data, sizeof(rep));

        if (rep.status != NET_OK) {
            return failed(L, rep.status);
        }

        if (rep.ready >= rep.length || tries > 0) {
            break;
        }

        /* More than it held: room for all of them and a few more. */
        if (!statsroom_make((sizeof(struct net_stats)
                             + (rep.length + 16u) * sizeof(struct net_stats_conn)
                             + 4095u) / 4096u)) {
            break;
        }
    }

    memcpy(&totals, statsroom.at, sizeof(totals));
    lua_createtable(L, 0, 8);
    set_int(L, "bytes_in",    (lua_Integer)totals.bytes_in);
    set_int(L, "bytes_out",   (lua_Integer)totals.bytes_out);
    set_int(L, "frames_in",   (lua_Integer)totals.frames_in);
    set_int(L, "frames_out",  (lua_Integer)totals.frames_out);
    set_int(L, "dropped_in",  (lua_Integer)totals.dropped_in);
    set_int(L, "dropped_out", (lua_Integer)totals.dropped_out);
    set_int(L, "there",       (lua_Integer)rep.length);

    lua_createtable(L, (int)rep.ready, 0);

    for (uint32_t i = 0; i < rep.ready; i++) {
        struct net_stats_conn e;

        memcpy(&e, statsroom.at + sizeof(totals) + i * sizeof(e), sizeof(e));
        lua_createtable(L, 0, 9);
        set_int(L, "handle",      (lua_Integer)e.handle);
        set_int(L, "process",     (lua_Integer)e.process);
        set_int(L, "bytes_in",    (lua_Integer)e.bytes_in);
        set_int(L, "bytes_out",   (lua_Integer)e.bytes_out);
        set_int(L, "local_port",  (lua_Integer)e.local_port);
        set_int(L, "remote_port", (lua_Integer)e.remote_port);
        lua_pushstring(L, e.kind == NET_KIND_LISTENER ? "listener"
                        : e.kind == NET_KIND_UDP ? "udp"
                        : e.kind == NET_KIND_TUN ? "tun" : "tcp");
        lua_setfield(L, -2, "kind");
        lua_pushstring(L, e.state == NET_TCP_OPENING ? "opening"
                        : e.state == NET_TCP_OPEN ? "open" : "closed");
        lua_setfield(L, -2, "state");
        push_addr(L, &e.remote);
        lua_setfield(L, -2, "remote");
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "connections");
    return 1;
}

/* A download into a region, in C (`download.c`). */
int  kosmos_net_download(lua_State *L);
void kosmos_net_download_methods(lua_State *L);

void kosmos_net_kit(lua_State *L)
{
    static const luaL_Reg api[] = {
        { "download",  kosmos_net_download },
        { "info",      l_info },
        { "configure", l_configure },
        { "dhcp",      l_dhcp },
        { "link",      l_link },
        { "adapters",  l_adapters },
        { "order",     l_order },
        { "ifconfig",  l_ifconfig },
        { "ping",      l_ping },
        { "connect",   l_connect },
        { "listen",    l_listen },
        { "accept",    l_accept },
        { "poll",      l_poll },
        { "stats",     l_stats },
        { "resolve",   l_resolve },
        { "udp",       l_udp },
        { "tun",       l_tun },
        { NULL, NULL }
    };

    static const luaL_Reg conn[] = {
        { "write",  l_write },
        { "read",   l_read },
        { "read_into", l_read_into },
        { "wait",   l_wait },
        { "closed", l_closed },
        { "close",  l_close },
        { "abort",  l_abort },
        { "wrong_password", l_wrong_password },
        { "send",   l_send },
        { "receive", l_receive },
        { "port",   l_port },
        { "state",  l_state },
        { "__gc",   l_gc },
        { NULL, NULL }
    };

    /* The connection type. A userdata with methods rather than a handle
     * number, so a connection cannot be named by a program that was not
     * given one - the same reason everything else here is a capability. */
    luaL_newmetatable(L, "kosmos.tcp");
    lua_pushvalue(L, -1);
    lua_setfield(L, -2, "__index");
    luaL_setfuncs(L, conn, 0);
    lua_pop(L, 1);

    kosmos_net_download_methods(L);
    luaL_newlib(L, api);
}
