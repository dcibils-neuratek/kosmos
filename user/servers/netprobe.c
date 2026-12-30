/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* `netprobe.h` says what this is for. */

#include <string.h>

#include "bytes.h"
#include "dnsmsg.h"
#include "inetsum.h"
#include "netprobe.h"

#define ETH   14u
#define IP    20u
#define UDP    8u
#define TCP   20u
#define ARP   28u

#define PROTO_TCP   6u
#define PROTO_UDP  17u

/* Ports of its own, so an answer is not taken for one of the stack's. */
#define FROM_UDP    40053u
#define FROM_TCP    40054u

#define SYN 0x02u
#define RST 0x04u
#define ACK 0x10u

static const uint8_t everyone[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };

static void ethernet(const struct netprobe *p, uint8_t *frame, const uint8_t *to, uint16_t type)
{
    memcpy(frame, to, 6);
    memcpy(frame + 6, p->mac, 6);
    put_be16(frame + 12, type);
}

/* An ARP message: `op` 1 asks for `ip`'s hardware address, 2 answers. */
static unsigned arp(const struct netprobe *p, uint8_t *frame, uint16_t op, const uint8_t *mac,
                    const uint8_t *ip)
{
    uint8_t *a = frame + ETH;

    ethernet(p, frame, op == 1u ? everyone : mac, 0x0806u);
    memset(a, 0, ARP);
    put_be16(a, 1u);
    put_be16(a + 2, 0x0800u);
    a[4] = 6;
    a[5] = 4;
    put_be16(a + 6, op);
    memcpy(a + 8, p->mac, 6);
    memcpy(a + 14, p->address, 4);
    if (op == 2u) {
        memcpy(a + 18, mac, 6);
    }
    memcpy(a + 24, ip, 4);
    return ETH + ARP;
}

/* The IP header over `length` bytes already in place after it. */
static unsigned ip(const struct netprobe *p, uint8_t *frame, const uint8_t *from, const uint8_t *to,
                   uint8_t protocol, unsigned length)
{
    uint8_t *h = frame + ETH;

    memset(h, 0, IP);
    h[0] = 0x45;
    put_be16(h + 2, (uint16_t)(IP + length));
    put_be16(h + 4, p->id);
    h[8] = 64;
    h[9] = protocol;
    memcpy(h + 12, from, 4);
    memcpy(h + 16, to, 4);
    put_be16(h + 10, inet_checksum(h, IP));
    return ETH + IP + length;
}

/* UDP with no checksum, which IPv4 allows. */
static void udp(uint8_t *frame, uint16_t from, uint16_t to, unsigned length)
{
    uint8_t *u = frame + ETH + IP;

    put_be16(u, from);
    put_be16(u + 2, to);
    put_be16(u + 4, (uint16_t)(UDP + length));
    put_be16(u + 6, 0);
}

static unsigned ask_name(const struct netprobe *p, uint8_t *frame)
{
    uint8_t *q = frame + ETH + IP + UDP;
    unsigned at;

    memset(q, 0, DNS_HEADER);
    put_be16(q, p->id);
    put_be16(q + 2, 0x0100u);           /* recursion desired */
    put_be16(q + 4, 1);
    at = dns_put_name(q + DNS_HEADER, 256u, p->name, p->name_length);

    if (at == 0) {
        return 0;
    }

    at += DNS_HEADER;
    put_be16(q + at, DNS_TYPE_A);
    put_be16(q + at + 2, DNS_CLASS_IN);
    at += 4;
    udp(frame, FROM_UDP, 53u, at);
    ethernet(p, frame, p->router_mac, 0x0800u);
    return ip(p, frame, p->address, p->dns, PROTO_UDP, UDP + at);
}

static unsigned segment(const struct netprobe *p, uint8_t *frame, uint32_t seq, uint32_t acked,
                        uint8_t flags)
{
    uint8_t *t = frame + ETH + IP;

    memset(t, 0, TCP);
    put_be16(t, FROM_TCP);
    put_be16(t + 2, p->port);
    put_be32(t + 4, seq);
    put_be32(t + 8, acked);
    t[12] = (TCP / 4u) << 4;
    t[13] = flags;
    put_be16(t + 14, 1024u);
    put_be16(t + 16, inet_tcp_checksum(p->address, p->host, t, TCP));
    ethernet(p, frame, p->router_mac, 0x0800u);
    return ip(p, frame, p->address, p->host, PROTO_TCP, TCP);
}

/* A DHCP DISCOVER, answered to everyone since there is no address yet. */
static unsigned discover(const struct netprobe *p, uint8_t *frame)
{
    static const uint8_t nobody[4] = { 0, 0, 0, 0 };
    static const uint8_t all[4] = { 255, 255, 255, 255 };
    static const uint8_t options[8] = { 99, 130, 83, 99, 53, 1, 1, 255 };
    uint8_t *d = frame + ETH + IP + UDP;
    unsigned length = 236u + sizeof(options);

    memset(d, 0, length);
    d[0] = 1;
    d[1] = 1;
    d[2] = 6;
    put_be32(d + 4, 0x4b500000u | p->id);
    put_be16(d + 10, 0x8000u);
    memcpy(d + 28, p->mac, 6);
    memcpy(d + 236, options, sizeof(options));
    udp(frame, 68u, 67u, length);
    ethernet(p, frame, everyone, 0x0800u);
    return ip(p, frame, nobody, all, PROTO_UDP, UDP + length);
}

unsigned netprobe_ask(struct netprobe *p, uint8_t *frame)
{
    if (++p->id == 0) {
        p->id = 1;
    }

    if (p->kind == NETPROBE_LEASE) {
        return discover(p, frame);
    }

    if (p->kind != NETPROBE_NAME && p->kind != NETPROBE_HOST) {
        return 0;
    }

    if (!p->router_known) {
        return arp(p, frame, 1u, everyone, p->router);
    }

    return p->kind == NETPROBE_NAME ? ask_name(p, frame)
                                    : segment(p, frame, (uint32_t)p->id << 16, 0, SYN);
}

static enum netprobe_said heard_arp(struct netprobe *p, const uint8_t *a, unsigned length,
                                    uint8_t *reply, unsigned *reply_length)
{
    if (length < ARP || get_be16(a + 2) != 0x0800u || p->kind == NETPROBE_LEASE) {
        return NETPROBE_NOTHING;
    }

    if (memcmp(a + 14, p->router, 4) == 0) {
        memcpy(p->router_mac, a + 8, 6);
        p->router_known = true;
    }

    /* The router asks where this address is before it can answer. */
    if (get_be16(a + 6) == 1u && memcmp(a + 24, p->address, 4) == 0) {
        *reply_length = arp(p, reply, 2u, a + 8, a + 14);
        return NETPROBE_REPLY;
    }

    return NETPROBE_NOTHING;
}

enum netprobe_said netprobe_heard(struct netprobe *p, const uint8_t *frame, unsigned length,
                                  uint8_t *reply, unsigned *reply_length)
{
    const uint8_t *h = frame + ETH, *body;
    unsigned head, size;

    *reply_length = 0;

    if (length < ETH || p->id == 0) {
        return NETPROBE_NOTHING;
    }

    if (get_be16(frame + 12) == 0x0806u) {
        return heard_arp(p, h, length - ETH, reply, reply_length);
    }

    if (get_be16(frame + 12) != 0x0800u || length < ETH + IP) {
        return NETPROBE_NOTHING;
    }

    head = (h[0] & 0x0fu) * 4u;
    size = get_be16(h + 2);

    if ((h[0] >> 4) != 4u || head < IP || size > length - ETH || size < head + UDP
        || (get_be16(h + 6) & 0x3fffu) != 0) {
        return NETPROBE_NOTHING;
    }

    body = h + head;
    size -= head;

    if (p->kind == NETPROBE_LEASE) {
        return h[9] == PROTO_UDP && get_be16(body) == 67u && get_be16(body + 2) == 68u
               && size >= UDP + 240u && body[UDP] == 2u
               && get_be32(body + UDP + 4) == (0x4b500000u | p->id)
             ? NETPROBE_BACK : NETPROBE_NOTHING;
    }

    if (memcmp(h + 16, p->address, 4) != 0) {
        return NETPROBE_NOTHING;
    }

    /* An address, or "no such name", came from outside. A server that could
     * not ask anybody says 2. */
    if (p->kind == NETPROBE_NAME) {
        const uint8_t *q = body + UDP;

        return h[9] == PROTO_UDP && memcmp(h + 12, p->dns, 4) == 0 && size >= UDP + DNS_HEADER
               && get_be16(body) == 53u && get_be16(body + 2) == FROM_UDP
               && get_be16(q) == p->id && (q[2] & 0x80u) != 0
               && ((q[3] & 0x0fu) == 0 || (q[3] & 0x0fu) == 3u)
             ? NETPROBE_BACK : NETPROBE_NOTHING;
    }

    if (p->kind == NETPROBE_HOST && h[9] == PROTO_TCP && size >= TCP
        && memcmp(h + 12, p->host, 4) == 0 && get_be16(body) == p->port
        && get_be16(body + 2) == FROM_TCP && (body[13] & ACK) != 0
        && get_be32(body + 8) == ((uint32_t)p->id << 16) + 1u) {
        /* A connection opened only to see that it can be is ended. */
        if ((body[13] & SYN) != 0) {
            *reply_length = segment(p, reply, get_be32(body + 8), 0, RST);
        }

        return NETPROBE_BACK;
    }

    return NETPROBE_NOTHING;
}
