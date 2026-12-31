/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * /Network: Ethernet, ARP, IPv4, ICMP echo, UDP, TCP, DNS and DHCP.
 *
 * The one process that holds the card. `SPAWN_NET` is the disk's grant
 * pointed outwards - whoever can put a raw frame on a wire can claim any
 * address on the network and read every frame that reaches the machine - so
 * exactly one process gets it and everything else asks this one.
 *
 * **C, because it is a server and it is on the packet path.** `CLAUDE.md`
 * draws that line by layer rather than by judgement, and the reason it does
 * is the audio server: written in Lua because somebody decided it did not
 * look like a frame path, and it was a period path, which is a frame path
 * with a different clock. A stack is not going to be the third case.
 *
 * **TCP, both ways.** This end connects out - SYN_SENT, ESTABLISHED, and a
 * close from either side - and, since the HTTP server, listens: LISTEN and
 * SYN_RECEIVED hand a caller a connection it did not ask for. What is not
 * here is CLOSING and simultaneous open, which nothing does on purpose (the
 * states are below). A window of segments in flight, as many as the
 * congestion window (`cwnd`, RFC 5681), the far end's window and the ring
 * allow, sent again from the oldest on one retransmission timer (`struct
 * conn` has the account); and a window offered that is the ring's free space
 * rather than a number this end made up.
 *
 * **And this machine itself, at 127.0.0.0/8** (`docs/mailrework.md` R6): a
 * third way out, `VIA_LOOP`, whose packets come back in here instead of
 * leaving - so a program can listen and another connect to it on the same
 * machine, through the same TCP. Below with the routes.
 *
 * **UDP for DNS and DHCP, and a port a program binds**: a resolver that
 * sends a question and recognises its answer, a client that asks for an
 * address and keeps its lease, and a bound port's datagrams in a ring
 * (`NET_OP_UDP_BIND`, which `mdnsd` and the Network Kit use), with the
 * multicast groups it joins said to the network in IGMP.
 *
 * **A connection's bytes never travel in a message.** `tcpring.h` is the
 * region both sides hold, and that decision was written down before a byte
 * moved rather than after somebody found a message worked for the first ten
 * kilobytes. The audio server is what the rule was learned from.
 *
 * **Its tables grow**, as the kernel's pools do: the connections, the echoes
 * in flight, the names being looked up and the programs parked in a poll are
 * slabs from `calloc` (`table_grow`), never moved and never given back, up
 * to a ceiling from the machine's memory. Running out is still a refusal at
 * a number, but the machine decides the number. The ARP cache is the one
 * table that stays fixed, at sixteen entries.
 *
 * **Written against RFC 768, 791, 792, 793, 826, 1112, 2131, 2236 and 5681
 * from knowledge**, so the field offsets are the part to distrust. What
 * establishes them is a reply coming back from a real host: a wrong offset
 * produces no answer at all rather than a wrong one, because the far end is
 * checking the same fields.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "kosmos.h"
#include "bytes.h"
#include "ended.h"
#include "ethproto.h"
#include "ethring.h"
#include "netproto.h"
#include "tcpring.h"
#include "dnsmsg.h"
#include "inetsum.h"
#include "netprobe.h"
#include "tcp_reasm.h"
#include "fwrules.h"
#include "../init/say.h"

/*------------------------------------------------------------------------
 * The wire, as offsets.
 *
 * Byte offsets and explicit assembly rather than packed structs. A struct
 * with `__attribute__((packed))` would read better and would put this file's
 * correctness in the hands of a compiler attribute; every one of these
 * fields is big-endian on the wire and this machine is not, so the
 * conversion has to be written down somewhere and writing it here makes it
 * visible.
 *----------------------------------------------------------------------*/

#define ETH_DST         0
#define ETH_SRC         6
#define ETH_TYPE        12
#define ETH_HEADER      14

#define ETHERTYPE_IP    0x0800u
#define ETHERTYPE_ARP   0x0806u

/* RFC 826. Only Ethernet-and-IPv4 is understood, which is the only pair
 * anything here will meet. */
#define ARP_HTYPE       0
#define ARP_PTYPE       2
#define ARP_HLEN        4
#define ARP_PLEN        5
#define ARP_OP          6
#define ARP_SHA         8
#define ARP_SPA         14
#define ARP_THA         18
#define ARP_TPA         24
#define ARP_LENGTH      28

#define ARP_REQUEST     1u
#define ARP_REPLY       2u

/* RFC 791, and no options: this stack builds a twenty-byte header and
 * refuses to parse one with options rather than half-understanding it. */
#define IP_VER_IHL      0
#define IP_TOS          1
#define IP_LENGTH       2
#define IP_ID           4
#define IP_FLAGS        6
#define IP_TTL          8
#define IP_PROTO        9
#define IP_CHECKSUM     10
#define IP_SRC          12
#define IP_DST          16
#define IP_HEADER       20

#define IP_PROTO_ICMP   1u
#define IP_PROTO_IGMP   2u
#define IP_PROTO_TCP    6u
#define IP_PROTO_UDP   17u

/* Defined below, beside DNS - the only thing that sends one. */
static void udp_receive(const uint8_t *packet, unsigned total, unsigned via);
static bool udp_deliver(const uint8_t *packet, unsigned total, unsigned via);
static void igmp_receive(const uint8_t *packet, unsigned total);
static bool joined(const uint8_t *group);
static void dhcp_receive(const uint8_t *m, unsigned length);
static void dhcp_start(void);

#define DHCP_SERVER_PORT  67u

/* UDP's header (RFC 768). */
#define UDP_HEADER   8u
#define UDP_SRC      0u
#define UDP_DST      2u
#define UDP_LEN      4u
#define UDP_SUM      6u
#define DHCP_CLIENT_PORT  68u

/*
 * RFC 793, and the twenty-byte header this stack builds.
 *
 * Options are sent on the SYN only - the maximum segment size, which a far
 * end needs in order not to send something this cannot take - and are
 * skipped on the way in. Skipping is right here where it was wrong for IP:
 * TCP options are ordinary and every stack sends them, where an IP option is
 * something somebody built deliberately.
 */
#define TCP_SPORT       0
#define TCP_DPORT       2
#define TCP_SEQ         4
#define TCP_ACK         8
#define TCP_OFF         12
#define TCP_FLAGS       13
#define TCP_WINDOW      14
#define TCP_CHECKSUM    16
#define TCP_URGENT      18
#define TCP_HEADER      20

/*
 * Sending (`struct conn`): a segment's payload at most - what the SYN says
 * this end takes - the congestion window a connection starts with, ten
 * segments as RFC 6928 has it, and the most it may grow to. The far end's
 * window and the ring (`TCP_RING_BYTES`) bound what is in flight long
 * before the last.
 */
#define TCP_MSS              1460u
#define TCP_INITIAL_WINDOW   (10u * TCP_MSS)
#define TCP_MAX_WINDOW       (1024u * 1024u)

#define TCP_FIN         0x01u
#define TCP_SYN         0x02u
#define TCP_RST         0x04u
#define TCP_PSH         0x08u
#define TCP_ACK_FLAG    0x10u

/*
 * The states this stack has, which are not all nine of TCP's.
 *
 * There is no CLOSING and no simultaneous open - two ends that SYN each
 * other at the same moment - because nothing does that on purpose and
 * handling it is a state that exists to be correct rather than to be used.
 *
 * LISTEN and SYN_RECEIVED were not here either, on the grounds that this end
 * always connects out. **An HTTP server is what changed that**, and it is
 * the case `netproto.h` predicted would: serving needs a way to hand a
 * caller a connection it did not ask for, which is `accept`.
 */
#define ST_FREE         0
#define ST_SYN_SENT     1
#define ST_OPEN         2
#define ST_LISTEN       7       /* a port, waiting to be connected to */
#define ST_SYN_RCVD     8       /* answered a SYN, waiting for the ACK */
#define ST_FIN_WAIT     3       /* we sent FIN, waiting for theirs */
#define ST_CLOSE_WAIT   4       /* they sent FIN, we may still send */
#define ST_LAST_ACK     5       /* both sent; waiting to be acknowledged */
#define ST_DEAD         6
#define ST_UDP          9       /* a port bound for datagrams (N11a) */
#define ST_TUN         10       /* the tunnel's packets, `tun0` (VPN V3) */

/* RFC 792. */
#define ICMP_TYPE       0
#define ICMP_CODE       1
#define ICMP_CHECKSUM   2
#define ICMP_ID         4
#define ICMP_SEQ        6
#define ICMP_HEADER     8

#define ICMP_ECHO_REPLY     0u
#define ICMP_ECHO_REQUEST   8u

#define ARP_CACHE       16u

/*------------------------------------------------------------------------
 * State. All of it fixed, all of it here.
 *----------------------------------------------------------------------*/

struct arp_entry {
    struct net_addr ip;
    uint8_t         mac[6];
    bool            known;
};

/*
 * An echo that has gone out and not come back.
 *
 * `who` is a sender the kernel gave us and we have not replied to - the same
 * trick the console plays with `read` and ramfs with `watch`. The caller is
 * parked inside `call` and nothing here is blocked on it, which is what lets
 * one process ping while another reads a file.
 */
struct pending {
    bool     used;
    uint64_t who;
    uint16_t id;
    uint16_t seq;
    uint64_t sent_at;               /* counter ticks, undecoded */
    struct net_addr to;
};

/*
 * A name asked about and not yet answered.
 *
 * The same shape as `pending` above and for the same reason: the caller is
 * parked inside `call` and this process is not blocked on it, so one
 * program can be resolving while another is reading a file. `id` is the
 * DNS query's own, which is what matches an answer to a question - there is
 * no connection to match on, because UDP has none.
 */
struct asking {
    bool     used;
    uint64_t who;
    uint16_t id;
    uint64_t until;                 /* counter ticks, or 0 for no deadline */

    /* Asked while this machine was still asking for its address, and not
     * sent yet: the name is kept here until it can be (`release_held`). */
    bool     held;
    uint64_t asked_at;              /* when it was sent */
    uint16_t length;
    uint8_t  name[NET_PAYLOAD_MAX];
};

/*
 * **A table that grows** - the kernel's pools in a server (`kernel/pool.h`,
 * `netproto.h`). Slabs of items from `calloc`, made when every item is taken,
 * never moved - so a pointer to an item stays good while the table grows
 * round it - and never given back, up to a ceiling from the machine's memory.
 * Running out is still a refusal, at a number the machine decides.
 */
struct table {
    void   **slab;
    unsigned slabs;
    unsigned per;                   /* items a slab */
    size_t   size;                  /* bytes an item */
    unsigned ceiling;               /* items at most */
};

/*
 * A program parked in a poll, and the set it sent (`netproto.h`,
 * `NET_OP_POLL`): the region mapped here only until it is answered.
 */
struct poller {
    bool     used;
    uint64_t who;
    uint32_t process;               /* whose connections it may ask about */
    long     region;
    struct net_poll_entry *set;
    unsigned long pages;
    uint32_t count;
    uint64_t until;
};

/*
 * One connection.
 *
 * `snd_una` is the oldest byte this end has sent and not had acknowledged,
 * `snd_nxt` the next it will send, and `rcv_nxt` what it expects from the
 * far end. Those three names are RFC 793's and are worth keeping: every
 * sentence in that document about what is legal is written in them.
 *
 * **A window of segments in flight** (10 October 2026). This sent one
 * segment and waited for it to be acknowledged before the next - "costs
 * throughput on a long fat link and costs nothing on a line protocol" - and
 * a gigabit link one millisecond long is a long fat link for that rule: the
 * M700 sent a 9.9 MB screen in 7 s, 1.4 MB a second, one segment a round
 * trip. Now as many go as the congestion window (`cwnd`, RFC 5681: slow
 * start, then a segment a round trip), the far end's window and the ring
 * allow. The bytes still stay in the ring until acknowledged, which is what
 * makes sending again simple: on the timer, or three acknowledgements
 * repeating, everything from `snd_una` goes again (go-back-N - the far end
 * keeps what it already had), and the window starts small again. One timer,
 * for the oldest byte in flight.
 */
struct conn {
    unsigned state;
    uint64_t handle;                /* its name: slot, and generation */
    uint32_t slot;                  /* where it is in the table; kept */
    uint32_t generation;            /* how often the slot was taken; kept */
    uint64_t opened_by;             /* the caller parked in CONNECT */
    uint64_t waiter;                /* the caller parked in WAIT, or 0 */
    uint64_t wait_until;

    /*
     * For a listener: who is parked in ACCEPT, and nothing else. A listener
     * has no sequence numbers, no ring and no remote address - it is a port
     * this machine will answer on, and the connections it produces are
     * separate entries in this same pool.
     */
    uint64_t accepter;
    uint64_t accept_until;          /* or 0, meaning wait for ever */

    /* For a connection made by a listener: which one, and whether it has
     * been handed over yet. */
    int      from_listener;
    bool     handed_over;
    uint64_t arrived;               /* when its SYN came */

    struct net_addr remote;
    uint16_t local_port;
    uint16_t remote_port;

    uint32_t snd_una;
    uint32_t snd_nxt;
    uint32_t snd_max;               /* the highest `snd_nxt` has been */
    uint32_t rcv_nxt;
    uint32_t peer_window;

    uint64_t sent_at;               /* when the oldest byte in flight went */
    uint32_t tries;
    uint32_t cwnd;                  /* bytes the congestion window allows */
    uint32_t mss;                   /* the most one segment carries, to them */
    uint32_t ssthresh;              /* slow start up to here */
    uint32_t dupacks;               /* the same acknowledgement, again */
    uint64_t sent_total;            /* bytes sent, again included */
    uint64_t bytes_in;              /* payload delivered to its ring */
    uint64_t bytes_out;             /* payload sent, once: not again */
    uint32_t process;               /* who opened it (`SYS_SENDER`) */
    uint32_t most_in_flight;        /* the window's high water */
    bool     said_sent;             /* its four megabytes said */

    /* Why sending stopped, counted until the four megabytes are said: the
     * ring had nothing more (the program is behind), or the window was
     * full (the network is); and the segments and acknowledgements, and
     * when the first byte went. */
    uint32_t stop_empty, stop_window, segments, acks;
    uint64_t first_sent;
    bool     fin_sent;
    bool     want_close;            /* asked to close; waiting for the ring */
    bool     held;                  /* the SYN waits for an address, or a neighbour's */
    uint64_t tried_at;              /* when a held SYN was last tried */
    uint32_t advertised;            /* the window the far end was last told, in bytes */
    bool     owed;                  /* a segment taken and not acknowledged yet */

    /* What arrived ahead of `rcv_nxt`, already in the ring past `in_write`
     * (`tcp_reasm.h`), and how often a piece was kept that way. */
    struct tcp_reasm ahead;
    uint32_t kept_ahead;

    /*
     * **Window scaling** (RFC 7323 2): `rcv_scale` is how far the windows
     * this end says are shifted, `snd_scale` how far theirs are - both 0
     * unless both SYNs carried the option. `offer_scale` is whether this
     * end's SYN carries it: always when this end connects, and on a
     * SYN-ACK only when their SYN did.
     */
    uint8_t  rcv_scale, snd_scale;
    bool     offer_scale;

    /*
     * **Selective acknowledgement** (RFC 2018), the receiving half:
     * `offer_sack` is whether this end's SYN says it may be sent - always
     * when this end connects, on a SYN-ACK only when their SYN said it -
     * and `sack` whether both said so, after which every acknowledgement
     * names what is held in `ahead`. `sack_latest` is where the newest
     * piece kept ahead of a gap began, an offset like `ahead`'s, so its
     * block can go first, as 2018 asks.
     */
    bool     offer_sack, sack;
    uint32_t sack_latest;

    /* For a listener: the ring each connection it makes is given. */
    uint32_t ring_ask;

    /* The program others reach here, for the firewall's rules, and whether
     * it was the other machine that connected. */
    bool     inbound;
    char     owner[sizeof(((struct sender_info *)0)->from)];

    /*
     * **The ring's size, this end's own copy.** The ring's `bytes` is in
     * memory the program can write, and every index here is taken modulo
     * the size and the receive half found past it - so a program that
     * wrote a larger number there would have this server write outside
     * the region. The shared field is written once, for the program to
     * read, and never read here.
     */
    uint32_t ring_bytes;
    bool     said_in;               /* its first four megabytes in said */
    bool     fin_ahead;             /* their FIN has come, at `fin_at` */
    uint32_t fin_at;

    /* The region, and where it is mapped in this process. */
    long     region;
    struct tcp_ring *ring;

    /* For datagrams (`ST_UDP`): the multicast group joined, if one was,
     * and since when the datagram at the front of `out` has waited for an
     * address's answer. */
    struct net_addr group;
    bool     grouped;
    uint64_t out_waiting;

    /* Which interface a TCP connection goes through (`VIA_*`), chosen
     * when it opens and kept until it closes: one opened before a tunnel
     * came up stays outside it, since moving it would break it. */
    uint8_t  via;
};

static struct {
    bool     has_card;
    uint8_t  mac[6];
    bool     owing;                 /* a connection has `owed` set */

    /* `opt/kosmos/net_drop=N`: every Nth data segment not sent, as if the
     * wire had lost it - for a suite to see the stack send it again
     * (`tools/run_tcploss.py`). 0, the default, drops nothing. */
    uint32_t drop_every;
    uint32_t drop_count;
    uint32_t dropped;

    /* `opt/kosmos/net_drop_in=N`: every Nth data segment that arrives let
     * go unread, as if the wire had lost it on the way here - for a suite
     * to see what comes after it kept and the gap filled (9 November). */
    uint32_t drop_in_every;
    uint32_t drop_in_count;

    /* `opt/kosmos/net_mtu=N`: a router on the path that passes no packet
     * over N bytes and says so, as a PPPoE line's does - for a suite to see
     * a connection's segments made to fit (`tools/run_tcploss.py`). 0, the
     * default, is no such router. */
    uint32_t path_mtu;

    /* `opt/kosmos/net_address=A.B.C.D/N`: an address from the boot, for a
     * network where no DHCP answers - a test's multicast segment. */
    bool     fixed;
    uint32_t mtu;

    struct net_addr address;
    struct net_addr netmask;
    struct net_addr gateway;
    bool     configured;

    /* How the address was come by, `NET_ADDRESS_*`, and DHCP's part in it. */
    uint32_t addressed_by;

    struct {
        bool     on;                /* asking for a lease, or keeping one */
        uint8_t  stage;             /* DHCP_DISCOVER, _REQUEST, _BOUND, _RENEW */
        uint8_t  tries;             /* questions sent since the last answer */
        uint32_t xid;               /* this conversation's, in every message */
        struct net_addr offered;
        struct net_addr server;
        struct net_addr router;     /* what the lease said, before an */
        struct net_addr dns;        /* interface's own (`iface_own`) */
        uint32_t lease;             /* seconds */
        uint64_t next_at;           /* counter: ask again */
        uint64_t renew_at;          /* counter: half the lease */
        uint64_t ends_at;           /* counter: the lease is gone */
    } dhcp;

    long console;                   /* where a line for the log goes, or -1 */

    struct arp_entry arp[ARP_CACHE];

    /* Echoes in flight, and names being asked about - tables that grow;
     * they were eight and four. */
    struct table     pending;
    struct table     asking;
    struct net_addr  dns;
    uint16_t         dns_id;        /* the last query id handed out */

    uint16_t next_id;               /* the IP header's, and the echo's */
    uint64_t hz;                    /* the counter's frequency, read once */

    /*
     * And the scheduler's, which is the unit a request's `wait_ticks` is
     * in. Read rather than written out as 250: it is the kernel's number,
     * three call sites had it as a literal, and a fourth forgot to divide
     * by it at all.
     */
    uint64_t tick_hz;

    /*
     * The connections, and the callers parked on several at once - a
     * poller is not a connection, it belongs to whoever asked, so it cannot
     * live in the connection table. Both grow; they were sixteen and four.
     */
    struct table conns;
    struct table pollers;
    uint16_t next_port;
    uint32_t next_seq;              /* where the next connection starts */

    uint8_t  frame[NET_FRAME_MAX];  /* one at a time; nothing here queues */

    /*
     * **The second interface, `tun0`** (`docs/vpn.md` V3): whoever opened
     * it (`NET_OP_TUN`, `wgd`), the tunnel's address and its server's, the
     * networks routed into it, and what `wgd` last said of it. No ARP and
     * no Ethernet: what goes in its ring is an IP packet.
     */
    struct {
        struct conn *c;             /* the ST_TUN connection, or NULL */
        bool     up;                /* a session with the server */
        bool     kill_switch;       /* and while there is none, nothing out */
        bool     hold;              /* and while there is no tunnel (V6) */
        bool     full;              /* a route to 0.0.0.0/0 */
        struct net_addr address;
        struct net_addr server;
        struct net_addr dns;
        uint32_t mtu;
        struct net_route route[NET_TUN_ROUTES];
        unsigned routes;
        uint64_t killed;            /* packets the kill switch dropped */

        /*
         * **Whose it is** (V4). The operations on `tun0` are taken only
         * through its own door, a second endpoint init hands `wgd` and no
         * other server: a thread here receives on it and forwards each
         * message with `token` stamped on, a number this process drew and
         * nobody outside it knows - the keyring's arrangement for its doors.
         * `/Network`, which every program has, cannot open a tunnel.
         *
         * And `life`, an endpoint the opener sent with its request: an
         * endpoint ends with the process that made it, so when it is gone
         * the opener is, and `tun0` comes down with it rather than routing
         * into a ring nobody reads.
         */
        long     door;
        uint64_t token;
        long     life;
        struct sender_info caller;      /* who asked through the door */

    } tun;

    /*
     * The firewall (`docs/firewall.md`). `table` points into `region`, the
     * rules `firewalld` sent last, through a door of its own. `router` is the
     * hardware address `router_ip` answered with, which tells one network
     * from another.
     */
    struct {
        long     door;
        uint64_t token;
        long     region, at, pages;
        bool     ruled;
        struct fw_table table;
        uint8_t  router[6];
        struct net_addr router_ip;
        bool     router_known;
        uint64_t looked_at;
        uint32_t said;                  /* FW_HERE_* as last printed */
    } fw;

    /*
     * **Each interface's settings, and the cable turned off**
     * (`NET_OP_IFCONFIG`, `NET_OP_LINK`, 6 December 2026). `conf` is the
     * cable's and the radio's, `NET_IFACE_x - 1`; `iface` the one whose
     * settings were last applied; `off` a bit an interface, only the
     * cable's ever set; and `told` whether anybody has said how this
     * machine has its address yet - until then nothing is applied, as a
     * stack before any of this applied nothing until init asked.
     */
    struct net_ifconf conf[NET_IFACES];
    unsigned iface;
    uint32_t off;
    bool     told;

    /* Each Wi-Fi network's own settings (`NET_IF_NAMED`), a `struct
     * net_named` each, and the network the radio last joined. */
    struct table named;
    uint8_t      network[NET_NETWORK_MAX];
    uint32_t     network_length;
    bool         network_dropped;   /* the radio left it since */
} net;

#define OFF_WIRED  (1u << (NET_IFACE_WIRED - 1u))

/*------------------------------------------------------------------------
 * The tables, grown as they fill.
 *----------------------------------------------------------------------*/

static void table_init(struct table *t, size_t size, unsigned per,
                       unsigned ceiling)
{
    memset(t, 0, sizeof(*t));
    t->size = size;
    t->per = per;
    t->ceiling = ceiling < per ? per : ceiling;
}

static unsigned table_count(const struct table *t)
{
    return t->slabs * t->per;
}

static void *table_at(const struct table *t, unsigned i)
{
    return (char *)t->slab[i / t->per] + (size_t)(i % t->per) * t->size;
}

/* One more slab, zeroed - every item in it free. False at the ceiling, or
 * when the memory is not there. */
static bool table_grow(struct table *t)
{
    void **dir;
    void *slab;

    if (table_count(t) + t->per > t->ceiling) {
        return false;
    }

    slab = calloc(t->per, t->size);

    if (slab == NULL) {
        return false;
    }

    dir = realloc(t->slab, (t->slabs + 1u) * sizeof(void *));

    if (dir == NULL) {
        free(slab);
        return false;
    }

    dir[t->slabs++] = slab;
    t->slab = dir;
    return true;
}

/*
 * The most items of `each` bytes a table may hold: as many as a sixteenth
 * of the machine's memory would, and never fewer than `floor`. The
 * sixteenth is the stack's share of the machine, which is a choice and
 * says so; the connections' is what their rings cost.
 */
static unsigned ceiling_for(size_t each, unsigned floor)
{
    struct sysinfo info;
    uint64_t n;

    memset(&info, 0, sizeof(info));
    (void)kosmos_sysinfo(&info);

    n = (uint64_t)info.pages_total * 4096u / 16u / (each ? each : 1u);

    if (n < floor) {
        n = floor;
    }

    return n > 0x7fffffffu ? 0x7fffffffu : (unsigned)n;
}

static unsigned conn_count(void)
{
    return table_count(&net.conns);
}

static struct conn *conn_slot(unsigned i)
{
    return table_at(&net.conns, i);
}

static struct pending *pending_at(unsigned i)
{
    return table_at(&net.pending, i);
}

static struct asking *asking_at(unsigned i)
{
    return table_at(&net.asking, i);
}

static struct poller *poller_at(unsigned i)
{
    return table_at(&net.pollers, i);
}

/* Emptied, keeping only what outlives a connection: where it is and how
 * often it has been taken. */
static void conn_clear(struct conn *c)
{
    uint32_t slot = c->slot, generation = c->generation;

    memset(c, 0, sizeof(*c));
    c->slot = slot;
    c->generation = generation;
}

/* Where this stack's generations count from (`struct net_kept`). */
static uint32_t generation_base;

/* A slot just taken, named: the slot, and one more generation of it -
 * counted above every handle an earlier stack handed out. */
static void conn_named(struct conn *c)
{
    c->generation++;
    c->handle = ((uint64_t)(uint32_t)(generation_base + c->generation) << 32) | c->slot;
}

static void conn_free(struct conn *c);

/* How long the far end has to end its half once this end's is over. */
#define FIN_WAIT_SECONDS 30u

/* Whether the program is done with `c`, all it sent has arrived, and only the
 * far end's FIN is missing. A far end can leave that out for ever. */
static bool waits_for_fin(const struct conn *c)
{
    return c->state == ST_FIN_WAIT && c->want_close && c->snd_una == c->snd_nxt;
}

/* The connection that has waited longest for the far end's FIN, or NULL. */
static struct conn *longest_left(void)
{
    struct conn *oldest = NULL;
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (waits_for_fin(c) && (oldest == NULL || c->sent_at < oldest->sent_at)) {
            oldest = c;
        }
    }

    return oldest;
}

/*
 * A free slot, cleared and named, the table grown for one when every slot
 * is taken; at the ceiling, that of `longest_left`, or NULL. Still `ST_FREE`
 * until its caller says what it is, so nothing else finds it half made.
 */
static struct conn *conn_claim(void)
{
    unsigned i;
    struct conn *left;

    for (;;) {
        for (i = 0; i < conn_count(); i++) {
            struct conn *c = conn_slot(i);

            if (c->state == ST_FREE) {
                c->slot = i;
                conn_clear(c);
                conn_named(c);
                return c;
            }
        }

        if (table_grow(&net.conns)) {
            continue;
        }

        left = longest_left();

        if (left == NULL) {
            return NULL;
        }

        conn_free(left);
    }
}

/* A free item of a table of items that begin with `bool used`, the table
 * grown when there is none; NULL at the ceiling. Cleared, and not yet
 * marked used. */
static void *claim_used(struct table *t)
{
    unsigned i;

    for (;;) {
        for (i = 0; i < table_count(t); i++) {
            bool *used = table_at(t, i);

            if (!*used) {
                memset(used, 0, t->size);
                return used;
            }
        }

        if (!table_grow(t)) {
            return NULL;
        }
    }
}

/*------------------------------------------------------------------------
 * Numbers on the wire: big-endian, network order, and read and written by
 * `bytes.h`'s `get_be16`, `put_be16`, `get_be32` and `put_be32`, which
 * this file had copies of.
 *----------------------------------------------------------------------*/

/* RFC 1071's checksum (`inetsum.h`). */
static uint16_t checksum(const uint8_t *data, unsigned length)
{
    return inet_checksum(data, length);
}

static bool same_addr(const struct net_addr *a, const struct net_addr *b)
{
    return memcmp(a->byte, b->byte, 4) == 0;
}

/*------------------------------------------------------------------------
 * ARP.
 *----------------------------------------------------------------------*/

static const uint8_t BROADCAST[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };

/* 255.255.255.255: everybody on this wire, which DHCP speaks to and from. */
static bool everybody(const struct net_addr *a)
{
    return a->byte[0] == 255 && a->byte[1] == 255 && a->byte[2] == 255
        && a->byte[3] == 255;
}

static struct arp_entry *arp_find(const struct net_addr *ip)
{
    unsigned i;

    for (i = 0; i < ARP_CACHE; i++) {
        if (net.arp[i].known && same_addr(&net.arp[i].ip, ip)) {
            return &net.arp[i];
        }
    }

    return NULL;
}

/*
 * Remember an address.
 *
 * Every entry is learned from a frame that arrived, which is what an ARP
 * cache is and also what makes it the oldest attack in networking: anybody
 * on the wire can tell this machine that they are the router. There is
 * nothing to do about that at this layer and it is worth writing down rather
 * than leaving as an unexamined assumption - the answer is upstairs, in not
 * trusting a network you did not authenticate.
 *
 * The oldest is overwritten when the table is full, by position rather than
 * by age, because keeping an age means a clock read on a path that does not
 * otherwise need one and sixteen entries is more than a home network has.
 */
static void arp_learn(const struct net_addr *ip, const uint8_t *mac)
{
    struct arp_entry *e = arp_find(ip);
    static unsigned next;

    if (e == NULL) {
        unsigned i;

        for (i = 0; i < ARP_CACHE; i++) {
            if (!net.arp[i].known) {
                e = &net.arp[i];
                break;
            }
        }

        if (e == NULL) {
            e = &net.arp[next % ARP_CACHE];
            next++;
        }
    }

    e->ip = *ip;
    memcpy(e->mac, mac, 6);
    e->known = true;

    if (same_addr(ip, &net.gateway)
        && (!net.fw.router_known || memcmp(net.fw.router, mac, 6) != 0
            || !same_addr(&net.fw.router_ip, ip))) {
        memcpy(net.fw.router, mac, 6);
        net.fw.router_ip = *ip;
        net.fw.router_known = true;
        net.fw.looked_at = 0;           /* `fw_look`, on the next pass */
    }
}

/*------------------------------------------------------------------------
 * The wire, when it is a driver rather than the kernel.
 *
 * **Two ways a frame can leave this process**, and which one is decided
 * once, at start-up. The kernel's virtio card is three syscalls -
 * `kosmos_net_info`, `_send`, `_recv` - and is what every machine with a
 * card in it uses. A USB Ethernet adapter is driven by a *process*
 * (`xhci.c`), the kernel must not learn what USB is, and so the frames
 * cross between two EL0 processes through a ring in a region
 * (`ethring.h`, `usb.md` 7d).
 *
 * **Only when the kernel has no card.** A machine with virtio-net keeps
 * every path it had; this is what a machine without one gets instead, which
 * is the ThinkPad and every machine whose network arrived on a cable from a
 * USB port.
 *
 * **Attaching waits for the driver**, because a call waits for whoever
 * receives it. init spawns the USB driver before this process and hands
 * this capability on only when that spawn succeeded, so the wait is bounded
 * by how long the driver takes to enumerate its controllers and reach its
 * loop. A driver that dies before it ever answers would hold this here, and
 * that is the same exposure every client of every server has.
 *----------------------------------------------------------------------*/

/*
 * **More than one driver may have a wire**, since 23 September. The USB
 * adapter is one and the Intel card on the PCI bus is another, they are
 * different processes, and which of them a machine has is a fact about the
 * machine. So the stack holds an endpoint for each driver it was given.
 *
 * **Each wire with an adapter gets a ring of its own** (`docs/wifi.md` W2,
 * 2 December), and frames go through one of them: the first, in init's
 * order, whose link is not down (`ethring.h`, `link`). A cable pulled out
 * hands the machine to the radio, and plugged in again takes it back. The
 * rings of the wires not in use are kept, which is how their links are
 * seen to come back, and whatever arrives on them is let go.
 *
 * In the order of their kinds, which a person may change (`NET_OP_ORDER`).
 * Until then a card on the bus comes before an adapter in a socket, because
 * the socket is the one somebody may want for something else; and the radio
 * last, so a cable is taken whenever one carries anything.
 *
 * One link at a time still: one address, one lease, one gateway, so a move
 * from one wire to another asks for an address again on the network it
 * moved to. Two at once is W2's second half.
 */
#define WIRES_MAX 3u

struct wire_at {
    long              region;           /* this wire's ring, or -1 */
    struct eth_ring  *ring;             /* mapped here */
    bool              attached;
    bool              lost;             /* its driver went; attaching again */
    uint32_t          mtu;
    uint8_t           mac[6];
    bool              radio;            /* `ETH_KIND_RADIO`: not a cable */
    uint8_t           kind;             /* NET_ADAPTER_*, once attached */
    uint32_t          link;             /* its link as last looked at */
    uint64_t          changed_at;       /* counter, when that changed, or 0 */
    uint64_t          looked_at;        /* counter, the last SEND */

    /* Nothing on the internet answers through it, and what is asked there
     * from time to time to know when something does (`netprobe.h`). */
    bool              silent;
    struct netprobe   probe;
    uint64_t          probe_at;         /* counter, the last question */
    unsigned          probes;
};

static struct {
    long              caps[WIRES_MAX];  /* the drivers' endpoints */
    unsigned          count;
    struct wire_at    at[WIRES_MAX];
    int               active;           /* the one frames go through, or -1 */

    /* The active one's, for the paths that send and receive. */
    long              cap;
    struct eth_ring  *ring;
    bool              attached;

    uint64_t          asked_at;         /* counter, for the next attempt */
} wire;

/* Ask a driver something. False when there is none or it refused. */
static bool wire_ask_at(long cap, uint32_t op, long region,
                        struct eth_reply *out)
{
    struct eth_request req;
    struct message msg;
    struct message rep;

    if (cap < 0) {
        return false;
    }

    memset(&req, 0, sizeof(req));
    req.op = op;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    msg.cap_plus_one = region < 0 ? 0 : (uint32_t)(region + 1);
    memcpy(msg.data, &req, sizeof(req));

    memset(&rep, 0, sizeof(rep));

    if (kosmos_call(cap, &msg, &rep) != 0 || rep.length < sizeof(*out)) {
        return false;
    }

    memcpy(out, rep.data, sizeof(*out));
    return out->error == ETH_OK;
}

static void wire_empty(struct eth_ring *r)
{
    unsigned i;

    r->out_write = 0;
    r->out_read = 0;
    r->in_write = 0;
    r->in_read = 0;
    r->link = ETH_LINK_UNSAID;

    for (i = 0; i < ETH_RING_SLOTS; i++) {
        r->out_length[i] = 0;
        r->in_length[i] = 0;
    }
}

/* A cable, while the cable is turned off (`NET_OP_LINK`): held, and let
 * go of everything that arrives on it, and never chosen. */
static bool wire_off(unsigned i)
{
    return (net.off & OFF_WIRED) != 0 && !wire.at[i].radio;
}

static bool wire_carries(unsigned i)
{
    return wire.at[i].attached && !wire_off(i) && wire.at[i].ring->link != ETH_LINK_DOWN;
}

static void iface_apply(void);
static unsigned iface_now(void);
static void outside_forget(void);

static void wire_answers(unsigned i)
{
    struct say_line line;

    if (!wire.at[i].silent) {
        return;
    }

    wire.at[i].silent = false;
    say_begin(&line);
    say_text(&line, "net: the internet answers through wire ");
    say_dec(&line, i + 1u);
    say_text(&line, " again");
    say_send(net.console, &line);
}

/* The kinds, the first used first (`NET_OP_ORDER`). */
static uint8_t wire_kinds[NET_ADAPTER_KINDS] = {
    NET_ADAPTER_BUILT_IN, NET_ADAPTER_USB, NET_ADAPTER_RADIO,
};

/* The wires in that order into `order`, those never attached last. */
static void wire_sort(unsigned order[WIRES_MAX])
{
    unsigned n = 0, k, i;

    for (k = 0; k < NET_ADAPTER_KINDS; k++) {
        for (i = 0; i < wire.count; i++) {
            if (wire.at[i].kind == wire_kinds[k]) {
                order[n++] = i;
            }
        }
    }

    for (i = 0; i < wire.count; i++) {
        if (wire.at[i].kind == 0) {
            order[n++] = i;
        }
    }
}

/*
 * `length` kinds, the first used first. False, and nothing changed, for one
 * that is no kind or is named twice.
 */
static bool wire_order_set(const uint8_t *kinds, uint32_t length)
{
    uint8_t want[NET_ADAPTER_KINDS];
    unsigned n = 0, k;
    uint32_t named = 0;

    if (length == 0 || length > NET_ADAPTER_KINDS) {
        return false;
    }

    for (n = 0; n < length; n++) {
        if (kinds[n] == 0 || kinds[n] > NET_ADAPTER_KINDS || (named & (1u << kinds[n])) != 0) {
            return false;
        }

        named |= 1u << kinds[n];
        want[n] = kinds[n];
    }

    for (k = 1; k <= NET_ADAPTER_KINDS; k++) {
        if ((named & (1u << k)) == 0) {
            want[n++] = (uint8_t)k;
        }
    }

    memcpy(wire_kinds, want, sizeof(wire_kinds));
    return true;
}

/* When each link changed, for whoever asks (`NET_OP_ADAPTERS`). */
static void wire_watch(void)
{
    unsigned i;

    for (i = 0; i < wire.count; i++) {
        struct wire_at *w = &wire.at[i];
        uint32_t link = w->attached ? w->ring->link : ETH_LINK_DOWN;

        /* Its first word is not a change, and saying nothing is no word. */
        if (w->kind != 0 && link != w->link && link != ETH_LINK_UNSAID) {
            if (w->link != ETH_LINK_UNSAID) {
                w->changed_at = kosmos_ticks();
            }

            w->silent = false;          /* another network, perhaps */

            w->link = link;
        }
    }
}

/*
 * **Which wire frames go through**: the first through which the internet
 * answers, then the first that carries anything, and when none does, the one already in use - or the first attached, so a
 * machine whose only adapter is a radio not yet joined still has it. A
 * move between two wires is a move between two networks, most likely, so
 * an address that came from DHCP is asked for again on the new one; an
 * address given at boot is kept.
 */
static void wire_choose(void)
{
    struct say_line line;
    int best = -1;
    int was = wire.active;
    unsigned order[WIRES_MAX];
    unsigned i;

    wire_sort(order);

    for (i = 0; i < wire.count && best < 0; i++) {
        if (wire_carries(order[i]) && !wire.at[order[i]].silent) {
            best = (int)order[i];
        }
    }

    for (i = 0; i < wire.count && best < 0; i++) {
        if (wire_carries(order[i])) {
            best = (int)order[i];
        }
    }

    if (best < 0 && was >= 0 && wire.at[was].attached && !wire_off((unsigned)was)) {
        best = was;
    }

    for (i = 0; i < wire.count && best < 0; i++) {
        if (wire.at[order[i]].attached && !wire_off(order[i])) {
            best = (int)order[i];
        }
    }

    if (best == was) {
        return;
    }

    outside_forget();
    wire.active = best;
    wire.attached = best >= 0;
    wire.cap = best >= 0 ? wire.caps[best] : -1;
    wire.ring = best >= 0 ? wire.at[best].ring : NULL;

    if (best < 0) {
        return;
    }

    net.has_card = true;
    net.mtu = wire.at[best].mtu > ETH_HEADER ? wire.at[best].mtu - ETH_HEADER
                                             : wire.at[best].mtu;
    memcpy(net.mac, wire.at[best].mac, sizeof(net.mac));

    /*
     * The first wire, or the same one back after its driver went: the
     * address stands, as it did - unless the interface is another than
     * the one whose settings were last applied, which is a stack started
     * again finding its wire, or the cable turned on again.
     */
    if (was < 0) {
        if (iface_now() != net.iface) {
            iface_apply();
        }

        return;
    }

    say_begin(&line);
    say_text(&line, "net: frames go through wire ");
    say_dec(&line, (unsigned)best + 1u);
    say_text(&line, " now; wire ");
    say_dec(&line, (unsigned)was + 1u);
    say_text(&line, wire_off((unsigned)was) ? " is off"
                    : !wire.at[was].attached ? " is gone"
                    : !wire_carries((unsigned)was) ? " carries nothing"
                    : wire.at[was].silent ? " reaches no internet" : " comes after it");
    say_send(net.console, &line);

    memset(net.arp, 0, sizeof(net.arp));
    net.fw.router_known = false;

    /*
     * A move between two wires is a move between two networks, most
     * likely, so the interface's own settings are applied again: an
     * address asked for again by DHCP, or the one given for it. With
     * nothing said for any interface yet, as before: DHCP asked again if
     * it was being asked, and an address given kept.
     */
    if (net.told) {
        iface_apply();
    } else if (net.dhcp.on) {
        memset(&net.address, 0, sizeof(net.address));
        net.configured = false;
        dhcp_start();
    }
}

/*
 * **The card's driver went** (`docs/restart.md`, step 4): it died, and init
 * started it again on the same endpoint, where it answers SEND with "no
 * ring" because nobody has attached to it yet - or the call itself was
 * abandoned, the driver dying with it. So the ring is emptied, the driver
 * forgotten, and attached again on the loop's next turn. Nothing above the
 * card is touched when it comes back to the same wire: the address and its
 * lease are this machine's whatever driver carries the frames, so open
 * connections retransmit what was lost and go on.
 */
static void wire_lost(unsigned i)
{
    struct say_line line;

    wire.at[i].attached = false;
    wire.at[i].lost = true;
    wire.asked_at = 0;                  /* at once, not in a second */
    wire_empty(wire.at[i].ring);

    say_begin(&line);
    say_text(&line, "net: the card's driver is gone; attaching to it again");
    say_send(net.console, &line);

    /* The rest of the stack keeps the wire it had until another is
     * chosen: a driver that comes straight back is the same wire. */
    if ((int)i == wire.active) {
        wire.attached = false;
    }
}

/* Any wire's, by its index. A SEND that finds the driver gone says so
 * (`wire_lost`). */
static bool wire_ask_wire(unsigned i, uint32_t op, struct eth_reply *out)
{
    bool ok;

    memset(out, 0, sizeof(*out));
    ok = wire_ask_at(wire.caps[i], op, -1, out);

    if (op == ETH_OP_SEND) {
        wire.at[i].looked_at = kosmos_ticks();

        /* Refused as a driver with no ring refuses, or never answered: an
         * error of ETH_OK with no answer is the call itself failing. */
        if (!ok && (out->error == ETH_OK || out->error == ETH_ERR_NO_RING
                    || out->error == ETH_ERR_NO_ADAPTER)) {
            wire_lost(i);
        }
    }

    return ok;
}

/* The active one's, for everything that sends. */
static bool wire_ask(uint32_t op, long region, struct eth_reply *out)
{
    (void)region;

    if (wire.active < 0) {
        memset(out, 0, sizeof(*out));
        return false;
    }

    return wire_ask_wire((unsigned)wire.active, op, out);
}

/*
 * The region made here and handed over, which is the shape `audioproto.h`
 * uses: the client owns the memory, the server maps what it is given, and a
 * region of the wrong shape is refused rather than read.
 *
 * Every driver not attached is asked; a driver with no adapter answers
 * `ETH_ERR_NO_ADAPTER` and is asked again the next time round, because an
 * adapter can be plugged in later.
 */
static bool wire_attach(void)
{
    struct eth_reply rep;
    unsigned i;
    long at;

    for (i = 0; i < wire.count; i++) {
        struct wire_at *w = &wire.at[i];

        if (w->attached) {
            continue;
        }

        if (w->ring == NULL) {
            w->region = kosmos_mem_create((ETH_RING_REGION + 4095u) / 4096u);
            at = w->region < 0 ? w->region : kosmos_mem_map(w->region);

            if (at < 0) {
                continue;               /* no memory for it this time */
            }

            w->ring = (struct eth_ring *)(uintptr_t)at;
            memset(w->ring, 0, sizeof(*w->ring));
            w->ring->magic = ETH_RING_MAGIC;
            w->ring->slots = ETH_RING_SLOTS;
            w->ring->slot_bytes = ETH_RING_SLOT;
        }

        memset(&rep, 0, sizeof(rep));

        if (!wire_ask_at(wire.caps[i], ETH_OP_ATTACH, w->region, &rep)
            || rep.present == 0) {
            continue;
        }

        w->attached = true;
        w->looked_at = kosmos_ticks();
        w->radio = rep.kind == ETH_KIND_RADIO;
        w->kind = w->radio ? NET_ADAPTER_RADIO
                : rep.kind == ETH_KIND_USB ? NET_ADAPTER_USB : NET_ADAPTER_BUILT_IN;
        w->mtu = rep.mtu;
        memcpy(w->mac, rep.mac, sizeof(w->mac));

        if (w->lost) {
            struct say_line line;

            w->lost = false;
            say_begin(&line);
            say_text(&line, "net: the card's driver answers again; frames go through it");
            say_send(net.console, &line);

            if ((int)i == wire.active) {
                wire.attached = true;
            }
        }
    }

    wire_choose();
    return wire.attached;
}

/* A frame out through any wire. False when its ring is full. */
static bool wire_put(unsigned i, const uint8_t *frame, unsigned bytes)
{
    struct eth_ring *r = wire.at[i].ring;
    struct eth_reply rep;
    uint32_t write = r->out_write;

    if (eth_ring_space(write, eth_ring_acquire(&r->out_read)) == 0) {
        return false;
    }

    memcpy(eth_ring_out(r, write), frame, bytes);
    r->out_length[write % ETH_RING_SLOTS] = bytes;
    eth_ring_publish(&r->out_write, write + 1u);
    return wire_ask_wire(i, ETH_OP_SEND, &rep);
}

/* A frame that arrived on a wire the internet does not answer through. The
 * stack answers for its own address on the wire in use. */
static void probe_hears(unsigned i, const uint8_t *frame, unsigned bytes)
{
    struct wire_at *w = &wire.at[i];
    uint8_t reply[NETPROBE_FRAME_MAX];
    unsigned length = 0;
    bool met = w->probe.router_known;
    enum netprobe_said said = netprobe_heard(&w->probe, frame, bytes, reply, &length);

    if (length != 0 && (int)i != wire.active) {
        (void)wire_put(i, reply, length);
    }

    if (said == NETPROBE_BACK) {
        wire_answers(i);
    } else if (!met && w->probe.router_known) {
        w->probe_at = 0;                /* the question itself, at once */
    }
}

/* Asks again through every wire the internet does not answer through: every
 * five seconds for a minute, then every thirty. */
static void probe_tick(void)
{
    uint8_t frame[NETPROBE_FRAME_MAX];
    unsigned i, length;

    for (i = 0; i < wire.count; i++) {
        struct wire_at *w = &wire.at[i];
        uint64_t now = kosmos_ticks();

        if (!w->silent || !wire_carries(i)
            || (w->probe_at != 0 && now - w->probe_at < net.hz * (w->probes < 12u ? 5u : 30u))) {
            continue;
        }

        w->probe_at = now;
        w->probes++;
        length = netprobe_ask(&w->probe, frame);

        if (length != 0) {
            (void)wire_put(i, frame, length);
        }
    }
}

/* What arrived on a wire not in use is let go, so its ring never fills
 * and the driver never counts it as frames it had no room for. */
static void wire_let_go(void)
{
    unsigned i;

    for (i = 0; i < wire.count; i++) {
        struct eth_ring *r = wire.at[i].ring;
        uint32_t read, write;

        if ((int)i == wire.active || !wire.at[i].attached) {
            continue;
        }

        write = eth_ring_acquire(&r->in_write);

        for (read = r->in_read; wire.at[i].silent && eth_ring_ready(write, read) != 0; read++) {
            uint32_t bytes = r->in_length[read % ETH_RING_SLOTS];

            if (bytes <= ETH_RING_SLOT && bytes <= sizeof(net.frame)) {
                memcpy(net.frame, eth_ring_in(r, read), bytes);
                probe_hears(i, net.frame, bytes);
            }
        }

        eth_ring_publish(&r->in_read, write);
    }
}

/*
 * **What went in and out** (`NET_OP_STATS`): every frame, counted where it
 * enters and leaves this process, and what the stack itself had no room
 * for. Additions on a path that copies the frame anyway.
 */
static struct net_stats counted;

/* Whether the request being served came through the tunnel's door. */
static bool through_tun;

/* Who sent the request being served. The tunnel's door forwards for its
 * caller, whom its thread left in `net.tun.caller`. Zeroes for nobody. */
static bool asked_by(struct sender_info *who)
{
    memset(who, 0, sizeof(*who));

    if (through_tun) {
        *who = net.tun.caller;
        return who->id != 0;
    }

    return kosmos_sender(who) == 0;
}

/* The same, as a process for a connection to remember. */
static uint32_t asker(void)
{
    struct sender_info who;

    return asked_by(&who) ? who.id : 0;
}

/* What a rule calls a process: the file it runs, or a server's name. */
static const char *program_of(const struct sender_info *who)
{
    return who->from[0] != '\0' ? who->from : who->name;
}

/* Whether a listener is the asker's to take over: its own, its file's, or
 * one whose process has ended. */
static bool owns(const struct conn *listener, const struct sender_info *who)
{
    return listener->process == who->id || kosmos_process_ended(listener->process)
        || strcmp(listener->owner, program_of(who)) == 0;
}

static bool send_frame(const uint8_t *dst, uint16_t type,
                       const uint8_t *body, unsigned length)
{
    if (ETH_HEADER + length > NET_FRAME_MAX) {
        return false;
    }

    memcpy(net.frame + ETH_DST, dst, 6);
    memcpy(net.frame + ETH_SRC, net.mac, 6);
    put_be16(net.frame + ETH_TYPE, type);
    memcpy(net.frame + ETH_HEADER, body, length);

    if (wire.attached) {
        struct eth_reply rep;
        uint32_t write = wire.ring->out_write;
        uint32_t read = eth_ring_acquire(&wire.ring->out_read);
        unsigned bytes = ETH_HEADER + length;

        if (eth_ring_space(write, read) == 0 || bytes > ETH_RING_SLOT) {
            counted.dropped_out++;
            return false;
        }

        counted.frames_out++;
        counted.bytes_out += bytes;

        memcpy(eth_ring_out(wire.ring, write), net.frame, bytes);
        wire.ring->out_length[write % ETH_RING_SLOTS] = bytes;
        eth_ring_publish(&wire.ring->out_write, write + 1u);

        /*
         * One message, whatever is in the ring. It says "look", and the
         * driver drains - so a burst is one call rather than one a frame,
         * which is the whole reason the frames are not in the message.
         */
        return wire_ask(ETH_OP_SEND, -1, &rep);
    }

    /* The kernel's card is a cable, and turned off sends nothing; a
     * machine whose wires are drivers' has no kernel card to send through. */
    if (wire.count > 0 || (net.off & OFF_WIRED) != 0
        || kosmos_net_send(net.frame, ETH_HEADER + length) != 0) {
        counted.dropped_out++;
        return false;
    }

    counted.frames_out++;
    counted.bytes_out += ETH_HEADER + length;
    return true;
}

static bool arp_ask(const struct net_addr *ip)
{
    uint8_t body[ARP_LENGTH];

    memset(body, 0, sizeof(body));

    put_be16(body + ARP_HTYPE, 1);             /* Ethernet */
    put_be16(body + ARP_PTYPE, ETHERTYPE_IP);
    body[ARP_HLEN] = 6;
    body[ARP_PLEN] = 4;
    put_be16(body + ARP_OP, ARP_REQUEST);

    memcpy(body + ARP_SHA, net.mac, 6);
    memcpy(body + ARP_SPA, net.address.byte, 4);
    /* THA stays zero: that is the question. */
    memcpy(body + ARP_TPA, ip->byte, 4);

    return send_frame(BROADCAST, ETHERTYPE_ARP, body, sizeof(body));
}

static void arp_receive(const uint8_t *body, unsigned length)
{
    struct net_addr sender;

    if (length < ARP_LENGTH) {
        return;
    }

    if (get_be16(body + ARP_PTYPE) != ETHERTYPE_IP
        || body[ARP_HLEN] != 6 || body[ARP_PLEN] != 4) {
        return;                     /* not a pair this stack speaks */
    }

    memcpy(sender.byte, body + ARP_SPA, 4);
    arp_learn(&sender, body + ARP_SHA);

    /*
     * And answer, if it was for us.
     *
     * Answering is not optional on a real network: a host that never
     * replies to ARP is a host nothing can send to, so it can ping out and
     * nothing can ping in - which looks like a firewall rather than a bug.
     */
    if (get_be16(body + ARP_OP) == ARP_REQUEST && net.configured
        && memcmp(body + ARP_TPA, net.address.byte, 4) == 0) {
        uint8_t reply[ARP_LENGTH];

        memset(reply, 0, sizeof(reply));

        put_be16(reply + ARP_HTYPE, 1);
        put_be16(reply + ARP_PTYPE, ETHERTYPE_IP);
        reply[ARP_HLEN] = 6;
        reply[ARP_PLEN] = 4;
        put_be16(reply + ARP_OP, ARP_REPLY);

        memcpy(reply + ARP_SHA, net.mac, 6);
        memcpy(reply + ARP_SPA, net.address.byte, 4);
        memcpy(reply + ARP_THA, body + ARP_SHA, 6);
        memcpy(reply + ARP_TPA, body + ARP_SPA, 4);

        (void)send_frame(body + ARP_SHA, ETHERTYPE_ARP, reply, sizeof(reply));
    }
}

/*
 * Which machine to hand a frame to for a given address.
 *
 * On this subnet it is that machine; off it, the router. That one comparison
 * is the whole of routing here, and it is enough: a home network has one way
 * out. A routing *table* is what you need when there is more than one, and
 * there is not.
 */
static const struct net_addr *next_hop(const struct net_addr *to)
{
    unsigned i;

    for (i = 0; i < 4; i++) {
        if ((to->byte[i] & net.netmask.byte[i])
            != (net.address.byte[i] & net.netmask.byte[i])) {
            return &net.gateway;
        }
    }

    return to;
}

/*------------------------------------------------------------------------
 * IPv4 and ICMP.
 *----------------------------------------------------------------------*/

/* A multicast group's address: 224.0.0.0 to 239.255.255.255. */
static bool multicast(const struct net_addr *a)
{
    return (a->byte[0] & 0xf0u) == 0xe0u;
}

/*
 * **Which interface, for an address** (`docs/vpn.md` V3): the card, the
 * tunnel, or neither. With no tunnel open it is the card, always, and
 * nothing below costs more than one comparison.
 *
 * With one, a short route table, longest prefix first: the tunnel's
 * networks to `tun0`; the local subnet to the card, as one route among
 * them, so a tunnel's narrower network inside it still wins; and **the
 * VPN server's own address to the card before anything**, or `wgd`'s
 * datagrams would be routed into the tunnel they make. A broadcast or a
 * group is the card's: they are about the wire this machine is on. A tie
 * goes to the tunnel, which is what a person who switched one on meant.
 *
 * **The kill switch** is the one rule more: a packet the table sends into
 * a tunnel that is not up - no session with the server yet, or not any
 * more - is dropped and counted rather than given to the card. Without
 * it, such a packet goes out through the card as though there were no
 * tunnel, which is what "off" means while it connects.
 */
#define VIA_ETH   0u
#define VIA_TUN   1u
#define VIA_DROP  2u
#define VIA_LOOP  3u

/*
 * **127.0.0.0/8, this machine** (RFC 1122 3.2.1.3; `docs/mailrework.md`
 * R6): a packet to it never reaches a card or a tunnel. It is put in a
 * queue of its own (`loop_put`) and taken from there by `drain`, before the
 * loop blocks, as a frame from the card is - through `ip_receive`, so a
 * connection to 127.0.0.1 is the same TCP as one across the room, with the
 * same states, windows and rings. The first that needed it is OAuth's
 * sign-in, whose browser comes back to `http://127.0.0.1:<port>/` where
 * `oauth.lua` listens.
 *
 * **Queued, never delivered where it is sent**: sending happens deep in
 * `tcp_receive` and `tcp_pump`, and a SYN delivered there would have the
 * listener answer from inside the connector's own handling of a segment -
 * two connections' state changing at once in one call stack. The queue
 * makes a looped packet arrive as any packet does, between two others.
 *
 * And the other way: a packet from 127/8 or to it that arrives through the
 * card or the tunnel is somebody pretending to be this machine, and is
 * dropped (RFC 1122 3.2.1.3 (g): "MUST NOT appear outside a host").
 */
static bool loopback(const struct net_addr *a)
{
    return a->byte[0] == 127u;
}

/* Whether `a` is this machine: 127/8, or its address on the card. A packet
 * to either goes through the loop. Its address in a tunnel is left out: a
 * packet to that goes into the tunnel, as any other in its routes does. */
static bool own(const struct net_addr *a)
{
    return loopback(a) || (net.configured && same_addr(a, &net.address));
}

static bool in_prefix(const struct net_addr *a, const struct net_addr *base,
                      unsigned prefix)
{
    unsigned i;

    for (i = 0; i < 4 && prefix > 0; i++, prefix = prefix > 8 ? prefix - 8 : 0) {
        uint8_t mask = (uint8_t)(prefix >= 8 ? 0xffu : (0xffu << (8 - prefix)) & 0xffu);

        if ((a->byte[i] & mask) != (base->byte[i] & mask)) {
            return false;
        }
    }

    return true;
}

static unsigned prefix_of(const struct net_addr *mask)
{
    unsigned bits = 0, i;

    for (i = 0; i < 4; i++) {
        uint8_t b = mask->byte[i];

        while (b & 0x80u) {
            bits++;
            b = (uint8_t)(b << 1);
        }
    }

    return bits;
}

static bool tunnel_dns(void);

/*
 * **Whether the internet answers** (`docs/netadapters.html`, decision 3),
 * from what programs ask for anyway. Two different things in a row that do
 * not answer, or an address nobody gives, make the wire in use silent, and
 * `wire_choose` prefers any other. Anything that does answer ends that.
 */
static struct {
    struct netprobe last;               /* what did not answer, of `kind` */
    uint64_t        since;              /* counter, when this wire was taken */
} outside;

static void outside_forget(void)
{
    outside.last.kind = NETPROBE_NONE;
    outside.since = kosmos_ticks();
}

static void outside_heard(void)
{
    outside.last.kind = NETPROBE_NONE;

    if (wire.active >= 0) {
        wire_answers((unsigned)wire.active);
    }
}

/* `what` did not answer; its kind and subject are filled in. */
static void outside_silent(const struct netprobe *what)
{
    struct wire_at *w;
    struct say_line line;
    bool same = what->kind == outside.last.kind
             && memcmp(what->host, outside.last.host, 4) == 0
             && what->name_length == outside.last.name_length
             && memcmp(what->name, outside.last.name, what->name_length) == 0;

    if (wire.active < 0 || wire.at[wire.active].silent || same) {
        return;
    }

    if (outside.last.kind == NETPROBE_NONE && what->kind != NETPROBE_LEASE) {
        outside.last = *what;
        return;
    }

    w = &wire.at[wire.active];
    w->silent = true;
    w->probe = *what;
    w->probe_at = kosmos_ticks();
    w->probes = 0;
    memcpy(w->probe.mac, w->mac, 6);
    memcpy(w->probe.address, net.address.byte, 4);
    memcpy(w->probe.router, net.gateway.byte, 4);
    memcpy(w->probe.dns, net.dns.byte, 4);

    say_begin(&line);
    say_text(&line, what->kind == NETPROBE_LEASE ? "net: no server gives an "
                                                   "address through wire "
                                                 : "net: nothing on the internet answers through wire ");
    say_dec(&line, (unsigned)wire.active + 1u);
    say_send(net.console, &line);
}

/* A computer outside this network: a public address, by any router. */
static bool outside_is(const struct net_addr *a)
{
    const uint8_t *b = a->byte;

    return b[0] != 0 && b[0] != 10 && b[0] != 127 && b[0] < 224
        && !(b[0] == 172 && (b[1] & 0xf0u) == 16) && !(b[0] == 192 && b[1] == 168)
        && !(b[0] == 169 && b[1] == 254)
        && !(net.configured && in_prefix(a, &net.address, prefix_of(&net.netmask)));
}

/* A name the DNS server gave no answer for, unless a tunnel's was asked. */
static void name_silent(const struct asking *a)
{
    struct netprobe what;

    if (a->held || a->asked_at < outside.since || tunnel_dns()) {
        return;
    }

    memset(&what, 0, sizeof(what));
    what.kind = NETPROBE_NAME;
    what.name_length = a->length < sizeof(what.name) ? a->length : (unsigned)sizeof(what.name);
    memcpy(what.name, a->name, what.name_length);
    outside_silent(&what);
}

/* A computer that has not answered for seven seconds. */
static void host_silent(const struct conn *c)
{
    struct netprobe what;

    if (c->via != VIA_ETH || !outside_is(&c->remote)
        || kosmos_ticks() - outside.since < net.hz * 8u) {
        return;
    }

    memset(&what, 0, sizeof(what));
    what.kind = NETPROBE_HOST;
    what.port = c->remote_port;
    memcpy(what.host, c->remote.byte, 4);
    outside_silent(&what);
}

static unsigned route_for(const struct net_addr *to)
{
    int best = -1;
    unsigned i;

    /* First, and whatever a tunnel or a hold says: nothing to this machine
     * leaves it. */
    if (own(to)) {
        return VIA_LOOP;
    }

    if (everybody(to) || multicast(to)) {
        return VIA_ETH;
    }

    /* No tunnel: the card, or, held, the local network alone (V6). */
    if (net.tun.c == NULL) {
        if (net.tun.hold
            && !(net.configured && in_prefix(to, &net.address, prefix_of(&net.netmask)))) {
            return VIA_DROP;
        }

        return VIA_ETH;
    }

    if (same_addr(to, &net.tun.server)) {
        return VIA_ETH;
    }

    for (i = 0; i < net.tun.routes; i++) {
        if (in_prefix(to, &net.tun.route[i].addr, net.tun.route[i].prefix)
            && (int)net.tun.route[i].prefix > best) {
            best = net.tun.route[i].prefix;
        }
    }

    if (best < 0
        || (net.configured && in_prefix(to, &net.address, prefix_of(&net.netmask))
            && (int)prefix_of(&net.netmask) > best)) {
        return VIA_ETH;
    }

    if (!net.tun.up) {
        return net.tun.kill_switch ? VIA_DROP : VIA_ETH;
    }

    return VIA_TUN;
}

/* This machine's address on an interface: what a packet sent through it
 * is from, and what its checksums' pseudo-header says. Looped, the address
 * it was sent to, so the answer goes back to the address that was asked -
 * every one of 127/8 is this machine, and a connection is known by its far
 * end's address. */
static const struct net_addr *source_for(unsigned via, const struct net_addr *to)
{
    return via == VIA_TUN ? &net.tun.address : via == VIA_LOOP ? to : &net.address;
}

/* Everything disconnected, by hand. */
static bool cut(void)
{
    return net.fw.ruled && (net.fw.table.flags & FW_CUT) != 0;
}

static bool send_ip_via(unsigned via, const struct net_addr *to, uint8_t protocol,
                        const uint8_t *body, unsigned length, uint8_t ttl);

static bool send_ip_ttl(const struct net_addr *to, uint8_t protocol,
                        const uint8_t *body, unsigned length, uint8_t ttl)
{
    return send_ip_via(route_for(to), to, protocol, body, length, ttl);
}

static bool send_ip(const struct net_addr *to, uint8_t protocol,
                    const uint8_t *body, unsigned length)
{
    return send_ip_ttl(to, protocol, body, length, 64);
}

/* A packet into the tunnel's ring, written below with the datagrams. */
static void tun_put(const uint8_t *packet, unsigned length);

/* A packet to this machine, into the loop's queue: below `drain`. */
static void loop_put(const uint8_t *packet, unsigned length);

static bool send_ip_via(unsigned via, const struct net_addr *to, uint8_t protocol,
                        const uint8_t *body, unsigned length, uint8_t ttl)
{
    /*
     * A whole datagram, not a whole ping.
     *
     * **This was `NET_PAYLOAD_MAX + ICMP_HEADER` - 156 bytes - because ICMP
     * was the only thing that used it**, and TCP then silently could not
     * send anything larger than a handshake. Pings worked, connections
     * opened, and every response body was refused here and dropped: the
     * capture showed a FIN with no data in front of it, which reads as a
     * server that answered nothing rather than as a buffer that was the
     * wrong size.
     *
     * Sized to the MTU now, which is what an IP datagram may be.
     */
    uint8_t packet[NET_FRAME_MAX];
    const struct net_addr *hop;
    struct arp_entry *e;

    if (IP_HEADER + length > sizeof(packet)) {
        return false;
    }

    /* Everything disconnected: only what keeps the address goes out. */
    if (cut() && via != VIA_LOOP
        && !(protocol == IP_PROTO_UDP && get_be16(body + UDP_DST) == DHCP_SERVER_PORT)) {
        return true;
    }

    /* Dropped, as though sent: what sent it is not to try again, and a
     * connection through a tunnel that never comes back times out as one
     * across a dead network does. */
    if (via == VIA_DROP || (via == VIA_TUN && net.tun.c == NULL)) {
        net.tun.killed++;
        return true;
    }

    /*
     * **To everybody: a broadcast, which asks nobody where it is.** DHCP's
     * questions go to 255.255.255.255 before this machine has an address
     * to be answered at, and an ARP for "everybody" has no answer.
     */
    /*
     * **To a multicast group: an address of its own on the wire**, the
     * group's low 23 bits under 01:00:5e (RFC 1112), and no question asked
     * about it - every member takes that address (N11a).
     */
    uint8_t group_mac[6] = { 0x01, 0x00, 0x5e, 0, 0, 0 };

    if (multicast(to)) {
        group_mac[3] = to->byte[1] & 0x7fu;
        group_mac[4] = to->byte[2];
        group_mac[5] = to->byte[3];
    }

    hop = everybody(to) || multicast(to) ? to : next_hop(to);
    e = everybody(to) || multicast(to) || via != VIA_ETH ? NULL : arp_find(hop);

    if (e == NULL && !everybody(to) && !multicast(to) && via == VIA_ETH) {
        /*
         * Nobody knows where that is yet. The question goes out and this
         * fails - it does not queue the packet waiting for an answer.
         *
         * A real stack holds one packet per unresolved address and sends it
         * when the reply lands. Here the caller is a person typing `ping`,
         * the second attempt is a second later, and by then the cache is
         * warm. Queuing would be a buffer, a timeout and a retry policy for
         * a case that resolves itself.
         */
        (void)arp_ask(hop);
        return false;
    }

    memset(packet, 0, IP_HEADER);

    packet[IP_VER_IHL] = 0x45;      /* version 4, twenty-byte header */
    packet[IP_TOS]     = 0;
    put_be16(packet + IP_LENGTH, (uint16_t)(IP_HEADER + length));
    put_be16(packet + IP_ID, net.next_id++);
    put_be16(packet + IP_FLAGS, 0x4000u);   /* don't fragment, offset zero */
    packet[IP_TTL]     = ttl;
    packet[IP_PROTO]   = protocol;

    memcpy(packet + IP_SRC, source_for(via, to)->byte, 4);
    memcpy(packet + IP_DST, to->byte, 4);

    /* Over the header only, and with the field itself zero - which it is,
     * from the memset. IPv4's checksum does not cover the payload; ICMP's
     * covers its own. */
    put_be16(packet + IP_CHECKSUM, checksum(packet, IP_HEADER));

    memcpy(packet + IP_HEADER, body, length);

    /* Through the tunnel: the packet as it is, and no link layer. */
    if (via == VIA_TUN) {
        tun_put(packet, IP_HEADER + length);
        return true;
    }

    /* To this machine: the same, into the loop's queue. */
    if (via == VIA_LOOP) {
        loop_put(packet, IP_HEADER + length);
        return true;
    }

    return send_frame(e != NULL ? e->mac : multicast(to) ? group_mac : BROADCAST,
                      ETHERTYPE_IP, packet, IP_HEADER + length);
}

static struct pending *pending_find(uint16_t id, uint16_t seq)
{
    unsigned i;

    for (i = 0; i < table_count(&net.pending); i++) {
        if (pending_at(i)->used && pending_at(i)->id == id
            && pending_at(i)->seq == seq) {
            return pending_at(i);
        }
    }

    return NULL;
}

static void answer(uint64_t who, const struct net_reply *reply)
{
    struct message msg;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*reply);
    memcpy(msg.data, reply, sizeof(*reply));

    (void)kosmos_reply(who, &msg);
}

static void fail(uint64_t who, uint32_t status)
{
    struct net_reply reply;

    memset(&reply, 0, sizeof(reply));
    reply.status = status;

    answer(who, &reply);
}

/*
 * An echo reply came back. Find whoever is waiting for it and answer them.
 *
 * Matched on the identifier *and* the sequence: the identifier says the echo
 * is ours rather than another machine's, and the sequence says which one.
 * Matching on sequence alone would have two programs pinging two hosts
 * answer each other's.
 */
static void tcp_pump(struct conn *c);

/*
 * **"Fragmentation needed"** (ICMP type 3, code 4; RFC 1191): a router
 * between here and there cannot pass a packet this size, and every packet
 * this stack sends says not to fragment it. It names its MTU and quotes the
 * IP header and the first eight bytes of what it dropped - the ports - so
 * the connection is found, its segments made to fit, and what was in
 * flight sent again in the new size rather than waited on to time out.
 */
static void too_big(const uint8_t *icmp, unsigned icmp_len)
{
    const uint8_t *quoted = icmp + ICMP_HEADER;
    unsigned ihl, i;
    uint32_t mtu = get_be16(icmp + 6), mss;
    struct net_addr to;

    if (icmp_len < ICMP_HEADER + IP_HEADER + 8 || quoted[IP_PROTO] != IP_PROTO_TCP) {
        return;
    }

    ihl = (unsigned)(quoted[IP_VER_IHL] & 0x0fu) * 4u;

    if (ihl < IP_HEADER || icmp_len < ICMP_HEADER + ihl + 8) {
        return;
    }

    memcpy(to.byte, quoted + IP_DST, 4);
    mss = mtu > IP_HEADER + TCP_HEADER + 536 ? mtu - IP_HEADER - TCP_HEADER : 536;

    for (i = 0; i < conn_count(); i++) {
        struct conn *k = conn_slot(i);

        if ((k->state == ST_OPEN || k->state == ST_CLOSE_WAIT)
            && k->local_port == get_be16(quoted + ihl + TCP_SPORT)
            && k->remote_port == get_be16(quoted + ihl + TCP_SPORT + 2)
            && same_addr(&k->remote, &to) && mss < k->mss) {
            struct say_line line;

            k->mss = mss;
            k->snd_nxt = k->snd_una;            /* again, in pieces that fit */
            say_begin(&line);
            say_text(&line, "net: a router can pass only ");
            say_dec(&line, mtu);
            say_text(&line, " bytes: a connection's segments made ");
            say_dec(&line, mss);
            say_send(net.console, &line);
            tcp_pump(k);
        }
    }
}

/*
 * What programs have sent, for their answers (`fwrules.h`). One is expected
 * for three minutes, which is what a home router allows.
 */
static struct fw_flows flows;

#define ANSWER_SECONDS 180u

static uint32_t network_read(uint8_t *into);

static struct fw_stops stops;

static const struct fw_table *rules(void)
{
    return net.fw.ruled ? &net.fw.table : NULL;
}

/*
 * The network on the other side of `via`, as the rules tell it from another.
 * FW_NET_NONE while the router has not answered.
 */
static void network_at(unsigned via, struct fw_network *n)
{
    static const struct net_addr NONE;

    memset(n, 0, sizeof(*n));

    if (via == VIA_TUN) {
        if (net.tun.c != NULL) {
            n->kind = FW_NET_VPN;
            n->length = 4;
            memcpy(n->name, net.tun.address.byte, 4);
        }
        return;
    }

    if (!net.configured) {
        return;
    }

    if (!same_addr(&net.gateway, &NONE)) {
        if (!net.fw.router_known || !same_addr(&net.fw.router_ip, &net.gateway)) {
            return;
        }
        memcpy(n->router, net.fw.router, 6);
    }

    if (iface_now() == NET_IFACE_RADIO) {
        uint8_t name[NET_NETWORK_MAX];
        uint32_t length = network_read(name);

        if (length == 0 || length > sizeof(n->name)) {
            return;
        }
        n->length = (uint8_t)length;
        memcpy(n->name, name, length);
        n->kind = FW_NET_WIFI;
    } else {
        n->kind = FW_NET_CABLE;
    }
}

static bool home_at(unsigned via)
{
    struct fw_network n;

    network_at(via, &n);
    return fw_home(rules(), &n);
}

/*
 * Whether `from` is on the network it came through. A tunnel's own network
 * is what is routed into it, or the 256 addresses around this machine's when
 * everything is.
 */
static bool near(const struct net_addr *from, unsigned via)
{
    static const uint8_t AROUND[4] = { 255, 255, 255, 0 };
    unsigned i;

    if (via != VIA_TUN) {
        return net.configured && fw_local(from->byte, net.address.byte, net.netmask.byte);
    }

    if (same_addr(from, &net.tun.address)) {
        return false;
    }

    for (i = 0; i < net.tun.routes; i++) {
        if (net.tun.route[i].prefix > 0
            && in_prefix(from, &net.tun.route[i].addr, net.tun.route[i].prefix)) {
            return true;
        }
    }

    return fw_local(from->byte, net.tun.address.byte, AROUND);
}

/* Why `from` may not start something with `program` here, or FW_YES. */
static uint32_t stopped_by(const char *program, const struct net_addr *from, unsigned via)
{
    return via == VIA_LOOP ? FW_YES
                           : fw_reach(rules(), program, from->byte, home_at(via), near(from, via));
}

/* Remembers who was stopped. */
static void stopped(const struct net_addr *from, uint32_t why, const char *program, uint16_t port)
{
    fw_stopped(&stops, from->byte, why, program, port, kosmos_ticks());
}

/* Whether a datagram from `from` answers one sent there from `port`. */
static bool is_answer(uint16_t port, const struct net_addr *from, uint16_t from_port)
{
    return fw_expected(&flows, port, from->byte, from_port, kosmos_ticks(),
                       (uint64_t)net.hz * ANSWER_SECONDS);
}

static void icmp_receive(const uint8_t *packet, unsigned length,
                         const struct net_addr *from, uint8_t ttl, unsigned via)
{
    const uint8_t *icmp = packet + IP_HEADER;
    unsigned icmp_len;

    if (length < IP_HEADER + ICMP_HEADER) {
        return;
    }

    icmp_len = length - IP_HEADER;

    if (icmp[ICMP_TYPE] == 3 && icmp[ICMP_CODE] == 4) {
        too_big(icmp, icmp_len);
        return;
    }

    if (icmp[ICMP_TYPE] == ICMP_ECHO_REQUEST) {
        uint32_t why = via == VIA_LOOP ? FW_YES
                       : fw_ping(rules(), from->byte, home_at(via), near(from, via));

        if (why != FW_YES) {
            stopped(from, why, "", 0);
            return;
        }

        /*
         * Somebody pinged us. Answered, because a host that does not is a
         * host nobody can check is alive - and because it is four lines:
         * the reply is the request with the type changed and the checksum
         * recomputed.
         */
        uint8_t reply[NET_PAYLOAD_MAX + ICMP_HEADER];

        if (icmp_len > sizeof(reply)) {
            return;
        }

        memcpy(reply, icmp, icmp_len);
        reply[ICMP_TYPE] = ICMP_ECHO_REPLY;
        put_be16(reply + ICMP_CHECKSUM, 0);
        put_be16(reply + ICMP_CHECKSUM, checksum(reply, icmp_len));

        (void)send_ip(from, IP_PROTO_ICMP, reply, icmp_len);
        return;
    }

    if (icmp[ICMP_TYPE] == ICMP_ECHO_REPLY) {
        struct pending *p = pending_find(get_be16(icmp + ICMP_ID),
                                         get_be16(icmp + ICMP_SEQ));
        struct net_reply reply;
        unsigned payload;

        if (p == NULL) {
            return;                 /* not ours, or already answered */
        }

        memset(&reply, 0, sizeof(reply));

        reply.status = NET_OK;
        reply.seq    = p->seq;
        reply.from   = *from;
        reply.ttl    = ttl;
        reply.ticks  = kosmos_ticks() - p->sent_at;

        payload = icmp_len - ICMP_HEADER;

        if (payload > NET_PAYLOAD_MAX) {
            payload = NET_PAYLOAD_MAX;
        }

        reply.length = payload;
        memcpy(reply.payload, icmp + ICMP_HEADER, payload);

        answer(p->who, &reply);
        p->used = false;
    }
}

/* Written below, with the rest of TCP; declared here because a packet is
 * dispatched before it is decoded. */
static void tcp_receive(const uint8_t *packet, unsigned total,
                        const struct net_addr *from, unsigned via);

/* A packet, from the card (`VIA_ETH`), out of the tunnel (`VIA_TUN`) or
 * from this machine to itself (`VIA_LOOP`). */
static void ip_receive(const uint8_t *packet, unsigned length, unsigned via)
{
    struct net_addr from;
    struct net_addr to;
    unsigned header;
    unsigned total;

    if (length < IP_HEADER) {
        return;
    }

    if ((packet[IP_VER_IHL] >> 4) != 4) {
        return;                     /* not IPv4, and there is no IPv6 here */
    }

    header = (unsigned)(packet[IP_VER_IHL] & 0x0fu) * 4u;

    /*
     * Options are refused rather than skipped.
     *
     * Skipping them is one line and would be wrong in a way that hides: a
     * packet with options is a packet somebody built deliberately, and a
     * stack that ignores what it does not understand is a stack that
     * silently accepts what it should have questioned. Nothing sends them.
     */
    /*
     * **But IGMP's are taken** (N11a): RFC 2236 has every IGMPv2 message
     * carry the Router Alert option, so a router's query - asking who is
     * still in a group - arrives with one, and refusing it would leave the
     * network's switches forgetting this machine's groups.
     */
    if (header != IP_HEADER
        && (packet[IP_PROTO] != IP_PROTO_IGMP || header < IP_HEADER || header > length)) {
        return;
    }

    total = get_be16(packet + IP_LENGTH);

    if (total > length || total < IP_HEADER) {
        return;                     /* the frame is shorter than it claims */
    }

    /*
     * Fragments are refused, and this is where the honesty matters. A
     * fragmented packet needs a reassembly buffer, a timer and a policy
     * about overlapping pieces - which is a well-known way to get a stack
     * wrong. Nothing here sends the don't-fragment bit clear, and an echo
     * is sixty-four bytes.
     */
    if ((get_be16(packet + IP_FLAGS) & 0x3fffu) != 0) {
        return;
    }

    /* The header carries its own checksum, so running it over the whole
     * header including the field gives zero. */
    if (checksum(packet, header) != 0) {
        return;
    }

    memcpy(from.byte, packet + IP_SRC, 4);
    memcpy(to.byte, packet + IP_DST, 4);

    if (via == VIA_ETH && outside_is(&from)) {
        outside_heard();
    }

    /* This machine's addresses come from it alone: from a wire, an
     * impostor; and from the loop, nothing else is possible. */
    if (via == VIA_LOOP ? !(own(&from) && own(&to))
                        : (own(&from) || loopback(&to))) {
        return;
    }

    /* To everybody is ours as well: a DHCP server's answer is, while a
     * lease is renewed. And a group this machine joined, and every host's
     * (224.0.0.1), where a router asks about groups (N11a). */
    if (via == VIA_ETH && net.configured && !same_addr(&to, &net.address) && !everybody(&to)
        && !(multicast(&to) && joined(to.byte))) {
        return;                     /* somebody else's, on a shared wire */
    }

    /* Out of the tunnel, only what is for the tunnel's own address: a
     * tunnel has no broadcast, no groups and nobody else on it. */
    if (via == VIA_TUN && !same_addr(&to, &net.tun.address)) {
        return;
    }

    if (packet[IP_PROTO] == IP_PROTO_IGMP) {
        igmp_receive(packet, total);
        return;
    }

    if (header != IP_HEADER) {
        return;
    }

    if (packet[IP_PROTO] == IP_PROTO_ICMP) {
        icmp_receive(packet, total, &from, packet[IP_TTL], via);
    } else if (packet[IP_PROTO] == IP_PROTO_TCP) {
        tcp_receive(packet, total, &from, via);
    } else if (packet[IP_PROTO] == IP_PROTO_UDP) {
        udp_receive(packet, total, via);
    }
}

/*------------------------------------------------------------------------
 * UDP: the stack's own - DNS and DHCP - and a program's, through a port it
 * bound (`NET_OP_UDP_BIND`, below with the connections).
 *
 * There were no UDP sockets here for a long time - "When something else
 * wants UDP, the interface it wants will be visible" - and multicast DNS
 * was that something (`docs/sharing.md` N11a): a port, a group joined, and
 * whole datagrams each way in a ring, as a connection's bytes are.
 *----------------------------------------------------------------------*/


/* The port this stack asks from. Fixed, because there is one asker. */
#define DNS_PORT     53u
#define DNS_FROM  40000u

/*
 * A wait, from what the caller counts in to what this server measures in.
 *
 * Requests carry **scheduler ticks** - `netproto.h` says why the field is
 * named for its unit - and every deadline in this file is a `kosmos_ticks`
 * value, which is the counter. Three call sites wrote this conversion out
 * and a fourth forgot it, which is the whole argument for it being a
 * function.
 */
static uint64_t in_counter(uint32_t wait_ticks)
{
    return (uint64_t)wait_ticks * net.hz / net.tick_hz;
}

/* Who names are asked of: the card's resolver, or a full tunnel's. */
static const struct net_addr *dns_server(void);

static bool udp_send(const struct net_addr *to, uint16_t from_port,
                     uint16_t to_port, const uint8_t *body, unsigned length)
{
    /* A DHCP message may be 548 bytes, the most a client has to take
     * (RFC 2131 2); a DNS question is much less. */
    uint8_t datagram[UDP_HEADER + NET_DATAGRAM_MAX];
    uint32_t sum = 0;
    unsigned total = UDP_HEADER + length;
    unsigned via = route_for(to);
    unsigned i;

    if (length > sizeof(datagram) - UDP_HEADER) {
        return false;
    }

    put_be16(datagram + UDP_SRC, from_port);
    put_be16(datagram + UDP_DST, to_port);
    put_be16(datagram + UDP_LEN, (uint16_t)total);
    put_be16(datagram + UDP_SUM, 0);
    memcpy(datagram + UDP_HEADER, body, length);

    /*
     * The checksum, over the pseudo-header the way TCP's is.
     *
     * It is optional in IPv4 and zero is legal, which is a tempting three
     * lines fewer. It is computed anyway because the one thing that would
     * make a resolver hard to debug is an answer that never comes back for
     * a reason the other end never mentions.
     */
    for (i = 0; i < 4; i += 2) {
        sum += get_be16(source_for(via, to)->byte + i);
        sum += get_be16(to->byte + i);
    }

    sum += IP_PROTO_UDP;
    sum += total;

    for (i = 0; i + 1 < total; i += 2) {
        sum += get_be16(datagram + i);
    }

    if (total & 1) {
        sum += (uint32_t)datagram[total - 1] << 8;
    }

    while (sum >> 16) {
        sum = (sum & 0xffff) + (sum >> 16);
    }

    sum = ~sum & 0xffff;

    /* Zero means "not computed", so a checksum that lands on zero is sent
     * as all ones - which is the same value in one's complement and the
     * one case RFC 768 spells out. */
    put_be16(datagram + UDP_SUM, (uint16_t)(sum == 0 ? 0xffff : sum));

    /* To a group with a time to live of 255, which multicast DNS asks of
     * everything it sends (RFC 6762) and nothing else here minds. */
    if (!send_ip_via(via, to, IP_PROTO_UDP, datagram, total, multicast(to) ? 255 : 64)) {
        return false;
    }

    if (via != VIA_LOOP && !multicast(to) && !everybody(to)) {
        fw_sent(&flows, from_port, to->byte, to_port, kosmos_ticks());
    }

    return true;
}

/* Somewhere to record a question. NULL when there is no room. */
static struct asking *asking_free(void)
{
    return claim_used(&net.asking);
}

static struct asking *asking_find(uint16_t id)
{
    unsigned i;

    for (i = 0; i < table_count(&net.asking); i++) {
        if (asking_at(i)->used && asking_at(i)->id == id) {
            return asking_at(i);
        }
    }

    return NULL;
}

/*
 * One question, sent.
 *
 * Recursion desired, one question, class IN, type A. No EDNS and no
 * anything else: this asks a resolver for an address, and every other thing
 * DNS can carry is somebody else's question.
 */
static bool dns_ask(const char *name, unsigned len, uint16_t id)
{
    uint8_t query[12 + 256];
    unsigned at;

    put_be16(query + 0, id);
    put_be16(query + 2, 0x0100u);      /* recursion desired */
    put_be16(query + 4, 1);            /* one question */
    put_be16(query + 6, 0);
    put_be16(query + 8, 0);
    put_be16(query + 10, 0);

    at = dns_put_name(query + 12, sizeof(query) - 12 - 4, name, len);

    if (at == 0) {
        return false;
    }

    at += 12;

    put_be16(query + at, 1); at += 2;  /* type A */
    put_be16(query + at, 1); at += 2;  /* class IN */

    return udp_send(dns_server(), DNS_FROM, DNS_PORT, query, at);
}

/*
 * An answer came back. (Names are written and stepped over by `dnsmsg.c`,
 * which multicast DNS shares - `docs/sharing.md` N11b.) Find the first A record in it and hand the address
 * to whoever asked.
 */
static void dns_receive(const uint8_t *msg, unsigned len)
{
    struct asking *a;
    struct net_reply reply;
    unsigned questions, answers, at, i;

    if (len < 12) {
        return;
    }

    a = asking_find(get_be16(msg + 0));

    if (a == NULL) {
        return;                     /* not ours, or already answered */
    }

    memset(&reply, 0, sizeof(reply));

    /* The low four bits of the second flags byte are the response code, and
     * 3 is "there is no such name" - which is an answer, not a failure to
     * get one, and the caller should hear the difference. */
    if ((msg[3] & 0x0fu) == 0 || (msg[3] & 0x0fu) == 3u) {
        if (!tunnel_dns()) {
            outside_heard();
        }
    } else {
        name_silent(a);
    }

    if ((msg[3] & 0x0fu) != 0) {
        reply.status = NET_ERR_NO_NAME;
        answer(a->who, &reply);
        a->used = false;
        return;
    }

    questions = get_be16(msg + 4);
    answers   = get_be16(msg + 6);
    at = 12;

    for (i = 0; i < questions && at < len; i++) {
        at = dns_skip_name(msg, len, at) + 4;   /* and its type and class */
    }

    for (i = 0; i < answers && at + 10 <= len; i++) {
        unsigned type, length;

        at = dns_skip_name(msg, len, at);

        if (at + 10 > len) {
            break;
        }

        type   = get_be16(msg + at);
        length = get_be16(msg + at + 8);
        at += 10;

        if (at + length > len) {
            break;
        }

        if (type == 1 && length == 4) {
            reply.status = NET_OK;
            memcpy(reply.address.byte, msg + at, 4);
            answer(a->who, &reply);
            a->used = false;
            return;
        }

        at += length;               /* a CNAME, or something else */
    }

    /* It answered, and said nothing this stack can use - a name that is
     * only a CNAME chain the resolver did not follow, most often. */
    reply.status = NET_ERR_NO_NAME;
    answer(a->who, &reply);
    a->used = false;
}

static void udp_receive(const uint8_t *packet, unsigned total, unsigned via)
{
    unsigned header = (unsigned)(packet[0] & 0x0fu) * 4u;
    const uint8_t *udp = packet + header;
    struct net_addr from;
    unsigned length;

    if (total < header + UDP_HEADER) {
        return;
    }

    length = get_be16(udp + UDP_LEN);

    if (length < UDP_HEADER || header + length > total) {
        return;
    }

    /* A port a program bound (N11a), before the stack's own two. */
    if (udp_deliver(packet, total, via)) {
        return;
    }

    /* **Never the stack's own from this machine**: a datagram on the loop
     * is one a program here wrote, and DHCP's and DNS's answers are the
     * network's to give - a program that could send itself a lease could
     * choose this machine's address and its resolver. */
    if (via == VIA_LOOP) {
        return;
    }

    /* The two ports this stack listens on: DNS's answers, and DHCP's. */
    if (get_be16(udp + UDP_DST) == DHCP_CLIENT_PORT
        && get_be16(udp + UDP_SRC) == DHCP_SERVER_PORT) {
        dhcp_receive(udp + UDP_HEADER, length - UDP_HEADER);
        return;
    }

    if (get_be16(udp + UDP_DST) != DNS_FROM) {
        return;
    }

    /* An answer comes from the server that was asked, or is a forgery. */
    memcpy(from.byte, packet + IP_SRC, 4);

    if (!is_answer(DNS_FROM, &from, get_be16(udp + UDP_SRC))) {
        return;
    }

    dns_receive(udp + UDP_HEADER, length - UDP_HEADER);
}

/*------------------------------------------------------------------------
 * TCP.
 *----------------------------------------------------------------------*/

/*
 * Is `a` at or after `b`, in sequence space?
 *
 * Sequence numbers wrap at 2^32 and comparing them as plain integers is
 * wrong exactly once per four gigabytes - which is a bug that appears after
 * an hour of traffic and nowhere in a test. The subtraction is the standard
 * answer: the difference is what matters and it is correct across the wrap
 * as long as the two are within 2^31 of each other, which RFC 793 requires
 * anyway.
 */
static bool seq_ge(uint32_t a, uint32_t b)
{
    return (int32_t)(a - b) >= 0;
}

/*------------------------------------------------------------------------
 * DHCP: an address from the network (RFC 2131), as a client and no more.
 *
 * **Asked for, not assumed.** The stack came up at QEMU's 10.0.2.15 on
 * every machine, because DHCP needed UDP and there was none; `init` gave it
 * that address unless `/Home/Preferences/network` said another. The M700
 * sat on a network of 192.168.0 as 10.0.2.15, where the Mac could not reach
 * it - and remote needs the Mac to (`roadmap.md`, Diego, 29 September).
 *
 * Four messages: DISCOVER to everybody, an OFFER back, a REQUEST for what
 * was offered, and an ACK with the lease - the mask, the router and the
 * resolver with it. Asked for again at half the lease, and given up when
 * the lease ends unanswered. Everything goes to and comes from
 * 255.255.255.255 with the BROADCAST flag set, since until the ACK this
 * machine has no address to be answered at; and every answer has to carry
 * this conversation's number and this card's MAC, or it is somebody else's.
 *----------------------------------------------------------------------*/

#define DHCP_FIXED      236u        /* op to file, before the options */
#define DHCP_COOKIE     0x63825363u

#define DHCP_DISCOVER   1u
#define DHCP_OFFER      2u
#define DHCP_REQUEST    3u
#define DHCP_ACK        5u
#define DHCP_NAK        6u

/* The client's stages: `dhcp.stage`. REQUEST and RENEW both send one. */
#define DHCP_ASKING     1u          /* DISCOVER until an OFFER */
#define DHCP_CHOSEN     2u          /* REQUEST until an ACK */
#define DHCP_BOUND      3u          /* a lease, until half of it is gone */
#define DHCP_RENEWING   4u          /* REQUEST again, until an ACK or the end */

static const struct net_addr EVERYBODY = { { 255, 255, 255, 255 } };

static bool dhcp_send(unsigned type)
{
    uint8_t m[DHCP_FIXED + 4 + 64];
    unsigned n;

    memset(m, 0, sizeof(m));
    m[0] = 1;                       /* a request */
    m[1] = 1;                       /* Ethernet */
    m[2] = 6;                       /* its addresses' length */
    put_be32(m + 4, net.dhcp.xid);
    put_be16(m + 10, 0x8000u);         /* answer to everybody: see above */

    /* Renewing, the address being renewed; otherwise there is none. */
    if (net.dhcp.stage == DHCP_RENEWING) {
        memcpy(m + 12, net.address.byte, 4);
    }

    memcpy(m + 28, net.mac, 6);
    put_be32(m + DHCP_FIXED, DHCP_COOKIE);
    n = DHCP_FIXED + 4;

    m[n++] = 53;                    /* which message this is */
    m[n++] = 1;
    m[n++] = (uint8_t)type;

    if (type == DHCP_REQUEST && net.dhcp.stage == DHCP_CHOSEN) {
        m[n++] = 50;                /* the address offered */
        m[n++] = 4;
        memcpy(m + n, net.dhcp.offered.byte, 4);
        n += 4;
        m[n++] = 54;                /* and who offered it */
        m[n++] = 4;
        memcpy(m + n, net.dhcp.server.byte, 4);
        n += 4;
    }

    m[n++] = 55;                    /* what to be told: mask, router, DNS, lease */
    m[n++] = 4;
    m[n++] = 1;
    m[n++] = 3;
    m[n++] = 6;
    m[n++] = 51;

    m[n++] = 12;                    /* this machine's name, for the router's list */
    m[n++] = 6;
    memcpy(m + n, "kosmos", 6);
    n += 6;

    m[n++] = 255;

    return udp_send(&EVERYBODY, DHCP_CLIENT_PORT, DHCP_SERVER_PORT, m, n);
}

static void say_addr(struct say_line *line, const struct net_addr *a)
{
    unsigned i;

    for (i = 0; i < 4; i++) {
        say_dec(line, a->byte[i]);

        if (i < 3) {
            say_text(line, ".");
        }
    }
}

static void dhcp_start(void)
{
    uint64_t now = kosmos_ticks();

    net.dhcp.on = true;
    net.dhcp.stage = DHCP_ASKING;
    net.dhcp.xid = (uint32_t)now ^ ((uint32_t)net.mac[2] << 24)
                 ^ ((uint32_t)net.mac[3] << 16) ^ ((uint32_t)net.mac[4] << 8)
                 ^ net.mac[5];
    net.dhcp.next_at = now;
    net.dhcp.tries = 0;

    if (!net.configured) {
        net.addressed_by = NET_ADDRESS_ASKING;
    }
}

/* From the loop: whatever is due - a question again, or a renewal. */
static void dhcp_tick(void)
{
    uint64_t now = kosmos_ticks();

    if (!net.dhcp.on) {
        return;
    }

    if (net.dhcp.stage == DHCP_BOUND) {
        if (now < net.dhcp.renew_at) {
            return;
        }

        net.dhcp.stage = DHCP_RENEWING;
        net.dhcp.next_at = now;
    }

    /* The lease ran out with nobody answering: the address is not ours. */
    if (net.dhcp.stage == DHCP_RENEWING && now >= net.dhcp.ends_at) {
        struct say_line line;

        say_begin(&line);
        say_text(&line, "net: the lease on ");
        say_addr(&line, &net.address);
        say_text(&line, " ended; asking again");
        say_send(net.console, &line);

        memset(&net.address, 0, sizeof(net.address));
        net.configured = false;
        net.addressed_by = NET_ADDRESS_ASKING;
        net.dhcp.stage = DHCP_ASKING;
    }

    if (now < net.dhcp.next_at) {
        return;
    }

    /*
     * **Not sent is not asked.** The card may be a driver that has not
     * attached yet - the e1000's is a process of its own, up a moment after
     * this one - and a question that went nowhere waited four seconds for
     * an answer that could not come. So a quarter of a second then; and once
     * one has gone, a second, two, then four between them, as RFC 2131 4.1
     * begins; renewing, half a minute, since the lease is still good.
     */
    if (!dhcp_send(net.dhcp.stage == DHCP_ASKING ? DHCP_DISCOVER : DHCP_REQUEST)) {
        net.dhcp.next_at = now + net.hz / 4u;
        return;
    }

    if (net.dhcp.stage == DHCP_RENEWING) {
        net.dhcp.next_at = now + net.hz * 30u;
    } else {
        net.dhcp.next_at = now + net.hz * (net.dhcp.tries < 2 ? 1u << net.dhcp.tries : 4u);
        net.dhcp.tries++;

        /* Eleven seconds with no answer. */
        if (net.dhcp.tries == 5) {
            struct netprobe what = { .kind = NETPROBE_LEASE };

            outside_silent(&what);
        }
    }
}

static void iface_own(void);

static void dhcp_receive(const uint8_t *m, unsigned length)
{
    unsigned type = 0, i;
    struct net_addr mask, router, dns, server;
    uint32_t lease = 0;
    struct say_line line;

    if (!net.dhcp.on || length < DHCP_FIXED + 4 || m[0] != 2
        || get_be32(m + 4) != net.dhcp.xid || memcmp(m + 28, net.mac, 6) != 0
        || get_be32(m + DHCP_FIXED) != DHCP_COOKIE) {
        return;
    }

    memset(&mask, 0, sizeof(mask));
    memset(&router, 0, sizeof(router));
    memset(&dns, 0, sizeof(dns));
    memset(&server, 0, sizeof(server));

    /* The options, each code, length and value - bounded by the datagram. */
    for (i = DHCP_FIXED + 4; i < length && m[i] != 255; ) {
        unsigned code = m[i], len;

        if (code == 0) {            /* padding */
            i++;
            continue;
        }

        if (i + 2 > length || i + 2u + m[i + 1] > length) {
            return;
        }

        len = m[i + 1];

        if (code == 53 && len == 1) {
            type = m[i + 2];
        } else if (code == 1 && len == 4) {
            memcpy(mask.byte, m + i + 2, 4);
        } else if (code == 3 && len >= 4) {
            memcpy(router.byte, m + i + 2, 4);
        } else if (code == 6 && len >= 4) {
            memcpy(dns.byte, m + i + 2, 4);
        } else if (code == 51 && len == 4) {
            lease = get_be32(m + i + 2);
        } else if (code == 54 && len == 4) {
            memcpy(server.byte, m + i + 2, 4);
        }

        i += 2u + len;
    }

    if (type == DHCP_OFFER && net.dhcp.stage == DHCP_ASKING) {
        memcpy(net.dhcp.offered.byte, m + 16, 4);
        net.dhcp.server = server;
        net.dhcp.stage = DHCP_CHOSEN;
        net.dhcp.tries = 0;
        net.dhcp.next_at = kosmos_ticks();      /* the REQUEST, from the loop */
        return;
    }

    if (type == DHCP_NAK) {
        net.dhcp.stage = DHCP_ASKING;
        net.dhcp.next_at = kosmos_ticks();
        return;
    }

    if (type != DHCP_ACK || (net.dhcp.stage != DHCP_CHOSEN
                             && net.dhcp.stage != DHCP_RENEWING)) {
        return;
    }

    /* A lease of no length, or none said, is taken as an hour. */
    if (lease == 0 || lease == 0xffffffffu) {
        lease = 3600;
    }

    {
        bool renewed = net.dhcp.stage == DHCP_RENEWING;
        uint64_t now = kosmos_ticks();

        memcpy(net.address.byte, m + 16, 4);
        net.netmask = mask;
        net.gateway = router;
        net.dns = dns;
        net.dhcp.router = router;
        net.dhcp.dns = dns;
        net.configured = true;
        net.addressed_by = NET_ADDRESS_LEASED;
        net.dhcp.lease = lease;
        net.dhcp.server = server;
        net.dhcp.stage = DHCP_BOUND;
        net.dhcp.tries = 0;
        net.dhcp.renew_at = now + net.hz * (uint64_t)(lease / 2u);
        net.dhcp.ends_at = now + net.hz * (uint64_t)lease;
        iface_own();

        (void)arp_ask(&net.gateway);

        if (net.dns.byte[0] != 0) {
            (void)arp_ask(&net.dns);
        }

        if (renewed) {
            return;
        }
    }

    say_begin(&line);
    say_text(&line, "net: an address from DHCP: ");
    say_addr(&line, &net.address);
    say_text(&line, " mask ");
    say_addr(&line, &net.netmask);
    say_text(&line, ", router ");
    say_addr(&line, &net.gateway);
    say_text(&line, ", from ");
    say_addr(&line, &net.dhcp.server);
    say_text(&line, " for ");
    say_dec(&line, lease);
    say_text(&line, " s");
    say_send(net.console, &line);
}

/*
 * TCP's checksum covers a header that is not on the wire.
 *
 * The pseudo-header - source, destination, protocol, length - is prepended
 * for the sum and then thrown away. It exists so that a segment delivered to
 * the wrong address fails its checksum rather than being accepted by
 * whoever received it, which is a property IP alone does not give.
 *
 * Computed here in two passes rather than by building a buffer with the
 * pseudo-header in front, because that buffer would be a copy of the whole
 * segment for the sake of twelve bytes.
 */
static uint16_t tcp_checksum(const struct net_addr *src,
                             const struct net_addr *dst,
                             const uint8_t *segment, unsigned length)
{
    return inet_tcp_checksum(src->byte, dst->byte, segment, length);
}

static struct conn *conn_at(uint64_t handle)
{
    struct conn *c;

    if (NET_HANDLE_SLOT(handle) >= conn_count()) {
        return NULL;
    }

    c = conn_slot(NET_HANDLE_SLOT(handle));

    if (c->state == ST_FREE || c->handle != handle) {
        return NULL;
    }

    return c;
}

/* The same, for the process it belongs to. Another's is no handle at all: a
 * handle is a number anyone can guess. */
static struct conn *conn_of(uint64_t handle, uint32_t process)
{
    struct conn *c = conn_at(handle);

    return c != NULL && process != 0 && c->process == process ? c : NULL;
}

/*
 * A slot given back: its region let go - unmapped here and this process's
 * capability dropped, in that order, since a region's pages live as long as
 * a capability to it does and not a mapping. The program's own capability
 * keeps the ring readable to it until it lets go too.
 *
 * **`kosmos_share_unmap`, and never `kosmos_unmap`**, which this called for
 * a day: a region lands in the share window and `SYS_UNMAP` refuses any
 * address outside its own, so the ring stayed mapped, the capability went,
 * and once the program let go as well the pages were freed under two live
 * mappings. Nothing touched them, which is why nothing said so - so a
 * refusal here is said now rather than ignored, and the capability is kept
 * when the mapping could not be let go of: a leak is safe, and the other
 * is not.
 */
/*
 * **A ring of the size a connection asked for** (9 November 2026): a
 * power of two - the indices are taken modulo the size as they wrap past
 * 2^32, which only a power of two survives - from `TCP_RING_BYTES` up to
 * what was asked, and no further than a 256th of this machine's memory or
 * 2^30, the most a scaled window can say. Nothing asked is 64 KB, which is
 * plenty for a server across the room; a download from across the world
 * asks for more (`download.c`), since a window a round trip is the most a
 * connection can bring in one.
 */
static uint32_t ring_bytes_for(uint32_t ask)
{
    struct sysinfo info;
    uint64_t most;
    uint32_t bytes = TCP_RING_BYTES;

    if (ask <= TCP_RING_BYTES) {
        return TCP_RING_BYTES;
    }

    memset(&info, 0, sizeof(info));
    (void)kosmos_sysinfo(&info);
    most = (uint64_t)info.pages_total * 4096u / 256u;

    if (most > (1u << 30)) {
        most = 1u << 30;
    }

    while (bytes < ask && (uint64_t)bytes * 2u <= most) {
        bytes *= 2u;
    }

    return bytes;
}

static void conn_free(struct conn *c)
{
    if (c->ring != NULL) {
        if (kosmos_share_unmap((unsigned long)(uintptr_t)c->ring,
                               tcp_ring_pages(c->ring_bytes)) == 0) {
            (void)kosmos_cap_drop(c->region);
        } else {
            struct say_line line;

            say_begin(&line);
            say_text(&line, "net: couldn't unmap a connection's ring; kept it");
            say_send(net.console, &line);
        }
    }

    conn_clear(c);
}

/*
 * How much this end is prepared to receive, which is the ring's free space.
 *
 * **Not a number this stack invented.** The window is a promise: whatever is
 * advertised, the far end may send, and anything that arrives with nowhere
 * to go is dropped and retransmitted - which looks exactly like a lossy
 * network. So it is computed from the one thing that decides it, and a
 * client that stops reading really does slow the sender down. That is flow
 * control, and it is free when the window is the ring.
 */
static uint32_t window_of(const struct conn *c)
{
    uint32_t space;

    if (c->ring == NULL) {
        return 0;
    }

    space = tcp_ring_space(c->ring_bytes, c->ring->in_write,
                           tcp_ring_acquire(&c->ring->in_read));

    /*
     * **The whole ring, since what arrives out of order is kept**
     * (9 November 2026). From 10 October to then it was never more than
     * 16 KB: nothing out of order was kept, so one segment lost in a window
     * meant everything after it was dropped and sent again, and under load
     * a 64 MB read from a share stalled on the losses at 64 KB (`testing.md`
     * 18.523). 16 KB a round trip is about 160 KB/s from a server 100 ms
     * away, which is what Hugging Face's CDN gave the M700 (18.737). Now
     * what follows a loss waits in the ring (`tcp_reasm.h`), and the window
     * is the ring - in sixteen bits shifted by `rcv_scale` (`window_field`).
     */
    return space;
}

/*
 * The window as the header's sixteen bits say it: shifted by this end's
 * scale, except on a SYN, whose window RFC 7323 2.2 says is never scaled;
 * and never more than sixteen bits hold. What it promises, in bytes, is
 * kept in `advertised`, rounded down to what the field can say.
 */
static uint16_t window_field(struct conn *c, bool syn)
{
    uint32_t bytes = window_of(c);
    unsigned shift = syn ? 0u : c->rcv_scale;
    uint32_t field = bytes >> shift;

    if (field > 0xffffu) {
        field = 0xffffu;
    }

    c->advertised = field << shift;
    return (uint16_t)field;
}

/*
 * One segment out. `data` may be NULL for a pure ACK, a SYN or a FIN.
 *
 * The maximum segment size goes on the SYN and nowhere else, which is what
 * RFC 793 says and also the only option this stack sends. Without it a far
 * end assumes 536 bytes, which works and wastes most of every frame.
 */
/*
 * **The most a segment to them may carry**: the MSS their SYN or SYN-ACK
 * announced (RFC 9293 3.7.1, option kind 2), never more than this stack's
 * own, never less than the 536 every host must take; 536 when they said
 * nothing, as the RFC has it. It was `TCP_MSS` whatever they said, and a
 * PPPoE line's router - MTU 1492, which rewrites the MSS in every SYN it
 * passes to 1452 - dropped each full segment: a request over one segment to
 * anywhere past it never arrived (13 October, a sandbox's TLS hello).
 */
static uint32_t mss_of(const uint8_t *tcp, unsigned header)
{
    unsigned at = TCP_HEADER;

    while (at < header) {
        uint8_t kind = tcp[at];

        if (kind == 0) {
            break;                              /* the end of the options */
        }

        if (kind == 1) {
            at++;                               /* a no-op, for alignment */
            continue;
        }

        if (at + 1 >= header || tcp[at + 1] < 2 || at + tcp[at + 1] > header) {
            break;                              /* malformed: stop reading */
        }

        if (kind == 2 && tcp[at + 1] == 4) {
            uint32_t mss = get_be16(tcp + at + 2);

            return mss < 536 ? 536 : mss > TCP_MSS ? TCP_MSS : mss;
        }

        at += tcp[at + 1];
    }

    return 536;
}

/*
 * **The most a segment through an interface carries**: an IP header and a
 * TCP header less than its MTU - 1460 on the card, and 1380 through a
 * tunnel of WireGuard's 1420, whose 80 bytes of its own then fit inside
 * the card's 1500 (`docs/vpn.md` V3). Said in this end's SYN, and what
 * holds a segment to them however large their SYN said they take.
 */
static uint32_t mss_for(unsigned via)
{
    return via == VIA_TUN ? net.tun.mtu - IP_HEADER - TCP_HEADER : TCP_MSS;
}

/*
 * **Their window scale** (RFC 7323 2.3, option kind 3): the shift their
 * SYN or SYN-ACK said, never past 14, which is the RFC's own limit and what
 * keeps a window under 2^30; -1 when it said nothing, which is "no scaling,
 * either way".
 */
static int option_at(const uint8_t *tcp, unsigned header, uint8_t want, uint8_t length)
{
    unsigned at = TCP_HEADER;

    while (at < header) {
        uint8_t kind = tcp[at];

        if (kind == 0) {
            break;
        }

        if (kind == 1) {
            at++;
            continue;
        }

        if (at + 1 >= header || tcp[at + 1] < 2 || at + tcp[at + 1] > header) {
            break;
        }

        if (kind == want && tcp[at + 1] == length) {
            return (int)at;
        }

        at += tcp[at + 1];
    }

    return -1;
}

static int wscale_of(const uint8_t *tcp, unsigned header)
{
    int at = option_at(tcp, header, 3, 3);

    return at < 0 ? -1 : tcp[at + 2] > 14 ? 14 : tcp[at + 2];
}

/* Whether their SYN said selective acknowledgements may be sent to it
 * (RFC 2018 2, option kind 4, length 2). */
static bool sack_permitted(const uint8_t *tcp, unsigned header)
{
    return option_at(tcp, header, 4, 2) >= 0;
}

/*
 * **What is held past a gap, said** (RFC 2018 3): option kind 5, after two
 * no-ops to keep the header in whole words, a block of two sequence numbers
 * for each stretch in `ahead` - up to four, all that fits beside nothing
 * else in forty bytes of options. The one holding the newest piece first,
 * then the rest in order. Without it a sender that lost several segments
 * of one window learns of one a round trip, or waits for its timer; with
 * it, of all of them at once. Returns the bytes written.
 */
static unsigned sack_blocks(const struct conn *c, uint8_t *at)
{
    uint32_t i, first = c->ahead.count, n = 0;
    uint32_t most = c->ahead.count < 4u ? c->ahead.count : 4u;

    if (!c->sack || most == 0) {
        return 0;
    }

    for (i = 0; i < c->ahead.count; i++) {
        if (c->ahead.range[i].from <= c->sack_latest
            && c->sack_latest < c->ahead.range[i].to) {
            first = i;
        }
    }

    at[0] = 1;
    at[1] = 1;
    at[2] = 5;
    at[3] = (uint8_t)(2u + 8u * most);

    if (first < c->ahead.count) {
        put_be32(at + 4, c->rcv_nxt + c->ahead.range[first].from);
        put_be32(at + 8, c->rcv_nxt + c->ahead.range[first].to);
        n = 1;
    }

    for (i = 0; i < c->ahead.count && n < most; i++) {
        if (i != first) {
            put_be32(at + 4 + 8u * n, c->rcv_nxt + c->ahead.range[i].from);
            put_be32(at + 8 + 8u * n, c->rcv_nxt + c->ahead.range[i].to);
            n++;
        }
    }

    return 4u + 8u * most;
}

/* The shift this end asks for: the least that lets the whole ring be said
 * in sixteen bits. */
static uint8_t scale_for(uint32_t ring_bytes)
{
    uint8_t shift = 0;

    while (shift < 14 && (ring_bytes >> shift) > 0xffffu) {
        shift++;
    }

    return shift;
}

static bool tcp_send(struct conn *c, uint32_t flags, uint32_t seq,
                     const uint8_t *data, unsigned length)
{
    uint8_t segment[TCP_HEADER + 40 + 1460];
    unsigned header = TCP_HEADER;

    if (length > 1460u) {
        return false;
    }

    memset(segment, 0, TCP_HEADER + 40);
    c->owed = false;                /* every segment carries the acknowledgement */

    put_be16(segment + TCP_SPORT, c->local_port);
    put_be16(segment + TCP_DPORT, c->remote_port);
    put_be32(segment + TCP_SEQ, seq);
    put_be32(segment + TCP_ACK, c->rcv_nxt);
    segment[TCP_FLAGS] = (uint8_t)flags;
    put_be16(segment + TCP_WINDOW, window_field(c, (flags & TCP_SYN) != 0));

    if ((flags & TCP_SYN) != 0) {
        /* Kind 2, length 4, then the value: 1460, which is the MTU less an
         * IP header and a TCP header - the tunnel's MTU through `tun0`. */
        segment[TCP_HEADER + 0] = 2;
        segment[TCP_HEADER + 1] = 4;
        put_be16(segment + TCP_HEADER + 2, (uint16_t)mss_for(c->via));
        header = TCP_HEADER + 4;

        /* A no-op to keep the header in whole words, then kind 3, length
         * 3, and the shift this end's windows will have. */
        if (c->offer_scale) {
            segment[TCP_HEADER + 4] = 1;
            segment[TCP_HEADER + 5] = 3;
            segment[TCP_HEADER + 6] = 3;
            segment[TCP_HEADER + 7] = c->ring != NULL ? scale_for(c->ring_bytes) : 0;
            header = TCP_HEADER + 8;
        }

        /* Two no-ops, then kind 4, length 2: selective acknowledgements
         * may be sent here. */
        if (c->offer_sack) {
            segment[header + 0] = 1;
            segment[header + 1] = 1;
            segment[header + 2] = 4;
            segment[header + 3] = 2;
            header += 4;
        }
    } else if ((flags & TCP_ACK_FLAG) != 0 && length == 0) {
        /* On an acknowledgement alone: beside a full segment the blocks
         * would carry the packet past the MTU. */
        header += sack_blocks(c, segment + TCP_HEADER);
    }

    /* The data offset is in 32-bit words, in the high nibble. A stack that
     * writes the byte count here builds a segment whose payload starts
     * eighty bytes in, which the far end reads as garbage. */
    segment[TCP_OFF] = (uint8_t)((header / 4u) << 4);

    if (data != NULL && length > 0) {
        memcpy(segment + header, data, length);
    }

    put_be16(segment + TCP_CHECKSUM, 0);
    put_be16(segment + TCP_CHECKSUM,
          tcp_checksum(source_for(c->via, &c->remote), &c->remote, segment, header + length));

    return send_ip_via(c->via, &c->remote, IP_PROTO_TCP, segment, header + length, 64);
}

/*
 * Whatever is waiting in `out`, up to what the far end will take.
 *
 * As much as the window allows (`struct conn`): every byte the client has
 * written that is not yet in flight, a segment at a time, while what is in
 * flight stays under both the congestion window and the far end's. The
 * timer starts with the first byte in flight and is the oldest byte's.
 */
static void tcp_pump(struct conn *c)
{
    uint32_t have;
    uint32_t read;
    unsigned i;
    uint8_t  piece[TCP_MSS];

    if (c->ring == NULL || (c->state != ST_OPEN && c->state != ST_CLOSE_WAIT)) {
        return;
    }

    if (c->fin_sent) {
        return;                     /* everything was sent; only the FIN is left */
    }

    read = c->ring->out_read;
    have = tcp_ring_ready(tcp_ring_acquire(&c->ring->out_write), read);

    if (have == 0) {
        /*
         * Nothing left. If a close was asked for, this is the moment it
         * becomes legal: every byte is sent and acknowledged, so the FIN's
         * sequence number is the one after the last of them.
         */
        if (c->want_close && c->snd_nxt == c->snd_una) {
            (void)tcp_send(c, TCP_ACK_FLAG | TCP_FIN, c->snd_nxt, NULL, 0);
            c->snd_nxt++;
            c->snd_max = c->snd_nxt;
            c->fin_sent = true;
            c->sent_at = kosmos_ticks();
            c->tries = 0;
            c->state = (c->state == ST_CLOSE_WAIT) ? ST_LAST_ACK : ST_FIN_WAIT;
        }

        return;
    }

    for (;;) {
        uint32_t flight = c->snd_nxt - c->snd_una;
        uint32_t allowed = c->cwnd < c->peer_window ? c->cwnd : c->peer_window;
        uint32_t send;

        if (flight >= have || flight >= allowed) {
            if (flight >= have) {
                c->stop_empty++;
            } else {
                c->stop_window++;
            }

            return;                 /* all of it in flight, or all the window */
        }

        send = have - flight;

        if (send > allowed - flight) {
            send = allowed - flight;
        }

        if (send > c->mss) {
            send = c->mss;
        }

        for (i = 0; i < send; i++) {
            piece[i] = tcp_ring_out(c->ring)[(read + flight + i) % c->ring_bytes];
        }

        if (net.path_mtu != 0 && IP_HEADER + TCP_HEADER + send > net.path_mtu) {
            /*
             * Too big for the router on purpose: not sent, and its "too
             * big" given back as the router would send it - our IP header
             * quoted, and the first eight bytes of the segment.
             */
            uint8_t icmp[ICMP_HEADER + IP_HEADER + 8];

            memset(icmp, 0, sizeof icmp);
            icmp[ICMP_TYPE] = 3;
            icmp[ICMP_CODE] = 4;
            put_be16(icmp + 6, (uint16_t)net.path_mtu);
            icmp[ICMP_HEADER + IP_VER_IHL] = 0x45;
            icmp[ICMP_HEADER + IP_PROTO] = IP_PROTO_TCP;
            memcpy(icmp + ICMP_HEADER + IP_DST, c->remote.byte, 4);
            put_be16(icmp + ICMP_HEADER + IP_HEADER + TCP_SPORT, c->local_port);
            put_be16(icmp + ICMP_HEADER + IP_HEADER + TCP_DPORT, c->remote_port);
            too_big(icmp, sizeof icmp);
            return;
        }

        if (net.drop_every != 0 && ++net.drop_count % net.drop_every == 0) {
            /* Lost on the way, on purpose: counted as sent, and not sent. */
            net.dropped++;
        } else if (!tcp_send(c, TCP_ACK_FLAG | TCP_PSH, c->snd_nxt, piece, send)) {
            return;
        }

        if (flight == 0) {
            c->sent_at = kosmos_ticks();
            c->tries = 0;
        }

        c->snd_nxt += send;
        c->segments++;

        if (c->first_sent == 0) {
            c->first_sent = kosmos_ticks();
        }

        /* Only what is new counts as the connection's: a byte sent again
         * is the network's cost, in the frame totals, not more of what its
         * program sent. */
        if (!seq_ge(c->snd_max, c->snd_nxt)) {
            c->bytes_out += c->snd_nxt - c->snd_max;
            c->snd_max = c->snd_nxt;
        }

        if (flight + send > c->most_in_flight) {
            c->most_in_flight = flight + send;
        }

        /*
         * **Said once a connection has sent four megabytes** - a screen to a
         * viewer, a file - with the most it ever had in flight: the window
         * is working when that is more than a segment. Bytes sent again
         * count again.
         */
        c->sent_total += send;

        if (!c->said_sent && c->sent_total >= 4u * 1024u * 1024u) {
            struct say_line line;

            c->said_sent = true;
            say_begin(&line);
            say_text(&line, "net: 4 MB to ");
            say_addr(&line, &c->remote);
            say_text(&line, ", at most ");
            say_dec(&line, c->most_in_flight);
            say_text(&line, " in flight, ");
            say_dec(&line, (unsigned long)((kosmos_ticks() - c->first_sent) * 1000u / net.hz));
            say_text(&line, " ms, ");
            say_dec(&line, c->segments);
            say_text(&line, " sent, ");
            say_dec(&line, c->acks);
            say_text(&line, " acked; stops: ");
            say_dec(&line, c->stop_empty);
            say_text(&line, " ring, ");
            say_dec(&line, c->stop_window);
            say_text(&line, " window");

            if (net.drop_every != 0) {
                say_text(&line, "; lost ");
                say_dec(&line, net.dropped);
            }

            say_send(net.console, &line);
        }
    }

    /*
     * The bytes stay in the ring until they are acknowledged, which is what
     * makes retransmission possible without a second buffer: `out_read` only
     * advances when the far end says it has them.
     */
}

static void wake_waiter(struct conn *c);
/*
 * A connection is open and nobody has it yet: give it to whoever is parked
 * in `accept` on its listener, or leave it for whoever asks next.
 *
 * The capability travels with the reply, exactly as `connect`'s does - so
 * "a socket" is a region somebody was handed rather than a number, and a
 * program that was not given one cannot name it.
 */
static void hand_over(struct conn *c)
{
    struct conn *listener;
    struct net_reply reply;
    struct message msg;

    if (c->handed_over || c->from_listener < 0) {
        return;
    }

    listener = conn_slot((unsigned)c->from_listener);

    if (listener->state != ST_LISTEN || listener->accepter == 0) {
        return;                     /* nobody is asking yet; it waits */
    }

    memset(&reply, 0, sizeof(reply));
    reply.status     = NET_OK;
    reply.handle     = c->handle;
    reply.state      = NET_TCP_OPEN;
    reply.from       = c->remote;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(reply);
    msg.cap_plus_one = (uint32_t)c->region + 1u;
    memcpy(msg.data, &reply, sizeof(reply));

    (void)kosmos_reply(listener->accepter, &msg);

    listener->accepter     = 0;
    listener->accept_until = 0;
    c->handed_over         = true;
}

/* Whoever is parked in WAIT on this connection is told something happened.
 * The reply carries no data - the data is in the ring - only the state, so
 * a client that was woken by a close knows to stop. */
static void wake_waiter(struct conn *c)
{
    struct net_reply reply;

    if (c->waiter == 0) {
        return;
    }

    memset(&reply, 0, sizeof(reply));
    reply.status = NET_OK;
    reply.handle = c->handle;
    reply.state  = (c->state == ST_OPEN || c->state == ST_FIN_WAIT)
                   ? NET_TCP_OPEN : NET_TCP_CLOSED;

    answer(c->waiter, &reply);
    c->waiter = 0;
}

/*------------------------------------------------------------------------
 * Datagrams: a port a program bound (`NET_OP_UDP_BIND`, `docs/sharing.md`
 * N11a). Whole datagrams in the two rings of `tcpring.h`, each a
 * `struct net_datagram` and its bytes, published once it is all there.
 *----------------------------------------------------------------------*/

/* The receive half, found past the send half by this end's own size. */
static uint8_t *ring_in(const struct conn *c)
{
    return (uint8_t *)c->ring + TCP_RING_DATA + c->ring_bytes;
}

static void ring_put(uint32_t bytes, uint8_t *base, uint32_t at,
                     const void *from, uint32_t n)
{
    const uint8_t *p = from;
    uint32_t i;

    for (i = 0; i < n; i++) {
        base[(at + i) % bytes] = p[i];
    }
}

static void ring_get(uint32_t bytes, const uint8_t *base,
                     uint32_t at, void *to, uint32_t n)
{
    uint8_t *p = to;
    uint32_t i;

    for (i = 0; i < n; i++) {
        p[i] = base[(at + i) % bytes];
    }
}

/* Whether a program here joined `group` - or it is every host's, 224.0.0.1,
 * where a router asks who is in which group. */
static bool joined(const uint8_t *group)
{
    static const uint8_t ALL_HOSTS[4] = { 224, 0, 0, 1 };
    unsigned i;

    if (memcmp(group, ALL_HOSTS, 4) == 0) {
        return true;
    }

    for (i = 0; i < conn_count(); i++) {
        const struct conn *c = conn_slot(i);

        if (c->state == ST_UDP && c->grouped && memcmp(c->group.byte, group, 4) == 0) {
            return true;
        }
    }

    return false;
}

/* The binding a datagram to `port` at `to` is for: to a group, one that
 * joined it; otherwise the port's. */
static struct conn *udp_bound(uint16_t port, const struct net_addr *to)
{
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->state != ST_UDP || c->local_port != port) {
            continue;
        }

        if (!multicast(to) || (c->grouped && same_addr(&c->group, to))) {
            return c;
        }
    }

    return NULL;
}

/*
 * A datagram for a port a program bound: into its ring whole, and the
 * program woken - or dropped, when the ring has no room for all of it,
 * which UDP allows and a half datagram would not be. False when no program
 * has the port, and the stack's own two are asked. One the rules do not let
 * in is dropped, unless it answers one the program sent.
 */
static bool udp_deliver(const uint8_t *packet, unsigned total, unsigned via)
{
    unsigned header = (unsigned)(packet[0] & 0x0fu) * 4u;
    const uint8_t *udp = packet + header;
    struct net_datagram d;
    struct net_addr to;
    struct conn *c;
    uint32_t n, write, space;

    memcpy(to.byte, packet + IP_DST, 4);
    c = udp_bound(get_be16(udp + UDP_DST), &to);

    if (c == NULL || c->ring == NULL) {
        return false;
    }

    n = get_be16(udp + UDP_LEN) - UDP_HEADER;

    if (n > NET_DATAGRAM_MAX || header + UDP_HEADER + n > total) {
        return true;
    }

    memset(&d, 0, sizeof(d));
    memcpy(d.addr.byte, packet + IP_SRC, 4);
    d.port = get_be16(udp + UDP_SRC);
    d.length = (uint16_t)n;

    if (!is_answer(c->local_port, &d.addr, d.port)) {
        uint32_t why = stopped_by(c->owner, &d.addr, via);

        if (why != FW_YES) {
            /* What is said to everybody on the network was not for us. */
            if (!multicast(&to) && !everybody(&to)) {
                stopped(&d.addr, why, c->owner, c->local_port);
            }
            return true;
        }
    }

    write = c->ring->in_write;
    space = tcp_ring_space(c->ring_bytes, write, tcp_ring_acquire(&c->ring->in_read));

    if (space < sizeof(d) + n) {
        counted.dropped_in++;
        return true;                    /* no room for all of it */
    }

    c->bytes_in += n;

    ring_put(c->ring_bytes, ring_in(c), write, &d, sizeof(d));
    ring_put(c->ring_bytes, ring_in(c), write + sizeof(d), udp + UDP_HEADER, n);
    tcp_ring_publish(&c->ring->in_write, write + (uint32_t)sizeof(d) + n);
    wake_waiter(c);
    return true;
}

/*
 * What a program wrote, sent: each whole datagram in `out`, in order. One
 * to an address whose Ethernet address is not known yet waits for the
 * answer - the question is asked as it is tried - and is dropped after a
 * second, so one unreachable address does not hold up the rest for ever.
 */
static void udp_drain(struct conn *c)
{
    uint8_t body[NET_DATAGRAM_MAX];

    uint32_t drained = 0;

    while (c->ring != NULL && drained < c->ring_bytes) {
        uint32_t read = c->ring->out_read;
        uint32_t write = tcp_ring_acquire(&c->ring->out_write);
        uint32_t have = tcp_ring_ready(write, read);
        struct net_datagram d;

        if (have < sizeof(d)) {
            return;
        }

        ring_get(c->ring_bytes, tcp_ring_out(c->ring), read, &d, sizeof(d));

        /* A program that wrote something that is not a datagram has its
         * ring emptied rather than read as one. */
        if (d.length > NET_DATAGRAM_MAX || sizeof(d) + d.length > have || have > c->ring_bytes) {
            tcp_ring_publish(&c->ring->out_read, write);
            return;
        }

        ring_get(c->ring_bytes, tcp_ring_out(c->ring), read + sizeof(d), body, d.length);

        bool sent = udp_send(&d.addr, c->local_port, d.port, body, d.length);

        if (sent) {
            c->bytes_out += d.length;
        } else {
            uint64_t now = kosmos_ticks();

            if (c->out_waiting == 0) {
                c->out_waiting = now;
            }

            if (now - c->out_waiting < net.hz) {
                return;                 /* asked where it is; again next pass */
            }
        }

        c->out_waiting = 0;
        tcp_ring_publish(&c->ring->out_read, read + (uint32_t)sizeof(d) + d.length);
        drained += (uint32_t)sizeof(d) + d.length;
    }
}

/*
 * **The tunnel's ring** (`docs/vpn.md` V3): the datagrams' shape, a
 * `struct net_datagram` and the bytes, with the bytes a whole IP packet and
 * the address and port zero - so `wgd` reads and writes it with what the
 * Network Kit already has for a bound port, and no second ring format
 * exists. A packet routed in, written whole and published once; one that
 * finds the ring full is dropped, as a card's full ring drops a frame.
 */
static void tun_put(const uint8_t *packet, unsigned length)
{
    struct conn *c = net.tun.c;
    struct net_datagram d;
    uint32_t write, space;

    if (c == NULL || c->ring == NULL || length > NET_TUN_PACKET_MAX) {
        net.tun.killed++;
        return;
    }

    write = c->ring->in_write;
    space = tcp_ring_space(c->ring_bytes, write, tcp_ring_acquire(&c->ring->in_read));

    if (space < sizeof(d) + length) {
        counted.dropped_out++;
        return;
    }

    memset(&d, 0, sizeof(d));
    d.length = (uint16_t)length;
    c->bytes_out += length;

    ring_put(c->ring_bytes, ring_in(c), write, &d, sizeof(d));
    ring_put(c->ring_bytes, ring_in(c), write + sizeof(d), packet, length);
    tcp_ring_publish(&c->ring->in_write, write + (uint32_t)sizeof(d) + length);
    wake_waiter(c);
}

/* What came out of the tunnel, each packet taken as the card's would be -
 * except that it is for the tunnel's address, and nothing else is. */
static void tun_drain(struct conn *c)
{
    uint8_t packet[NET_TUN_PACKET_MAX];

    uint32_t drained = 0;

    while (c->ring != NULL && c == net.tun.c && drained < c->ring_bytes) {
        uint32_t read = c->ring->out_read;
        uint32_t write = tcp_ring_acquire(&c->ring->out_write);
        uint32_t have = tcp_ring_ready(write, read);
        struct net_datagram d;

        if (have < sizeof(d)) {
            return;
        }

        ring_get(c->ring_bytes, tcp_ring_out(c->ring), read, &d, sizeof(d));

        if (d.length > NET_TUN_PACKET_MAX || sizeof(d) + d.length > have
            || have > c->ring_bytes) {
            tcp_ring_publish(&c->ring->out_read, write);
            return;
        }

        ring_get(c->ring_bytes, tcp_ring_out(c->ring), read + sizeof(d), packet, d.length);
        tcp_ring_publish(&c->ring->out_read, read + (uint32_t)sizeof(d) + d.length);
        drained += (uint32_t)sizeof(d) + d.length;
        c->bytes_in += d.length;
        ip_receive(packet, d.length, VIA_TUN);
    }
}

/*
 * IGMPv2 (RFC 2236): a group joined is said - a membership report to the
 * group itself - so the network's switches send its traffic here; one left
 * is said to every router (224.0.0.2); and a router's query is answered
 * with a report for each group still joined. Sent with a time to live of
 * one, as the RFC has it. Not with its Router Alert option, which this
 * stack does not put on what it sends; switches take the reports without.
 */
#define IGMP_QUERY   0x11u
#define IGMP_REPORT  0x16u
#define IGMP_LEAVE   0x17u

static void igmp_send(uint8_t type, const struct net_addr *group,
                      const struct net_addr *to)
{
    uint8_t m[8];

    memset(m, 0, sizeof(m));
    m[0] = type;
    memcpy(m + 4, group->byte, 4);
    put_be16(m + 2, checksum(m, sizeof(m)));
    (void)send_ip_ttl(to, IP_PROTO_IGMP, m, sizeof(m), 1);
}

static void igmp_receive(const uint8_t *packet, unsigned total)
{
    unsigned header = (unsigned)(packet[0] & 0x0fu) * 4u;
    const uint8_t *m = packet + header;
    unsigned i;

    if (total < header + 8 || checksum(m, total - header) != 0 || m[0] != IGMP_QUERY) {
        return;
    }

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);
        static const uint8_t NONE[4] = { 0, 0, 0, 0 };

        if (c->state == ST_UDP && c->grouped
            && (memcmp(m + 4, NONE, 4) == 0 || memcmp(m + 4, c->group.byte, 4) == 0)) {
            igmp_send(IGMP_REPORT, &c->group, &c->group);
        }
    }
}

static void conn_die(struct conn *c, uint32_t status)
{
    /* One nobody was ever handed - refused, timed out, or never accepted -
     * has nobody to close it, so it is closed here and given back. */
    if (c->opened_by != 0) {
        fail(c->opened_by, status);
        c->opened_by = 0;
        c->want_close = true;
    }

    if (c->from_listener >= 0 && !c->handed_over) {
        c->want_close = true;
    }

    if (c->ring != NULL) {
        tcp_ring_publish(&c->ring->closed, 1);
    }

    c->state = ST_DEAD;
    wake_waiter(c);
}

/*
 * Ends the connections to a listener that nobody was handed yet. The next
 * listener in this place must not be given them.
 */
static void waiting_drop(const struct conn *listener)
{
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        struct conn *k = conn_slot(i);

        if ((k->state != ST_SYN_RCVD && k->state != ST_OPEN && k->state != ST_CLOSE_WAIT)
            || k->handed_over || k->from_listener != (int)listener->slot) {
            continue;
        }

        (void)tcp_send(k, TCP_ACK_FLAG | TCP_RST, k->snd_nxt, NULL, 0);

        if (k->state == ST_SYN_RCVD) {
            conn_free(k);
        } else {
            conn_die(k, NET_ERR_CLOSED);
        }
    }
}

/* Stops listening: the port is free and nobody more is answered on it. */
static void listener_free(struct conn *listener)
{
    waiting_drop(listener);

    if (listener->accepter != 0) {
        fail(listener->accepter, NET_ERR_CLOSED);
    }

    conn_free(listener);
}

/*
 * This end is done with a connection or a port. A listener and a port bound
 * for datagrams are free at once, the port's group left when nobody else
 * here is in it. A connection sends what its ring still holds first.
 */
static void conn_close(struct conn *c)
{
    static const struct net_addr ROUTERS = { { 224, 0, 0, 2 } };

    if (c->state == ST_LISTEN) {
        listener_free(c);
    } else if (c->state == ST_UDP) {
        bool was = c->grouped;
        struct net_addr group = c->group;

        c->grouped = false;
        conn_free(c);

        if (was && !joined(group.byte)) {
            igmp_send(IGMP_LEAVE, &group, &ROUTERS);
        }
    } else {
        c->want_close = true;
        tcp_pump(c);
    }
}

/* Whether a full tunnel is up: then names are asked of the tunnel's DNS,
 * and the card's resolver - the café's, the hotel's - hears none of them. */
static bool tunnel_dns(void)
{
    return net.tun.c != NULL && net.tun.up && net.tun.full && net.tun.dns.byte[0] != 0;
}

static const struct net_addr *dns_server(void)
{
    return tunnel_dns() ? &net.tun.dns : &net.dns;
}

/*
 * `tun0` taken down - its opener closed it - and its routes with it. A
 * connection that went through it ends now, as one would whose cable was
 * pulled, rather than timing out against a ring nobody reads.
 */
static void tun_down(void)
{
    struct conn *t = net.tun.c;
    struct say_line line;
    unsigned i;

    if (t == NULL) {
        return;
    }

    net.tun.c = NULL;
    net.tun.up = false;
    net.tun.routes = 0;

    if (net.tun.life >= 0) {
        (void)kosmos_cap_drop(net.tun.life);
        net.tun.life = -1;
    }

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->via == VIA_TUN && c->state != ST_FREE && c->state != ST_DEAD
            && c->state != ST_LISTEN && c->state != ST_UDP && c->state != ST_TUN) {
            conn_die(c, NET_ERR_CLOSED);
        }
    }

    conn_free(t);
    say_begin(&line);
    say_text(&line, "net: tun0 down");
    say_send(net.console, &line);
}

/*
 * **The window, said again once it has opened** (`roadmap.md` 6zz j).
 *
 * The far end may send only what the last segment from here said there was
 * room for, and this end used to say so only on segments it sent anyway. A
 * ring filled, the window said zero, the program read the ring empty - which
 * is arithmetic on two indices and tells nobody - and the sender waited for
 * its own probe timer, which backs off to a minute. Wikipedia's Dam article
 * arrived at about 4 KB a second for it, plain HTTP from the Mac no faster
 * than TLS from the internet, and a page cut short when the stall outlasted
 * the reader's patience.
 *
 * So once the room has grown by two segments - or half the ring, on a ring
 * small enough for that to be less - a bare acknowledgement says so: RFC
 * 1122's rule for a receiver (4.2.3.3), which keeps it from announcing every
 * few bytes. Looked at on every pass of the loop - and a pass follows every
 * message before it is answered, so a program that has just emptied the
 * ring and asks to wait or poll has the window said first.
 */
static void window_update(struct conn *c)
{
    uint32_t step;

    if (c->ring == NULL || (c->state != ST_OPEN && c->state != ST_FIN_WAIT)) {
        return;
    }

    step = c->ring_bytes / 2u < 2u * 1460u ? c->ring_bytes / 2u : 2u * 1460u;

    if ((uint32_t)window_of(c) >= (uint32_t)c->advertised + step) {
        (void)tcp_send(c, TCP_ACK_FLAG, c->snd_nxt, NULL, 0);
    }
}

static void window_updates(void)
{
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        if (conn_slot(i)->state != ST_FREE && conn_slot(i)->state != ST_UDP
            && conn_slot(i)->state != ST_TUN) {
            window_update(conn_slot(i));
        }
    }
}

/*
 * Whether this SYN is this machine's own, come back through the tunnel from
 * a program that connected to the tunnel's address here. The address alone
 * could be forged at the far end.
 */
static bool own_syn(const struct net_addr *from, unsigned via, const uint8_t *tcp)
{
    unsigned i;

    if (!same_addr(from, source_for(via, from))) {
        return false;
    }

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->state == ST_SYN_SENT && c->via == via && same_addr(&c->remote, from)
            && c->local_port == get_be16(tcp + TCP_SPORT)
            && c->remote_port == get_be16(tcp + TCP_DPORT)) {
            return true;
        }
    }

    return false;
}

/*
 * Whether one more connection from `from` may start. Half the table may be
 * unfinished; past that the oldest one makes room, so a flood of SYNs from
 * forged addresses cannot keep everybody else out.
 */
static bool half_open_room(const struct net_addr *from)
{
    unsigned all = 0, same = 0, i;
    unsigned most = net.conns.ceiling / 2u;
    struct conn *oldest = NULL;
    enum fw_room room;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->state != ST_SYN_RCVD) {
            continue;
        }

        all++;
        same += same_addr(&c->remote, from);

        if (oldest == NULL || c->arrived < oldest->arrived) {
            oldest = c;
        }
    }

    room = fw_half_open(all, same, most);

    if (room == FW_REPLACE && oldest != NULL) {
        conn_free(oldest);
    }

    return room != FW_REFUSE;
}

/*
 * A segment arrived.
 *
 * The order of the checks is RFC 793's and matters: a reset is honoured
 * before anything else, a SYN-ACK only means something in SYN_SENT, and data
 * is only taken when it is the byte expected next. Out-of-order segments are
 * *dropped* rather than queued, which costs a retransmission and saves a
 * reassembly buffer - the same trade as refusing IP fragments, and defensible
 * for the same reason.
 */
static void tcp_receive(const uint8_t *packet, unsigned total,
                        const struct net_addr *from, unsigned via)
{
    const uint8_t *tcp = packet + IP_HEADER;
    unsigned tcp_len = total - IP_HEADER;
    unsigned header;
    unsigned payload;
    uint32_t flags;
    uint32_t seq, ack;
    struct conn *c = NULL;
    unsigned i;

    if (tcp_len < TCP_HEADER) {
        return;
    }

    header = (unsigned)(tcp[TCP_OFF] >> 4) * 4u;

    if (header < TCP_HEADER || header > tcp_len) {
        return;
    }

    flags   = tcp[TCP_FLAGS];
    seq     = get_be32(tcp + TCP_SEQ);
    ack     = get_be32(tcp + TCP_ACK);
    payload = tcp_len - header;

    /* Lost on the way here, on purpose (`net_drop_in`). */
    if (payload > 0 && net.drop_in_every != 0
        && ++net.drop_in_count % net.drop_in_every == 0) {
        return;
    }

    /*
     * Four fields identify a connection - both addresses and both ports -
     * and a listener matches on the local port alone. So the exact match is
     * tried first: a listener on port 80 must not swallow a segment for a
     * connection it produced on that same port.
     */
    for (i = 0; i < conn_count(); i++) {
        struct conn *k = conn_slot(i);

        if (k->state != ST_FREE && k->state != ST_DEAD
            && k->state != ST_LISTEN && k->state != ST_UDP && k->state != ST_TUN
            && k->local_port == get_be16(tcp + TCP_DPORT)
            && k->remote_port == get_be16(tcp + TCP_SPORT)
            && same_addr(&k->remote, from)) {
            c = k;
            break;
        }
    }

    /*
     * Nobody's yet. If it is a SYN and something is listening on that port,
     * this is somebody arriving.
     */
    if (c == NULL && (flags & TCP_SYN) != 0 && (flags & TCP_ACK_FLAG) == 0) {
        struct conn *listener = NULL;
        struct conn *made = NULL;
        long region;
        long at;

        for (i = 0; i < conn_count(); i++) {
            if (conn_slot(i)->state == ST_LISTEN
                && conn_slot(i)->local_port == get_be16(tcp + TCP_DPORT)) {
                listener = conn_slot(i);
                break;
            }
        }

        if (listener != NULL && kosmos_process_ended(listener->process)) {
            listener_free(listener);
            listener = NULL;
        }

        if (listener == NULL) {
            stopped(from, FW_WHY_UNUSED, "", get_be16(tcp + TCP_DPORT));
            return;                 /* a real stack would RST */
        }

        {
            uint32_t why = stopped_by(listener->owner, from, via);

            if (why != FW_YES && !own_syn(from, via, tcp)) {
                stopped(from, why, listener->owner, listener->local_port);
                return;
            }
        }

        if (!half_open_room(from)) {
            return;
        }

        made = conn_claim();

        /*
         * No room - the table at its ceiling. Dropped rather than refused, which is what a busy server
         * does: the far end retries, and by then something may have closed.
         * A RST here would turn a moment of load into a refusal the client
         * reports as "connection refused", which is a different and worse
         * lie.
         */
        if (made == NULL) {
            return;
        }

        /*
         * The region is allocated when the SYN arrives rather than when the
         * connection is accepted, because the far end may send its request
         * in the same breath as the final ACK - and there has to be
         * somewhere to put it.
         *
         * A flood of SYNs is bounded by `half_open_room`, above.
         */
        made->ring_bytes = ring_bytes_for(listener->ring_ask);
        region = kosmos_mem_create(tcp_ring_pages(made->ring_bytes));

        if (region < 0) {
            conn_clear(made);
            return;
        }

        at = kosmos_mem_map(region);

        if (at < 0) {
            (void)kosmos_cap_drop(region);
            conn_clear(made);
            return;
        }

        made->region = region;
        made->ring   = (struct tcp_ring *)(uintptr_t)at;

        memset(made->ring, 0, TCP_RING_DATA);
        made->ring->magic = TCP_RING_MAGIC;
        made->ring->bytes = made->ring_bytes;

        made->local_port    = listener->local_port;
        made->remote_port   = get_be16(tcp + TCP_SPORT);
        made->remote        = *from;
        made->rcv_nxt       = seq + 1;      /* their SYN takes one */
        made->snd_una       = net.next_seq;
        made->snd_nxt       = net.next_seq;
        made->peer_window   = get_be16(tcp + TCP_WINDOW);   /* a SYN's: never scaled */
        made->cwnd          = TCP_INITIAL_WINDOW;
        made->via           = (uint8_t)via;
        made->mss           = mss_of(tcp, header);

        if (made->mss > mss_for(via)) {
            made->mss = mss_for(via);
        }

        /* Their SYN offered a scale: this SYN-ACK offers one back, and
         * both are in force from the next segment. Otherwise neither. */
        {
            int theirs = wscale_of(tcp, header);

            made->offer_scale = theirs >= 0;
            made->snd_scale   = theirs >= 0 ? (uint8_t)theirs : 0;
            made->rcv_scale   = theirs >= 0 ? scale_for(made->ring_bytes) : 0;
        }
        made->offer_sack    = sack_permitted(tcp, header);
        made->sack          = made->offer_sack;
        made->ssthresh      = 0xffffffffu;
        made->dupacks       = 0;
        made->state         = ST_SYN_RCVD;
        made->arrived       = kosmos_ticks();
        made->from_listener = (int)listener->slot;
        made->process       = listener->process;
        made->inbound       = true;
        memcpy(made->owner, listener->owner, sizeof(made->owner));
        made->sent_at       = kosmos_ticks();

        net.next_seq += 0x01000000u;

        (void)tcp_send(made, TCP_SYN | TCP_ACK_FLAG, made->snd_nxt, NULL, 0);
        made->snd_nxt++;            /* our SYN takes one too */
        made->snd_max = made->snd_nxt;

        return;
    }

    if (c == NULL) {
        return;                     /* nobody's; a real stack would RST */
    }

    if ((flags & TCP_RST) != 0) {
        conn_die(c, (c->state == ST_SYN_SENT) ? NET_ERR_REFUSED
                                              : NET_ERR_CLOSED);
        return;
    }

    /*
     * The third leg of the handshake. Their ACK acknowledges our SYN, and
     * from here it is an ordinary connection - except that nobody has been
     * given it yet, which is what `accept` is for.
     */
    if (c->state == ST_SYN_RCVD) {
        if ((flags & TCP_ACK_FLAG) == 0 || ack != c->snd_nxt) {
            return;
        }

        c->snd_una = ack;
        c->state   = ST_OPEN;

        hand_over(c);

        /* And whatever came with it. A client that sends its request in the
         * same segment as the ACK is doing nothing unusual, and falling
         * through here is what makes that work. */
    }

    if (c->state == ST_SYN_SENT) {
        struct net_reply reply;

        if ((flags & (TCP_SYN | TCP_ACK_FLAG)) != (TCP_SYN | TCP_ACK_FLAG)) {
            return;                 /* not the answer to our question */
        }

        if (ack != c->snd_nxt) {
            return;                 /* acknowledging something we never sent */
        }

        /* Their SYN takes one sequence number, so the next byte we expect is
         * one past it. Forgetting that is a connection that opens and then
         * acknowledges everything one short for ever. */
        c->rcv_nxt = seq + 1;
        c->snd_una = ack;
        c->peer_window = get_be16(tcp + TCP_WINDOW);   /* a SYN's: never scaled */
        c->mss = mss_of(tcp, header);

        if (c->mss > mss_for(c->via)) {
            c->mss = mss_for(c->via);
        }

        /* Scaling both ways if their SYN-ACK answered ours with a scale;
         * neither way if it did not. */
        {
            int theirs = wscale_of(tcp, header);

            c->snd_scale = theirs >= 0 ? (uint8_t)theirs : 0;
            c->rcv_scale = theirs >= 0 ? scale_for(c->ring_bytes) : 0;
        }
        c->sack = c->offer_sack && sack_permitted(tcp, header);
        c->state = ST_OPEN;

        (void)tcp_send(c, TCP_ACK_FLAG, c->snd_nxt, NULL, 0);

        /*
         * What was written while it was opening: a connection handed back
         * at once (`NET_CONNECT_AT_ONCE`) can be written to before this, and
         * its PUSH found it in SYN_SENT, where `tcp_pump` sends nothing. The
         * bytes waited in the ring for the timer's next pass; sent now, a
         * request written as the connection opened goes with the open.
         */
        tcp_pump(c);

        memset(&reply, 0, sizeof(reply));
        reply.status     = NET_OK;
        reply.handle     = c->handle;
        reply.state      = NET_TCP_OPEN;

        {
            struct message msg;

            memset(&msg, 0, sizeof(msg));
            msg.length = sizeof(reply);
            msg.cap_plus_one = (uint32_t)c->region + 1u;
            memcpy(msg.data, &reply, sizeof(reply));

            /* Nobody waiting when it was answered at once. */
            if (c->opened_by != 0) {
                (void)kosmos_reply(c->opened_by, &msg);
            }
        }

        c->opened_by = 0;
        return;
    }

    /*
     * Up to the highest byte ever sent, not `snd_nxt`: sending again goes
     * back to `snd_una`, and the far end, holding what came after the gap,
     * then acknowledges past where `snd_nxt` has got to again - which this
     * used to refuse, and a connection that lost one segment stopped.
     */
    if ((flags & TCP_ACK_FLAG) != 0 && seq_ge(ack, c->snd_una)
        && seq_ge(c->snd_max, ack)) {
        uint32_t acked = ack - c->snd_una;

        /*
         * The far end has these bytes, so they leave the ring. This is the
         * only place `out_read` moves, which is what makes the client the
         * sole writer of `out_write` and this the sole writer of
         * `out_read` - the discipline `tcpring.h` describes.
         */
        if (acked > 0 && c->ring != NULL) {
            uint32_t data_acked = acked;

            /* A FIN takes a sequence number and is not a byte in the ring. */
            if (c->fin_sent && seq_ge(ack, c->snd_nxt) && data_acked > 0) {
                data_acked--;
            }

            tcp_ring_publish(&c->ring->out_read,
                             c->ring->out_read + data_acked);

            /*
             * And whoever is waiting to write more.
             *
             * **This was missing and the symptom was a truncated file.** A
             * client that fills the ring can only continue once the far end
             * acknowledges some of it, and without this it parked in `wait`
             * - which only ever woke for *incoming* bytes - until the
             * connection died. A 152 KB image came out as the first 16 KB,
             * which is the ring, and nothing anywhere said so.
             */
            if (data_acked > 0) {
                wake_waiter(c);
            }
        }

        /*
         * **The congestion window** (RFC 5681): a segment's worth for each
         * acknowledgement in slow start, which doubles it every round
         * trip, and about a segment a round trip after. Three
         * acknowledgements of the same byte, with more in flight and
         * nothing else in them, say a segment went missing: everything
         * from it goes again now rather than at the timer, and the window
         * halves. Not also asking that the window be unchanged, as RFC
         * 5681 does: a far end holding what came after the hole shrinks
         * its window as it holds it - QEMU's does - and then no loss was
         * ever seen before the one-second timer (`run_tcploss.py`).
         */
        if (acked > 0) {
            uint32_t grow = acked < TCP_MSS ? acked : TCP_MSS;

            c->acks++;

            if (c->cwnd < c->ssthresh) {
                c->cwnd += grow;
            } else {
                c->cwnd += (TCP_MSS * TCP_MSS) / (c->cwnd ? c->cwnd : 1u);
            }

            if (c->cwnd > TCP_MAX_WINDOW) {
                c->cwnd = TCP_MAX_WINDOW;
            }

            c->dupacks = 0;
            c->sent_at = kosmos_ticks();        /* the timer, for what is left */
            c->tries = 0;
        } else if (payload == 0 && c->snd_nxt != c->snd_una && !c->fin_sent
                   && (flags & (TCP_SYN | TCP_FIN)) == 0 && ++c->dupacks == 3) {
            uint32_t flight = c->snd_nxt - c->snd_una;

            c->ssthresh = flight / 2 > 2 * TCP_MSS ? flight / 2 : 2 * TCP_MSS;
            c->cwnd = c->ssthresh;
            c->snd_nxt = c->snd_una;
            c->sent_at = kosmos_ticks();
        }

        c->snd_una = ack;

        if (!seq_ge(c->snd_nxt, ack)) {
            c->snd_nxt = ack;           /* past what was being sent again */
        }

        if (c->state == ST_LAST_ACK && seq_ge(ack, c->snd_nxt)) {
            conn_die(c, NET_OK);
            return;
        }
    }

    c->peer_window = (uint32_t)get_be16(tcp + TCP_WINDOW) << c->snd_scale;

    /*
     * **Data, wherever it falls in the window** (9 November 2026).
     *
     * Each byte goes into the ring at the place it will have when all
     * before it have come: `in_write` plus how far past `rcv_nxt` it is.
     * That is the ring's free space, which only this stack writes and the
     * program does not read until `in_write` passes it - so the ring is the
     * reassembly buffer, and `ahead` only remembers which stretches of it
     * hold bytes. A piece that arrives twice writes the same bytes twice:
     * TCP's byte at a number is that byte, so overlap needs no policy, and
     * a piece before `rcv_nxt` is trimmed to what is new.
     *
     * Every piece is acknowledged once what has arrived is read. In order, that says how far the
     * bytes now run, which may be well past it; out of order, it is the
     * same acknowledgement again, and three of those make the far end send
     * the missing one now rather than at its timer (RFC 5681 4.2).
     *
     * Until 9 November anything but the next byte expected was dropped
     * unacknowledged, which is correct and slow, and is why the window was
     * held to 16 KB (`window_of`).
     */
    if (payload > 0 && c->ring != NULL) {
        uint32_t write = c->ring->in_write;
        uint32_t space = tcp_ring_space(c->ring_bytes, write,
                                        tcp_ring_acquire(&c->ring->in_read));
        uint32_t past = seq - c->rcv_nxt;           /* modulo 2^32 */
        const uint8_t *data = tcp + header;
        uint32_t len = payload;

        if ((int32_t)past < 0) {
            uint32_t old = c->rcv_nxt - seq;

            if (old >= len) {
                len = 0;                            /* all of it had come */
            } else {
                data += old;
                len -= old;
            }
            past = 0;
        }

        if (past >= space) {
            len = 0;                                /* past the window */
        } else if (past + len > space) {
            len = space - past;
        }

        if (len > 0) {
            for (i = 0; i < len; i++) {
                ring_in(c)[(write + past + i) % c->ring_bytes] = data[i];
            }

            if (past == 0) {
                uint32_t run = tcp_reasm_advance(&c->ahead, len);

                tcp_ring_publish(&c->ring->in_write, write + run);
                c->rcv_nxt += run;
                c->sack_latest = c->sack_latest > run ? c->sack_latest - run : 0;
                c->bytes_in += run;
                wake_waiter(c);

                /* Four megabytes in, said once: how many pieces came ahead
                 * of a gap and were kept rather than sent again. */
                if (!c->said_in && c->bytes_in >= 4u * 1024u * 1024u) {
                    struct say_line line;

                    c->said_in = true;
                    say_begin(&line);
                    say_text(&line, "net: 4 MB from ");
                    say_addr(&line, &c->remote);
                    say_text(&line, ", ");
                    say_dec(&line, c->kept_ahead);
                    say_text(&line, " pieces kept that came ahead of a gap; a ring of ");
                    say_dec(&line, c->ring_bytes / 1024u);
                    say_text(&line, " KB, windows shifted ");
                    say_dec(&line, c->rcv_scale);
                    say_text(&line, " here and ");
                    say_dec(&line, c->snd_scale);
                    say_text(&line, " there, ");
                    say_dec(&line, c->advertised / 1024u);
                    say_text(&line, " KB offered last");
                    say_send(net.console, &line);
                }
            } else if (tcp_reasm_add(&c->ahead, past, past + len)) {
                c->kept_ahead++;
                c->sack_latest = past;
            }
        }

        /* In order, one acknowledgement answers two segments, as RFC 9293
         * 3.8.6.3 allows: the second, or the last that has arrived
         * (`owed_send`). Out of order each is said at once. */
        if (!c->owed && len > 0 && past == 0 && c->ahead.count == 0) {
            c->owed = net.owing = true;
        } else {
            (void)tcp_send(c, TCP_ACK_FLAG, c->snd_nxt, NULL, 0);
        }
    }

    /*
     * Their FIN, taken once every byte before it is here - it takes one
     * sequence number too - or that FIN again, its acknowledgement lost,
     * and said again. A FIN that came ahead of a gap is remembered rather
     * than dropped: a download's last segment carries it, so the segment
     * before it lost would otherwise hold the close until the far end's
     * timer sent it all again.
     */
    if ((flags & TCP_FIN) != 0) {
        c->fin_ahead = true;
        c->fin_at = seq + payload;
    }

    if (c->fin_ahead && (c->rcv_nxt == c->fin_at || c->rcv_nxt == c->fin_at + 1)) {
        c->rcv_nxt = c->fin_at + 1;
        c->fin_ahead = false;           /* until it comes again */

        if (c->ring != NULL) {
            tcp_ring_publish(&c->ring->closed, 1);
        }

        if (c->state == ST_OPEN) {
            c->state = ST_CLOSE_WAIT;
        } else if (c->state == ST_FIN_WAIT) {
            c->state = ST_LAST_ACK;
        }

        (void)tcp_send(c, TCP_ACK_FLAG, c->snd_nxt, NULL, 0);
        wake_waiter(c);

        /* This end's FIN was acknowledged before theirs came: it is over. */
        if (c->state == ST_LAST_ACK && c->snd_una == c->snd_nxt) {
            conn_die(c, NET_OK);
            return;
        }
    }

    tcp_pump(c);
}

/*
 * Is there anything for a poller yet?
 *
 * Two questions, because the caller asked two. A connection it wants to
 * *read* is ready when bytes have arrived; one it wants to *write* is ready
 * when there is room for them. A connection that has died or been closed by
 * the far end is ready either way - **closed counts**, and has to: a client
 * waiting for the end of a response would otherwise wait for the deadline
 * instead of being told at once, which is a server that is slow for the one
 * reason it should be quick. And a listener is ready when somebody it has
 * not handed over yet has arrived.
 *
 * Neither question can produce a spin, which is what the single mask was
 * trying to avoid and got wrong. A caller only asks about writing after a
 * write has already failed for want of room, so "there is room" is news.
 * Asking about reading is news by construction.
 *
 * **The set is the caller's region, and read as untrusted**: each entry
 * once, into locals, and `got` the only thing written. A handle that names
 * nothing - closed and given back, or never one - is over, which is what
 * the caller waiting on it needs to hear.
 */
static bool someone_arrived(const struct conn *listener)
{
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        const struct conn *k = conn_slot(i);

        if (!k->handed_over && k->from_listener == (int)listener->slot
            && (k->state == ST_OPEN || k->state == ST_CLOSE_WAIT)) {
            return true;
        }
    }

    return false;
}

static uint32_t poll_ready(struct net_poll_entry *set, uint32_t count, uint32_t process)
{
    uint32_t i, ready = 0;

    for (i = 0; i < count; i++) {
        uint64_t handle = set[i].handle;
        uint32_t want = set[i].want;
        uint32_t got = 0;
        struct conn *c;

        /* A wake: the caller's own word, written by another of its
         * threads (`NET_OP_NUDGE`). Read, never written, here. */
        if ((want & NET_WANT_WAKE) != 0) {
            set[i].got = __atomic_load_n(&set[i].handle, __ATOMIC_ACQUIRE) != 0
                         ? NET_WANT_WAKE : 0;
            ready += set[i].got != 0;
            continue;
        }

        /* An entry that wants nothing is a place held: a caller with
         * nothing to watch, waiting for its deadline and no more. */
        if ((want & (NET_WANT_READ | NET_WANT_WRITE | NET_WANT_ACCEPT)) == 0) {
            set[i].got = 0;
            continue;
        }

        c = conn_of(handle, process);

        if (c == NULL) {
            got = NET_GOT_OVER;
        } else if ((want & NET_WANT_ACCEPT) != 0) {
            if (c->state != ST_LISTEN) {
                got = NET_GOT_OVER;
            } else if (someone_arrived(c)) {
                got = NET_WANT_ACCEPT;
            }
        } else if (c->state == ST_DEAD || c->ring == NULL || c->ring->closed != 0) {
            got = NET_GOT_OVER;
        } else {
            if ((want & NET_WANT_READ) != 0
                && tcp_ring_ready(c->ring->in_write,
                                  tcp_ring_acquire(&c->ring->in_read)) > 0) {
                got |= NET_WANT_READ;
            }

            if ((want & NET_WANT_WRITE) != 0
                && tcp_ring_space(c->ring_bytes,
                                  tcp_ring_acquire(&c->ring->out_write),
                                  c->ring->out_read) > 0) {
                got |= NET_WANT_WRITE;
            }
        }

        set[i].got = got;

        if (got != 0) {
            ready++;
        }
    }

    return ready;
}

/* A poller's set, let go of: unmapped, then the capability, in that order
 * (`conn_free` says why). */
static void poller_release(struct poller *p)
{
    if (p->set != NULL
        && kosmos_share_unmap((unsigned long)(uintptr_t)p->set, p->pages) == 0) {
        (void)kosmos_cap_drop(p->region);
    }

    memset(p, 0, sizeof(*p));
}

static void poller_answer(struct poller *p, uint32_t ready)
{
    struct net_reply reply;

    memset(&reply, 0, sizeof(reply));
    reply.status = NET_OK;
    reply.ready  = ready;

    answer(p->who, &reply);
    poller_release(p);
}

/* Answer every poller that has something, or whose deadline has come. */
static void poll_service(void)
{
    uint64_t now = kosmos_ticks();
    unsigned i;

    for (i = 0; i < table_count(&net.pollers); i++) {
        struct poller *p = poller_at(i);
        uint32_t ready;

        if (!p->used) {
            continue;
        }

        ready = poll_ready(p->set, p->count, p->process);

        if (ready > 0 || now >= p->until) {
            poller_answer(p, ready);
        }
    }
}

/* The earlier of two deadlines, where 0 is none. */
static uint64_t sooner(uint64_t a, uint64_t b)
{
    return b != 0 && (a == 0 || b < a) ? b : a;
}

/*
 * How long the main loop may sleep, in scheduler ticks: until the first
 * deadline a waiting program gave, and LOOP_TICKS at most. Rounded up, so
 * the deadline has passed when the loop wakes, and never 0.
 */
#define LOOP_TICKS 25UL

static unsigned long ticks_until_due(void)
{
    uint64_t now = kosmos_ticks();
    uint64_t due = 0, ticks;
    unsigned i;

    for (i = 0; i < table_count(&net.pollers); i++) {
        const struct poller *p = poller_at(i);

        due = p->used ? sooner(due, p->until) : due;
    }

    for (i = 0; i < conn_count(); i++) {
        const struct conn *c = conn_slot(i);

        due = c->waiter != 0 ? sooner(due, c->wait_until) : due;
        due = c->state == ST_LISTEN && c->accepter != 0
            ? sooner(due, c->accept_until) : due;
    }

    if (due == 0) {
        return LOOP_TICKS;
    }

    if (due <= now) {
        return 1UL;
    }

    ticks = ((due - now) * net.tick_hz + net.hz - 1) / net.hz;
    return ticks < LOOP_TICKS ? (unsigned long)ticks : LOOP_TICKS;
}

/* Everything the card has, decoded. Drained rather than one at a time: a
 * burst arrives together and leaving frames in the ring is leaving the
 * device with fewer buffers than it needs for the next one. */
/*
 * **The loop's queue**: packets this machine sent to itself, waiting for
 * `drain`. Fixed, as a card's ring is, and full is a wire that lost one -
 * counted, and TCP sends it again. Sixty-four is two full windows of
 * a 64 KB ring in 1460-byte segments, more than one connection's burst.
 */
#define LOOP_SLOTS  64u

static struct {
    uint32_t put, taken;            /* counted up; the slot is modulo */
    uint16_t length[LOOP_SLOTS];
    uint8_t  packet[LOOP_SLOTS][NET_FRAME_MAX];
    uint64_t delivered, dropped;
} loop;

static void loop_put(const uint8_t *packet, unsigned length)
{
    if (length > NET_FRAME_MAX || loop.put - loop.taken >= LOOP_SLOTS) {
        loop.dropped++;
        return;
    }

    memcpy(loop.packet[loop.put % LOOP_SLOTS], packet, length);
    loop.length[loop.put % LOOP_SLOTS] = (uint16_t)length;
    loop.put++;
}

/*
 * Every looped packet, each taken out of its slot before it is handled, so
 * what handling it sends - a SYN's SYN-ACK - is queued behind it and
 * delivered in the same pass. Bounded, so that two ends that answered each
 * other for ever could not hold the stack here: what is left is the next
 * pass's, and the loop below comes round in a twenty-fifth of a second.
 */
static void loop_drain(void)
{
    static uint8_t packet[NET_FRAME_MAX];
    unsigned budget = 16u * LOOP_SLOTS;

    while (loop.taken != loop.put && budget-- > 0) {
        unsigned length = loop.length[loop.taken % LOOP_SLOTS];

        memcpy(packet, loop.packet[loop.taken % LOOP_SLOTS], length);
        loop.taken++;
        loop.delivered++;
        ip_receive(packet, length, VIA_LOOP);
    }
}

static void drain_frames(void)
{
    loop_drain();

    for (;;) {
        long got;
        uint16_t type;

        if (wire.attached) {
            uint32_t read = wire.ring->in_read;
            uint32_t write = eth_ring_acquire(&wire.ring->in_write);
            uint32_t bytes;

            if (eth_ring_ready(write, read) == 0) {
                return;
            }

            bytes = wire.ring->in_length[read % ETH_RING_SLOTS];

            if (bytes > ETH_RING_SLOT || bytes > sizeof(net.frame)) {
                bytes = 0;              /* a length the driver got wrong */
            }

            memcpy(net.frame, eth_ring_in(wire.ring, read), bytes);
            eth_ring_publish(&wire.ring->in_read, read + 1u);
            got = (long)bytes;

            if (bytes != 0 && wire.at[wire.active].silent) {
                probe_hears((unsigned)wire.active, net.frame, bytes);
            }
        } else {
            got = kosmos_net_recv(net.frame, sizeof(net.frame));

            /* The kernel's card turned off: what arrives is let go. */
            if (got >= (long)ETH_HEADER && (net.off & OFF_WIRED) != 0) {
                continue;
            }
        }

        if (got < (long)ETH_HEADER) {
            if (wire.attached) {
                continue;               /* a bad slot, not an empty ring */
            }

            return;
        }

        counted.frames_in++;
        counted.bytes_in += (uint64_t)got;
        type = get_be16(net.frame + ETH_TYPE);

        if (type == ETHERTYPE_ARP) {
            arp_receive(net.frame + ETH_HEADER,
                        (unsigned)got - ETH_HEADER);
        } else if (type == ETHERTYPE_IP) {
            ip_receive(net.frame + ETH_HEADER, (unsigned)got - ETH_HEADER, VIA_ETH);
        }
    }
}

/* The acknowledgements still owed once everything that arrived is read. */
static void owed_send(void)
{
    unsigned i;

    if (!net.owing) {
        return;
    }
    net.owing = false;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->owed) {
            (void)tcp_send(c, TCP_ACK_FLAG, c->snd_nxt, NULL, 0);
        }
    }
}

static void drain(void)
{
    drain_frames();
    owed_send();
}

/*------------------------------------------------------------------------
 * The protocol.
 *----------------------------------------------------------------------*/

/*
 * Whether this machine is still asking DHCP for its address.
 *
 * **A connection or a name asked for then waits for the address** rather
 * than being refused with "no route". A machine asks for its lease as it
 * boots, and whatever a person opens first - the browser, most often -
 * raced it: on x86 under TCG the browser lost about one boot in three and
 * showed "could not connect: 3" for a page it would have had a second
 * later. Each program could wait for the lease itself, and each would have
 * to know to; held here, every one of them is right without knowing.
 *
 * Bounded as everything parked here is: a connection by its own five turns,
 * about thirty seconds, and a name by its caller's wait or thirty seconds.
 * An address given by hand, or none asked for, is refused at once as before.
 */
static bool still_asking(void)
{
    return net.has_card && !net.configured
        && net.addressed_by == NET_ADDRESS_ASKING;
}

/*
 * From the loop: whatever was held for an address, sent once there is one.
 *
 * Not at the moment the lease arrives, because a send needs the router's
 * MAC and the question for it goes out in the same breath as the lease is
 * taken - so the first try would fail. Each pass tries what is held and
 * keeps what did not go, which is DHCP's own "not sent is not asked"; the
 * deadlines in `expire` end whatever never goes.
 */
static void release_held(void)
{
    unsigned i;

    if (!net.configured) {
        return;
    }

    for (i = 0; i < table_count(&net.asking); i++) {
        struct asking *a = asking_at(i);

        if (!a->used || !a->held) {
            continue;
        }

        if (dns_server()->byte[0] == 0) {   /* a lease that named no resolver */
            a->used = a->held = false;
            fail(a->who, NET_ERR_NO_RESOLVER);
        } else if (dns_ask((const char *)a->name, a->length, a->id)) {
            a->held = false;
            a->asked_at = kosmos_ticks();
        }
    }

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        /* Twenty times a second at most: each try that cannot go asks
         * ARP again, and a pass follows every frame. */
        if (c->held && c->state == ST_SYN_SENT
            && kosmos_ticks() - c->tried_at >= net.hz / 20u
            && (c->tried_at = kosmos_ticks(), tcp_send(c, TCP_SYN, c->snd_una, NULL, 0))) {
            c->held    = false;
            c->tries   = 0;             /* its whole budget, from now */
            c->sent_at = kosmos_ticks();
        }
    }
}

/*
 * A name, asked about on the caller's behalf.
 *
 * Parks them the way `accept` does: the sender is kept and answered when
 * the resolver replies or the deadline passes. Nothing here blocks, so a
 * program resolving does not stop another reading a file.
 */
static void resolve(const struct net_request *req, uint64_t sender)
{
    struct asking *a;
    uint16_t id;

    if (!net.has_card) {
        fail(sender, NET_ERR_NO_CARD);
        return;
    }

    if (req->length == 0 || req->length > NET_PAYLOAD_MAX) {
        fail(sender, NET_ERR_BAD_ADDRESS);
        return;
    }

    /* Which resolver to ask is part of the lease, so a name asked for
     * before it arrives waits for it rather than hearing there is none. */
    if (dns_server()->byte[0] == 0 && !still_asking()) {
        fail(sender, NET_ERR_NO_RESOLVER);
        return;
    }

    a = asking_free();

    if (a == NULL) {
        fail(sender, NET_ERR_FULL);
        return;
    }

    if (!net.configured) {
        a->used   = true;
        a->held   = true;
        a->who    = sender;
        a->id     = ++net.dns_id;
        a->length = (uint16_t)req->length;
        memcpy(a->name, req->payload, req->length);
        a->until  = kosmos_ticks() + (req->wait_ticks
                                      ? in_counter(req->wait_ticks)
                                      : net.hz * 30u);
        return;
    }

    /* Not random, and it does not need to be: this asks one resolver on a
     * link nobody else is on, and the id is here to match an answer to a
     * question rather than to defend against a forged one. A stack on a
     * real network would want a random id and a random source port. */
    id = ++net.dns_id;

    if (!dns_ask((const char *)req->payload, req->length, id)) {
        fail(sender, NET_ERR_NO_ROUTE);
        return;
    }

    a->used  = true;
    a->who   = sender;
    a->id    = id;
    a->asked_at = kosmos_ticks();
    a->length = (uint16_t)req->length;
    memcpy(a->name, req->payload, req->length);
    a->until = req->wait_ticks
             ? kosmos_ticks() + in_counter(req->wait_ticks)
             : 0;
}

/* An address given by hand - by `.network`, through init's shell, or by
 * what a stack before this one was given. */
static void configure_given(const struct net_addr *address, const struct net_addr *netmask,
                            const struct net_addr *gateway, const struct net_addr *dns)
{
    net.dhcp.on    = false;         /* an address by hand ends asking */
    net.addressed_by = NET_ADDRESS_GIVEN;
    net.address    = *address;
    net.netmask    = *netmask;
    net.gateway    = *gateway;
    net.dns        = *dns;
    net.configured = true;

    /*
     * And ask for the gateway straight away, rather than waiting for
     * the first packet to fail.
     *
     * Almost every first packet goes through the router, so without
     * this the first `ping` always reports one lost - which reads as a
     * flaky network rather than as a cache that had not been filled.
     */
    (void)arp_ask(&net.gateway);

    /*
     * And the resolver, for exactly the same reason and it was missed.
     *
     * `send_ip` fails rather than queueing when it has no MAC for an
     * address, so the *first* datagram to the resolver was always lost:
     * the first name anybody looked up failed with "no route" and the
     * second worked. That reads as a flaky network rather than as a
     * cache nobody had filled, which is the sentence above this about
     * the gateway, one address later.
     *
     * Not conditional on the resolver being on this subnet: `arp_ask`
     * for something the router owns is answered by the router, and one
     * frame that goes nowhere is cheaper than the question.
     */
    if (net.dns.byte[0] != 0) {
        (void)arp_ask(&net.dns);
    }
}

/* The page init keeps for the stack (`struct net_kept`), or NULL. */
static struct net_kept *net_kept;

/* How the address was had, kept for a stack started after this one. */
static void kept_how(uint32_t how)
{
    if (net_kept == NULL) {
        return;
    }

    net_kept->how = how;

    if (how == NET_KEPT_GIVEN) {
        memcpy(net_kept->address, net.address.byte, 4);
        memcpy(net_kept->netmask, net.netmask.byte, 4);
        memcpy(net_kept->gateway, net.gateway.byte, 4);
        memcpy(net_kept->dns, net.dns.byte, 4);
    }
}

/*------------------------------------------------------------------------
 * Each interface's own settings, and the cable turned off
 * (`NET_OP_IFCONFIG`, `NET_OP_LINK`).
 *----------------------------------------------------------------------*/

/* The interface frames go through: the kernel's card is a cable; a
 * driver's wire is a cable unless it said it is a radio. */
static unsigned iface_now(void)
{
    if (wire.count == 0) {
        return net.has_card && (net.off & OFF_WIRED) == 0 ? NET_IFACE_WIRED
                                                          : NET_IFACE_NONE;
    }

    if (wire.active < 0) {
        return NET_IFACE_NONE;
    }

    return wire.at[wire.active].radio ? NET_IFACE_RADIO : NET_IFACE_WIRED;
}

/*
 * The settings kept for the network called `name`, or NULL. With `make`, a
 * free entry for it when there are none, or NULL when the table is full.
 */
static struct net_named *named_find(const uint8_t *name, uint32_t length, bool make)
{
    struct net_named *free_one = NULL;
    unsigned i;

    for (i = 0; i < table_count(&net.named); i++) {
        struct net_named *n = table_at(&net.named, i);

        if (n->length == length && memcmp(n->name, name, length) == 0) {
            return n;
        }

        if (n->length == 0 && free_one == NULL) {
            free_one = n;
        }
    }

    if (!make) {
        return NULL;
    }

    if (free_one == NULL && table_grow(&net.named)) {
        free_one = table_at(&net.named, table_count(&net.named) - net.named.per);
    }

    if (free_one != NULL) {
        memset(free_one, 0, sizeof(*free_one));
        free_one->length = length;
        memcpy(free_one->name, name, length);
    }

    return free_one;
}

/*
 * The name of the network the radio in use is joined to, from its ring,
 * into `name`. Returns its length, 0 when it is joined to nothing.
 */
static uint32_t network_read(uint8_t *name)
{
    const struct eth_ring *r = wire.ring;
    uint32_t length, i;

    if (iface_now() != NET_IFACE_RADIO || r == NULL || r->link != ETH_LINK_UP) {
        return 0;
    }

    length = r->network_length;

    if (length > NET_NETWORK_MAX) {
        return 0;
    }

    for (i = 0; i < length; i++) {
        name[i] = r->network[i];
    }

    return length;
}

/* The settings of the interface `iface`, or NULL when nothing was said:
 * for the radio, its network's own before the radio's. */
static const struct net_ifconf *iface_conf(unsigned iface)
{
    if (iface == NET_IFACE_RADIO && net.network_length > 0) {
        const struct net_named *n = named_find(net.network, net.network_length, false);

        if (n != NULL) {
            return &n->conf;
        }
    }

    if (iface < 1u || iface > NET_IFACES || (net.conf[iface - 1u].flags & NET_IF_SET) == 0) {
        return NULL;
    }

    return &net.conf[iface - 1u];
}

static const char *iface_name(unsigned iface)
{
    return iface == NET_IFACE_WIRED ? "the cable" : iface == NET_IFACE_RADIO ? "the radio" : "nothing";
}

/*
 * **What the interface's own settings say over what the network said**:
 * its router and its DNS servers, when it has its own - with a lease, as
 * with an address given. The first DNS server is the one asked.
 */
static void iface_own(void)
{
    const struct net_ifconf *c = iface_conf(iface_now());

    if (net.addressed_by != NET_ADDRESS_LEASED) {
        return;
    }

    net.gateway = net.dhcp.router;
    net.dns = net.dhcp.dns;

    if (c != NULL && (c->flags & NET_IF_OWN_GATEWAY) != 0) {
        memcpy(net.gateway.byte, c->gateway, 4);
    }

    if (c != NULL && (c->flags & NET_IF_OWN_DNS) != 0 && c->dns_count > 0) {
        memcpy(net.dns.byte, c->dns[0], 4);
    }
}

/* No address, on no interface: what nothing carrying anything means. */
static void address_forget(void)
{
    memset(&net.address, 0, sizeof(net.address));
    memset(&net.netmask, 0, sizeof(net.netmask));
    memset(&net.gateway, 0, sizeof(net.gateway));
    memset(&net.dns, 0, sizeof(net.dns));
    memset(net.arp, 0, sizeof(net.arp));
    net.fw.router_known = false;
    net.configured = false;
    net.addressed_by = NET_ADDRESS_NONE;
}

/*
 * **The settings of the interface in use, applied**: when the interface
 * frames go through changes, when its settings change, and when the cable
 * is turned off or on. None in use: the address forgotten and DHCP
 * stopped. An interface with nothing said for it asks DHCP, which is what
 * every network this machine joins expects. An address from the boot
 * (`opt/kosmos/net_address`) stands whatever is said.
 */
static void iface_apply(void)
{
    unsigned now = iface_now();
    const struct net_ifconf *c;
    struct say_line line;
    uint8_t name[NET_NETWORK_MAX];
    uint32_t length = network_read(name);

    if (length > 0) {
        memcpy(net.network, name, length);
        net.network_length = length;
    }

    c = iface_conf(now);
    net.iface = now;

    if (net.fixed || !net.told) {
        return;
    }

    say_begin(&line);
    say_text(&line, "net: ");

    if (now == NET_IFACE_NONE) {
        address_forget();
        net.dhcp.on = false;
        say_text(&line, "no interface has a link; dropped the address");
        say_send(net.console, &line);
        return;
    }

    if (c != NULL && (c->flags & NET_IF_MANUAL) != 0) {
        struct net_addr address, netmask, gateway, dns;

        memcpy(address.byte, c->address, 4);
        memcpy(netmask.byte, c->netmask, 4);
        memcpy(gateway.byte, c->gateway, 4);
        memset(&dns, 0, sizeof(dns));

        if ((c->flags & NET_IF_OWN_DNS) != 0 && c->dns_count > 0) {
            memcpy(dns.byte, c->dns[0], 4);
        }

        memset(net.arp, 0, sizeof(net.arp));
        configure_given(&address, &netmask, &gateway, &dns);
        say_text(&line, iface_name(now));
        say_text(&line, "'s address by hand: ");
        say_addr(&line, &net.address);
        say_text(&line, ", router ");
        say_addr(&line, &net.gateway);
        say_text(&line, ", DNS ");
        say_addr(&line, &net.dns);
        say_send(net.console, &line);
        return;
    }

    address_forget();
    dhcp_start();
    say_text(&line, iface_name(now));
    say_text(&line, "'s address by DHCP; asking");
    say_send(net.console, &line);
}

/*
 * **A join, followed**: when the radio in use joins a network other than
 * the one last applied, that network's settings are applied. A join to the
 * same name after a drop asks DHCP again, since another router may answer
 * for that name now; the address stays in use until the answer comes.
 */
static void network_follow(void)
{
    uint8_t name[NET_NETWORK_MAX];
    uint32_t length = network_read(name);

    if (length == 0) {
        net.network_dropped = net.network_length > 0;
    } else if (length != net.network_length || memcmp(name, net.network, length) != 0) {
        net.network_dropped = false;
        iface_apply();
    } else if (net.network_dropped) {
        net.network_dropped = false;
        if (net.dhcp.on) {
            struct say_line line;

            say_begin(&line);
            say_text(&line, "net: the radio joined its network again; asking DHCP");
            say_send(net.console, &line);
            dhcp_start();
        }
    }
}

/*
 * **The cable's link, as its driver said it** (`ethring.h`): the cable in
 * use, else the first cable held. The kernel's card says nothing of it.
 */
static void wired_said(struct net_reply *r)
{
    int at = -1;
    unsigned i;

    for (i = 0; i < wire.count; i++) {
        if (wire.at[i].attached && !wire.at[i].radio && (at < 0 || (int)i == wire.active)) {
            at = (int)i;
        }
    }

    if (at < 0) {
        r->wired_link = wire.count == 0 && net.has_card ? NET_WIRED_UNSAID : NET_WIRED_NONE;
        return;
    }

    {
        const struct eth_ring *ring = wire.at[at].ring;
        uint32_t link = ring->link, duplex = ring->link_duplex;

        r->wired_link = link == ETH_LINK_UP ? NET_WIRED_UP
                      : link == ETH_LINK_DOWN ? NET_WIRED_DOWN : NET_WIRED_UNSAID;
        r->wired_mbps = link == ETH_LINK_DOWN ? 0u : ring->link_mbps;
        r->wired_duplex = duplex == ETH_DUPLEX_FULL ? NET_DUPLEX_FULL
                        : duplex == ETH_DUPLEX_HALF ? NET_DUPLEX_HALF : NET_DUPLEX_UNSAID;
    }
}

/* `NET_OP_ADAPTERS`: each one in the order they are used. */
static void adapters_said(struct net_reply *r)
{
    struct net_adapters all;
    unsigned order[WIRES_MAX];
    unsigned i;

    memset(&all, 0, sizeof(all));
    memcpy(all.order, wire_kinds, sizeof(all.order));

    /* The kernel's card, which says nothing of its link. */
    if (wire.count == 0 && net.has_card) {
        struct net_adapter *a = &all.at[all.count++];

        a->kind = NET_ADAPTER_BUILT_IN;
        a->link = NET_WIRED_UNSAID;
        a->state = (net.off & OFF_WIRED) != 0 ? NET_ADAPTER_OFF : NET_ADAPTER_IN_USE;
        memcpy(a->mac, net.mac, sizeof(a->mac));
    }

    wire_sort(order);

    for (i = 0; i < wire.count; i++) {
        const struct wire_at *w = &wire.at[order[i]];
        struct net_adapter *a = &all.at[all.count];
        uint32_t link;

        if (w->kind == 0) {
            continue;                   /* no adapter there yet */
        }

        link = w->attached ? w->ring->link : ETH_LINK_DOWN;
        a->kind = w->kind;
        a->link = link == ETH_LINK_UP ? NET_WIRED_UP
                : link == ETH_LINK_DOWN ? NET_WIRED_DOWN : NET_WIRED_UNSAID;
        a->mbps = link == ETH_LINK_DOWN ? 0u : w->ring->link_mbps;
        a->state = wire_off(order[i]) ? NET_ADAPTER_OFF
                 : (int)order[i] == wire.active && link != ETH_LINK_DOWN ? NET_ADAPTER_IN_USE : 0u;

        if (!w->attached) {
            a->state |= NET_ADAPTER_GONE;
        }

        if (w->silent) {
            a->state |= NET_ADAPTER_SILENT;
        }

        if (w->changed_at != 0) {
            a->state |= NET_ADAPTER_CHANGED;
            a->changed_seconds = (uint32_t)((kosmos_ticks() - w->changed_at) / net.hz);
        }

        memcpy(a->mac, w->mac, sizeof(a->mac));
        all.count++;
    }

    memcpy(r->payload, &all, sizeof(all));
    r->length = sizeof(all);
}

/* Kept for a stack started after this one. */
static void iface_keep(void)
{
    if (net_kept != NULL) {
        unsigned i, kept = 0;

        net_kept->off = net.off;
        memcpy(net_kept->order, wire_kinds, sizeof(net_kept->order));
        memcpy(net_kept->conf, net.conf, sizeof(net_kept->conf));

        for (i = 0; i < table_count(&net.named) && kept < NET_KEPT_NAMED; i++) {
            const struct net_named *n = table_at(&net.named, i);

            if (n->length > 0) {
                net_kept->network[kept++] = *n;
            }
        }

        net_kept->named = kept;
    }
}

/*
 * Settings from a request's addresses and `dns_bytes` of DNS servers at
 * `dns`, checked, into `c`. Returns NET_OK, or why they were refused.
 */
static uint32_t conf_take(const struct net_request *req, const uint8_t *dns,
                          uint32_t dns_bytes, struct net_ifconf *c)
{
    static const uint8_t none[4] = { 0, 0, 0, 0 };

    if ((req->flags & ~(NET_IF_ALL | NET_IF_NAMED)) != 0
        || dns_bytes > NET_DNS_MAX * 4u || dns_bytes % 4u != 0) {
        return NET_ERR_BAD_OP;
    }

    memset(c, 0, sizeof(*c));

    if ((req->flags & NET_IF_SET) == 0) {
        return NET_OK;
    }

    c->flags = req->flags & NET_IF_ALL;
    memcpy(c->address, req->address.byte, 4);
    memcpy(c->netmask, req->netmask.byte, 4);
    memcpy(c->gateway, req->gateway.byte, 4);
    c->dns_count = dns_bytes / 4u;
    memcpy(c->dns, dns, dns_bytes);

    /* An address by hand is an address and a mask; a router of their own,
     * or DNS servers of their own, are at least one. */
    if (((c->flags & NET_IF_MANUAL) != 0
         && (memcmp(c->address, none, 4) == 0 || memcmp(c->netmask, none, 4) == 0))
        || ((c->flags & NET_IF_OWN_GATEWAY) != 0 && memcmp(c->gateway, none, 4) == 0)
        || ((c->flags & NET_IF_OWN_DNS) != 0 && c->dns_count == 0)) {
        return NET_ERR_BAD_ADDRESS;
    }

    return NET_OK;
}

/*
 * `NET_OP_IFCONFIG` with `NET_IF_NAMED`: a Wi-Fi network's settings, kept
 * by its name, and applied now if the radio in use is joined to it.
 */
static uint32_t network_config(const struct net_request *req)
{
    struct net_ifconf c;
    struct net_named *n;
    uint32_t length = 0, status;
    bool set, was_auto;

    if (req->handle != NET_IFACE_RADIO || req->length < NET_NETWORK_MAX) {
        return NET_ERR_BAD_OP;
    }

    while (length < NET_NETWORK_MAX && req->payload[length] != 0) {
        length++;
    }

    status = length == 0 ? NET_ERR_BAD_OP
           : conf_take(req, req->payload + NET_NETWORK_MAX, req->length - NET_NETWORK_MAX, &c);

    if (status != NET_OK) {
        return status;
    }

    set = (c.flags & NET_IF_SET) != 0;
    n = named_find(req->payload, length, set);

    if (n == NULL) {
        return set ? NET_ERR_FULL : NET_OK;
    }

    was_auto = (n->conf.flags & NET_IF_MANUAL) == 0;
    n->conf = c;

    if (!set) {
        n->length = 0;
    }

    iface_keep();

    if (iface_now() == NET_IFACE_RADIO && net.network_length == length
        && memcmp(net.network, req->payload, length) == 0) {
        if (was_auto && (c.flags & NET_IF_MANUAL) == 0 && net.dhcp.on) {
            iface_own();
        } else {
            iface_apply();
        }
    }

    return NET_OK;
}

/* `NET_OP_IFCONFIG`: an interface's settings, checked and taken. */
static uint32_t iface_config(const struct net_request *req)
{
    struct net_ifconf c;
    uint32_t status;

    if (req->handle < 1u || req->handle > NET_IFACES) {
        return NET_ERR_BAD_OP;
    }

    if ((req->flags & NET_IF_NAMED) != 0) {
        return network_config(req);
    }

    status = conf_take(req, req->payload, req->length, &c);

    if (status != NET_OK) {
        return status;
    }

    {
        bool was_auto = (net.conf[req->handle - 1u].flags & NET_IF_MANUAL) == 0;
        bool first = !net.told;
        bool again = !(was_auto && (c.flags & NET_IF_MANUAL) == 0 && net.told && net.dhcp.on);

        net.conf[req->handle - 1u] = c;
        net.told = true;
        iface_keep();

        /*
         * DHCP before and after: the lease stands, and only its router and
         * DNS servers are chosen again. Otherwise applied whole. And the
         * first settings the stack is told - init's, at boot - apply to
         * whatever it is using, whichever interface they name: a radio
         * held before init spoke is otherwise never asked through, since
         * holding it applied nothing while nothing had been said.
         */
        if (first) {
            iface_apply();
        } else if (iface_now() == req->handle) {
            if (again) {
                iface_apply();
            } else {
                iface_own();
            }
        }
    }

    return NET_OK;
}

/* `NET_OP_LINK`: the cable off or on. The radio is `wifid`'s to turn. */
static uint32_t iface_link(const struct net_request *req)
{
    bool off = (req->flags & NET_LINK_ON) == 0;
    struct say_line line;

    if (req->handle != NET_IFACE_WIRED || (req->flags & ~NET_LINK_ON) != 0) {
        return NET_ERR_BAD_OP;
    }

    if (off == ((net.off & OFF_WIRED) != 0)) {
        return NET_OK;
    }

    net.off = off ? (net.off | OFF_WIRED) : (net.off & ~OFF_WIRED);
    iface_keep();

    say_begin(&line);
    say_text(&line, off ? "net: the cable turned off" : "net: the cable turned on");
    say_send(net.console, &line);

    /* A wire chosen again - which applies the settings when it moves - and
     * the rest here: the kernel's card, and no wire left at all. */
    if (wire.count > 0) {
        wire_choose();
    }

    if (iface_now() != net.iface) {
        iface_apply();
    }

    return NET_OK;
}

/*
 * The connections the rules no longer allow, ended: those others made to a
 * program here, and all of them when everything is disconnected. A network
 * that cannot be told yet ends none, or a cable unplugged for a moment would.
 */
static void fw_sweep(void)
{
    unsigned i;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);
        struct fw_network n;

        if (c->state == ST_FREE || c->state == ST_DEAD || c->state == ST_LISTEN
            || c->state == ST_UDP || c->state == ST_TUN || c->via == VIA_LOOP) {
            continue;
        }

        network_at(c->via, &n);

        if (!cut() && (!c->inbound || n.kind == FW_NET_NONE
                       || stopped_by(c->owner, &c->remote, c->via) == FW_YES)) {
            continue;
        }

        if (c->state == ST_SYN_RCVD) {
            conn_free(c);
        } else {
            conn_die(c, NET_ERR_CLOSED);
        }
    }
}

/* What was last printed of the network this machine is on. */
#define FW_HERE_NONE   0u
#define FW_HERE_HOME   1u
#define FW_HERE_PUBLIC 2u

/*
 * Once a second, and when the rules or the router change: the router asked
 * who it is while that is not known, and the connections held to the rules
 * when the network turned out to be another one.
 */
static void fw_look(void)
{
    uint64_t now = kosmos_ticks();
    struct fw_network n;
    uint32_t here;

    if (net.fw.looked_at != 0 && now - net.fw.looked_at < net.hz) {
        return;
    }

    net.fw.looked_at = now;
    network_at(VIA_ETH, &n);

    if (net.configured && n.kind == FW_NET_NONE) {
        (void)arp_ask(&net.gateway);
    }

    here = n.kind == FW_NET_NONE || !net.fw.ruled ? FW_HERE_NONE
           : fw_home(rules(), &n) ? FW_HERE_HOME : FW_HERE_PUBLIC;

    if (here != net.fw.said && here != FW_HERE_NONE) {
        struct say_line line;

        say_begin(&line);
        say_text(&line, here == FW_HERE_HOME
                 ? "net: a Home network; the services turned on answer"
                 : "net: a Public network; nobody can connect to this machine");
        say_send(net.console, &line);
        net.fw.said = here;
        fw_sweep();
    }
}

/* The rules in `cap`, taken in place of the ones before. */
static uint32_t fw_take(long cap)
{
    long pages = kosmos_mem_size(cap);
    long at = pages > 0 ? kosmos_mem_map(cap) : -1;
    struct fw_table table;

    if (at < 0 || !fw_open(&table, (const void *)(uintptr_t)at, (uint64_t)pages * 4096u)) {
        if (at >= 0) {
            (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
        }
        (void)kosmos_cap_drop(cap);
        return NET_ERR_BAD_ADDRESS;
    }

    if (net.fw.ruled) {
        (void)kosmos_share_unmap((unsigned long)net.fw.at, (unsigned long)net.fw.pages);
        (void)kosmos_cap_drop(net.fw.region);
    }

    net.fw.region = cap;
    net.fw.at = at;
    net.fw.pages = pages;
    net.fw.table = table;
    net.fw.ruled = true;
    net.fw.looked_at = 0;
    fw_sweep();
    return NET_OK;
}

/* What the stack knows, written into `cap`: as many rows as it has room for. */
static uint32_t fw_tell(long cap)
{
    long pages = kosmos_mem_size(cap);
    long at = pages > 0 ? kosmos_mem_map(cap) : -1;
    struct fw_seen *seen = (struct fw_seen *)(uintptr_t)at;
    struct fw_listener *l;
    struct fw_stop *s;
    uint8_t *end;
    uint64_t now = kosmos_ticks();
    unsigned i;

    if (at < 0) {
        (void)kosmos_cap_drop(cap);
        return NET_ERR_BAD_ADDRESS;
    }

    end = (uint8_t *)seen + (uint64_t)pages * 4096u;
    memset(seen, 0, sizeof(*seen));
    seen->ruled = net.fw.ruled;
    seen->home = home_at(VIA_ETH);
    seen->vpn_home = home_at(VIA_TUN);
    network_at(VIA_ETH, &seen->here);
    network_at(VIA_TUN, &seen->vpn);
    l = (struct fw_listener *)(void *)(seen + 1);

    for (i = 0; i < conn_count() && (uint8_t *)(l + 1) <= end; i++) {
        const struct conn *c = conn_slot(i);

        if ((c->state != ST_LISTEN && c->state != ST_UDP) || kosmos_process_ended(c->process)) {
            continue;
        }

        memcpy(l->file, c->owner, sizeof(l->file));
        l->port = c->local_port;
        l->datagrams = c->state == ST_UDP;
        l++;
        seen->listeners++;
    }

    s = (struct fw_stop *)(void *)l;

    for (i = 0; i < FW_STOPS && (uint8_t *)(s + 1) <= end; i++) {
        if (stops.row[i].at != 0) {
            *s = stops.row[i].s;
            s->ago_s = (uint32_t)((now - stops.row[i].at) / net.hz);
            s->fresh = s->count - stops.row[i].told;
            stops.row[i].told = s->count;
            s++;
            seen->stops++;
        }
    }

    (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
    (void)kosmos_cap_drop(cap);
    return NET_OK;
}

static void serve(const struct message *msg, uint64_t sender)
{
    struct net_request req;
    struct net_reply reply;
    long cap = msg->cap_plus_one ? (long)msg->cap_plus_one - 1 : -1;

    if (msg->length < sizeof(req)) {
        if (cap >= 0) {
            (void)kosmos_cap_drop(cap);
        }

        fail(sender, NET_ERR_BAD_OP);
        return;
    }

    memcpy(&req, msg->data, sizeof(req));
    memset(&reply, 0, sizeof(reply));

    /*
     * **A capability comes only with a poll or a count** - the region its
     * list or its answer goes in - and one
     * sent with anything else is let go of at once rather than kept: this
     * process's table would otherwise fill with whatever callers sent.
     */
    if (cap >= 0 && req.op != NET_OP_POLL && req.op != NET_OP_STATS && req.op != NET_OP_TUN
        && req.op != NET_OP_FW_RULES && req.op != NET_OP_FW_SEEN) {
        (void)kosmos_cap_drop(cap);
        cap = -1;
    }

    /* The tunnel's operations through its door alone; everything else
     * through either. */
    {
        bool door = through_tun = net.tun.token != 0 && msg->tag == net.tun.token;
        struct conn *named = (req.op == NET_OP_CLOSE) ? conn_at(req.handle) : NULL;

        if (!door && (req.op == NET_OP_TUN || req.op == NET_OP_TUN_STATE
                      || req.op == NET_OP_TUN_HOLD
                      || (named != NULL && named->state == ST_TUN))) {
            if (cap >= 0) {
                (void)kosmos_cap_drop(cap);
            }

            fail(sender, NET_ERR_REFUSED);
            return;
        }
    }

    if ((req.op == NET_OP_FW_RULES || req.op == NET_OP_FW_SEEN)
        && (net.fw.token == 0 || msg->tag != net.fw.token || cap < 0)) {
        if (cap >= 0) {
            (void)kosmos_cap_drop(cap);
        }

        fail(sender, NET_ERR_REFUSED);
        return;
    }

    switch (req.op) {
    case NET_OP_FW_RULES:
        reply.status = fw_take(cap);
        answer(sender, &reply);
        return;

    case NET_OP_FW_SEEN:
        reply.status = fw_tell(cap);
        answer(sender, &reply);
        return;

    case NET_OP_INFO:
        reply.status   = NET_OK;
        reply.has_card = net.has_card ? 1u : 0u;
        reply.dns      = net.dns;
        reply.mtu      = net.mtu;
        reply.address  = net.address;
        reply.netmask  = net.netmask;
        reply.gateway  = net.gateway;
        memcpy(reply.mac, net.mac, sizeof(reply.mac));
        reply.addressed_by  = net.addressed_by;
        reply.lease_seconds = net.addressed_by == NET_ADDRESS_LEASED
                              ? net.dhcp.lease : 0;
        reply.lease_from    = net.dhcp.server;
        reply.iface         = iface_now();
        reply.off           = net.off;
        wired_said(&reply);
        memcpy(reply.conf, net.conf, sizeof(reply.conf));

        if (net.addressed_by == NET_ADDRESS_LEASED) {
            uint64_t now = kosmos_ticks();

            reply.lease_left_seconds = now < net.dhcp.ends_at
                                       ? (uint32_t)((net.dhcp.ends_at - now) / net.hz) : 0u;
        }

        answer(sender, &reply);
        return;

    case NET_OP_LINK:
        reply.status = iface_link(&req);
        answer(sender, &reply);
        return;

    case NET_OP_ADAPTERS:
        adapters_said(&reply);
        answer(sender, &reply);
        return;

    case NET_OP_ORDER:
        reply.status = NET_ERR_BAD_OP;

        if (wire_order_set(req.payload, req.length)) {
            iface_keep();
            wire_choose();
            reply.status = NET_OK;
        }

        answer(sender, &reply);
        return;

    case NET_OP_IFCONFIG:
        reply.status = iface_config(&req);
        answer(sender, &reply);
        return;

    case NET_OP_DHCP:
        /* Not over an address the machine was booted with. Asked again
         * with a lease held, this is Renew Lease: the address is kept
         * while the network is asked. */
        if (!net.fixed) {
            dhcp_start();
            kept_how(NET_KEPT_DHCP);
        }

        net.told = true;

        reply.status = NET_OK;
        answer(sender, &reply);
        return;

    case NET_OP_CONFIG:
        configure_given(&req.address, &req.netmask, &req.gateway, &req.dns);
        kept_how(NET_KEPT_GIVEN);
        net.told = true;
        reply.status = NET_OK;
        answer(sender, &reply);
        return;

    case NET_OP_PING: {
        uint8_t echo[ICMP_HEADER + NET_PAYLOAD_MAX];
        struct pending *p = NULL;
        unsigned length;

        if (!net.has_card) {
            fail(sender, NET_ERR_NO_CARD);
            return;
        }

        if (!net.configured) {
            fail(sender, NET_ERR_NO_ROUTE);
            return;
        }

        p = claim_used(&net.pending);

        if (p == NULL) {
            fail(sender, NET_ERR_FULL);
            return;
        }

        length = req.length;

        if (length > NET_PAYLOAD_MAX) {
            length = NET_PAYLOAD_MAX;
        }

        memset(echo, 0, ICMP_HEADER);
        echo[ICMP_TYPE] = ICMP_ECHO_REQUEST;
        echo[ICMP_CODE] = 0;
        put_be16(echo + ICMP_ID, net.next_id);
        put_be16(echo + ICMP_SEQ, (uint16_t)req.seq);
        memcpy(echo + ICMP_HEADER, req.payload, length);

        /* Over the whole message, header and payload, with the field zero.
         * ICMP has no pseudo-header, which is the one thing that makes it
         * simpler than everything above it. */
        put_be16(echo + ICMP_CHECKSUM,
              checksum(echo, ICMP_HEADER + length));

        p->used    = true;
        p->who     = sender;
        p->id      = net.next_id;
        p->seq     = (uint16_t)req.seq;
        p->to      = req.to;
        p->sent_at = kosmos_ticks();

        if (!send_ip(&req.to, IP_PROTO_ICMP, echo, ICMP_HEADER + length)) {
            p->used = false;
            fail(sender, NET_ERR_UNREACHABLE);
            return;
        }

        /*
         * And no reply. The caller stays parked inside `call` until an echo
         * comes back or the loop below gives up on it - which is the whole
         * point: this process is not blocked, and something else can be
         * served while a ping is in the air.
         */
        return;
    }

    case NET_OP_CONNECT: {
        struct conn *c = NULL;
        long region;
        long at;

        if (!net.has_card || (!net.configured && !still_asking() && !loopback(&req.to))) {
            fail(sender, net.has_card ? NET_ERR_NO_ROUTE : NET_ERR_NO_CARD);
            return;
        }

        /* The kill switch, said at once rather than as a connection that
         * times out: nothing goes there while the tunnel is down. */
        if (route_for(&req.to) == VIA_DROP) {
            net.tun.killed++;
            fail(sender, NET_ERR_NO_ROUTE);
            return;
        }

        c = conn_claim();

        if (c == NULL) {
            fail(sender, NET_ERR_FULL);
            return;
        }

        /*
         * The region first, because a connection with nowhere to put bytes
         * is a connection that would have to be torn down after the far end
         * had already answered.
         */
        c->ring_bytes = ring_bytes_for(req.ring_bytes);
        region = kosmos_mem_create(tcp_ring_pages(c->ring_bytes));

        if (region < 0) {
            conn_clear(c);
            fail(sender, NET_ERR_FULL);
            return;
        }

        at = kosmos_mem_map(region);

        if (at < 0) {
            (void)kosmos_cap_drop(region);
            fail(sender, NET_ERR_FULL);
            return;
        }

        c->region = region;
        c->ring   = (struct tcp_ring *)(uintptr_t)at;

        memset(c->ring, 0, TCP_RING_DATA);
        c->ring->magic = TCP_RING_MAGIC;
        c->ring->bytes = c->ring_bytes;

        /*
         * A port nobody else is using, from the range IANA leaves to
         * whoever is asking. Counted rather than random, which a real stack
         * would not do - a predictable port is one an off-path attacker can
         * guess - and there is no source of randomness here to do better
         * with. Worth naming rather than leaving as an unexamined choice.
         */
        c->local_port  = net.next_port++;

        if (net.next_port < 49152u) {
            net.next_port = 49152u;
        }

        /*
         * **To this machine, never from a port a listener here holds**: both
         * ends are in this table, and a connection from port P to port P
         * would be its own far end. A few tries, and the counter moves on.
         */
        if (own(&req.to)) {
            unsigned tries = 0, k;
            bool taken = true;

            while (taken && tries++ < 64u) {
                taken = false;
                for (k = 0; k < conn_count(); k++) {
                    struct conn *o = conn_slot(k);

                    if (o != c && o->state != ST_FREE && o->state != ST_DEAD
                        && o->local_port == c->local_port) {
                        taken = true;
                        break;
                    }
                }

                if (taken) {
                    c->local_port = net.next_port++;
                    if (net.next_port < 49152u) {
                        net.next_port = 49152u;
                    }
                }
            }
        }

        c->remote      = req.to;
        c->remote_port = (uint16_t)req.port;
        c->snd_una     = net.next_seq;
        c->snd_nxt     = net.next_seq;
        c->peer_window = 1460;
        c->cwnd        = TCP_INITIAL_WINDOW;
        c->via         = (uint8_t)route_for(&req.to);
        c->mss         = mss_for(c->via);   /* until their SYN-ACK says */
        c->ssthresh    = 0xffffffffu;
        c->dupacks     = 0;
        c->state         = ST_SYN_SENT;
        c->from_listener = -1;
        c->process       = asker();
        c->offer_scale   = true;        /* RFC 7323: the one who connects offers */
        c->offer_sack    = true;        /* and RFC 2018 */
        c->opened_by     = sender;
        c->sent_at     = kosmos_ticks();

        net.next_seq += 0x01000000u;

        /* Asked for before this machine has an address: the connection is
         * made and the SYN waits for one (`release_held`), with the caller
         * parked exactly as it would be for an answer. */
        /*
         * **Or before its neighbour is known** (9 November 2026): the SYN
         * cannot go until an ARP answer says where, and the question has
         * gone out in `send_ip`. It is held as for an address, and sent
         * from the loop when the answer lands. It used to be refused
         * there and then - "nobody answered for that address" before
         * anybody could have - so the first connection to a machine on
         * the same network failed, and the second, a moment later,
         * worked. Behind QEMU's network the router is known from the
         * lease, which is why no suite met it until one spoke to a
         * machine of its own (`tools/farpeer.py`).
         */
        if ((!net.configured && c->via != VIA_LOOP)
            || !tcp_send(c, TCP_SYN, c->snd_nxt, NULL, 0)) {
            c->held = true;
            c->tried_at = kosmos_ticks();
            c->snd_nxt++;
        } else {
            c->snd_nxt++;           /* our SYN takes one sequence number */
        }

        c->snd_max = c->snd_nxt;

        /*
         * **At once, when asked** (`NET_CONNECT_AT_ONCE`): the rings now,
         * the connection still opening. Nobody is left parked, so the
         * answer to the SYN has nobody to reply to, and a connection that
         * never opens ends as any does - its ring closed.
         */
        if ((req.flags & NET_CONNECT_AT_ONCE) != 0) {
            struct message msg;

            c->opened_by = 0;

            memset(&reply, 0, sizeof(reply));
            reply.status     = NET_OK;
            reply.handle     = c->handle;
            reply.state      = NET_TCP_OPENING;

            memset(&msg, 0, sizeof(msg));
            msg.length = sizeof(reply);
            msg.cap_plus_one = (uint32_t)c->region + 1u;
            memcpy(msg.data, &reply, sizeof(reply));

            (void)kosmos_reply(sender, &msg);
            return;
        }

        if (c->held) {
            return;
        }

        /*
         * And no reply. The caller stays parked until the far end answers,
         * is refused, or the timer gives up - which is what `connect` means
         * everywhere else, and what lets this process go on serving.
         */
        return;
    }

    case NET_OP_NUDGE:
        poll_service();
        reply.status = NET_OK;
        answer(sender, &reply);
        return;

    case NET_OP_PUSH: {
        struct conn *c = conn_of(req.handle, asker());

        if (c == NULL) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        if (c->state == ST_UDP) {
            udp_drain(c);
        } else if (c->state == ST_TUN) {
            tun_drain(c);
        } else {
            tcp_pump(c);
        }

        reply.status = NET_OK;
        reply.handle = req.handle;
        reply.state  = (c->state == ST_OPEN || c->state == ST_CLOSE_WAIT
                        || c->state == ST_UDP || c->state == ST_TUN)
                       ? NET_TCP_OPEN : NET_TCP_CLOSED;
        answer(sender, &reply);
        return;
    }

    case NET_OP_WAIT: {
        struct conn *c = conn_of(req.handle, asker());
        uint32_t ready;

        /* A port listened on has no bytes to wait for. */
        if (c == NULL || c->ring == NULL) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        ready = tcp_ring_ready(c->ring->in_write,
                               tcp_ring_acquire(&c->ring->in_read));

        /*
         * Answered at once when there is something, parked when there is
         * not. A client that always got parked would take a round trip to
         * learn about bytes that had already arrived.
         */
        if (ready > 0 || c->state == ST_DEAD || c->ring->closed != 0) {
            reply.status = NET_OK;
            reply.handle = req.handle;
            reply.state  = (c->state == ST_OPEN || c->state == ST_FIN_WAIT)
                           ? NET_TCP_OPEN : NET_TCP_CLOSED;
            answer(sender, &reply);
            return;
        }

        /*
         * Parked, with a deadline this time.
         *
         * `wait_until` was recorded and never looked at, so a wait that
         * nothing woke was a caller held for ever. The deadline is in
         * scheduler ticks like every other wait in this system, converted
         * here because the counter is what this server measures in.
         */
        c->waiter     = sender;
        c->wait_until = kosmos_ticks()
                      + in_counter(req.wait_ticks ? req.wait_ticks : 25u);
        return;
    }

    case NET_OP_WRONG_PASSWORD: {
        struct conn *c = conn_of(req.handle, asker());

        if (c == NULL || c->from_listener < 0) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        stopped(&c->remote, FW_WHY_PASSWORDS, c->owner, c->local_port);
        reply.status = NET_OK;
        answer(sender, &reply);
        return;
    }

    case NET_OP_CLOSE: {
        struct conn *c = conn_of(req.handle, asker());

        if (c == NULL) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        /*
         * This end is done *sending*. The far end may still have things to
         * say, which is why this is a FIN rather than a teardown: a client
         * that has sent its request and closes should still read the answer.
         */
        /*
         * **Wanted, not done.** The FIN takes a sequence number and must come
         * *after* every byte this end has to send - and the ring may still
         * hold some, because `write` puts bytes there and the stack sends
         * what fits.
         *
         * Sending it here regardless is what truncated a 152 KB image at
         * 141 KB: the FIN went out with the sequence number of data that had
         * not left yet, the far end saw the connection end, and the last
         * eleven kilobytes were never asked for again. Nothing reported it -
         * the server logged a complete file and the client believed the
         * connection had finished properly.
         *
         * So this records the wish and `tcp_pump` acts on it once there is
         * nothing left to send.
         */
        /* The tunnel: taken down, and what went through it with it. */
        if (c->state == ST_TUN) {
            tun_down();
            reply.status = NET_OK;
            reply.handle = req.handle;
            answer(sender, &reply);
            return;
        }

        conn_close(c);

        reply.status = NET_OK;
        reply.handle = req.handle;
        answer(sender, &reply);
        return;
    }

    case NET_OP_ABORT: {
        struct conn *c = conn_of(req.handle, asker());

        if (c == NULL) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        if (c->state == ST_LISTEN || c->state == ST_UDP || c->state == ST_TUN) {
            fail(sender, NET_ERR_REFUSED);
            return;
        }

        if (c->state != ST_DEAD) {
            if (c->state != ST_SYN_SENT) {
                (void)tcp_send(c, TCP_ACK_FLAG | TCP_RST, c->snd_nxt, NULL, 0);
            }

            conn_die(c, NET_ERR_CLOSED);
        }

        c->want_close = true;
        reply.status = NET_OK;
        reply.handle = req.handle;
        answer(sender, &reply);
        return;
    }

    case NET_OP_UDP_BIND: {
        struct conn *c;
        uint32_t port = req.port;
        long region, at;
        unsigned i;

        if (!net.has_card || !net.configured) {
            fail(sender, net.has_card ? NET_ERR_NO_ROUTE : NET_ERR_NO_CARD);
            return;
        }

        if (port > 65535u || (req.to.byte[0] != 0 && !multicast(&req.to))) {
            fail(sender, NET_ERR_BAD_ADDRESS);
            return;
        }

        /* Any free one, from the range IANA leaves to whoever asks. */
        if (port == 0) {
            port = net.next_port++;

            if (net.next_port < 49152u) {
                net.next_port = 49152u;
            }
        }

        /* One binding a port, and never the stack's own two. */
        if (port == DNS_FROM || port == DHCP_CLIENT_PORT) {
            fail(sender, NET_ERR_IN_USE);
            return;
        }

        for (i = 0; i < conn_count(); i++) {
            struct conn *held = conn_slot(i);

            if (held->state != ST_UDP || held->local_port != port) {
                continue;
            }

            /* Held by a process that has ended: let go, and bound below
             * to the one asking. Its group is joined again there if this
             * one asks for it; left, if nobody here is in it, otherwise. */
            if (kosmos_process_ended(held->process)) {
                bool was = held->grouped;
                struct net_addr group = held->group;
                static const struct net_addr ROUTERS = { { 224, 0, 0, 2 } };
                struct say_line line;

                say_begin(&line);
                say_text(&line, "net: port ");
                say_dec(&line, port);
                say_text(&line, " closed; process ");
                say_dec(&line, held->process);
                say_text(&line, ", which opened it, ended");
                say_send(net.console, &line);

                held->grouped = false;
                conn_free(held);

                if (was && !joined(group.byte)
                        && !(multicast(&req.to) && memcmp(req.to.byte, group.byte, 4) == 0)) {
                    igmp_send(IGMP_LEAVE, &group, &ROUTERS);
                }

                break;
            }

            fail(sender, NET_ERR_IN_USE);
            return;
        }

        c = conn_claim();

        if (c == NULL) {
            fail(sender, NET_ERR_FULL);
            return;
        }

        c->ring_bytes = TCP_RING_BYTES;
        region = kosmos_mem_create(tcp_ring_pages(c->ring_bytes));
        at = region >= 0 ? kosmos_mem_map(region) : -1;

        if (at < 0) {
            if (region >= 0) {
                (void)kosmos_cap_drop(region);
            }

            conn_clear(c);
            fail(sender, NET_ERR_FULL);
            return;
        }

        c->region = region;
        c->ring   = (struct tcp_ring *)(uintptr_t)at;
        memset(c->ring, 0, TCP_RING_DATA);
        c->ring->magic = TCP_RING_MAGIC;
        c->ring->bytes = c->ring_bytes;

        fw_forget(&flows, (uint16_t)port);  /* what an earlier program sent */
        c->state         = ST_UDP;
        c->local_port    = (uint16_t)port;
        c->from_listener = -1;

        {
            struct sender_info who;

            if (asked_by(&who)) {
                c->process = who.id;
                strncpy(c->owner, program_of(&who), sizeof(c->owner) - 1);
            }
        }

        if (multicast(&req.to)) {
            c->group   = req.to;
            c->grouped = true;
            igmp_send(IGMP_REPORT, &c->group, &c->group);
        }

        {
            struct say_line line;

            say_begin(&line);
            say_text(&line, "net: port ");
            say_dec(&line, port);
            say_text(&line, " bound for datagrams");

            if (c->grouped) {
                say_text(&line, ", group ");
                say_addr(&line, &c->group);
                say_text(&line, " joined");
            }

            say_send(net.console, &line);
        }

        {
            struct message msg;

            memset(&reply, 0, sizeof(reply));
            reply.status = NET_OK;
            reply.handle = c->handle;
            reply.state  = port;

            memset(&msg, 0, sizeof(msg));
            msg.length = sizeof(reply);
            msg.cap_plus_one = (uint32_t)c->region + 1u;
            memcpy(msg.data, &reply, sizeof(reply));
            (void)kosmos_reply(sender, &msg);
        }

        return;
    }

    case NET_OP_TUN: {
        struct net_tun t;
        struct conn *c;
        long region, at;
        unsigned i;

        if (!net.has_card) {
            if (cap >= 0) {
                (void)kosmos_cap_drop(cap);
            }

            fail(sender, NET_ERR_NO_CARD);
            return;
        }

        if (net.tun.c != NULL || req.length < sizeof(t)) {
            if (cap >= 0) {
                (void)kosmos_cap_drop(cap);
            }

            fail(sender, net.tun.c != NULL ? NET_ERR_IN_USE : NET_ERR_BAD_ADDRESS);
            return;
        }

        memcpy(&t, req.payload, sizeof(t));

        /* A shape that could not have arrived wrong, held to it: routes the
         * struct has room for, prefixes an address has bits for, and an
         * MTU a packet through the card's 1500 can carry with WireGuard's
         * 80 bytes around it. */
        {
            bool bad = t.routes > NET_TUN_ROUTES || t.address.byte[0] == 0
                       || (t.mtu != 0 && (t.mtu < 576u || t.mtu > NET_TUN_PACKET_MAX));

            for (i = 0; !bad && i < t.routes; i++) {
                bad = t.route[i].prefix > 32u;
            }

            if (bad) {
                if (cap >= 0) {
                    (void)kosmos_cap_drop(cap);
                }

                fail(sender, NET_ERR_BAD_ADDRESS);
                return;
            }
        }

        c = conn_claim();

        if (c == NULL) {
            if (cap >= 0) {
                (void)kosmos_cap_drop(cap);
            }

            fail(sender, NET_ERR_FULL);
            return;
        }

        c->ring_bytes = TCP_RING_BYTES;
        region = kosmos_mem_create(tcp_ring_pages(c->ring_bytes));
        at = region >= 0 ? kosmos_mem_map(region) : -1;

        if (at < 0) {
            if (region >= 0) {
                (void)kosmos_cap_drop(region);
            }

            conn_clear(c);

            if (cap >= 0) {
                (void)kosmos_cap_drop(cap);
            }

            fail(sender, NET_ERR_FULL);
            return;
        }

        c->region = region;
        c->ring   = (struct tcp_ring *)(uintptr_t)at;
        memset(c->ring, 0, TCP_RING_DATA);
        c->ring->magic = TCP_RING_MAGIC;
        c->ring->bytes = c->ring_bytes;

        net.tun.life     = cap;         /* the opener's endpoint, or -1 */
        c->state         = ST_TUN;
        c->from_listener = -1;
        c->process       = asker();

        net.tun.c           = c;
        net.tun.address     = t.address;
        net.tun.server      = t.server;
        net.tun.dns         = t.dns;
        net.tun.mtu         = t.mtu != 0 ? t.mtu : 1420u;
        net.tun.up          = (t.flags & NET_TUN_UP) != 0;
        net.tun.kill_switch = (t.flags & NET_TUN_KILL_SWITCH) != 0;
        net.tun.routes      = t.routes;
        net.tun.full        = false;

        for (i = 0; i < t.routes; i++) {
            net.tun.route[i] = t.route[i];
            net.tun.full = net.tun.full || t.route[i].prefix == 0;
        }

        {
            struct say_line line;

            say_begin(&line);
            say_text(&line, "net: tun0 at ");
            say_addr(&line, &net.tun.address);
            say_text(&line, ", ");
            say_dec(&line, t.routes);
            say_text(&line, net.tun.full ? " routes, a full tunnel" : " routes");
            say_text(&line, "; its server ");
            say_addr(&line, &net.tun.server);
            say_text(&line, " through the card");
            say_send(net.console, &line);
        }

        {
            struct message msg;

            memset(&reply, 0, sizeof(reply));
            reply.status = NET_OK;
            reply.handle = c->handle;
            reply.state  = net.tun.mtu;

            memset(&msg, 0, sizeof(msg));
            msg.length = sizeof(reply);
            msg.cap_plus_one = (uint32_t)c->region + 1u;
            memcpy(msg.data, &reply, sizeof(reply));
            (void)kosmos_reply(sender, &msg);
        }

        return;
    }

    case NET_OP_TUN_HOLD: {
        bool was = net.tun.hold;

        net.tun.hold = (req.flags & NET_TUN_KILL_SWITCH) != 0;

        /* Kept for a stack started after this one, which starts held. */
        if (net_kept != NULL) {
            net_kept->held = net.tun.hold ? 1u : 0u;
        }

        if (was != net.tun.hold) {
            struct say_line line;

            say_begin(&line);
            say_text(&line, net.tun.hold
                     ? "net: held - only the local network until the tunnel is "
                       "up"
                     : "net: no longer held");
            say_send(net.console, &line);
        }

        reply.status = NET_OK;
        reply.state  = (uint32_t)net.tun.killed;
        answer(sender, &reply);
        return;
    }

    case NET_OP_TUN_STATE: {
        struct conn *c = conn_of(req.handle, asker());
        bool was = net.tun.up;

        if (c == NULL || c->state != ST_TUN || c != net.tun.c) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        net.tun.up          = (req.flags & NET_TUN_UP) != 0;
        net.tun.kill_switch = (req.flags & NET_TUN_KILL_SWITCH) != 0;

        if (was != net.tun.up) {
            struct say_line line;

            say_begin(&line);
            say_text(&line, net.tun.up ? "net: tun0 up" : "net: tun0 waiting for its server");
            say_send(net.console, &line);
        }

        reply.status = NET_OK;
        reply.handle = req.handle;
        reply.state  = (uint32_t)net.tun.killed;
        answer(sender, &reply);
        return;
    }

    case NET_OP_LISTEN: {
        struct conn *c = NULL;
        struct sender_info who;
        unsigned i;

        if (!net.has_card || !net.configured) {
            fail(sender, net.has_card ? NET_ERR_NO_ROUTE : NET_ERR_NO_CARD);
            return;
        }

        if (!asked_by(&who)) {
            memset(&who, 0, sizeof(who));
        }

        /* A port already listened on is taken over by the program that has
         * it, asking again, and by anyone once that program has ended. */
        for (i = 0; i < conn_count(); i++) {
            if (conn_slot(i)->state == ST_LISTEN
                && conn_slot(i)->local_port == (uint16_t)req.port) {
                c = conn_slot(i);
                break;
            }
        }

        if (c != NULL && !owns(c, &who)) {
            fail(sender, NET_ERR_IN_USE);
            return;
        }

        if (c != NULL) {
            if (c->process != who.id) {
                waiting_drop(c);
            }

            conn_clear(c);          /* the same port again: a new name */
            conn_named(c);
        } else {
            c = conn_claim();
        }

        if (c == NULL) {
            fail(sender, NET_ERR_FULL);
            return;
        }

        c->state         = ST_LISTEN;
        c->local_port    = (uint16_t)req.port;
        c->from_listener = -1;
        c->process       = who.id;
        c->ring_ask      = req.ring_bytes;
        strncpy(c->owner, program_of(&who), sizeof(c->owner) - 1);

        reply.status = NET_OK;
        reply.handle = c->handle;
        answer(sender, &reply);
        return;
    }

    case NET_OP_ACCEPT: {
        struct conn *listener = conn_of(req.handle, asker());
        unsigned i;

        if (listener == NULL || listener->state != ST_LISTEN) {
            fail(sender, NET_ERR_NO_HANDLE);
            return;
        }

        listener->accepter = sender;

        /*
         * Somebody may already be waiting - a connection that completed its
         * handshake before anybody asked. Handed over now rather than left
         * for the next arrival, which would be a server that answers every
         * request one client late.
         */
        for (i = 0; i < conn_count(); i++) {
            struct conn *k = conn_slot(i);

            if (!k->handed_over
                && k->from_listener == (int)NET_HANDLE_SLOT(req.handle)
                && (k->state == ST_OPEN || k->state == ST_CLOSE_WAIT)) {
                hand_over(k);
                return;
            }
        }

        /*
         * Nobody yet, so the caller stays parked - for as long as it asked
         * for, and for ever when it asked for nothing.
         *
         * **A deadline matters here because of the race with `poll`**, which
         * is the only reason an event loop calls this at all: `poll` says
         * somebody has arrived, and between that answer and this message the
         * stack goes round its loop once more. A reset in that window kills
         * the connection, this scan then matches nothing, and a caller that
         * could not be woken would be a server wedged for good by a client
         * that connected and hung up - which is not an exotic thing for a
         * client to do.
         *
         * With it, every park in this file is bounded: the pings, the waits,
         * the pollers and now this.
         */
        listener->accept_until = req.wait_ticks
                               ? kosmos_ticks() + in_counter(req.wait_ticks)
                               : 0;
        return;
    }

    case NET_OP_RESOLVE:
        resolve(&req, sender);
        return;                     /* parked; answered later or expired */

    case NET_OP_STATS: {
        long pages, at;
        unsigned long room;
        uint32_t there = 0, written = 0;

        /* The answer into the caller's region, held to the kernel's word
         * for its size, mapped while it is written and let go of then. */
        if (cap < 0) {
            fail(sender, NET_ERR_BAD_OP);
            return;
        }

        pages = kosmos_mem_size(cap);
        at = pages > 0 ? kosmos_mem_map(cap) : -1;

        if (at < 0) {
            (void)kosmos_cap_drop(cap);
            fail(sender, pages > 0 ? NET_ERR_FULL : NET_ERR_BAD_ADDRESS);
            return;
        }

        room = ((unsigned long)pages * 4096u - sizeof(struct net_stats))
             / sizeof(struct net_stats_conn);
        memcpy((void *)(uintptr_t)at, &counted, sizeof(counted));

        for (unsigned i = 0; i < conn_count(); i++) {
            const struct conn *c = conn_slot(i);
            struct net_stats_conn e;

            if (c->state == ST_FREE || c->state == ST_DEAD) {
                continue;
            }

            there++;

            if (written >= room) {
                continue;
            }

            memset(&e, 0, sizeof(e));
            e.handle      = c->handle;
            e.bytes_in    = c->bytes_in;
            e.bytes_out   = c->bytes_out;
            e.process     = c->process;
            e.kind        = c->state == ST_LISTEN ? NET_KIND_LISTENER
                          : c->state == ST_UDP ? NET_KIND_UDP
                          : c->state == ST_TUN ? NET_KIND_TUN : NET_KIND_TCP;
            e.state       = (c->state == ST_SYN_SENT || c->state == ST_SYN_RCVD)
                          ? NET_TCP_OPENING
                          : (c->state == ST_OPEN || c->state == ST_CLOSE_WAIT)
                          ? NET_TCP_OPEN : NET_TCP_CLOSED;
            e.remote      = c->remote;
            e.local_port  = c->local_port;
            e.remote_port = c->remote_port;
            memcpy((uint8_t *)(uintptr_t)at + sizeof(struct net_stats)
                   + written * sizeof(e), &e, sizeof(e));
            written++;
        }

        (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
        (void)kosmos_cap_drop(cap);

        reply.status = NET_OK;
        reply.ready  = written;
        reply.length = there;
        answer(sender, &reply);
        return;
    }

    case NET_OP_POLL: {
        struct poller *p;
        long pages, at;
        uint32_t ready;

        /*
         * The set, in the region that came with the request: its size is
         * the kernel's word, not the caller's, and the count is held to it.
         * Mapped until this is answered - at once when something is ready,
         * which is the round trip `wait` saves too, or when it is, or at
         * the deadline - and let go of then.
         */
        if (cap < 0) {
            fail(sender, NET_ERR_BAD_OP);
            return;
        }

        pages = kosmos_mem_size(cap);

        if (pages <= 0 || req.length == 0
            || req.length > (uint64_t)pages * 4096u / sizeof(struct net_poll_entry)) {
            (void)kosmos_cap_drop(cap);
            fail(sender, NET_ERR_BAD_ADDRESS);
            return;
        }

        at = kosmos_mem_map(cap);

        if (at < 0) {
            (void)kosmos_cap_drop(cap);
            fail(sender, NET_ERR_FULL);
            return;
        }

        p = claim_used(&net.pollers);

        if (p == NULL) {
            (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
            (void)kosmos_cap_drop(cap);
            fail(sender, NET_ERR_FULL);
            return;
        }

        p->used   = true;
        p->who    = sender;
        p->process = asker();
        p->region = cap;
        p->set    = (struct net_poll_entry *)(uintptr_t)at;
        p->pages  = (unsigned long)pages;
        p->count  = req.length;
        p->until  = kosmos_ticks() + in_counter(req.wait_ticks ? req.wait_ticks : 25u);

        ready = poll_ready(p->set, p->count, p->process);

        if (ready > 0) {
            poller_answer(p, ready);
        }

        return;
    }

    default:
        fail(sender, NET_ERR_BAD_OP);
        return;
    }
}

/*
 * Give up on echoes nobody answered.
 *
 * A ping that is never replied to would otherwise park its caller for ever,
 * which is not a lost packet - it is a hung program. One second, in counter
 * ticks read from the machine rather than assumed, because that frequency is
 * 62.5 MHz under TCG and 24 MHz under `hvf` and a constant here would be a
 * timeout four times too long on one of them.
 */
/*
 * Closes what a program that ended left open, looked at every two seconds:
 * its ports are free, and its connections finish as if it had closed them.
 * The tunnel has its own rule (`net.tun.life`).
 */
static void owners_gone(uint64_t now, uint64_t hz)
{
    static uint64_t looked;
    uint32_t last = 0;
    bool ended = false;
    unsigned i;

    if (now - looked < 2u * hz) {
        return;
    }

    looked = now;

    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);

        if (c->state == ST_FREE || c->state == ST_TUN || c->process == 0
            || (c->want_close && c->state != ST_FIN_WAIT) || c->state == ST_DEAD) {
            continue;
        }

        if (c->process != last) {
            last = c->process;
            ended = kosmos_process_ended(last);
        }

        if (ended && c->state == ST_SYN_SENT) {
            c->want_close = true;       /* still opening: nobody is waiting for it */
            conn_die(c, NET_ERR_CLOSED);
        } else if (ended && !c->want_close) {
            conn_close(c);
        } else if (ended && now - c->sent_at > 60u * hz) {
            /* The far end never closes its half, and nobody here reads it. */
            (void)tcp_send(c, TCP_ACK_FLAG | TCP_RST, c->snd_nxt, NULL, 0);
            conn_die(c, NET_ERR_CLOSED);
        }
    }
}

static void expire(uint64_t hz)
{
    unsigned i;
    uint64_t now = kosmos_ticks();

    owners_gone(now, hz);

    for (i = 0; i < table_count(&net.pending); i++) {
        struct pending *p = pending_at(i);

        if (p->used && now - p->sent_at > hz) {
            p->used = false;
            fail(p->who, NET_ERR_UNREACHABLE);
        }
    }

    /*
     * And the names nobody answered. Every park in this server has to have
     * a deadline: a caller waiting on a reply that will never come is a
     * process stopped for ever, and UDP gives no indication that anything
     * was lost.
     */
    for (i = 0; i < table_count(&net.asking); i++) {
        struct asking *a = asking_at(i);

        if (a->used && a->until != 0 && now > a->until) {
            a->used = false;
            name_silent(a);
            fail(a->who, a->held ? NET_ERR_NO_ROUTE : NET_ERR_TIMEOUT);
            a->held = false;
        }
    }

    /*
     * And the connections.
     *
     * **One timer, and it does three jobs**: it retransmits what has not
     * been acknowledged, gives up on a connection nobody answered, and
     * pushes anything the client has written that has not gone yet.
     *
     * The interval doubles - one second, two, four - which is the backoff
     * every stack does and for the reason every stack does it: a network
     * that lost the first copy is a network that is probably busy, and
     * retrying faster makes it busier. Five attempts and then the
     * connection is dead, which is about thirty seconds.
     */
    for (i = 0; i < conn_count(); i++) {
        struct conn *c = conn_slot(i);
        uint64_t wait;

        /* A wait whose deadline has passed, answered so the caller can look
         * again. Nothing has happened, which is a fact rather than an
         * error. */
        if (c->waiter != 0 && c->wait_until != 0 && now >= c->wait_until) {
            wake_waiter(c);
        }

        /* And an `accept` that asked to be told when nobody came. */
        if (c->state == ST_LISTEN && c->accepter != 0
            && c->accept_until != 0 && now >= c->accept_until) {
            uint64_t who = c->accepter;

            c->accepter     = 0;
            c->accept_until = 0;
            fail(who, NET_ERR_TIMEOUT);
        }

        /*
         * **Given back** once TCP is finished with it and its program has
         * closed it, and not before: until then the program may still ask
         * about it, and a slot reused under a live handle would answer for
         * somebody else's connection.
         */
        if (c->state == ST_DEAD && c->want_close && c->waiter == 0) {
            conn_free(c);
            continue;
        }

        if (c->state == ST_FREE || c->state == ST_DEAD) {
            continue;
        }

        /* Waiting for an address rather than for an answer: the same
         * backoff and the same five turns, and nothing sent, since there is
         * nothing yet to send it from. What ends it is said as what it is. */
        if (c->held) {
            if (now - c->sent_at >= (hz << (c->tries > 3 ? 3 : c->tries))) {
                c->sent_at = now;

                if (++c->tries > 5) {
                    c->held = false;
                    conn_die(c, net.configured ? NET_ERR_UNREACHABLE : NET_ERR_NO_ROUTE);
                }
            }

            continue;
        }

        /* A port bound for datagrams: what waits for an address, tried
         * again, and nothing of TCP's below. */
        if (c->state == ST_UDP) {
            udp_drain(c);
            continue;
        }

        if (c->state == ST_TUN) {
            /* Its opener gone: so is `tun0`. */
            if (net.tun.life >= 0 && kosmos_cap_check(net.tun.life) != 0) {
                tun_down();
                continue;
            }

            tun_drain(c);
            continue;
        }

        if (waits_for_fin(c) && now - c->sent_at > FIN_WAIT_SECONDS * hz) {
            conn_free(c);
            continue;
        }

        /* Anything the client wrote while a segment was in flight. */
        tcp_pump(c);

        if (c->snd_una == c->snd_nxt && c->state != ST_SYN_SENT) {
            continue;               /* nothing outstanding */
        }

        wait = hz << (c->tries > 3 ? 3 : c->tries);

        if (now - c->sent_at < wait) {
            continue;
        }

        c->tries++;

        if (c->tries == 3 && c->state == ST_SYN_SENT) {
            host_silent(c);
        }

        if (c->tries > 5) {
            conn_die(c, (c->state == ST_SYN_SENT) ? NET_ERR_TIMEOUT
                                                  : NET_ERR_CLOSED);
            continue;
        }

        c->sent_at = now;

        /*
         * Sent again from `snd_una`, not `snd_nxt`. That is the whole point
         * of keeping the bytes in the ring until they are acknowledged: the
         * retransmission is the same bytes at the same sequence number, and
         * a stack that resent from `snd_nxt` would be sending new data with
         * an old segment's number.
         *
         * A FIN goes alone, since it is sent only once every byte is
         * acknowledged. Bytes go back to `snd_una` and are pumped again
         * from there - all that was in flight, as the window allows, with
         * the window back to one segment (RFC 5681's loss window).
         */
        if (c->state == ST_SYN_SENT) {
            (void)tcp_send(c, TCP_SYN, c->snd_una, NULL, 0);
        } else if (c->state == ST_SYN_RCVD) {
            /*
             * **Our SYN-ACK, again, as itself** (`testing.md` 18.1039). It
             * fell to the branch below, which moved `snd_nxt` back to the
             * SYN's own number and pumped bytes there were none of - so
             * nothing was sent, and the ACK that did come then acknowledged
             * one past what this end now expected and was refused. A
             * SYN-ACK lost on the way, or answered after a second, left a
             * connection half open until its tries ran out. `tun check`
             * found it, its loop being slower than the timer.
             */
            (void)tcp_send(c, TCP_SYN | TCP_ACK_FLAG, c->snd_una, NULL, 0);
        } else if (c->fin_sent) {
            (void)tcp_send(c, TCP_ACK_FLAG | TCP_FIN, c->snd_una, NULL, 0);
        } else {
            uint32_t flight = c->snd_nxt - c->snd_una;

            c->ssthresh = flight / 2 > 2 * TCP_MSS ? flight / 2 : 2 * TCP_MSS;
            c->cwnd = TCP_MSS;
            c->dupacks = 0;
            c->snd_nxt = c->snd_una;
            tcp_pump(c);
            c->sent_at = now;
        }
    }
}

/*
 * A door, the tunnel's or the firewall's: whatever arrives on it, sent on to
 * this process's own endpoint with the door's token stamped on, and the
 * answer - with the ring's capability when it carries one - handed back. A
 * thread each, so the loop below receives on one endpoint as it always has.
 */
static long net_endpoint = -1;

enum { DOOR_TUN, DOOR_FIREWALL, DOORS };

static void door_main(unsigned long which)
{
    static struct message ins[DOORS], backs[DOORS];
    struct message *in = &ins[which], *back = &backs[which];
    long door = which == DOOR_TUN ? net.tun.door : net.fw.door;
    uint64_t token = which == DOOR_TUN ? net.tun.token : net.fw.token;

    for (;;) {
        uint64_t caller = 0;

        if (kosmos_receive(door, in, &caller, 0, 0) != 0) {
            return;
        }

        in->tag = token;

        /* Who is really asking: the main thread sees this one. */
        if (which == DOOR_TUN && kosmos_sender(&net.tun.caller) != 0) {
            memset(&net.tun.caller, 0, sizeof(net.tun.caller));
        }

        /* Without a token the door is shut, and says so to whoever asks. */
        if (token == 0 || kosmos_call(net_endpoint, in, back) != 0) {
            struct net_reply reply;

            memset(back, 0, sizeof(*back));
            memset(&reply, 0, sizeof(reply));
            reply.status = token == 0 ? NET_ERR_REFUSED : NET_ERR_BAD_OP;
            back->length = sizeof(reply);
            memcpy(back->data, &reply, sizeof(reply));
        }

        (void)kosmos_reply(caller, back);

        /* Both were sent on as copies. */
        if (in->cap_plus_one != 0) {
            (void)kosmos_cap_drop((long)in->cap_plus_one - 1);
        }
        if (back->cap_plus_one != 0) {
            (void)kosmos_cap_drop((long)back->cap_plus_one - 1);
        }
    }
}

/*
 * The door's thread started, with a token drawn for it. Never 0, which is
 * what a message nobody stamped has. On a machine with no random numbers it
 * stays 0 and the thread refuses what is asked, so nobody waits for good.
 */
static void door_open(unsigned which, long door, uint64_t *token)
{
    while (door >= 0 && *token == 0
           && kosmos_entropy(token, sizeof(*token)) == (long)sizeof(*token)) {
    }

    if (door >= 0 && *token == 0) {
        say(net.console, "net: no random numbers for a door; it refuses every "
                         "request\n");
    }

    if (door >= 0 && kosmos_thread_start(door_main, which) < 0) {
        *token = 0;
    }
}

void net_server(long endpoint, long console, long tun_door, long frames, long frames2,
                long frames3, long kept_cap, long fw_door)
{
    struct netinfo card;
    uint64_t hz;

    memset(&net, 0, sizeof(net));
    memset(&wire, 0, sizeof(wire));

    /* The tables, empty: each grows a slab at a time when it fills, to a
     * ceiling from the machine's memory (`netproto.h`). */
    table_init(&net.conns, sizeof(struct conn), 32,
               ceiling_for(TCP_RING_REGION + sizeof(struct conn), 64));
    table_init(&net.pending, sizeof(struct pending), 16,
               ceiling_for(sizeof(struct pending), 64));
    table_init(&net.asking, sizeof(struct asking), 8,
               ceiling_for(sizeof(struct asking), 64));
    table_init(&net.pollers, sizeof(struct poller), 8,
               ceiling_for(sizeof(struct poller), 64));
    table_init(&net.named, sizeof(struct net_named), 8,
               ceiling_for(sizeof(struct net_named), 64));
    net.console = console;
    wire.cap = -1;
    wire.active = -1;

    for (unsigned w = 0; w < WIRES_MAX; w++) {
        wire.at[w].region = -1;
    }

    /* How many stacks there have been, raised for this one. */
    if (kept_cap >= 0 && kosmos_cap_check(kept_cap) == 0) {
        long at = kosmos_mem_map(kept_cap);

        if (at >= 0) {
            struct net_kept *kept = (struct net_kept *)(uintptr_t)at;
            uint32_t epoch = kept->magic == NET_KEPT_MAGIC ? kept->epoch + 1u : 0u;

            if (epoch == 0) {
                memset(kept, 0, sizeof(*kept));
            }

            kept->epoch = epoch;
            kept->magic = NET_KEPT_MAGIC;
            net_kept = kept;
            generation_base = epoch << NET_EPOCH_SHIFT;

            if (epoch > 0) {
                struct say_line line;

                say_begin(&line);
                say_text(&line, "net: started again (stack ");
                say_dec(&line, epoch + 1u);
                say_text(&line, "); the last one's connections are gone");
                say_send(console, &line);
            }
        }
    }
    net_endpoint = endpoint;
    net.tun.door = tun_door;
    net.tun.life = -1;

    net.fw.door = fw_door;
    door_open(DOOR_TUN, tun_door, &net.tun.token);
    door_open(DOOR_FIREWALL, fw_door, &net.fw.token);

    {
        char drop[12];
        long n = kosmos_boot_option("opt/kosmos/net_drop", drop, sizeof drop - 1);
        uint32_t every = 0;
        long k;

        for (k = 0; k < n && drop[k] >= '0' && drop[k] <= '9'; k++) {
            every = every * 10u + (uint32_t)(drop[k] - '0');
        }

        if (n > 0 && every > 1 && every < 1000000u) {
            struct say_line line;

            net.drop_every = every;
            say_begin(&line);
            say_text(&line, "net: one data segment in ");
            say_dec(&line, every);
            say_text(&line, " lost on purpose (opt/kosmos/net_drop)");
            say_send(net.console, &line);
        }
    }

    {
        char drop[12];
        long n = kosmos_boot_option("opt/kosmos/net_drop_in", drop, sizeof drop - 1);
        uint32_t every = 0;
        long k;

        for (k = 0; k < n && drop[k] >= '0' && drop[k] <= '9'; k++) {
            every = every * 10u + (uint32_t)(drop[k] - '0');
        }

        if (n > 0 && every > 1 && every < 1000000u) {
            struct say_line line;

            net.drop_in_every = every;
            say_begin(&line);
            say_text(&line, "net: one data segment in ");
            say_dec(&line, every);
            say_text(&line, " lost on its way in on purpose (opt/kosmos/net_drop_in)");
            say_send(net.console, &line);
        }
    }

    {
        char text[12];
        long n = kosmos_boot_option("opt/kosmos/net_mtu", text, sizeof text - 1);
        uint32_t mtu = 0;
        long k;

        for (k = 0; k < n && text[k] >= '0' && text[k] <= '9'; k++) {
            mtu = mtu * 10u + (uint32_t)(text[k] - '0');
        }

        if (n > 0 && mtu >= 576 && mtu < 1500) {
            struct say_line line;

            net.path_mtu = mtu;
            say_begin(&line);
            say_text(&line, "net: a router that passes only ");
            say_dec(&line, mtu);
            say_text(&line, " bytes, on purpose (opt/kosmos/net_mtu)");
            say_send(net.console, &line);
        }
    }

    {
        char text[40];
        long n = kosmos_boot_option("opt/kosmos/net_address", text, sizeof text - 1);
        unsigned part = 0, value = 0, bits = 24;
        uint8_t got[4] = { 0, 0, 0, 0 };
        uint8_t router[4] = { 0, 0, 0, 0 };
        bool ok = n > 0;
        long k;

        /*
         * And `,E.F.G.H` after it, a router: for a suite whose other
         * machine is the way out as well (`tools/run_tun.py`, where the
         * VPN's server is past it). Read first and cut off, so the address
         * is read below as it always was.
         */
        for (k = 0; ok && k < n; k++) {
            if (text[k] == ',') {
                unsigned at = 0, v = 0;
                long j;

                for (j = k + 1; ok && j < n; j++) {
                    if (text[j] >= '0' && text[j] <= '9') {
                        v = v * 10u + (unsigned)(text[j] - '0');
                        ok = v <= 255u;
                    } else if (text[j] == '.' && at < 3u) {
                        router[at++] = (uint8_t)v;
                        v = 0;
                    } else {
                        ok = false;
                    }
                }

                ok = ok && at == 3u;
                router[3] = (uint8_t)v;
                n = k;
                break;
            }
        }

        for (k = 0; ok && k < n; k++) {
            char ch = text[k];

            if (ch >= '0' && ch <= '9') {
                value = value * 10u + (unsigned)(ch - '0');
                ok = value <= 255u || part == 4u;
            } else if (ch == '.' && part < 3u) {
                got[part++] = (uint8_t)value;
                value = 0;
            } else if (ch == '/' && part == 3u) {
                got[part++] = (uint8_t)value;
                value = 0;
            } else {
                ok = false;
            }
        }

        if (ok && part == 3u) {
            got[3] = (uint8_t)value;
        } else if (ok && part == 4u && value >= 8u && value <= 30u) {
            bits = value;
        } else {
            ok = false;
        }

        if (ok) {
            struct say_line line;
            unsigned i;

            memcpy(net.address.byte, got, 4);
            memcpy(net.gateway.byte, router, 4);

            for (i = 0; i < 4; i++) {
                unsigned have = bits > i * 8u ? bits - i * 8u : 0u;

                net.netmask.byte[i] = (uint8_t)(have >= 8u ? 0xffu : (0xffu << (8u - have)) & 0xffu);
            }

            net.configured   = true;
            net.fixed        = true;
            net.addressed_by = NET_ADDRESS_GIVEN;
            say_begin(&line);
            say_text(&line, "net: the address ");
            say_addr(&line, &net.address);
            say_text(&line, " from the boot (opt/kosmos/net_address)");
            say_send(net.console, &line);
        }
    }

    if (frames >= 0) {
        wire.caps[wire.count++] = frames;
    }

    if (frames2 >= 0 && wire.count < WIRES_MAX) {
        wire.caps[wire.count++] = frames2;
    }

    /* **And the radio last** (`docs/wifi.md`): `wifid` answers an attach
     * with an adapter only while it is joined to a network, so a cable is
     * taken first whenever there is one. */
    if (frames3 >= 0 && wire.count < WIRES_MAX) {
        wire.caps[wire.count++] = frames3;
    }

    if (kosmos_net_info(&card) == 0 && card.present != 0) {
        net.has_card = true;
        net.mtu      = card.mtu;
        memcpy(net.mac, card.mac, sizeof(net.mac));
        wire.count = 0;                 /* the kernel's card is the wire */
    }

    {
        struct sysinfo info;

        bool asked = kosmos_sysinfo(&info) == 0;

        hz = (asked && info.counter_hz != 0) ? info.counter_hz : 62500000UL;
        net.hz = hz;

        /* Never zero, because `in_counter` divides by it. */
        net.tick_hz = (asked && info.tick_hz != 0) ? info.tick_hz : 250UL;
    }

    net.next_id = 1;

    /*
     * **A stack started again asks for its address itself**, as init's
     * shell asked for the first one: DHCP - sent once a card is attached,
     * as at boot - or what `.network` gave. Not over an address the machine
     * was booted with, which this stack has read for itself already.
     */
    /*
     * **Held, if the one before was** (`docs/vpn.md` V6): a kill switch
     * that let go when the stack died would let this one send through the
     * card before `wgd` had a tunnel again - exactly when it is wanted.
     */
    if (net_kept != NULL && net_kept->epoch > 0 && net_kept->held != 0) {
        struct say_line line;

        net.tun.hold = true;
        say_begin(&line);
        say_text(&line, "net: held, as before the restart - only the local "
                        "network until the tunnel is up");
        say_send(console, &line);
    }

    /*
     * **And each interface's settings, and the cable off, if it was**
     * (`NET_OP_IFCONFIG`, `NET_OP_LINK`): applied now for the kernel's
     * card, and as the first wire attaches for a driver's (`wire_choose`).
     * A stack before any of them was said follows how the address was had.
     */
    if (net_kept != NULL && net_kept->epoch > 0) {
        unsigned k;

        net.off = net_kept->off & OFF_WIRED;
        (void)wire_order_set(net_kept->order, sizeof(net_kept->order));
        memcpy(net.conf, net_kept->conf, sizeof(net.conf));

        for (k = 0; k < net_kept->named && k < NET_KEPT_NAMED; k++) {
            const struct net_named *kept = &net_kept->network[k];
            struct net_named *n;

            if (kept->length == 0 || kept->length > NET_NETWORK_MAX) {
                continue;
            }

            n = named_find(kept->name, kept->length, true);

            if (n != NULL) {
                n->conf = kept->conf;
                net.told = true;
            }
        }

        for (k = 0; k < NET_IFACES; k++) {
            net.told = net.told || (net.conf[k].flags & NET_IF_SET) != 0;
        }

        net.told = net.told || net.off != 0;

        if (net.told) {
            struct say_line line;

            say_begin(&line);
            say_text(&line, net.off != 0 ? "net: the cable is off, as before "
                                           "the restart"
                                         : "net: each interface's settings, as "
                                           "before the restart");
            say_send(console, &line);
            iface_apply();
        }
    }

    if (net_kept != NULL && net_kept->epoch > 0 && !net.fixed && !net.told) {
        if (net_kept->how == NET_KEPT_DHCP) {
            dhcp_start();
        } else if (net_kept->how == NET_KEPT_GIVEN) {
            struct net_addr address, netmask, gateway, dns;

            memcpy(address.byte, net_kept->address, 4);
            memcpy(netmask.byte, net_kept->netmask, 4);
            memcpy(gateway.byte, net_kept->gateway, 4);
            memcpy(dns.byte, net_kept->dns, 4);
            configure_given(&address, &netmask, &gateway, &dns);
        }
    }

    /*
     * Where sequence numbers start.
     *
     * Derived from the counter rather than left at zero, which is what it
     * was: an initial sequence number of zero is one an off-path attacker
     * knows, and knowing it is most of what is needed to inject into a
     * connection. This is not the specification's answer either - RFC 6528
     * wants a keyed hash of the connection's four fields - and it is better
     * than a constant, which is the honest description of it.
     */
    net.next_seq  = (uint32_t)kosmos_ticks();
    net.next_port = 49152u;

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        long status;

        /*
         * A deadline, because two different things can happen: a message,
         * or a frame. The card wakes this process through
         * `process_wake_net` when one arrives, so the deadline is a backstop
         * for the pings that have to be given up on rather than the
         * mechanism - the same arrangement the audio server has, and for the
         * same reason.
         */
        /*
         * **Everything that has arrived, before blocking on anything.**
         *
         * The loop drained after the receive and not before it, so a frame
         * that arrived while this process was *busy* - which is exactly
         * where the answer to a request it had just sent lands - sat in the
         * card's ring, or the driver's, until the deadline below came round.
         * A ping over the kernel's own virtio card came back in 103 ms and
         * over a USB adapter in 104, and both were this: a tenth of a second
         * of sleeping on an answer that was already here.
         *
         * The wake (`process_wake_net`) is the other half and covers the
         * other case - a frame that arrives while this process is asleep.
         * Neither is enough alone: the wake only finds a thread in a timed
         * receive, and the whole point of this one is that it was not in a
         * receive at all.
         */
        drain();

        /*
         * **And every parked poll looked at, before blocking.** What the
         * last request did can have made one ready - a segment `serve`
         * routed into `tun0` lands in a ring `wgd` polls on - and the polls
         * were looked at only after the receive below, which, with nothing
         * else arriving, is its whole deadline later. `wake_waiter` wakes a
         * `WAIT`, never a `POLL`. Through the VPN that was every ACK a
         * tenth of a second late, and a megabyte at 0.14 MB/s (`testing.md`
         * 18.1040).
         */
        poll_service();

        status = kosmos_receive(endpoint, &msg, &sender, 0, ticks_until_due());

        /*
         * **An adapter, if there is one and this machine has no card.**
         *
         * Asked here rather than before the loop so that a dongle plugged in
         * after boot is picked up, and no oftener than once a second so a
         * machine with no network is not calling the USB driver in a loop.
         * The call waits for the driver to receive it, which is why it is
         * only made when the kernel had no card to offer.
         */
        if (wire.count > 0) {
            uint64_t now = kosmos_ticks();
            bool all = true;
            unsigned i;

            for (i = 0; i < wire.count; i++) {
                all = all && wire.at[i].attached;
            }

            if (!all && (wire.asked_at == 0 || now - wire.asked_at >= hz)) {
                wire.asked_at = now;
                (void)wire_attach();
            }

            /*
             * **And a driver that went while nothing was sent** is found
             * within a second: a machine nobody is using sends nothing, and
             * would stay deaf to a Telnet or a VNC client until it did. A
             * SEND with an empty ring is "look"; the driver has nothing to
             * do, and answers. Every wire held, since a wire not in use is
             * one the machine may move to.
             */
            for (i = 0; i < wire.count; i++) {
                if (wire.at[i].attached
                    && kosmos_ticks() - wire.at[i].looked_at >= hz) {
                    struct eth_reply rep;

                    (void)wire_ask_wire(i, ETH_OP_SEND, &rep);
                }
            }

            /* A link that went down or came back, read from the rings. */
            wire_let_go();
            wire_watch();
            wire_choose();
            network_follow();
            probe_tick();
        }

        drain();
        fw_look();
        expire(hz);
        dhcp_tick();
        release_held();
        window_updates();
        poll_service();

        if (status == 0) {
            serve(&msg, sender);
        }
    }
}
