/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The whole network stack, `user/servers/net.c`, on the Mac. An input is what
 * happens to it, a piece at a time: frames off the wire, requests from
 * programs, and what a program writes into memory it shares with the stack.
 */
#include <setjmp.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#include "broken.h"
#include "worlds.h"

/* `net.c` meets these functions in place of the ones in `user/include`. */
#define KOSMOS_USER 1
#define KOSMOS_H
#define KOSMOS_ENDED_H
#include "../../kernel/syscall.h"

struct message {                    /* `user/include/kosmos.h`'s */
    uint64_t tag;
    uint64_t badge;
    uint32_t cap_plus_one;
    uint32_t length;
    uint8_t  data[2048];
};

#define GONE        (-2)
#define NO_MESSAGE  (-7)

#define PAGE  4096u
#define HZ    1000000u
#define SELF  7u                    /* the program every request comes from, */
#define OTHER 8u                    /* but for a stranger's */

enum { FRAME, REQUEST, WITH_REGION, TUNNEL, FIREWALL, SCRIBBLE, WAIT, STRANGER, KINDS };

/* ---- The input, and the peer that writes one. ---- */

static const uint8_t *input;
static size_t         input_length, input_at;
static bool           peer_on;
static uint8_t        made[60000];
static jmp_buf        finished;
static uint64_t       now, sender_count, stranger;
static uint32_t       asking = SELF;

static bool           frame_given, scribbled;
static unsigned       passes_after;

static void wrong(const char *what)
{
    fprintf(stderr, "net: %s\n", what);
    abort();
}

/* The next piece, left where it is unless `take`. */
static const uint8_t *next(size_t *length, bool take)
{
    size_t at = input_at;
    const uint8_t *p = broken_piece(input, input_length, &at, length);

    if (p != NULL && take) input_at = at;
    return p;
}

static void add(unsigned kind, const void *a, size_t an, const void *b, size_t bn)
{
    size_t n = 1 + an + bn;

    if (!peer_on || input_length + 2 + n > sizeof made) return;
    made[input_length++] = (uint8_t)n;
    made[input_length++] = (uint8_t)(n >> 8);
    made[input_length++] = (uint8_t)kind;
    memcpy(made + input_length, a, an);
    memcpy(made + input_length + an, b, bn);
    input_length += an + bn;
}

/* ---- Memory shared with the stack. ---- */

static struct region {
    uint8_t *at;
    unsigned long pages, maps;
    bool held;                      /* the stack has a capability to it */
    bool sent;                      /* it came with a request */
} regions[256];

static void region_free(struct region *r)
{
    if (r->at != NULL && !r->held && r->maps == 0) {
        broken_free(r->at);
        r->at = NULL;
    }
}

static long kosmos_mem_create(unsigned long pages)
{
    for (unsigned i = 0; i < 256; i++) {
        if (regions[i].at != NULL) continue;
        regions[i] = (struct region){ broken_malloc(pages * PAGE), pages, 0, true, false };
        if (regions[i].at == NULL) return -1;
        memset(regions[i].at, 0, pages * PAGE);
        return i;
    }
    return -1;
}

static struct region *held(long cap)
{
    return cap >= 0 && cap < 256 && regions[cap].at != NULL && regions[cap].held ? &regions[cap] : NULL;
}

static long kosmos_mem_map(long cap)
{
    struct region *r = held(cap);

    if (r == NULL) return -1;
    r->maps++;
    return (long)(uintptr_t)r->at;
}

static long kosmos_mem_size(long cap)
{
    struct region *r = held(cap);

    return r != NULL ? (long)r->pages : -1;
}

static long kosmos_cap_check(long cap)
{
    return held(cap) != NULL ? 0 : -1;
}

static long kosmos_cap_drop(long cap)
{
    struct region *r = held(cap);

    if (r == NULL) return -1;
    r->held = false;
    region_free(r);
    return 0;
}

static long kosmos_share_unmap(unsigned long at, unsigned long pages)
{
    for (unsigned i = 0; i < 256; i++) {
        struct region *r = &regions[i];

        if (r->at == NULL || (uintptr_t)r->at != at) continue;
        if (pages != r->pages || r->maps == 0) wrong("memory unmapped at another size, or twice");
        r->maps--;
        region_free(r);
        return 0;
    }
    wrong("memory unmapped that was not mapped");
    return -1;
}

/* ---- The rest of what `net.c` asks of the system. ---- */

static unsigned long kosmos_ticks(void)
{
    return now;
}

static long kosmos_sysinfo(struct sysinfo *info)
{
    memset(info, 0, sizeof *info);
    info->pages_total = 65536;
    info->counter_hz = HZ;
    info->tick_hz = 250;
    return 0;
}

static long kosmos_entropy(void *out, unsigned long n)
{
    memset(out, 3, n);
    return (long)n;
}

static long kosmos_boot_option(const char *name, char *out, unsigned long most)
{
    (void)name; (void)out; (void)most;
    return -1;
}

static long kosmos_sender(struct sender_info *who)
{
    memset(who, 0, sizeof *who);
    who->id = asking;
    strcpy(who->name, "telnetd");
    strcpy(who->from, "/Kosmos/Programs/telnetd.lua");
    return 0;
}

static bool kosmos_process_ended(uint32_t id)
{
    return id != 0 && id != SELF && id != OTHER;
}

static long kosmos_thread_start(void (*entry)(unsigned long), unsigned long arg)
{
    (void)entry; (void)arg;
    return 1;
}

static long kosmos_call(long cap, const struct message *in, struct message *back)
{
    (void)cap; (void)in; (void)back;
    return GONE;
}

static long kosmos_net_info(struct netinfo *card)
{
    *card = (struct netinfo){ { 2, 0, 0, 0, 0, 1 }, 1, 1500 };
    return 0;
}

static long kosmos_net_recv(void *frame, unsigned long most);
static long kosmos_net_send(const void *frame, unsigned long n);
static long kosmos_receive(long cap, struct message *in, uint64_t *sender, int nonblock, unsigned long ticks);
static long kosmos_reply(uint64_t sender, const struct message *back);

#include "../../user/servers/net.c"

/* What the stack writes in the log is read and let go. */
void say_begin(struct say_line *line) { line->at = 0; }
void say_dec(struct say_line *line, unsigned long n) { (void)line; (void)n; }
void say_hex(struct say_line *line, unsigned long n, unsigned digits) { (void)line; (void)n; (void)digits; }
void say_text(struct say_line *line, const char *s) { (void)line; broken_look(s, strlen(s)); }
void say_send(long console, struct say_line *line) { (void)console; (void)line; }
void say(long console, const char *s) { (void)console; broken_look(s, strlen(s)); }

static void put16(uint8_t *p, unsigned v)
{
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)v;
}

/* Makes a frame's checksums right, so what was changed in it is read. */
static void sums(uint8_t *frame, size_t n)
{
    uint8_t *ip = frame + ETH_HEADER, *in = ip + IP_HEADER;
    struct net_addr from, to;
    unsigned total;

    if (n < ETH_HEADER + IP_HEADER || get_be16(frame + ETH_TYPE) != ETHERTYPE_IP) return;
    put16(ip + IP_CHECKSUM, 0);
    put16(ip + IP_CHECKSUM, checksum(ip, IP_HEADER));
    total = get_be16(ip + IP_LENGTH);
    if (total < IP_HEADER || total > n - ETH_HEADER) return;
    total -= IP_HEADER;
    memcpy(from.byte, ip + IP_SRC, 4);
    memcpy(to.byte, ip + IP_DST, 4);
    if (ip[IP_PROTO] == IP_PROTO_TCP && total >= TCP_HEADER) {
        put16(in + TCP_CHECKSUM, 0);
        put16(in + TCP_CHECKSUM, tcp_checksum(&from, &to, in, total));
    } else if (ip[IP_PROTO] == IP_PROTO_UDP && total >= UDP_HEADER) {
        put16(in + 6, 0);                       /* a datagram may leave it out */
    } else if (ip[IP_PROTO] == IP_PROTO_ICMP && total >= ICMP_HEADER) {
        put16(in + 2, 0);
        put16(in + 2, checksum(in, total));
    }
}

/* ---- The programs. ---- */

/* Reads what arrived in each connection's ring, as its program would. */
static void programs_read(void)
{
    for (unsigned i = 0; i < 256; i++) {
        struct tcp_ring *ring = (struct tcp_ring *)regions[i].at;

        if (ring == NULL || regions[i].pages * PAGE <= TCP_RING_DATA || ring->magic != TCP_RING_MAGIC) continue;
        if (ring->in_write - ring->in_read > ring->bytes && !scribbled) wrong("more in a ring than it holds");
        ring->in_read = ring->in_write;
    }
}

static long kosmos_net_recv(void *frame, unsigned long most)
{
    size_t n;
    const uint8_t *p = next(&n, false);

    if (p == NULL || n < 1 || p[0] % KINDS != FRAME || frame_given) return 0;
    (void)next(&n, true);
    frame_given = true;
    if (--n > most) n = most;
    memcpy(frame, p + 1, n);
    sums(frame, n);
    return (long)n;
}

static void peer_next(void);

/* Whether a stranger's request names a connection of the first program's. */
static bool uses_another(const uint8_t *data)
{
    struct net_request r;
    const struct conn *c;

    memcpy(&r, data, sizeof r);
    c = conn_at(r.handle);
    return c != NULL && c->process == SELF
        && (r.op == NET_OP_PUSH || r.op == NET_OP_WAIT || r.op == NET_OP_CLOSE || r.op == NET_OP_ABORT
            || r.op == NET_OP_ACCEPT || r.op == NET_OP_WRONG_PASSWORD);
}

static long kosmos_receive(long cap, struct message *in, uint64_t *sender, int nonblock, unsigned long ticks)
{
    size_t n, asked;
    const uint8_t *p;
    unsigned kind;

    (void)cap; (void)nonblock; (void)ticks;
    programs_read();
    for (unsigned i = 0; i < 256; i++) {
        if (regions[i].at != NULL && regions[i].sent && regions[i].held && regions[i].maps == 0
            && net.tun.life != (long)i) {
            wrong("a request's capability kept");
        }
        regions[i].sent = false;
    }
    now += HZ / 1000;
    frame_given = false;
    if (peer_on && input_at == input_length) peer_next();

    p = next(&n, false);
    if (p == NULL) {
        now += HZ;
        if (++passes_after > 4) longjmp(finished, 1);
        return NO_MESSAGE;
    }
    if (n < 1) {
        (void)next(&n, true);
        return NO_MESSAGE;
    }
    kind = p[0] % KINDS;
    if (kind == FRAME) return NO_MESSAGE;
    (void)next(&n, true);
    p++;
    n--;
    if (kind == WAIT) {
        now += n > 0 ? p[0] * (uint64_t)HZ / 10 : 0;
        return NO_MESSAGE;
    }
    if (kind == SCRIBBLE) {
        struct region *r = n > 5 ? &regions[p[0]] : NULL;
        size_t at = n > 5 ? get_be32(p + 1) : 0;

        if (r != NULL && r->at != NULL && at + (n - 5) <= r->pages * PAGE) {
            memcpy(r->at + at, p + 5, n - 5);
            scribbled = scribbled || at < TCP_RING_DATA;
        }
        return NO_MESSAGE;
    }

    memset(in, 0, sizeof *in);
    asked = n;
    if (kind != REQUEST && kind != STRANGER && n > 0) {
        long region = kosmos_mem_create(1);
        size_t rest;

        n--;
        asked = *p++;
        if (asked > n) asked = n;
        rest = n - asked;
        if (rest > PAGE) rest = PAGE;
        if (region >= 0) {
            memcpy(regions[region].at, p + asked, rest);
            regions[region].sent = true;
            in->cap_plus_one = (uint32_t)region + 1u;
        }
    }
    if (asked > sizeof(struct net_request)) asked = sizeof(struct net_request);
    memcpy(in->data, p, asked);
    in->length = sizeof(struct net_request);
    in->tag = kind == TUNNEL ? net.tun.token : kind == FIREWALL ? net.fw.token : 0;
    *sender = ++sender_count;
    asking = kind == STRANGER ? OTHER : SELF;
    stranger = kind == STRANGER && uses_another(in->data) ? sender_count : 0;
    return 0;
}

void net_stack(const uint8_t *in, size_t n)
{
    struct table *tables[] = { &net.conns, &net.pending, &net.asking, &net.pollers, &net.named };

    input = in;
    input_length = n;
    input_at = 0;
    now = 1000000000u;
    sender_count = stranger = 0;
    asking = SELF;
    passes_after = 0;
    frame_given = scribbled = false;
    net_kept = NULL;
    generation_base = 0;
    through_tun = false;
    memset(&loop, 0, sizeof loop);
    memset(&counted, 0, sizeof counted);
    memset(&outside, 0, sizeof outside);
    memset(&flows, 0, sizeof flows);
    memset(&stops, 0, sizeof stops);

    if (setjmp(finished) == 0) net_server(0, 1, 2, -1, -1, -1, -1, 3);

    /* The stack never ends, so what it holds is given back here. */
    for (unsigned c = 0; c < conn_count(); c++) {
        if (conn_slot(c)->state != ST_FREE) conn_clear(conn_slot(c));
    }
    for (unsigned t = 0; t < 5; t++) {
        for (unsigned s = 0; s < tables[t]->slabs; s++) broken_free(tables[t]->slab[s]);
        broken_free(tables[t]->slab);
    }
    for (unsigned r = 0; r < 256; r++) {
        if (regions[r].at != NULL) broken_free(regions[r].at);
        regions[r].at = NULL;
    }
}

/* ---- The far end, which answers the stack while a good input is made. ---- */

static uint64_t handles[16];
static unsigned step;

static const uint8_t HERS[4] = { 10, 0, 2, 2 }, OURS[4] = { 10, 0, 2, 15 };

static void peer_ip(unsigned proto, const uint8_t from[4], const uint8_t to[4], const uint8_t *body, size_t n)
{
    uint8_t frame[1514] = { 2, 0, 0, 0, 0, 1, 2, 0, 0, 0, 0, 2, 8, 0, 0x45 };
    uint8_t *ip = frame + ETH_HEADER;

    put16(ip + IP_LENGTH, (unsigned)(IP_HEADER + n));
    ip[IP_TTL] = 64;
    ip[IP_PROTO] = (uint8_t)proto;
    memcpy(ip + IP_SRC, from, 4);
    memcpy(ip + IP_DST, to, 4);
    memcpy(ip + IP_HEADER, body, n);
    add(FRAME, frame, ETH_HEADER + IP_HEADER + n, NULL, 0);
}

static void peer_udp(const uint8_t src[4], unsigned from, unsigned to, const uint8_t dst[4], const void *body, size_t n)
{
    uint8_t udp[1400];

    put16(udp, from);
    put16(udp + 2, to);
    put16(udp + 4, (unsigned)(UDP_HEADER + n));
    put16(udp + 6, 0);
    memcpy(udp + UDP_HEADER, body, n);
    peer_ip(IP_PROTO_UDP, src, dst, udp, UDP_HEADER + n);
}

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, v >> 16);
    put16(p + 2, v & 0xffffu);
}

static void peer_tcp(unsigned from, unsigned to, uint32_t seq, uint32_t ack, unsigned flags,
                     const void *body, size_t n)
{
    static const uint8_t options[12] = { 2, 4, 5, 0xb4, 1, 3, 3, 7, 4, 2, 0, 0 };
    uint8_t tcp[1400] = { 0 };
    size_t header = TCP_HEADER + ((flags & TCP_SYN) != 0 ? sizeof options : 0);

    put16(tcp + TCP_SPORT, from);
    put16(tcp + TCP_DPORT, to);
    put32(tcp + TCP_SEQ, seq);
    put32(tcp + TCP_ACK, ack);
    tcp[12] = (uint8_t)(header / 4 << 4);
    tcp[TCP_FLAGS] = (uint8_t)flags;
    put16(tcp + 14, 8192);
    memcpy(tcp + TCP_HEADER, options, header - TCP_HEADER);
    memcpy(tcp + header, body, n);
    peer_ip(IP_PROTO_TCP, HERS, OURS, tcp, header + n);
}

static void peer_hears_tcp(const uint8_t *tcp, size_t n)
{
    static const char page[] = "HTTP/1.0 200 OK\r\n\r\nA page.";
    unsigned to = get_be16(tcp + TCP_SPORT), from = get_be16(tcp + TCP_DPORT), flags = tcp[TCP_FLAGS];
    size_t header = (size_t)(tcp[12] >> 4) * 4, body = n - header;
    uint32_t seq = get_be32(tcp + TCP_ACK);
    uint32_t ack = get_be32(tcp + TCP_SEQ) + (uint32_t)body + ((flags & (TCP_SYN | TCP_FIN)) != 0);

    if ((flags & TCP_SYN) != 0 && (flags & TCP_ACK_FLAG) == 0) {
        peer_tcp(from, to, 5000, ack, TCP_SYN | TCP_ACK_FLAG, NULL, 0);
    } else if ((flags & TCP_SYN) != 0) {
        peer_tcp(from, to, seq, ack, TCP_ACK_FLAG, NULL, 0);
        peer_tcp(from, to, seq, ack, TCP_ACK_FLAG, "hello", 5);
    } else if (body > 0) {
        /* Its second half first, then the first. */
        peer_tcp(from, to, seq + 10, ack, TCP_ACK_FLAG, page + 10, sizeof page - 10);
        peer_tcp(from, to, seq, ack, TCP_ACK_FLAG, page, 10);
        peer_tcp(from, to, seq + sizeof page, ack, TCP_ACK_FLAG | TCP_FIN, NULL, 0);
    } else if ((flags & TCP_FIN) != 0) {
        peer_tcp(from, to, seq, ack, TCP_ACK_FLAG, NULL, 0);
    }
}

static void peer_hears_udp(const uint8_t *ip, const uint8_t *udp, size_t n)
{
    const uint8_t *m = udp + UDP_HEADER;
    uint8_t back[600] = { 0 };

    n -= UDP_HEADER;
    if (get_be16(udp + 2) == DHCP_SERVER_PORT) {
        static const uint8_t all[4] = { 255, 255, 255, 255 };
        uint8_t options[] = { 53, 1, 0, 1, 4, 255, 255, 255, 0, 3, 4, 10, 0, 2, 2, 6, 4, 10, 0, 2, 3,
                              51, 4, 0, 0, 14, 16, 54, 4, 10, 0, 2, 2, 255 };

        memcpy(back, m, DHCP_FIXED + 4);
        back[0] = 2;
        memcpy(back + 16, OURS, 4);
        options[2] = m[DHCP_FIXED + 6] == DHCP_DISCOVER ? DHCP_OFFER : DHCP_ACK;
        memcpy(back + DHCP_FIXED + 4, options, sizeof options);
        peer_udp(HERS, DHCP_SERVER_PORT, DHCP_CLIENT_PORT, all, back, DHCP_FIXED + 4 + sizeof options);
    } else if (get_be16(udp + 2) == DNS_PORT && n + 16 <= sizeof back) {
        static const uint8_t answer[16] = { 0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 10, 0, 2, 2 };

        memcpy(back, m, n);
        back[2] = 0x81;
        back[3] = 0x80;
        back[7] = 1;
        memcpy(back + n, answer, sizeof answer);
        peer_udp(ip + IP_DST, DNS_PORT, get_be16(udp), OURS, back, n + sizeof answer);
    }
}

static long kosmos_net_send(const void *sent, unsigned long n)
{
    const uint8_t *frame = sent, *ip = frame + ETH_HEADER, *body = ip + IP_HEADER;
    uint8_t back[1514];

    broken_look(sent, n);
    if (!peer_on) return 0;

    if (get_be16(frame + ETH_TYPE) == ETHERTYPE_ARP && ip[7] == 1) {
        static const uint8_t mac[6] = { 2, 0, 0, 0, 0, 2 };

        memcpy(back, frame, n);
        memcpy(back, frame + ETH_SRC, 6);
        memcpy(back + ETH_SRC, mac, 6);
        back[ETH_HEADER + 7] = 2;
        memcpy(back + ETH_HEADER + 8, mac, 6);
        memcpy(back + ETH_HEADER + 14, ip + 24, 4);
        memcpy(back + ETH_HEADER + 18, ip + 8, 10);
        add(FRAME, back, n, NULL, 0);
    } else if (get_be16(frame + ETH_TYPE) == ETHERTYPE_IP) {
        size_t length = get_be16(ip + IP_LENGTH) - IP_HEADER;

        if (ip[IP_PROTO] == IP_PROTO_TCP) peer_hears_tcp(body, length);
        if (ip[IP_PROTO] == IP_PROTO_UDP) peer_hears_udp(ip, body, length);
        if (ip[IP_PROTO] == IP_PROTO_ICMP && body[0] == 8) {
            memcpy(back, body, length);
            back[0] = 0;
            peer_ip(IP_PROTO_ICMP, HERS, OURS, back, length);
        }
    }
    return 0;
}

static long kosmos_reply(uint64_t sender, const struct message *back)
{
    struct net_reply reply;

    if (sender == 0 || sender > sender_count) wrong("a reply to nobody");
    broken_look(back->data, back->length);
    memcpy(&reply, back->data, sizeof reply);
    if (sender == stranger && reply.status != NET_ERR_NO_HANDLE) wrong("a stranger used another's connection");
    if (peer_on && back->length >= sizeof reply && sender < 16) {
        memcpy(&reply, back->data, sizeof reply);
        handles[sender] = reply.handle;
        printf("net: request %llu answered %u\n", (unsigned long long)sender, reply.status);
    }
    return 0;
}

static struct net_request request(uint32_t op, uint64_t handle, uint32_t port, uint32_t wait)
{
    struct net_request r = { .op = op, .handle = handle, .port = port, .wait_ticks = wait };

    memcpy(r.to.byte, HERS, 4);
    return r;
}

/* What happens next, once everything before it is done. */
static void peer_next(void)
{
    struct net_request r;
    uint8_t bytes[200] = { 0 };
    uint8_t length = sizeof r;

    memset(&r, 0, sizeof r);
    switch (step++) {
    case 0:
        r = request(NET_OP_DHCP, 0, 0, 500);
        break;
    case 1: case 2: case 3: case 4:
        add(WAIT, "\x02", 1, NULL, 0);
        return;
    case 5: {                                                   /* 2: a Home network */
        struct {
            struct fw_rules head;
            struct fw_network home;
            struct fw_program program;
        } w = { { FW_RULES_MAGIC, FW_ON | FW_PING | FW_GUARD, 1, 1, 0, 0, { 0 } },
                { FW_NET_CABLE, 0, { 2, 0, 0, 0, 0, 2 }, { 0 } }, { "", FW_LOCAL, 0, 0, 0 } };
        struct sender_info who;

        (void)kosmos_sender(&who);
        strcpy(w.program.file, program_of(&who));
        r = request(NET_OP_FW_RULES, 0, 0, 0);
        bytes[0] = length;
        memcpy(bytes + 1, &r, sizeof r);
        add(FIREWALL, bytes, 1 + sizeof r, &w, sizeof w);
        return;
    }
    case 6:                                                     /* 3 */
        r = request(NET_OP_PING, 0, 0, 500);
        r.length = 32;
        break;
    case 7:                                                     /* 4 */
        r = request(NET_OP_RESOLVE, 0, 0, 500);
        r.length = 11;
        memcpy(r.payload, "kosmos.test", 11);
        break;
    case 8:                                                     /* 5, which 6 waits on */
        r = request(NET_OP_LISTEN, 0, 23, 0);
        break;
    case 9:
        r = request(NET_OP_ACCEPT, handles[5], 0, 2500);
        break;
    case 10:
        peer_tcp(41000, 23, 900, 0, TCP_SYN, NULL, 0);
        return;
    case 11:                                                     /* 7 */
        r = request(NET_OP_UDP_BIND, 0, 7000, 0);
        memset(r.to.byte, 0, 4);
        break;
    case 12:
        peer_udp(HERS, 9000, 7000, OURS, "a datagram", 10);
        return;
    case 13:                                                     /* 8 */
        r = request(NET_OP_CONNECT, 0, 80, 500);
        break;
    case 14: {
        /* The program that connected writes a request in its ring. */
        const struct conn *c = conn_at(handles[8]);
        uint32_t wrote = 16;

        if (c == NULL) return;
        bytes[0] = (uint8_t)c->region;
        put32(bytes + 1, TCP_RING_DATA);
        add(SCRIBBLE, bytes, 5, "GET / HTTP/1.0\r\n", 16);
        put32(bytes + 1, offsetof(struct tcp_ring, out_write));
        add(SCRIBBLE, bytes, 5, &wrote, 4);
        r = request(NET_OP_PUSH, handles[8], 0, 0);             /* 9 */
        break;
    }
    case 15: {                                                  /* 10 */
        struct net_poll_entry set[3] = { { handles[5], NET_WANT_ACCEPT, 0 }, { handles[6], NET_WANT_READ, 0 },
                                         { handles[7], NET_WANT_READ, 0 } };

        r = request(NET_OP_POLL, 0, 0, 250);
        r.length = 3;
        bytes[0] = length;
        memcpy(bytes + 1, &r, sizeof r);
        add(WITH_REGION, bytes, 1 + sizeof r, set, sizeof set);
        return;
    }
    case 16: {                                                  /* 11 */
        struct net_tun t = { .address = { { 10, 9, 0, 2 } }, .server = { { 10, 0, 2, 2 } }, .mtu = 1420,
                             .flags = NET_TUN_UP, .routes = 1, .route = { { { { 10, 9, 0, 0 } }, 24, { 0 } } } };

        r = request(NET_OP_TUN, 0, 0, 0);
        r.length = sizeof t;
        memcpy(r.payload, &t, sizeof t);
        bytes[0] = length;
        memcpy(bytes + 1, &r, sizeof r);
        add(TUNNEL, bytes, 1 + sizeof r, NULL, 0);
        return;
    }
    case 17:
        add(WAIT, "\x40", 1, NULL, 0);
        return;
    case 18:                                                    /* 12 */
        r = request(NET_OP_CLOSE, handles[8], 0, 0);
        break;
    case 19: {
        static const uint8_t echo[12] = { 8, 0, 0, 0, 0, 1, 0, 1, 'p', 'i', 'n', 'g' };

        peer_ip(IP_PROTO_ICMP, HERS, OURS, echo, sizeof echo);
        return;
    }
    case 20:                                                    /* 13 */
        r = request(NET_OP_CLOSE, handles[5], 0, 0);
        add(STRANGER, &r, sizeof r, NULL, 0);
        return;
    case 21:                                                    /* 14 */
        r = request(NET_OP_ACCEPT, handles[5], 0, 25);
        add(STRANGER, &r, sizeof r, NULL, 0);
        return;
    default:
        return;
    }
    add(REQUEST, &r, sizeof r, NULL, 0);
}

size_t net_make(const uint8_t **bytes)
{
    peer_on = true;
    step = 0;
    net_stack(made, 0);
    peer_on = false;
    *bytes = made;
    return input_length;
}
