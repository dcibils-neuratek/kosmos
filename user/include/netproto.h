/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NETPROTO_H
#define KOSMOS_NETPROTO_H

#include <stdint.h>

/*
 * /Network: the stack, as a shape.
 *
 * One process holds the card - `SPAWN_NET`, which is the disk's grant
 * pointed outwards - and everything else asks it. That is what makes a
 * connection a capability later rather than a number anybody can name, and
 * it is why this is a protocol rather than a library.
 *
 * **Two halves, and the line between them is where the bytes go.**
 * `INFO`, `CONFIG` and `PING` carry everything they need in the message,
 * because each is one question asked once. `CONNECT` and the operations
 * after it carry no data at all: a connection's bytes live in a region both
 * sides hold - `tcpring.h` - and the messages say only that something
 * happened.
 *
 * ---
 *
 * **Where the shared ring goes.**
 *
 * `CLAUDE.md` names a packet explicitly: if it recurs because the hardware
 * says so, the bytes live in a region and the message carries only where and
 * how much. That rule was learned from the audio server, which took a
 * 1024-byte period as a message payload 172 times a second and manufactured
 * 340 KB of garbage inside a 5.8 ms deadline.
 *
 * So it is worth being exact about where it bites here, rather than
 * discovering it the same way twice:
 *
 *   - **Card to driver** is already a shared ring. That is what a virtqueue
 *     is, and the device DMAs straight into the driver's buffers.
 *   - **Stack to application, for an echo**, is the one-shot case the rule
 *     allows. A ping happens because somebody asked, once, at whatever rate
 *     they typed - not because a clock came round. Sixty-four bytes in a
 *     message is a `getattr` reply with a different name.
 *   - **Stack to application, for a TCP stream**, is not. Bytes arrive
 *     because the far end sent them, at the wire's rate, for as long as the
 *     connection lasts. That is a period with a different clock, and it is
 *     exactly the shape that went wrong before.
 *
 * **That decision was written here before TCP existed**, so that whoever
 * added it would find it made rather than find that a message worked for the
 * first ten kilobytes. `tcpring.h` is what came of it, on `audioring.h`'s
 * model: single-producer, single-consumer, indices, nobody taking a lock.
 */

#define NET_OP_INFO      1u       /* what this stack is, and its addresses */
#define NET_OP_PING      2u       /* send one echo request */
#define NET_OP_CONFIG    4u       /* set the addresses */

/*
 * A connection, and the four things a client does with one.
 *
 * `CONNECT` hands back a *capability to a region* - the two rings in
 * `tcpring.h` - and a handle to name it by. After that the bytes never
 * travel in a message: the client writes into `out` and says `PUSH`, the
 * stack writes into `in` and the client reads it. `WAIT` is how a client
 * blocks until something happens rather than asking in a loop.
 *
 * **LISTEN arrived with the HTTP server**, which is the argument
 * `roadmap.md` said would settle it. It is the second half of the state
 * machine and a way to hand a caller a connection it did not ask for, and
 * both were cheaper than the note predicting them suggested.
 */
#define NET_OP_CONNECT   5u       /* open one, and get its rings */

/*
 * **Answered at once**, rather than when the far end answers: the rings come
 * back while the handshake is still under way, whatever is written waits in
 * them until the connection opens, and one that never does ends as any
 * connection ends - its ring closed. What lets a program open twelve at once
 * rather than one round trip after another (`http.get_many`, the browser's
 * pictures; `roadmap.md` 6zz g).
 */
#define NET_CONNECT_AT_ONCE  1u
#define NET_OP_PUSH      6u       /* there is something in `out` */
#define NET_OP_WAIT      7u       /* block until bytes arrive or it closes */
#define NET_OP_CLOSE     8u       /* this end is done sending */

/*
 * And the other direction, which `netproto.h` said was not here.
 *
 * **An HTTP server is what changed it.** `LISTEN` claims a port; `ACCEPT`
 * parks until somebody connects and comes back with the connection, its
 * rings, and who it is from. The connection that arrives is an ordinary one
 * from then on - the same handle, the same ring, the same `WAIT`.
 */
#define NET_OP_LISTEN    9u       /* answer on this port */
#define NET_OP_ACCEPT   10u       /* park until somebody arrives */

/*
 * Wait on several at once - the thing this system has wanted six times.
 *
 * Live queries wanted it, the stack's own loop wanted it, `telnet` wanted
 * it, the web server's log wanted it, and `httpd` reading a request wanted
 * it. Every one of them settled for a poll on a timer, which is a wait
 * wearing a worse hat: it costs a wake-up whether or not anything happened
 * and it adds half a period of latency to everything that did.
 *
 * **A server that handles one request at a time is the shape of not having
 * this.** With it, `httpd` runs a coroutine per connection and makes
 * progress on whichever one is ready - which is what a "multithreaded"
 * server is actually for, on a system that has no threads and does not want
 * a lock around its interpreter.
 *
 * **The set is a list in a region the caller sends** - `struct
 * net_poll_entry` below, the count in `length`. It was a bitmask in
 * `handle`, and a second in `writing`, which is what held a machine to
 * sixteen connections: a mask fits in a word only while there are few.
 *
 * **What each entry wants, because "ready" is not one question.** Reading
 * and writing are asked separately, and the answer for each is a different
 * fact: bytes have arrived, or room has appeared. One question cannot say
 * which, and the version that had one is worth recording because it
 * deadlocked rather than merely being imprecise.
 *
 * It reported a connection writable when there was space *and* something
 * still queued - a rule written for `wait`, where the question is "has
 * anything happened". A server sending a page larger than the ring fills it,
 * yields, and waits for room; if the far end then acknowledges the whole
 * ring before the next pass, there is space and nothing queued, so nothing
 * was reported - and nothing ever would be again, because both ends were
 * now waiting for the other. Eight requests for a 16 KB file hung, and the
 * server logged not one of them.
 *
 * With the interest declared, each side is a plain question with a plain
 * answer, and neither can spin: a caller only asks about writing when a
 * write has already failed for want of room.
 */
#define NET_OP_POLL     11u       /* wait until any of these has something */

/*
 * A name, turned into an address.
 *
 * The name goes in `payload` rather than in a field of its own, because
 * there is a payload here already and a second place to put bytes is a
 * second thing to get the length of wrong. The answer comes back in
 * `address`, which `NET_OP_INFO` already uses for the same kind of thing.
 *
 * The caller parks until an answer or `ticks` runs out, the way `accept`
 * does - a resolver is one question, and making the caller poll for it
 * would be inventing a state machine for something that has none.
 */
#define NET_OP_RESOLVE  12u       /* a name -> an address */

/*
 * **An address from the network: DHCP** (RFC 2131). The stack asks for one
 * and keeps it - renewing it at half its lease - until `NET_OP_CONFIG`
 * sets one by hand. Answered at once; `NET_OP_INFO` says when it has one.
 * Diego, 29 September: the M700 came up as QEMU's 10.0.2.15 on a network
 * of 192.168.0, and remote needs it where the Mac can reach it.
 */
#define NET_OP_DHCP     13u

/*
 * **Datagrams** (`docs/sharing.md` N11a, 10 October 2026): a port bound,
 * and - when `to` is a multicast group, 224.0.0.0 to 239.255.255.255 - that
 * group joined (IGMPv2), which is what multicast DNS needs, and NTP and a
 * stream of sound over the network after it. `port` 0 is any free one.
 *
 * Answered like a connection made at once: a handle and a region of the
 * two rings in `tcpring.h`, with `PUSH`, `WAIT`, `POLL` and `CLOSE` meaning
 * what they mean for a connection. What travels in a ring is not a stream
 * but whole datagrams, each a `struct net_datagram` and its bytes: in `in`,
 * written by the stack, who sent it; in `out`, written by the program,
 * where it goes. A datagram is written whole and published once, so the
 * other side never sees half of one; one that arrives to a full ring is
 * dropped, as UDP may.
 */
#define NET_OP_UDP_BIND 14u

/*
 * **What has gone in and out, and over what** (`docs/netmonitor.md`, N1):
 * the totals since the stack started and every connection there is, for
 * Network Monitor - asked once a pace, answered with numbers, and nothing
 * kept for the asker.
 *
 * The answer goes in a region the caller owns and sends with the request,
 * as `NET_OP_POLL`'s list does, because the connections are as many as the
 * machine holds and no message is that big: a `struct net_stats` at the
 * start, then a `struct net_stats_conn` for each connection that fits. The
 * reply's `ready` is how many were written and `length` how many there are,
 * so a caller whose region was too small knows it and asks with a larger.
 * The region is let go of when this is answered.
 */
#define NET_OP_STATS    15u     /* its shapes are below `struct net_addr` */

/*
 * **Look at every parked poll again** (`docs/w7.md` W7b). Answered at once,
 * and it asks nothing: what it does is answer any `NET_OP_POLL` whose
 * `NET_WANT_WAKE` entry has been written since it parked. A pipe in a
 * process - curl's own wake-up, which its thread sleeps on with no
 * deadline - is something the stack knows nothing about, and this is how
 * writing one ends a wait the stack is holding.
 */
#define NET_OP_NUDGE    16u

/*
 * **A second interface, `tun0`** (`docs/vpn.md` V3): IP packets with no
 * link layer, handed to whoever opened it - `wgd`, which seals them for
 * the VPN's server - and taken back from it as though a card had received
 * them. The payload is a `struct net_tun`: the tunnel's own address, the
 * server's (always reached through the card, or `wgd`'s datagrams would be
 * routed into the tunnel they make), its DNS, its MTU, and the networks
 * routed into it, longest prefix first; `0.0.0.0/0` is a full tunnel.
 *
 * Answered like `NET_OP_UDP_BIND`: a handle and a region of the two rings
 * in `tcpring.h`, each packet a `struct net_datagram` - whose address and
 * port mean nothing here and are zero - and the packet's bytes, up to
 * `NET_TUN_PACKET_MAX`. In `in`, written by the stack, packets routed into
 * the tunnel; in `out`, written by the opener, packets that came out of
 * it. One tunnel at a time: a second is `NET_ERR_IN_USE`. Closing the
 * handle is taking the interface down, and its routes with it.
 *
 * `NET_OP_TUN_STATE` says, for `handle`, whether the tunnel is up - a
 * session with the server, which only `wgd` knows - and whether the kill
 * switch is on, in `flags`. A packet routed into a tunnel that is not up
 * goes out through the card as though there were none, or, with the kill
 * switch, is dropped and counted.
 */
#define NET_OP_TUN        17u
#define NET_OP_TUN_STATE  18u

/*
 * **The hold** (`docs/vpn.md` V6): the kill switch without a tunnel. While
 * it is on and `tun0` is not open, nothing leaves through the card but a
 * broadcast, a group and the local network - DHCP, ARP and the router are
 * what bring a tunnel up - and the rest is dropped and counted, as the kill
 * switch drops it. `wgd` sets it when it is asked for a VPN with the kill
 * switch, before anything else, and lets go of it only when asked for
 * none: so the windows a tunnel has no say over - a VPN coming back at
 * boot, a name being resolved before `tun0` opens, `wgd` gone - are held
 * too. Through the tunnel door alone; `flags`' `NET_TUN_KILL_SWITCH` is
 * on or off, and the reply's `state` is what has been dropped.
 */
#define NET_OP_TUN_HOLD   19u

/*
 * 20 was `NET_OP_TUN_WANTED`, the VPN that was on left with the stack for a
 * `wgd` started again (0.12.135). The stack dies too now, and comes back, so
 * it was the wrong place to keep it: `wgd` has a page of its own from init
 * (`struct vpn_kept`). Not reused.
 */

/*
 * **Each interface's own settings, and an interface turned off**
 * (6 December 2026; Diego: "the network app needs a way to turn on and off
 * network adapters", "network settings should allow me to set static ip or
 * dhcp", "As well as DNS / Per adapter / And gateway").
 *
 * The stack has one link at a time - the first wire that carries anything,
 * cables before the radio - and one address on it. What changes is that
 * **the address is chosen per interface**: the cable (`NET_IFACE_WIRED`,
 * the kernel's card or a driver's wire) and the radio (`NET_IFACE_RADIO`)
 * each keep a `struct net_ifconf`, and the one for the interface frames go
 * through is applied whenever that interface becomes the one in use, or
 * its settings change while it is.
 *
 * `NET_OP_IFCONFIG` sets one: `handle` the interface, `flags` the
 * `NET_IF_*` below, `address`, `netmask` and `gateway` the manual address
 * (or, with `NET_IF_OWN_GATEWAY` alone, the router used over a lease's),
 * and `payload` the DNS servers, `length` bytes of up to `NET_DNS_MAX`
 * four-byte addresses, used when `NET_IF_OWN_DNS` is set - with DHCP too,
 * as macOS's and Windows' own lists are. Answered at once; applied now if
 * the interface is the one in use, and when it next comes up otherwise. A
 * flags word with no `NET_IF_SET` forgets the interface's settings, and the
 * stack goes back to doing what it is told by `NET_OP_DHCP` and
 * `NET_OP_CONFIG`, as it always did.
 *
 * `NET_OP_LINK` turns an interface off or on: `handle` the interface,
 * `flags` `NET_LINK_ON` or nothing. Only the cable can be turned off here -
 * the radio is `wifid`'s (`WIFI_OP_RADIO`), and asking for it is
 * `NET_ERR_BAD_OP`. Off, no frame goes out through a cable, what arrives
 * on one is let go, the address is forgotten, and the radio carries the
 * machine if it is joined; on, the cable is taken again and its settings
 * applied. Answered at once: nothing in it waits on hardware.
 *
 * `NET_OP_INFO` says which interface is in use, which are off and each
 * interface's settings, in the reply's tail (`struct net_reply`, after
 * `payload`), so a caller built before it reads what it always read.
 */
#define NET_OP_LINK       21u
#define NET_OP_IFCONFIG   22u

/*
 * The firewall's two operations, `firewalld`'s through its own door
 * (`fwproto.h`). Each comes with a region: the rules, which the stack keeps
 * and does not expect to change, and room for what the stack knows.
 */
#define NET_OP_FW_RULES   23u
#define NET_OP_FW_SEEN    24u

/*
 * Whoever is at the other end of `handle` gave a wrong password. Taken only
 * for a connection that was accepted here, and counted by the firewall.
 */
#define NET_OP_WRONG_PASSWORD 25u

/*
 * This end is done with the connection both ways: a reset is sent, what was
 * not sent or read is dropped, and the connection is given back. For a reply
 * nobody wants the rest of; `CLOSE` goes on taking it in.
 */
#define NET_OP_ABORT      26u

/*
 * **Every adapter, and the order they are used in** (`docs/netadapters.html`).
 * `NET_OP_ADAPTERS` fills `payload` with a `struct net_adapters`: the order
 * of the kinds, and the adapters met so far, the first one used first. Frames
 * go through the first that works, so at most one is `NET_ADAPTER_IN_USE`.
 *
 * `NET_OP_ORDER` sets the order: `payload` is `length` bytes of
 * `NET_ADAPTER_*`, each kind once. A kind left out comes after those named.
 * It takes effect at once.
 */
#define NET_OP_ADAPTERS   27u
#define NET_OP_ORDER      28u

#define NET_ADAPTER_BUILT_IN  1u    /* a cable's card in the computer */
#define NET_ADAPTER_USB       2u    /* a cable's adapter in a USB socket */
#define NET_ADAPTER_RADIO     3u    /* Wi-Fi */
#define NET_ADAPTER_KINDS     3u

#define NET_ADAPTER_IN_USE    1u    /* frames go through it */
#define NET_ADAPTER_OFF       2u    /* turned off (`NET_OP_LINK`) */
#define NET_ADAPTER_CHANGED   4u    /* its link was seen to change */
#define NET_ADAPTER_GONE      8u    /* unplugged, or its driver not answering */
#define NET_ADAPTER_SILENT    16u   /* nothing on the internet answers through it */
#define NET_ADAPTERS_MOST     3u

struct net_adapter {
    uint32_t kind;                  /* NET_ADAPTER_BUILT_IN, _USB, _RADIO */
    uint32_t state;                 /* NET_ADAPTER_IN_USE, _OFF, _CHANGED */
    uint32_t link;                  /* NET_WIRED_* */
    uint32_t mbps;                  /* 0: not said */
    uint32_t changed_seconds;       /* since its link changed, with _CHANGED */
    uint8_t  mac[6];
    uint8_t  reserved[2];
};

struct net_adapters {
    uint8_t  order[NET_ADAPTER_KINDS];
    uint8_t  count;
    struct net_adapter at[NET_ADAPTERS_MOST];
};

#define NET_IFACE_NONE    0u
#define NET_IFACE_WIRED   1u
#define NET_IFACE_RADIO   2u
#define NET_IFACES        2u

#define NET_IF_SET          1u    /* these are the interface's settings */
#define NET_IF_MANUAL       2u    /* the address by hand; DHCP otherwise */
#define NET_IF_OWN_DNS      4u    /* these DNS servers, whatever DHCP says */
#define NET_IF_OWN_GATEWAY  8u    /* this router, over a lease's */
#define NET_IF_ALL         15u

/*
 * **A Wi-Fi network's own settings** (`NET_IF_NAMED` in `flags`, with
 * `handle` the radio): `payload` begins with the network's name in
 * `NET_NETWORK_MAX` bytes, padded with zeros, and its DNS servers follow;
 * `length` counts both. They are used whenever the radio is joined to that
 * network, and over the radio's own. Without `NET_IF_SET` the network's
 * settings are forgotten.
 */
#define NET_IF_NAMED       16u
#define NET_NETWORK_MAX    32u

#define NET_LINK_ON         1u

/* The cable's link in `NET_OP_INFO`, as its driver says it (`ethring.h`):
 * no cable adapter at all, one that does not say, up, or down. */
#define NET_WIRED_NONE      0u
#define NET_WIRED_UNSAID    1u
#define NET_WIRED_UP        2u
#define NET_WIRED_DOWN      3u

#define NET_DUPLEX_UNSAID   0u
#define NET_DUPLEX_HALF     1u
#define NET_DUPLEX_FULL     2u

#define NET_DNS_MAX         4u

struct net_ifconf {                         /* 36 bytes */
    uint32_t flags;                         /* NET_IF_* */
    uint8_t  address[4];
    uint8_t  netmask[4];
    uint8_t  gateway[4];
    uint32_t dns_count;                     /* how many of `dns` */
    uint8_t  dns[NET_DNS_MAX][4];
};

_Static_assert(sizeof(struct net_ifconf) == 36, "an interface's settings are 36 bytes");

#define NET_TUN_UP           1u
#define NET_TUN_KILL_SWITCH  2u

#define NET_TUN_ROUTES      12u
#define NET_TUN_PACKET_MAX  1500u


/* The most a datagram carries: an Ethernet frame's, less IP and UDP. */
#define NET_DATAGRAM_MAX  1472u

/* How the address in `NET_OP_INFO` was come by. */
#define NET_ADDRESS_NONE    0u      /* none yet */
#define NET_ADDRESS_GIVEN   1u      /* `NET_OP_CONFIG`, by hand */
#define NET_ADDRESS_ASKING  2u      /* DHCP, and no answer yet */
#define NET_ADDRESS_LEASED  3u      /* DHCP, and a lease */

#define NET_OK               0u
#define NET_ERR_BAD_OP       1u
#define NET_ERR_NO_CARD      2u   /* this machine has no network */
#define NET_ERR_NO_ROUTE     3u   /* nothing knows how to reach that address */
#define NET_ERR_UNREACHABLE  4u   /* nobody answered the ARP for it */
#define NET_ERR_FULL         5u   /* too many pings in flight at once */
#define NET_ERR_BAD_ADDRESS  6u
#define NET_ERR_REFUSED      7u   /* the far end said no */
#define NET_ERR_CLOSED       8u   /* the connection is over */
#define NET_ERR_TIMEOUT      9u   /* nobody answered in time */
#define NET_ERR_NO_HANDLE   10u   /* no such connection */
#define NET_ERR_NO_RESOLVER 11u   /* no DNS server is configured */
#define NET_ERR_NO_NAME     12u   /* the resolver said there is no such name */
#define NET_ERR_IN_USE      13u   /* that port is bound already */

/*
 * **How many connections at once: as many as the machine will hold.**
 *
 * It was sixteen, compiled in - "running out is an error at a known limit"
 * - because sixteen fitted the bitmask `NET_OP_POLL` named them in. The
 * slots were never given back either, so a machine had sixteen connections
 * a boot and then "too many at once" for good, which the browser's suite
 * found on its seventeenth page (30 September 2026). Diego, told: "why is 16
 * tcp connections a limit?", "we shouldnt have limits".
 *
 * So the stack's tables grow, as the kernel's pools do (`kernel/pool.h`):
 * slabs that never move and are never given back, up to a ceiling from the
 * machine's memory - a connection costs its 36 KB ring - and a slot goes
 * back when TCP is finished with it and its program has closed it. The same
 * for the echoes in flight, the names being looked up, and the programs
 * parked in a poll, which were eight, four and four.
 *
 * **A handle is a slot and a generation**, the slot in the low half and how
 * often it has been taken in the high: a program that kept one past its
 * connection's end names nothing, rather than whichever took the slot next.
 */
#define NET_HANDLE_SLOT(h)  ((uint32_t)(h))

/*
 * **And a stack started again names nothing an old one handed out**
 * (`docs/restart.md`, step 4). A fresh stack's slots would be taken from
 * their first generation again, so a program's handle from before could
 * name another program's new connection. So init holds a page for the
 * stack, its fourth capability, with how many stacks there have been; each
 * raises it as it starts, and a generation counts from that many times
 * 2^20. An old handle then names nothing and is told `NET_ERR_NO_HANDLE` -
 * which is how a program learns its connection was lost with the stack.
 */
#define NET_KEPT_MAGIC  0x4b54454eu         /* `NETK` */
#define NET_EPOCH_SHIFT 20u

/*
 * And **how the address was had**, for the same stack: init's shell asks
 * once, at boot - DHCP, or the address `.network` gives - and a stack
 * started again asks for itself, the same way.
 */
#define NET_KEPT_NONE   0u
#define NET_KEPT_DHCP   1u
#define NET_KEPT_GIVEN  2u

/* A Wi-Fi network's settings, by its name (`NET_IF_NAMED`). */
struct net_named {                          /* 72 bytes */
    uint32_t length;                        /* of `name` */
    uint8_t  name[NET_NETWORK_MAX];
    struct net_ifconf conf;
};

/* The networks a restarted stack is given back; init gives every one at boot. */
#define NET_KEPT_NAMED  48u

struct net_kept {                           /* in one page */
    uint32_t magic;
    uint32_t epoch;                         /* stacks before this one */
    uint32_t how;                           /* NET_KEPT_NONE, _DHCP, _GIVEN */
    uint8_t  address[4];                    /* when given */
    uint8_t  netmask[4];
    uint8_t  gateway[4];
    uint8_t  dns[4];
    uint32_t held;                          /* the kill switch's hold, as `NET_OP_TUN_HOLD` left it */
    uint32_t off;                           /* interfaces turned off, a bit each (`NET_OP_LINK`) */
    struct net_ifconf conf[NET_IFACES];     /* each interface's settings (`NET_OP_IFCONFIG`) */
    uint32_t named;                         /* how many of `network` are used */
    struct net_named network[NET_KEPT_NAMED];
    uint8_t  order[NET_ADAPTER_KINDS];      /* `NET_OP_ORDER`'s, or noughts */
};

_Static_assert(sizeof(struct net_adapter) == 28, "net_adapter is 28 bytes");
_Static_assert(sizeof(struct net_kept) <= 4096, "the stack's kept settings fit their page");

/*
 * **What `NET_OP_POLL` waits on: a list in a region the caller owns.**
 *
 * Not a mask any more, which is what held the connections to sixteen, and
 * not a list in the message, which would hold them to what fits in one. The
 * caller writes an entry for each connection it waits on - its handle and
 * what it wants to know - into a region it made, and sends that region with
 * the request and the count in `length`. The stack maps it while it answers,
 * writes into each entry's `got` what is so, and lets it go when it answers:
 * nothing of the caller's is kept past that, so nothing outlives it.
 *
 * `NET_WANT_ACCEPT` is for a listener: somebody has arrived. `NET_GOT_OVER`
 * is said of a connection that is finished, whichever was asked - whoever
 * was waiting on it should stop.
 */
#define NET_WANT_READ    1u
#define NET_WANT_WRITE   2u
#define NET_WANT_ACCEPT  4u
#define NET_GOT_OVER     8u
/* An entry that names no connection: ready once its `handle` is not zero,
 * which another thread of the caller's own writes while the poll is parked,
 * before it sends `NET_OP_NUDGE`. The stack only reads it. */
#define NET_WANT_WAKE   16u

struct net_poll_entry {
    uint64_t handle;
    uint32_t want;                  /* NET_WANT_*, the caller's */
    uint32_t got;                   /* NET_WANT_* and NET_GOT_OVER, the stack's */
};

/* The largest echo payload. A ping is conventionally 56 bytes of payload
 * and this is room for the ones that are not, without a message being
 * mostly padding. */
#define NET_PAYLOAD_MAX   128u
_Static_assert(sizeof(struct net_adapters) <= NET_PAYLOAD_MAX, "the adapters fit a reply");

/*
 * An address, as four bytes.
 *
 * Not a `uint32_t`, and the difference matters more than it looks. An
 * address is four numbers in a written order, not a quantity - there is no
 * arithmetic anybody should do on it - and a 32-bit integer has a byte order
 * that this protocol would then have to name. Four bytes have the order they
 * are written in.
 *
 * The same argument `struct netinfo` makes about a MAC, one layer up.
 */
struct net_addr {
    uint8_t byte[4];
};

/* A datagram's header in a ring (`NET_OP_UDP_BIND`). */
struct net_datagram {
    struct net_addr addr;           /* in: who sent it; out: where it goes */
    uint16_t port;                  /* the far end's port */
    uint16_t length;                /* the bytes that follow */
};


/* A network routed into the tunnel (`NET_OP_TUN`). */
struct net_route {
    struct net_addr addr;
    uint8_t  prefix;                /* 0 to 32 */
    uint8_t  reserved[3];
};

/* What `NET_OP_TUN` carries in its payload. */
struct net_tun {
    struct net_addr address;        /* the tunnel's own, the `.conf`'s Address */
    struct net_addr server;         /* the VPN server's: through the card, always */
    struct net_addr dns;            /* asked while a full tunnel is up; 0 for none */
    uint16_t mtu;                   /* 0 for 1420 */
    uint16_t flags;                 /* NET_TUN_* */
    uint32_t routes;                /* how many of `route` are used */
    struct net_route route[NET_TUN_ROUTES];
};

_Static_assert(sizeof(struct net_tun) <= NET_PAYLOAD_MAX, "a tunnel's shape fits a request");

/* What `NET_OP_STATS` writes: the totals, then a connection each. */
struct net_stats {
    uint64_t bytes_in;              /* every frame's, headers included */
    uint64_t bytes_out;
    uint64_t frames_in;
    uint64_t frames_out;
    uint64_t dropped_in;            /* by the stack: no room in a ring */
    uint64_t dropped_out;           /* by the stack: the card's ring full */
};

/* What a connection is, beside its TCP state. */
#define NET_KIND_TCP       1u
#define NET_KIND_LISTENER  2u
#define NET_KIND_UDP       3u
#define NET_KIND_TUN       4u

struct net_stats_conn {
    uint64_t handle;
    uint64_t bytes_in;              /* its payload, delivered to its program */
    uint64_t bytes_out;             /* its payload sent, each byte once */
    uint32_t process;               /* who opened it, as `SYS_SENDER` said */
    uint32_t kind;                  /* NET_KIND_* */
    uint32_t state;                 /* NET_TCP_*, for NET_KIND_TCP */
    struct net_addr remote;
    uint16_t local_port;
    uint16_t remote_port;
    uint32_t reserved;
};

_Static_assert(sizeof(struct net_stats) == 48, "net_stats is six counters");
_Static_assert(sizeof(struct net_stats_conn) == 48, "net_stats_conn is 48 bytes");

struct net_request {
    uint32_t op;
    uint32_t seq;                   /* the echo's sequence number */
    uint64_t handle;                /* which connection, for the TCP ops */
    uint32_t port;                  /* where to connect */
    /*
     * How long a request that parks may park, in **scheduler ticks** -
     * `TICK_HZ` of them a second, which is what `sys.sleep` and
     * `fs.wait_input` count in and what every other wait in this system
     * means by a tick. Zero is "no deadline" where the operation allows
     * one.
     *
     * **The unit is in the name because leaving it out cost this system a
     * subsystem twice.** `wmproto.lua` has the first telling at length: a
     * field called `wait` was scheduler ticks in eight call sites and
     * counter ticks in the one that read it, a factor of a quarter of a
     * million, and every animating window asked to be woken in sixteen
     * nanoseconds.
     *
     * This field was the second. Three of the four operations that read it
     * converted correctly - one of them with a comment saying "scheduler
     * ticks like every other wait in this system" - and `NET_OP_RESOLVE`
     * added it to the counter raw. A five-second lookup became twenty
     * microseconds, so the resolver answered whichever query happened to
     * beat the next sweep and timed out the rest. The browser was the only
     * caller and passed `counter_hz`, which is wrong in the same direction
     * by the same factor and therefore worked.
     *
     * A number that crosses to another process carries no units. Only its
     * name can.
     */
    uint32_t wait_ticks;

    /* For NET_OP_CONNECT: `NET_CONNECT_AT_ONCE` below, or nothing. */
    uint32_t flags;

    /*
     * For NET_OP_CONNECT and NET_OP_LISTEN: **the ring each way, at
     * least** - 0 for 64 KB, which is plenty across a room. The window
     * this end offers is the ring, and a window a round trip is the most a
     * connection can bring, so a download from far away asks for more:
     * `download.c` asks for 4 MB, which is 40 MB/s from 100 ms away. The
     * stack makes it a power of two and holds it to what the machine
     * affords (`net.c`, `ring_bytes_for`); the ring says what it got.
     */
    uint32_t ring_bytes;
    struct net_addr to;

    /* For NET_OP_CONFIG: this machine's address, its mask, the router to
     * send anything outside the mask to, and who to ask about names. */
    struct net_addr address;
    struct net_addr netmask;
    struct net_addr gateway;
    struct net_addr dns;

    uint32_t length;                /* payload bytes that follow */
    uint8_t  payload[NET_PAYLOAD_MAX];
};

/*
 * A reply, and the one field worth explaining.
 *
 * `ticks` is the physical counter, undecoded - not milliseconds. The same
 * division `hal_pointer_poll` draws by reporting device units: the counter's
 * frequency is `/Devices/cpu`'s to report and the caller's to divide by, and a
 * server that converted here would be baking in a rate that is 62.5 MHz
 * under QEMU's TCG and 24 MHz when the same machine runs natively under
 * `hvf`. That is not a hypothetical - both happen on this machine, today.
 */
struct net_reply {
    uint32_t status;
    uint32_t seq;
    uint64_t handle;                /* the connection this is about */
    uint32_t state;                 /* NET_TCP_*, for a connection; for
                                       NET_OP_UDP_BIND, the port bound */

    /* For NET_OP_POLL: how many of the entries have something to say. */
    uint32_t ready;

    struct net_addr from;
    uint32_t ttl;
    uint64_t ticks;                 /* the round trip, in counter ticks */

    /* For NET_OP_INFO. */
    uint8_t  mac[6];
    uint16_t has_card;
    struct net_addr address;
    struct net_addr netmask;
    struct net_addr gateway;
    struct net_addr dns;
    uint32_t mtu;

    /* For NET_OP_INFO: how the address was come by (`NET_ADDRESS_*`), and
     * for a lease, who gave it and for how many seconds from when. */
    uint32_t addressed_by;
    uint32_t lease_seconds;
    struct net_addr lease_from;

    uint32_t length;
    uint8_t  payload[NET_PAYLOAD_MAX];

    /*
     * For NET_OP_INFO, and after everything else so that a program linked
     * before them reads what it always read (`NET_OP_LINK`): the interface
     * frames go through (`NET_IFACE_*`), the interfaces turned off - bit
     * `1 << (NET_IFACE_x - 1)` each - the seconds a lease has left, the
     * cable's link (`NET_WIRED_*`) with its speed and duplex as its driver
     * writes them in its ring (`ethring.h`), and each interface's
     * settings, `conf[NET_IFACE_x - 1]`.
     */
    uint32_t iface;
    uint32_t off;
    uint32_t lease_left_seconds;
    uint32_t wired_link;            /* NET_WIRED_* */
    uint32_t wired_mbps;            /* 0: not said */
    uint32_t wired_duplex;          /* NET_DUPLEX_* */
    struct net_ifconf conf[NET_IFACES];
};

/*
 * What a connection is doing, as the one thing a client needs to know.
 *
 * Not TCP's state machine - that is the stack's business and has nine
 * states, most of which are about closing tidily. A client wants to know
 * whether it may write, and these are the three answers.
 */
#define NET_TCP_OPENING  1u
#define NET_TCP_OPEN     2u
#define NET_TCP_CLOSED   3u

#endif /* KOSMOS_NETPROTO_H */
