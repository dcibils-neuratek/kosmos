/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `wgd`: the VPN, WireGuard (`docs/vpn.md` V4). `/Network/VPN` is its door.
 *
 * It holds three things and joins them: the stack's `tun0`, whose ring
 * carries the IP packets the stack routes into the tunnel and takes back
 * the ones that came out of it; a UDP port bound through the stack, which
 * carries WireGuard's datagrams to the VPN's server through the card; and
 * the WireGuard Kit, which turns one into the other. The private key is
 * the keyring's, through the `vpn` door, which only this process holds.
 *
 * **Two threads, so nothing waits behind the network** (`CLAUDE.md`,
 * *Nothing waits on hardware*). The control thread answers `/Network/VPN`
 * at once from what is known: `UP` checks the configuration, fetches the
 * key and says "connecting"; it never resolves a name or opens a port. The
 * data thread owns everything on the network - the name asked, the port
 * bound, `tun0` opened, the kit run - and sleeps in one `NET_OP_POLL` on
 * both rings with the kit's next timer as its deadline. The control thread
 * wakes it by its poll's `NET_WANT_WAKE` entry and `NET_OP_NUDGE`, which is
 * what that entry is for (`netproto.h`).
 *
 * **What they share is under one lock**: what is wanted (the
 * configuration, its key, and a generation that counts the changes) and
 * what is so (the state, the counters). The kit is the data thread's
 * alone; neither thread holds the lock across a call to another process.
 *
 * **Nothing leaks while it is connecting.** `tun0` is opened, with its
 * kill switch, before the first handshake is sent, and said to be up only
 * once there is a session; until then the stack drops what it would route
 * into the tunnel rather than send it around it (`net.c`, `route_for`).
 *
 * **When `wgd` ends, so does the tunnel**: the request that opens `tun0`
 * carries an endpoint this process made, and the stack takes the tunnel
 * down once that endpoint is gone, which it is when the process is (V4's
 * life line, `net.c`'s `expire`). **Not the door it answers on**: init
 * made that, so it outlived `wgd`, and the life line never fired - until
 * V6 ended `wgd` to see (`testing.md` 18.1042).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "netproto.h"
#include "tcpring.h"
#include "keyproto.h"
#include "vpnproto.h"
#include "wireguard.h"
#include "clock_epoch.h"
#include "init/say.h"

void wgd_server(long endpoint, long net_cap, long tun_cap, long console_cap,
                long keyring_cap, long devices_cap, long kept_cap);

#define KEY_SERVICE "wireguard"     /* a VPN's key: (this, the VPN's name) */
#define RETRY_S     5u              /* a set-up that failed, tried again */
#define TICK_MS     100u            /* the kit's timers, at least this often */

static long self = -1, life = -1, net = -1, tun_door = -1, console = -1, keyring = -1, devices = -1;
static uint64_t hz = 62500000u;     /* the counter, a second */
static uint64_t tick_hz = 250u;     /* the scheduler, a second */
static uint64_t start_ticks, start_unix;

static void say_line(const char *a, const char *b)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, a);

    if (b != NULL) {
        say_text(&line, b);
    }

    say_send(console, &line);
}

static void say_address(const char *a, struct net_addr x, unsigned port)
{
    struct say_line line;
    int i;

    say_begin(&line);
    say_text(&line, a);

    for (i = 0; i < 4; i++) {
        if (i > 0) {
            say_text(&line, ".");
        }

        say_dec(&line, x.byte[i]);
    }

    if (port != 0) {
        say_text(&line, ":");
        say_dec(&line, port);
    }

    say_send(console, &line);
}

/* The counter since start, as the kit's two clocks. The wall clock is read
 * once, at start, and carried on by the counter: a TAI64N timestamp must
 * only go forwards, and the counter does. */
static struct wg_now now(void)
{
    uint64_t d = kosmos_ticks() - start_ticks;
    struct wg_now n;

    n.ms = d / (hz / 1000u ? hz / 1000u : 1u);
    n.unix_ns = start_unix * 1000000000ull + (d / hz) * 1000000000ull
                + (d % hz) * 1000000000ull / hz;
    return n;
}

static uint64_t now_unix(void)
{
    return start_unix + (kosmos_ticks() - start_ticks) / hz;
}

/*------------------------------------------------------------------------
 * What the two threads share.
 *----------------------------------------------------------------------*/

static kosmos_lock_t lock;

static struct {
    /* Wanted: the control thread's to write. */
    bool     on;
    uint32_t generation;
    struct vpn_config cfg;
    uint8_t  key[32];

    /* So: the data thread's to write. */
    uint32_t state;                 /* VPN_STATE_* */
    uint32_t problem;               /* VPN_ERR_* of the last attempt, or 0 */
    struct net_addr endpoint;
    uint64_t since_unix, handshake_unix;
    struct wg_status st;
    uint64_t killed;
    bool     tunnel_open;           /* tun0 opened, the kill switch with it */
} shared;

/* The data thread's poll set, in a region the stack maps while it answers:
 * entry 0 is the wake, written by the control thread. */
static struct net_poll_entry *set;
static long set_region = -1;
static volatile uint32_t wake_pending;

/*------------------------------------------------------------------------
 * Asking another process. Each thread has its own messages.
 *----------------------------------------------------------------------*/

static bool net_ask(struct message *msg, struct message *out, const struct net_request *req,
                    struct net_reply *rep, long send_cap, long *got_cap)
{
    memset(msg, 0, sizeof(*msg));
    msg->length = sizeof(*req);
    msg->cap_plus_one = send_cap >= 0 ? (uint32_t)(send_cap + 1) : 0;
    memcpy(msg->data, req, sizeof(*req));

    if (got_cap != NULL) {
        *got_cap = -1;
    }

    if (kosmos_call(net, msg, out) != 0 || out->length < sizeof(*rep)) {
        return false;
    }

    memcpy(rep, out->data, sizeof(*rep));

    if (got_cap != NULL) {
        *got_cap = out->cap_plus_one > 0 ? (long)out->cap_plus_one - 1 : -1;
    }

    return true;
}

/* The control thread's: woken, the data thread looks at what is wanted. */
static struct message cmsg, cout;

static void wake_data(void)
{
    struct net_request req;
    struct net_reply rep;

    __atomic_store_n(&wake_pending, 1u, __ATOMIC_SEQ_CST);

    if (set != NULL) {
        __atomic_store_n(&set[0].handle, 1u, __ATOMIC_RELEASE);
    }

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_NUDGE;
    (void)net_ask(&cmsg, &cout, &req, &rep, -1, NULL);
}

/* The keyring, through its `vpn` door: a VPN's private key, kept under its
 * name. The control thread's alone. */
static struct message kmsg, kout;

static uint32_t keyring_ask(uint32_t op, const char *name, const uint8_t *secret)
{
    struct key_request *rq = (struct key_request *)kmsg.data;
    const struct key_reply *rp = (const struct key_reply *)kout.data;
    uint32_t error;
    size_t n = strnlen(name, VPN_NAME_MAX);

    if (keyring < 0) {
        return KEY_ERR_SEALED;
    }

    memset(&kmsg, 0, sizeof kmsg);
    memset(&kout, 0, sizeof kout);
    kmsg.length = sizeof *rq;
    rq->op = op;
    rq->entry.kind = KEY_KIND_VPN;
    memcpy(rq->entry.service, KEY_SERVICE, sizeof(KEY_SERVICE));
    memcpy(rq->entry.account, name, n);
    memcpy(rq->entry.title, "VPN ", 4);
    memcpy(rq->entry.title + 4, name, n < KEY_TITLE_MAX - 5 ? n : KEY_TITLE_MAX - 5);

    if (secret != NULL) {
        memcpy(rq->secret, secret, 32);
        rq->secret_bytes = 32;
    }

    if (kosmos_call(keyring, &kmsg, &kout) != 0 || kout.length < sizeof *rp) {
        error = KEY_ERR_SEALED;
    } else {
        error = rp->error;
    }

    memset(kmsg.data, 0, sizeof kmsg.data);
    return error;
}

/* The key kept for `name` into `key`, and true; or false, nothing kept. */
static bool key_for(const char *name, uint8_t key[32])
{
    const struct key_reply *rp = (const struct key_reply *)kout.data;
    bool ok = keyring_ask(KEY_OP_GET, name, NULL) == 0 && rp->secret_bytes == 32;

    if (ok) {
        memcpy(key, rp->secret, 32);
    }

    memset(kout.data, 0, sizeof kout.data);
    return ok;
}

/*------------------------------------------------------------------------
 * The data thread: the network, and the kit.
 *----------------------------------------------------------------------*/

static struct message dmsg, dout;

static struct {
    uint32_t generation;            /* of what was set up */
    bool     on;                    /* set up and running */
    struct vpn_config cfg;
    struct net_addr endpoint;
    uint64_t udp, tun;              /* handles */
    long     udp_region, tun_region;
    struct tcp_ring *udp_ring, *tun_ring;
    bool     push_udp, push_tun;
    bool     lost;                  /* the stack knows neither handle: it went */
    bool     told_up;
    uint64_t told_ms;               /* when the stack was last told */
    uint64_t retry_ms;              /* a failed set-up, tried again then */
    struct wg wg;
} d = { .udp_region = -1, .tun_region = -1 };

static void ring_write(struct tcp_ring *r, const void *head, uint32_t head_bytes,
                       const uint8_t *body, uint32_t body_bytes, bool *push)
{
    uint32_t write = r->out_write;
    uint32_t space = tcp_ring_space(r->bytes, write, tcp_ring_acquire(&r->out_read));
    uint32_t k;

    if (space < head_bytes + body_bytes) {
        return;                     /* dropped, as a full ring drops */
    }

    for (k = 0; k < head_bytes; k++) {
        tcp_ring_out(r)[(write + k) % r->bytes] = ((const uint8_t *)head)[k];
    }

    for (k = 0; k < body_bytes; k++) {
        tcp_ring_out(r)[(write + head_bytes + k) % r->bytes] = body[k];
    }

    tcp_ring_publish(&r->out_write, write + head_bytes + body_bytes);
    *push = true;
}

/* The kit's three doors to the world. */
static void to_peer(void *ctx, const uint8_t *datagram, size_t bytes)
{
    struct net_datagram h;

    (void)ctx;

    if (d.udp_ring == NULL || bytes > 65535u) {
        return;
    }

    memset(&h, 0, sizeof(h));
    h.addr = d.endpoint;
    h.port = d.cfg.endpoint_port;
    h.length = (uint16_t)bytes;
    ring_write(d.udp_ring, &h, sizeof(h), datagram, (uint32_t)bytes, &d.push_udp);
}

static void to_tunnel(void *ctx, const uint8_t *packet, size_t bytes)
{
    struct net_datagram h;

    (void)ctx;

    if (d.tun_ring == NULL || bytes > NET_TUN_PACKET_MAX) {
        return;
    }

    memset(&h, 0, sizeof(h));
    h.length = (uint16_t)bytes;
    ring_write(d.tun_ring, &h, sizeof(h), packet, (uint32_t)bytes, &d.push_tun);
}

static void random_bytes(void *ctx, void *out, size_t bytes)
{
    (void)ctx;

    while (kosmos_entropy(out, bytes) != (long)bytes) {
        kosmos_sleep(1);
    }
}

static void push(uint64_t handle)
{
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_PUSH;
    req.handle = handle;

    if (net_ask(&dmsg, &dout, &req, &rep, -1, NULL) && rep.status == NET_ERR_NO_HANDLE) {
        d.lost = true;
    }
}

/* Closing a handle the stack gave, and unmapping its rings first. */
static void let_go(uint64_t *handle, long *region, struct tcp_ring **ring, long via)
{
    struct net_request req;
    struct net_reply rep;

    if (*handle != 0) {
        memset(&req, 0, sizeof(req));
        req.op = NET_OP_CLOSE;
        req.handle = *handle;
        memset(&dmsg, 0, sizeof(dmsg));
        dmsg.length = sizeof(req);
        memcpy(dmsg.data, &req, sizeof(req));
        (void)kosmos_call(via, &dmsg, &dout);
        (void)rep;
    }

    /* Unmapped before the capability goes, or the pages would be freed
     * under the mapping (`net.c`, `conn_free`). */
    if (*ring != NULL && *region >= 0) {
        if (kosmos_share_unmap((unsigned long)(uintptr_t)*ring,
                               tcp_ring_pages((*ring)->bytes)) == 0) {
            (void)kosmos_cap_drop(*region);
        }
    } else if (*region >= 0) {
        (void)kosmos_cap_drop(*region);
    }

    *handle = 0;
    *region = -1;
    *ring = NULL;
}

/* Everything the data thread set up, taken down: the tunnel first, so the
 * stack stops routing into it, then the port, then every key. */
static void tear_down(void)
{
    if (d.on) {
        say_line("wgd: down", NULL);
    }

    let_go(&d.tun, &d.tun_region, &d.tun_ring, tun_door);
    let_go(&d.udp, &d.udp_region, &d.udp_ring, net);
    wg_clear(&d.wg);
    memset(&d.wg, 0, sizeof(d.wg));
    d.on = false;
    d.told_up = false;
}

/* An address written out, as four bytes. */
static bool parse_address(const char *s, struct net_addr *out)
{
    unsigned part = 0, value = 0, digits = 0;

    for (;; s++) {
        if (*s >= '0' && *s <= '9') {
            value = value * 10u + (unsigned)(*s - '0');

            if (value > 255u || ++digits > 3u) {
                return false;
            }
        } else if ((*s == '.' || *s == '\0') && digits > 0 && part < 4) {
            out->byte[part++] = (uint8_t)value;
            value = digits = 0;

            if (*s == '\0') {
                return part == 4;
            }
        } else {
            return false;
        }
    }
}

/* The server's address: written out, or its name asked of the stack -
 * through the card, since nothing is routed into a tunnel not made yet. */
static uint32_t find_server(const struct vpn_config *cfg, struct net_addr *out)
{
    struct net_request req;
    struct net_reply rep;
    size_t n = strnlen(cfg->endpoint_host, VPN_HOST_MAX);

    if (parse_address(cfg->endpoint_host, out)) {
        return 0;
    }

    if (n == 0 || n > NET_PAYLOAD_MAX) {
        return VPN_ERR_BAD_CONFIG;
    }

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_RESOLVE;
    req.wait_ticks = (uint32_t)(5u * tick_hz);
    req.length = (uint32_t)n;
    memcpy(req.payload, cfg->endpoint_host, n);

    if (!net_ask(&dmsg, &dout, &req, &rep, -1, NULL)) {
        return VPN_ERR_NO_NETWORK;
    }

    if (rep.status == NET_ERR_NO_CARD || rep.status == NET_ERR_NO_RESOLVER) {
        return VPN_ERR_NO_NETWORK;
    }

    if (rep.status != NET_OK) {
        return VPN_ERR_NO_SERVER;
    }

    *out = rep.address;
    return 0;
}

static bool map_ring(long region, long *keep, struct tcp_ring **ring)
{
    long at = region >= 0 ? kosmos_mem_map(region) : -1;

    if (at < 0) {
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }

        return false;
    }

    *keep = region;
    *ring = (struct tcp_ring *)(uintptr_t)at;
    return true;
}

/* What is wanted, set up: the server found, a port, `tun0` with its kill
 * switch, the kit begun and its first handshake sent. 0, or why not. */
static uint32_t set_up(const struct vpn_config *cfg, const uint8_t key[32])
{
    struct net_request req;
    struct net_reply rep;
    struct net_tun t;
    struct wg_config wc;
    struct wg_io io = { NULL, to_peer, to_tunnel, random_bytes };
    long region;
    uint32_t why, i;

    d.cfg = *cfg;
    why = find_server(cfg, &d.endpoint);

    if (why != 0) {
        return why;
    }

    /* The port: any free one. */
    memset(&req, 0, sizeof(req));
    req.op = NET_OP_UDP_BIND;

    if (!net_ask(&dmsg, &dout, &req, &rep, -1, &region) || rep.status != NET_OK) {
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }

        return rep.status == NET_ERR_NO_CARD ? VPN_ERR_NO_NETWORK : VPN_ERR_PORT;
    }

    d.udp = rep.handle;             /* closed by `tear_down`, whatever follows */

    if (!map_ring(region, &d.udp_region, &d.udp_ring)) {
        return VPN_ERR_PORT;
    }

    /* `tun0`, through the stack's tunnel door, with this process's own
     * endpoint as its life line. */
    memset(&t, 0, sizeof(t));
    t.address = cfg->address;
    t.server = d.endpoint;
    t.dns = cfg->dns;
    t.mtu = cfg->mtu;
    t.flags = (cfg->flags & VPN_KILL_SWITCH) ? NET_TUN_KILL_SWITCH : 0u;
    t.routes = cfg->allowed_n;

    for (i = 0; i < cfg->allowed_n; i++) {
        t.route[i].addr = cfg->allowed[i].addr;
        t.route[i].prefix = cfg->allowed[i].prefix;
    }

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_TUN;
    req.length = sizeof(t);
    memcpy(req.payload, &t, sizeof(t));
    memset(&dmsg, 0, sizeof(dmsg));
    dmsg.length = sizeof(req);
    dmsg.cap_plus_one = life >= 0 ? (uint32_t)(life + 1) : 0u;
    memcpy(dmsg.data, &req, sizeof(req));
    region = -1;

    if (kosmos_call(tun_door, &dmsg, &dout) != 0 || dout.length < sizeof(rep)) {
        return VPN_ERR_TUNNEL;
    }

    memcpy(&rep, dout.data, sizeof(rep));
    region = dout.cap_plus_one > 0 ? (long)dout.cap_plus_one - 1 : -1;

    if (rep.status != NET_OK) {
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }

        return rep.status == NET_ERR_NO_CARD ? VPN_ERR_NO_NETWORK : VPN_ERR_TUNNEL;
    }

    d.tun = rep.handle;

    if (!map_ring(region, &d.tun_region, &d.tun_ring)) {
        return VPN_ERR_TUNNEL;
    }

    /* The kit. */
    memset(&wc, 0, sizeof(wc));
    memcpy(wc.private_key, key, 32);
    memcpy(wc.peer_public, cfg->peer_public, 32);

    if (cfg->flags & VPN_HAS_PSK) {
        memcpy(wc.psk, cfg->psk, 32);
    }

    wc.keepalive_s = cfg->keepalive_s;
    wc.allowed_n = cfg->allowed_n;

    for (i = 0; i < cfg->allowed_n; i++) {
        memcpy(wc.allowed[i].addr, cfg->allowed[i].addr.byte, 4);
        wc.allowed[i].version = 4;
        wc.allowed[i].prefix = cfg->allowed[i].prefix;
    }

    i = (uint32_t)wg_init(&d.wg, &wc, &io, now());
    memset(&wc, 0, sizeof(wc));

    if (i != 0) {
        return VPN_ERR_BAD_CONFIG;
    }

    d.on = true;
    say_address("wgd: connecting to ", d.endpoint, cfg->endpoint_port);
    wg_connect(&d.wg, now());
    return 0;
}

/* Every whole datagram in a ring's `in`, handed to `each`. */
static void drain(struct tcp_ring *r, void (*each)(const struct net_datagram *, const uint8_t *))
{
    static uint8_t body[65536];

    while (r != NULL) {
        uint32_t read = r->in_read;
        uint32_t ready = tcp_ring_ready(tcp_ring_acquire(&r->in_write), read);
        struct net_datagram h;
        uint32_t k;

        if (ready < sizeof(h)) {
            return;
        }

        for (k = 0; k < sizeof(h); k++) {
            ((uint8_t *)&h)[k] = tcp_ring_in(r)[(read + k) % r->bytes];
        }

        if (sizeof(h) + h.length > ready) {
            tcp_ring_publish(&r->in_read, read + ready);    /* not a datagram: let go */
            return;
        }

        for (k = 0; k < h.length; k++) {
            body[k] = tcp_ring_in(r)[(read + (uint32_t)sizeof(h) + k) % r->bytes];
        }

        tcp_ring_publish(&r->in_read, read + (uint32_t)sizeof(h) + h.length);
        each(&h, body);
    }
}

static void from_udp(const struct net_datagram *h, const uint8_t *body)
{
    uint8_t source[6];

    /* Only the server's: a datagram from anywhere else is not WireGuard's
     * business, and the kit would refuse it after a decryption. */
    if (memcmp(h->addr.byte, d.endpoint.byte, 4) != 0 || h->port != d.cfg.endpoint_port) {
        return;
    }

    memcpy(source, h->addr.byte, 4);
    source[4] = (uint8_t)(h->port >> 8);
    source[5] = (uint8_t)h->port;
    wg_from_peer(&d.wg, now(), body, h->length, source, sizeof(source));
}

static void from_tun(const struct net_datagram *h, const uint8_t *body)
{
    wg_from_tunnel(&d.wg, now(), body, h->length);
}

/* The stack told whether the tunnel is up - a session, or not - and asked
 * how many packets its kill switch has dropped: when that changes, and
 * once a second besides, so the count a status says is fresh. */
static void tell_stack(bool up)
{
    struct net_request req;
    struct net_reply rep;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_TUN_STATE;
    req.handle = d.tun;
    req.flags = (up ? NET_TUN_UP : 0u)
                | ((d.cfg.flags & VPN_KILL_SWITCH) ? NET_TUN_KILL_SWITCH : 0u);
    memset(&dmsg, 0, sizeof(dmsg));
    dmsg.length = sizeof(req);
    memcpy(dmsg.data, &req, sizeof(req));

    if (kosmos_call(tun_door, &dmsg, &dout) == 0 && dout.length >= sizeof(rep)) {
        memcpy(&rep, dout.data, sizeof(rep));

        if (rep.status == NET_ERR_NO_HANDLE) {
            d.lost = true;          /* a stack started since: `tun0` is not its */
        } else {
            kosmos_lock(&lock);
            shared.killed = rep.state;
            kosmos_unlock(&lock);
        }
    }

    if (d.told_up != up) {
        say_line(up ? "wgd: up, a session with the server" : "wgd: the session is gone", NULL);
    }

    d.told_up = up;
    d.told_ms = now().ms;
}

static void poll_once(unsigned n, uint32_t wait_ticks)
{
    struct net_request req;
    struct net_reply rep;
    unsigned i;

    for (i = 0; i < n; i++) {
        set[i].got = 0;
    }

    /* A wake that came since the state was read: no wait at all. */
    if (__atomic_exchange_n(&wake_pending, 0u, __ATOMIC_SEQ_CST) != 0) {
        return;
    }

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_POLL;
    req.wait_ticks = wait_ticks;
    req.length = n;

    memset(&dmsg, 0, sizeof(dmsg));
    dmsg.length = sizeof(req);
    dmsg.cap_plus_one = (uint32_t)(set_region + 1);
    memcpy(dmsg.data, &req, sizeof(req));

    if (kosmos_call(net, &dmsg, &dout) != 0) {
        kosmos_sleep(tick_hz / 10u ? tick_hz / 10u : 1u);
    }

    (void)rep;
    __atomic_store_n(&wake_pending, 0u, __ATOMIC_SEQ_CST);
}

static bool recall(struct vpn_config *c);

/*
 * **Started again after a death: the VPN that was on, on again**
 * (`docs/restart.md`, step 4). Asked by the data thread, which owns
 * everything on the network, so the control thread answers `/Network/VPN`
 * from its first moment and never waits on the stack; and asked of this
 * process's own door, as the `vpn` library would ask it, so it is the same
 * `UP` in every way.
 */
static void bring_back(void)
{
    static struct vpn_request rq;
    static struct message m, r;
    struct vpn_reply rp;

    memset(&rq, 0, sizeof(rq));

    if (!recall(&rq.config)) {
        return;
    }

    rq.op = VPN_OP_UP;
    memset(&m, 0, sizeof(m));
    m.length = sizeof(rq);
    memcpy(m.data, &rq, sizeof(rq));
    memset(&rq, 0, sizeof(rq));
    memset(&rp, 0, sizeof(rp));

    if (kosmos_call(self, &m, &r) == 0 && r.length >= sizeof(rp)) {
        memcpy(&rp, r.data, sizeof(rp));
        say_line(rp.error == 0 ? "wgd: started again; turned the VPN back on"
                               : "wgd: started again; couldn't turn the VPN "
                                 "back on", NULL);
    }

    memset(&m, 0, sizeof(m));
}

static void data_main(unsigned long unused)
{
    static struct vpn_config want;
    static uint8_t key[32];

    (void)unused;
    bring_back();

    for (;;) {
        bool on;
        uint32_t generation, wait_ticks;
        unsigned n = 1;

        kosmos_lock(&lock);
        on = shared.on;
        generation = shared.generation;

        if (generation != d.generation) {
            want = shared.cfg;
            memcpy(key, shared.key, 32);
        }

        kosmos_unlock(&lock);

        /* What is wanted changed: what there was, taken down; and, when
         * something is wanted, set up - now, or when the last try's wait
         * is over. */
        if (generation != d.generation) {
            tear_down();
            d.generation = generation;
            d.retry_ms = 0;
            kosmos_lock(&lock);
            shared.tunnel_open = false;
            shared.state = on ? VPN_STATE_CONNECTING : VPN_STATE_OFF;
            shared.problem = 0;
            memset(&shared.st, 0, sizeof(shared.st));
            shared.handshake_unix = 0;
            kosmos_unlock(&lock);
        }

        if (on && !d.on && now().ms >= d.retry_ms) {
            uint32_t why = set_up(&want, key);

            if (why != 0) {
                tear_down();
                d.retry_ms = now().ms + RETRY_S * 1000u;
            }

            kosmos_lock(&lock);
            shared.problem = why;
            shared.endpoint = d.endpoint;
            shared.tunnel_open = d.on;
            kosmos_unlock(&lock);

            if (why != 0) {
                say_line("wgd: could not connect; trying again in five seconds", NULL);
            }
        }

        if (!on) {
            memset(key, 0, sizeof(key));
        }

        /* The poll: the wake, and both rings while running. */
        __atomic_store_n(&set[0].handle, 0u, __ATOMIC_RELEASE);
        set[0].want = NET_WANT_WAKE;

        if (d.on) {
            set[1].handle = d.udp;
            set[1].want = NET_WANT_READ;
            set[2].handle = d.tun;
            set[2].want = NET_WANT_READ;
            n = 3;
        }

        wait_ticks = d.on ? (uint32_t)(tick_hz * TICK_MS / 1000u) : 0u;

        if (on && !d.on) {
            wait_ticks = (uint32_t)tick_hz;     /* a retry's wait, a second at a time */
        }

        /* Off, nothing to wait for but the control thread's wake: a minute
         * is as long as one poll is let to be, and the stack's own default
         * for none is a tenth of a second - an idle `wgd` answered and
         * asking again ten times a second, a page mapped into the stack and
         * out each time, which the second name `x86-network` asked for came
         * to wait behind (`testing.md` 18.1040). */
        if (!on) {
            wait_ticks = (uint32_t)(tick_hz * 60u);
        }

        poll_once(n, wait_ticks ? wait_ticks : 1u);

        if (!d.on) {
            continue;
        }

        /* Everything waiting, both ways, then the timers. */
        d.push_udp = d.push_tun = false;
        drain(d.udp_ring, from_udp);
        drain(d.tun_ring, from_tun);
        wg_tick(&d.wg, now());

        /* The stack first, so nobody who hears of a VPN that is up finds no
         * route through it. */
        if ((d.wg.st.up != 0) != d.told_up) {
            tell_stack(d.wg.st.up != 0);
        }

        /* What is so, said before the pushes: a program that has its bytes
         * from the stack and asks then finds them counted. */
        kosmos_lock(&lock);
        shared.st = d.wg.st;
        shared.state = d.wg.st.up && !d.lost ? VPN_STATE_UP : VPN_STATE_CONNECTING;

        if (d.wg.st.handshake_ms != 0) {
            shared.handshake_unix = now_unix() - (now().ms - d.wg.st.handshake_ms) / 1000u;
        }

        kosmos_unlock(&lock);

        if (d.push_udp) {
            push(d.udp);
        }

        if (d.push_tun) {
            push(d.tun);
        }

        if (now().ms - d.told_ms >= 1000u) {
            tell_stack(d.wg.st.up != 0);
        }

        /*
         * **The network stack went** (`docs/restart.md`, step 4): the one
         * init started in its place knows neither the port nor `tun0`, and
         * says so. Taken down here and set up again at once from what is
         * wanted - the new stack, holding as the old one held, sends nothing
         * through the card meanwhile.
         */
        if (d.lost) {
            say_line("wgd: the network stack stopped; connecting again", NULL);
            tear_down();
            d.lost = false;
            d.retry_ms = 0;
            kosmos_lock(&lock);
            shared.tunnel_open = false;
            shared.state = VPN_STATE_CONNECTING;
            kosmos_unlock(&lock);
        }
    }
}

/*------------------------------------------------------------------------
 * The control thread: `/Network/VPN`.
 *----------------------------------------------------------------------*/

/*
 * **The hold** (`docs/vpn.md` V6, `NET_OP_TUN_HOLD`): asked for on the
 * control thread, before `UP` is answered, so nothing leaves through the
 * card from the moment a VPN with the kill switch is asked for - not only
 * once `tun0` is open - and let go of when one without it is, or none.
 * Never on `wgd`'s death: a kill switch that let go when its server died
 * would be off exactly when it is wanted.
 */
static struct message hmsg, hout;

static void hold(bool on)
{
    struct net_request req;

    memset(&req, 0, sizeof(req));
    req.op = NET_OP_TUN_HOLD;
    req.flags = on ? NET_TUN_KILL_SWITCH : 0u;
    memset(&hmsg, 0, sizeof(hmsg));
    hmsg.length = sizeof(req);
    memcpy(hmsg.data, &req, sizeof(req));

    if (kosmos_call(tun_door, &hmsg, &hout) != 0) {
        say_line("wgd: the stack did not answer the hold", NULL);
    }
}

/*
 * **The VPN that is on, kept past this process** (`struct vpn_kept`): the
 * page init holds, written by the control thread on `UP` and `DOWN` and
 * read once by the data thread as it starts. `on` is cleared first and set
 * last, so a death halfway leaves nothing to bring back rather than half a
 * configuration - and what is brought back is an `UP`, checked as any is.
 */
static struct vpn_kept *kept;

static void remember(const struct vpn_config *c)
{
    if (kept == NULL) {
        return;
    }

    __atomic_store_n(&kept->on, 0u, __ATOMIC_RELEASE);

    if (c != NULL) {
        kept->config = *c;
        kept->magic = VPN_KEPT_MAGIC;
        __atomic_store_n(&kept->on, 1u, __ATOMIC_RELEASE);
    }
}

static bool recall(struct vpn_config *c)
{
    if (kept == NULL || kept->magic != VPN_KEPT_MAGIC
        || __atomic_load_n(&kept->on, __ATOMIC_ACQUIRE) != 1u) {
        return false;
    }

    *c = kept->config;
    return true;
}

static bool name_good(const char *name)
{
    size_t n = strnlen(name, VPN_NAME_MAX), i;

    if (n == 0 || n == VPN_NAME_MAX) {
        return false;
    }

    for (i = 0; i < n; i++) {
        char c = name[i];

        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
              || c == '-' || c == '_' || c == '.' || c == ' ')) {
            return false;
        }
    }

    return true;
}

static bool config_good(const struct vpn_config *c)
{
    static const uint8_t zero[32];
    size_t host = strnlen(c->endpoint_host, VPN_HOST_MAX);
    uint32_t i;

    if (!name_good(c->name) || host == 0 || host == VPN_HOST_MAX || c->endpoint_port == 0
        || c->address.byte[0] == 0 || memcmp(c->peer_public, zero, 32) == 0
        || c->allowed_n == 0 || c->allowed_n > VPN_ALLOWED_MAX
        || (c->mtu != 0 && (c->mtu < 576u || c->mtu > NET_TUN_PACKET_MAX))
        || (c->flags & ~(VPN_KILL_SWITCH | VPN_HAS_PSK)) != 0) {
        return false;
    }

    for (i = 0; i < c->allowed_n; i++) {
        if (c->allowed[i].prefix > 32u) {
            return false;
        }
    }

    return true;
}

static void clamp(uint8_t k[32])
{
    k[0] &= 248u;
    k[31] &= 127u;
    k[31] |= 64u;
}

static void serve(const struct vpn_request *rq, struct vpn_reply *rp)
{
    uint8_t key[32];

    switch (rq->op) {
    case VPN_OP_UP:
        if (!config_good(&rq->config)) {
            rp->error = VPN_ERR_BAD_CONFIG;
            break;
        }

        if (!key_for(rq->config.name, key)) {
            rp->error = VPN_ERR_NO_KEY;
            break;
        }

        kosmos_lock(&lock);
        shared.on = true;
        shared.generation++;
        shared.tunnel_open = false;     /* until the data thread has made the new one */
        shared.cfg = rq->config;
        memcpy(shared.key, key, 32);
        shared.state = VPN_STATE_CONNECTING;
        shared.since_unix = now_unix();
        kosmos_unlock(&lock);
        memset(key, 0, sizeof(key));
        hold((rq->config.flags & VPN_KILL_SWITCH) != 0);
        remember(&rq->config);
        wake_data();
        say_line("wgd: asked to connect ", rq->config.name);
        break;

    case VPN_OP_DOWN:
        kosmos_lock(&lock);
        shared.on = false;
        shared.generation++;
        shared.tunnel_open = false;
        memset(shared.key, 0, 32);
        kosmos_unlock(&lock);
        hold(false);
        remember(NULL);
        wake_data();
        break;

    case VPN_OP_STATUS:
        break;

    case VPN_OP_KEEP_KEY:
    case VPN_OP_NEW_KEY:
        if (!name_good(rq->config.name)
            || (rq->op == VPN_OP_KEEP_KEY && rq->key_bytes != 32)) {
            rp->error = VPN_ERR_BAD_CONFIG;
            break;
        }

        if (rq->op == VPN_OP_KEEP_KEY) {
            memcpy(key, rq->key, 32);
        } else if (kosmos_entropy(key, 32) == 32) {
            clamp(key);
        } else {
            rp->error = VPN_ERR_KEYRING;    /* no random numbers for a key */
            break;
        }

        if (keyring_ask(KEY_OP_PUT, rq->config.name, key) != 0) {
            rp->error = VPN_ERR_KEYRING;
        } else {
            wg_public_key(key, rp->public_key);
        }

        memset(key, 0, sizeof(key));
        break;

    case VPN_OP_PUBLIC:
        if (!name_good(rq->config.name) || !key_for(rq->config.name, key)) {
            rp->error = VPN_ERR_NO_KEY;
            break;
        }

        wg_public_key(key, rp->public_key);
        memset(key, 0, sizeof(key));
        break;

    case VPN_OP_FORGET:
        if (!name_good(rq->config.name)) {
            rp->error = VPN_ERR_BAD_CONFIG;
        } else if (keyring_ask(KEY_OP_FORGET, rq->config.name, NULL) != 0) {
            rp->error = VPN_ERR_NO_KEY;
        }

        break;

    default:
        rp->error = VPN_ERR_BAD_OP;
        break;
    }

    /* What is so, said with every answer. */
    kosmos_lock(&lock);
    rp->state = shared.on ? shared.state : VPN_STATE_OFF;

    if (shared.on) {
        memcpy(rp->name, shared.cfg.name, VPN_NAME_MAX);
        rp->endpoint = shared.endpoint;
        rp->address = shared.cfg.address;
        rp->endpoint_port = shared.cfg.endpoint_port;
        rp->flags = (uint16_t)((shared.cfg.flags & VPN_KILL_SWITCH)
                               | (shared.tunnel_open ? VPN_TUNNEL_OPEN : 0u));
        rp->problem = shared.problem;
        rp->since_unix = shared.since_unix;
        rp->handshake_unix = shared.handshake_unix;
        rp->handshakes = shared.st.handshakes;
        rp->tx_bytes = shared.st.tx_bytes;
        rp->rx_bytes = shared.st.rx_bytes;
        rp->tx_packets = shared.st.tx_packets;
        rp->rx_packets = shared.st.rx_packets;
        rp->refused = shared.st.refused;
    }

    rp->killed = shared.killed;
    kosmos_unlock(&lock);
}

void wgd_server(long endpoint, long net_cap, long tun_cap, long console_cap,
                long keyring_cap, long devices_cap, long kept_cap)
{
    struct sysinfo info;
    struct schedinfo s;
    long at;

    self = endpoint;
    life = kosmos_endpoint();       /* ends with this process: the life line */
    net = net_cap;
    tun_door = tun_cap;
    console = console_cap;
    keyring = keyring_cap;
    devices = devices_cap;

    if (kept_cap >= 0 && kosmos_cap_check(kept_cap) == 0) {
        long page = kosmos_mem_map(kept_cap);

        if (page >= 0) {
            kept = (struct vpn_kept *)(uintptr_t)page;
        }
    }

    if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0) {
        hz = info.counter_hz;
    }

    if (kosmos_sched_info(&s) == 0 && s.tick_hz != 0) {
        tick_hz = s.tick_hz;
    }

    start_ticks = kosmos_ticks();
    start_unix = devices >= 0 ? clock_epoch(devices) : 0;

    /* The poll set: a page, mapped here and by the stack while it answers. */
    set_region = kosmos_mem_create(1);
    at = set_region >= 0 ? kosmos_mem_map(set_region) : -1;

    if (at >= 0) {
        set = (struct net_poll_entry *)(uintptr_t)at;
        memset(set, 0, 4096);
    }

    if (at < 0 || kosmos_thread_start(data_main, 0) < 0) {
        say_line("wgd: could not start", NULL);
        return;
    }

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        struct vpn_request rq;
        struct vpn_reply rp;

        if (kosmos_receive(self, &msg, &sender, 0, 0) != 0) {
            continue;
        }

        if (msg.cap_plus_one > 0) {
            (void)kosmos_cap_drop((long)msg.cap_plus_one - 1);
        }

        memset(&rp, 0, sizeof(rp));

        if (msg.length != sizeof(rq)) {
            rp.error = VPN_ERR_BAD_OP;
        } else {
            memcpy(&rq, msg.data, sizeof(rq));
            serve(&rq, &rp);
            memset(&rq, 0, sizeof(rq));
        }

        memset(&msg, 0, sizeof(msg));
        msg.length = sizeof(rp);
        memcpy(msg.data, &rp, sizeof(rp));
        (void)kosmos_reply(sender, &msg);
    }
}
