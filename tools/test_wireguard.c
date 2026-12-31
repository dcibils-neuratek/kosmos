/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The WireGuard Kit on the Mac (`docs/vpn.md` V2).
 *
 *     test_wireguard [path/to/wgpeer]
 *
 * **First, the kit against itself, on a clock the test turns.** Two
 * `struct wg`, their datagrams passed between them through a list the test
 * holds, so a datagram can be dropped, repeated, changed or held back, and
 * ten minutes take no time: the handshake both ways; a thousand packets
 * each way; rekeying at two minutes with packets still flowing; a lost
 * response retried; a handshake given up after ninety seconds; keys
 * forgotten after nine minutes; a responder under load answering with a
 * cookie and the initiator coming back with it; and what must be refused -
 * a changed byte, a datagram repeated, a stale initiation replayed, a
 * packet from an address the peer is not allowed. The replay window is
 * held to a plain model of what it promises on 200,000 random counters.
 *
 * **Then the kit against `wireguard-go`** (decision 5), the protocol's own
 * user-space implementation, through `tools/wgpeer` and a real UDP socket:
 * the kit initiating, with and without a pre-shared key, a thousand
 * packets out and their echoes back; then `wgpeer` initiating and the kit
 * responding. **Control**: `wgpeer` told another public key for us - no
 * session, and not one datagram answered.
 *
 * The kit's file is included rather than linked, so the window's static
 * functions can be asked directly.
 */

#define _DARWIN_C_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "../user/kits/wireguard/wireguard.c"

static int failures, checks;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static void random_bytes(void *ctx, void *out, size_t bytes)
{
    (void)ctx;
    arc4random_buf(out, bytes);
}

/* ---- packets: IPv4 and UDP, as a program would hand the tunnel ---- */

static uint16_t ip_sum(const uint8_t *p, size_t bytes)
{
    uint32_t s = 0;
    size_t i;

    for (i = 0; i + 1 < bytes; i += 2) s += (uint32_t)(p[i] << 8 | p[i + 1]);
    while (s >> 16) s = (s & 0xffff) + (s >> 16);
    return (uint16_t)~s;
}

static size_t udp_packet(uint8_t *out, const uint8_t src[4], const uint8_t dst[4],
                         uint16_t sport, uint16_t dport, const uint8_t *data, size_t bytes)
{
    size_t total = 20 + 8 + bytes;

    memset(out, 0, 28);
    out[0] = 0x45;
    put_be16(out + 2, (uint16_t)total);
    out[8] = 64;
    out[9] = 17;
    memcpy(out + 12, src, 4);
    memcpy(out + 16, dst, 4);
    put_be16(out + 10, ip_sum(out, 20));
    put_be16(out + 20, sport);
    put_be16(out + 22, dport);
    put_be16(out + 24, (uint16_t)(8 + bytes));     /* checksum 0: none, IPv4 allows it */
    memcpy(out + 28, data, bytes);
    return total;
}

static const uint8_t A_ADDR[4] = {10, 9, 0, 2}, B_ADDR[4] = {10, 9, 0, 1};

/* ---- part one: two kits and a wire the test holds ---- */

#define WIRE_MAX 256

struct dgram { int to; size_t bytes; uint8_t d[WG_DATAGRAM_MAX]; };

static struct dgram wire[WIRE_MAX];
static unsigned wire_n;
static int dropping;                    /* drop what either side sends */

struct side {
    int id;
    struct wg wg;
    unsigned got;                       /* packets out of the tunnel */
    uint8_t last[WG_PACKET_MAX];
    size_t last_bytes;
};

static void sim_to_peer(void *ctx, const uint8_t *d, size_t bytes)
{
    struct side *s = ctx;

    if (dropping || wire_n == WIRE_MAX) return;
    wire[wire_n].to = !s->id;
    wire[wire_n].bytes = bytes;
    memcpy(wire[wire_n].d, d, bytes);
    wire_n++;
}

static void sim_to_tunnel(void *ctx, const uint8_t *p, size_t bytes)
{
    struct side *s = ctx;

    s->got++;
    memcpy(s->last, p, bytes);
    s->last_bytes = bytes;
}

static struct side sa, sb;
static struct wg_now clk = {1000, 1700000000000000000ull};
static const uint8_t SRC_A[6] = {10, 0, 2, 15, 0xca, 0xfe}, SRC_B[6] = {10, 0, 2, 2, 0xca, 0x6c};

/* Every datagram on the wire delivered, and what that sends, until quiet. */
static void deliver(void)
{
    unsigned rounds = 0;

    while (wire_n > 0 && rounds++ < 64) {
        struct dgram held[WIRE_MAX];
        unsigned i, n = wire_n;

        memcpy(held, wire, n * sizeof(wire[0]));
        wire_n = 0;
        for (i = 0; i < n; i++) {
            struct side *to = held[i].to ? &sb : &sa;

            wg_from_peer(&to->wg, clk, held[i].d, held[i].bytes,
                         to == &sa ? SRC_B : SRC_A, 6);
        }
    }
}

static void advance(uint64_t ms)
{
    uint64_t end = clk.ms + ms;

    while (clk.ms < end) {
        uint64_t step = end - clk.ms < 100 ? end - clk.ms : 100;

        clk.ms += step;
        clk.unix_ns += step * 1000000ull;
        wg_tick(&sa.wg, clk);
        wg_tick(&sb.wg, clk);
        deliver();
    }
}

static void keys(uint8_t priv[32], uint8_t pub[32])
{
    arc4random_buf(priv, 32);
    wg_public_key(priv, pub);
}

static void setup(const uint8_t a_priv[32], const uint8_t b_priv[32],
                  const uint8_t a_thinks_b[32], const uint8_t b_thinks_a[32],
                  const uint8_t psk[32])
{
    struct wg_config ca, cb;
    struct wg_io io = {0, sim_to_peer, sim_to_tunnel, random_bytes};

    memset(&ca, 0, sizeof(ca));
    memset(&cb, 0, sizeof(cb));
    memcpy(ca.private_key, a_priv, 32);
    memcpy(ca.peer_public, a_thinks_b, 32);
    memcpy(cb.private_key, b_priv, 32);
    memcpy(cb.peer_public, b_thinks_a, 32);
    if (psk) {
        memcpy(ca.psk, psk, 32);
        memcpy(cb.psk, psk, 32);
    }
    /* A is a client of everything; B allows A one address. */
    ca.allowed[0] = (struct wg_allowed){{0}, 4, 0};
    ca.allowed_n = 1;
    cb.allowed[0] = (struct wg_allowed){{10, 9, 0, 2}, 4, 32};
    cb.allowed_n = 1;

    wire_n = 0;
    dropping = 0;
    memset(&sa, 0, sizeof(sa));
    memset(&sb, 0, sizeof(sb));
    sa.id = 0;
    sb.id = 1;
    io.ctx = &sa;
    check(wg_init(&sa.wg, &ca, &io, clk) == 0, "wg_init, side A");
    io.ctx = &sb;
    check(wg_init(&sb.wg, &cb, &io, clk) == 0, "wg_init, side B");
}

static void send_ab(struct side *from, unsigned n, size_t size)
{
    uint8_t data[1400], pkt[1500];
    unsigned i;

    for (i = 0; i < n; i++) {
        size_t bytes = size ? size : 1 + (i * 37) % 1372, len;

        memset(data, (int)(i & 0xff), bytes);
        put_le32(data, i);
        len = from == &sa ? udp_packet(pkt, A_ADDR, B_ADDR, 4000, 7, data, bytes)
                          : udp_packet(pkt, B_ADDR, A_ADDR, 7, 4000, data, bytes);
        wg_from_tunnel(&from->wg, clk, pkt, len);
        deliver();
    }
}

static void part_one(void)
{
    uint8_t a_priv[32], a_pub[32], b_priv[32], b_pub[32], x_priv[32], x_pub[32], psk[32];
    uint8_t pkt[1500], saved[WG_DATAGRAM_MAX];
    char what[160];
    size_t saved_bytes, len;
    unsigned before;
    uint64_t hs;

    keys(a_priv, a_pub);
    keys(b_priv, b_pub);
    keys(x_priv, x_pub);
    arc4random_buf(psk, 32);

    /* The handshake, begun by a packet; it is held and arrives after. */
    setup(a_priv, b_priv, b_pub, a_pub, NULL);
    send_ab(&sa, 1, 100);
    check(sa.wg.st.up && sb.got == 1, "a packet held through the handshake and delivered");
    check(sa.wg.current.initiator && !sb.wg.current.initiator,
          "A the initiator, B the responder");

    send_ab(&sa, 1000, 0);
    send_ab(&sb, 1000, 0);
    snprintf(what, sizeof what, "a thousand packets each way (B got %u of 1001, A %u of 1000)",
             sb.got, sa.got);
    check(sb.got == 1001 && sa.got == 1000, what);
    check(sa.wg.st.handshakes == 1 && sb.wg.st.handshakes == 1, "one handshake for all of them");

    /* What must be refused. */
    len = udp_packet(pkt, A_ADDR, B_ADDR, 4000, 7, (const uint8_t *)"once", 4);
    dropping = 0;
    wg_from_tunnel(&sa.wg, clk, pkt, len);
    saved_bytes = wire[0].bytes;
    memcpy(saved, wire[0].d, saved_bytes);
    deliver();
    before = sb.got;
    wg_from_peer(&sb.wg, clk, saved, saved_bytes, SRC_A, 6);
    check(sb.got == before, "a datagram repeated is refused");
    saved[saved_bytes - 1] ^= 1;
    saved[8]++;                         /* a counter not yet seen, and a changed tag */
    wg_from_peer(&sb.wg, clk, saved, saved_bytes, SRC_A, 6);
    check(sb.got == before, "a changed datagram is refused");
    len = udp_packet(pkt, (const uint8_t[4]){10, 9, 0, 99}, B_ADDR, 4000, 7,
                     (const uint8_t *)"spoof", 5);
    wg_from_tunnel(&sa.wg, clk, pkt, len);
    deliver();
    check(sb.got == before, "a packet from an address A is not allowed is refused");

    /* Rekeying at two minutes, with packets flowing all along. */
    hs = sa.wg.st.handshakes;
    before = sb.got;
    {
        unsigned i;

        for (i = 0; i < 26; i++) {
            advance(5000);
            send_ab(&sa, 1, 64);
            send_ab(&sb, 1, 64);
        }
    }
    snprintf(what, sizeof what, "rekeyed after two minutes (%llu handshakes), "
             "and every packet through (%u of 26)",
             (unsigned long long)sa.wg.st.handshakes, sb.got - before);
    check(sa.wg.st.handshakes == hs + 1 && sb.got - before == 26, what);

    /* A lost response retried five seconds on. */
    setup(a_priv, b_priv, b_pub, a_pub, psk);
    wg_connect(&sa.wg, clk);
    wire_n = 0;                         /* the initiation lost */
    advance(4000);
    check(!sa.wg.st.up, "no session while the initiation is lost");
    advance(2000);
    check(sa.wg.st.up, "the initiation retried after five seconds, with a pre-shared key");

    /* A peer that never answers: given up after ninety seconds. */
    setup(a_priv, b_priv, b_pub, a_pub, NULL);
    dropping = 1;
    send_ab(&sa, 3, 100);
    advance(85000);
    check(sa.wg.hs.state == HS_INITIATION_SENT && sa.wg.queue_n == 3,
          "still trying at 85 s, the packets held");
    advance(6000);
    check(sa.wg.hs.state == HS_NONE && sa.wg.queue_n == 0,
          "given up at 90 s, the packets let go");

    /* Nine minutes without a handshake: every key forgotten. */
    setup(a_priv, b_priv, b_pub, a_pub, NULL);
    send_ab(&sa, 1, 100);
    dropping = 1;
    advance(530000);
    check(sa.wg.previous.valid || sa.wg.current.valid, "keys still held at 530 s");
    advance(11000);
    check(!sa.wg.current.valid && !sa.wg.previous.valid && !sa.wg.next.valid,
          "every key forgotten at nine minutes");

    /* An old initiation replayed to the responder. */
    setup(a_priv, b_priv, b_pub, a_pub, NULL);
    wg_connect(&sa.wg, clk);
    saved_bytes = wire[0].bytes;
    memcpy(saved, wire[0].d, saved_bytes);
    deliver();
    hs = sb.wg.st.handshakes;
    advance(1000);
    wg_from_peer(&sb.wg, clk, saved, saved_bytes, SRC_A, 6);
    check(sb.wg.st.handshakes == hs, "an initiation replayed is refused by its timestamp");

    /* Under load: answered with a cookie, and the retry carries it. */
    setup(a_priv, b_priv, b_pub, a_pub, NULL);
    sb.wg.under_load = 1;
    wg_connect(&sa.wg, clk);
    deliver();
    check(!sa.wg.st.up && sa.wg.have_cookie, "under load, the responder answers with a cookie");
    advance(6000);
    check(sa.wg.st.up, "the initiation retried with the cookie's mac2 is answered");

    /* Control: a peer that names the wrong public key - no session. */
    setup(a_priv, b_priv, b_pub, x_pub, NULL);
    send_ab(&sa, 1, 100);
    advance(20000);
    check(!sa.wg.st.up && !sb.wg.next.valid && sb.got == 0,
          "control: B expects another key, and there is no session");
    setup(a_priv, b_priv, x_pub, a_pub, NULL);
    send_ab(&sa, 1, 100);
    advance(20000);
    check(!sa.wg.st.up && sb.got == 0,
          "control: A has the wrong key for B, and there is no session");
}

/* ---- the replay window against a model of it ---- */

static void part_window(void)
{
    static uint8_t seen[1 << 17];
    struct wg_keypair kp;
    uint64_t top = 0;
    unsigned i, wrong = 0;
    int first = 1;

    memset(&kp, 0, sizeof(kp));
    memset(seen, 0, sizeof(seen));

    for (i = 0; i < 200000; i++) {
        /* Mostly near the top, sometimes far behind, sometimes far ahead. */
        uint32_t r = arc4random();
        int64_t c = (int64_t)top + (int64_t)(r % 4200) - 4000;
        int want, got;

        if (r % 97 == 0) c += 3000;
        if (c < 0) c = (int64_t)(r % 64);
        if (c >= (int64_t)sizeof(seen) * 8) break;

        want = !(seen[c >> 3] & (1 << (c & 7)))
            && (first || (uint64_t)c > top || top - (uint64_t)c <= WINDOW_BITS);
        got = replay_mark(&kp, (uint64_t)c);
        if (want != got) wrong++;
        if (got) {
            seen[c >> 3] |= (uint8_t)(1 << (c & 7));
            if ((uint64_t)c > top || first) top = (uint64_t)c;
            first = 0;
        }
    }

    {
        char what[120];

        snprintf(what, sizeof what, "the replay window agrees with its model on %u counters "
                 "(%u disagreements)", i, wrong);
        check(wrong == 0, what);
    }
    check(!replay_mark(&kp, REJECT_AFTER_MESSAGES), "a counter at the limit is refused");
}

/* ---- part two: against wireguard-go ---- */

struct real {
    int fd;
    struct sockaddr_in peer;
    unsigned got, bad;
    uint32_t seen[1000 / 32 + 1];
};

static void real_to_peer(void *ctx, const uint8_t *d, size_t bytes)
{
    struct real *r = ctx;

    sendto(r->fd, d, bytes, 0, (struct sockaddr *)&r->peer, sizeof(r->peer));
}

static void real_to_tunnel(void *ctx, const uint8_t *p, size_t bytes)
{
    struct real *r = ctx;
    uint32_t n;

    /* An echo from 10.9.0.1:7 to us, carrying the number it went with. */
    if (bytes < 32 || p[9] != 17 || memcmp(p + 12, B_ADDR, 4) != 0
        || get_be16(p + 20) != 7) {
        r->bad++;
        return;
    }

    n = get_le32(p + 28);
    if (n < 1000 && !(r->seen[n / 32] & (1u << (n % 32)))) {
        uint8_t want = (uint8_t)(n & 0xff);
        size_t i;

        for (i = 32; i < bytes; i++) {
            if (p[i] != want) { r->bad++; return; }
        }
        r->seen[n / 32] |= 1u << (n % 32);
        r->got++;
    }
}

static struct wg_now real_now(void)
{
    struct timespec m, w;

    clock_gettime(CLOCK_MONOTONIC, &m);
    clock_gettime(CLOCK_REALTIME, &w);
    return (struct wg_now){(uint64_t)m.tv_sec * 1000 + (uint64_t)m.tv_nsec / 1000000,
                           (uint64_t)w.tv_sec * 1000000000ull + (uint64_t)w.tv_nsec};
}

static void hex(char *out, const uint8_t *k)
{
    int i;

    for (i = 0; i < 32; i++) sprintf(out + 2 * i, "%02x", k[i]);
}

/* Run for `ms`, answering the socket and the timers; stop early once `n`
 * echoes have come back. */
static void pump(struct wg *wg, struct real *r, uint64_t ms, unsigned n)
{
    uint64_t end = real_now().ms + ms;

    while (real_now().ms < end && (n == 0 || r->got < n)) {
        struct pollfd p = {r->fd, POLLIN, 0};
        uint8_t d[2048];

        if (poll(&p, 1, 20) > 0) {
            struct sockaddr_in from;
            socklen_t fl = sizeof(from);
            ssize_t got = recvfrom(r->fd, d, sizeof(d), 0, (struct sockaddr *)&from, &fl);

            if (got > 0) {
                wg_from_peer(wg, real_now(), d, (size_t)got,
                             (const uint8_t *)&from.sin_addr, 6);
            }
        }
        wg_tick(wg, real_now());
    }
}

static pid_t start_peer(const char *path, int port, const uint8_t peer_priv[32],
                        const uint8_t our_pub[32], const uint8_t *psk, int our_port)
{
    char a[65], b[65], c[65], ps[16], ep[32];
    int out[2];
    pid_t pid;

    hex(a, peer_priv);
    hex(b, our_pub);
    snprintf(ps, sizeof ps, "%d", port);
    snprintf(ep, sizeof ep, "127.0.0.1:%d", our_port);
    if (psk) hex(c, psk);

    if (pipe(out) != 0) return -1;
    pid = fork();
    if (pid == 0) {
        dup2(out[1], 1);
        close(out[0]);
        if (our_port && psk) {
            execl(path, path, "-port", ps, "-private", a, "-peer", b, "-psk", c,
                  "-endpoint", ep, "-keepalive", "1", (char *)NULL);
        } else if (our_port) {
            execl(path, path, "-port", ps, "-private", a, "-peer", b,
                  "-endpoint", ep, "-keepalive", "1", (char *)NULL);
        } else if (psk) {
            execl(path, path, "-port", ps, "-private", a, "-peer", b, "-psk", c, (char *)NULL);
        } else {
            execl(path, path, "-port", ps, "-private", a, "-peer", b, (char *)NULL);
        }
        _exit(127);
    }
    close(out[1]);

    {
        char line[128];
        FILE *f = fdopen(out[0], "r");

        if (!f || !fgets(line, sizeof line, f) || strncmp(line, "wgpeer: ready", 13) != 0) {
            kill(pid, SIGKILL);
            waitpid(pid, NULL, 0);
            return -1;
        }
    }
    return pid;
}

static void stop_peer(pid_t pid)
{
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
}

static int bound_socket(int *port)
{
    struct sockaddr_in a;
    socklen_t al = sizeof(a);
    int fd = socket(AF_INET, SOCK_DGRAM, 0);

    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    bind(fd, (struct sockaddr *)&a, sizeof(a));
    getsockname(fd, (struct sockaddr *)&a, &al);
    *port = ntohs(a.sin_port);
    return fd;
}

static int free_port(void)
{
    int port, fd = bound_socket(&port);

    close(fd);
    return port;
}

/* One run against wgpeer: `initiator` says who begins. Returns the echoes. */
static unsigned against(const char *path, int initiator, int use_psk, int wrong_key,
                        uint64_t *ms_handshake, uint64_t *ms_packets)
{
    uint8_t our_priv[32], our_pub[32], peer_priv[32], peer_pub[32], x_priv[32], x_pub[32];
    uint8_t psk[32];
    struct wg_config cfg;
    struct wg_io io = {0, real_to_peer, real_to_tunnel, random_bytes};
    static struct wg wg;
    struct real r;
    int our_port, tries;
    pid_t pid = -1;
    uint64_t t0, t1;
    unsigned i;

    keys(our_priv, our_pub);
    keys(peer_priv, peer_pub);
    keys(x_priv, x_pub);
    arc4random_buf(psk, 32);

    memset(&r, 0, sizeof(r));
    r.fd = bound_socket(&our_port);
    r.peer.sin_family = AF_INET;
    r.peer.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    /* Another program may take the free port before wgpeer does. */
    for (tries = 0; pid < 0 && tries < 5; tries++) {
        int port = free_port();

        r.peer.sin_port = htons((uint16_t)port);
        pid = start_peer(path, port, peer_priv, wrong_key ? x_pub : our_pub,
                         use_psk ? psk : NULL, initiator ? 0 : our_port);
    }

    if (pid < 0) {
        check(0, "wgpeer started");
        close(r.fd);
        return 0;
    }

    memset(&cfg, 0, sizeof(cfg));
    memcpy(cfg.private_key, our_priv, 32);
    memcpy(cfg.peer_public, peer_pub, 32);
    if (use_psk) memcpy(cfg.psk, psk, 32);
    cfg.allowed[0] = (struct wg_allowed){{0}, 4, 0};
    cfg.allowed_n = 1;
    io.ctx = &r;
    wg_init(&wg, &cfg, &io, real_now());

    t0 = real_now().ms;
    if (initiator) wg_connect(&wg, real_now());
    while (!wg.st.up && real_now().ms - t0 < (wrong_key ? 7000u : 5000u)) {
        pump(&wg, &r, 20, 0);
    }
    t1 = real_now().ms;
    *ms_handshake = t1 - t0;

    if (wg.st.up) {
        for (i = 0; i < 1000; i++) {
            uint8_t data[1400], pkt[1500];
            size_t bytes = 4 + (i * 53) % 1360, len;

            memset(data, (int)(i & 0xff), bytes);
            put_le32(data, i);
            len = udp_packet(pkt, A_ADDR, B_ADDR, 4000, 7, data, bytes);
            wg_from_tunnel(&wg, real_now(), pkt, len);
            if (i % 50 == 49) pump(&wg, &r, 1, 0);
        }
        pump(&wg, &r, 3000, 1000);
    }
    *ms_packets = real_now().ms - t1;

    if (r.bad) {
        char what[80];

        snprintf(what, sizeof what, "%u echoes came back wrong", r.bad);
        check(0, what);
    }

    stop_peer(pid);
    close(r.fd);
    wg_clear(&wg);
    return r.got;
}

static void part_two(const char *path)
{
    uint64_t hs, pk;
    unsigned got;
    char what[200];

    got = against(path, 1, 0, 0, &hs, &pk);
    snprintf(what, sizeof what, "against wireguard-go, the kit initiating: a handshake in "
             "%llu ms, %u of 1000 packets echoed in %llu ms", (unsigned long long)hs, got,
             (unsigned long long)pk);
    check(got == 1000, what);
    printf("  %s\n", what);

    got = against(path, 1, 1, 0, &hs, &pk);
    snprintf(what, sizeof what, "against wireguard-go, with a pre-shared key: a handshake in "
             "%llu ms, %u of 1000 echoed", (unsigned long long)hs, got);
    check(got == 1000, what);
    printf("  %s\n", what);

    got = against(path, 0, 1, 0, &hs, &pk);
    snprintf(what, sizeof what, "against wireguard-go, wireguard-go initiating and the kit "
             "responding: a session in %llu ms, %u of 1000 echoed",
             (unsigned long long)hs, got);
    check(got == 1000, what);
    printf("  %s\n", what);

    got = against(path, 1, 0, 1, &hs, &pk);
    snprintf(what, sizeof what, "control: wireguard-go told another key for us - "
             "no session in %llu ms, %u echoed", (unsigned long long)hs, got);
    check(got == 0 && hs >= 7000, what);
    printf("  %s\n", what);
}

int main(int argc, char **argv)
{
    signal(SIGPIPE, SIG_IGN);

    part_one();
    part_window();
    if (argc > 1) {
        part_two(argv[1]);
    }

    if (failures) {
        printf("FAIL: %d of %d checks on the WireGuard Kit\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the WireGuard Kit: the handshake both ways, a thousand "
           "packets each way, rekeying, retries, giving up, forgetting, the cookie, "
           "replays and forgeries refused, the replay window against its model%s\n",
           checks, argc > 1 ? ", and against wireguard-go both ways with and without "
           "a pre-shared key; a wrong key no session" : "");
    return 0;
}
