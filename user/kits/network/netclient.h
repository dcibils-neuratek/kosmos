/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Network Kit from C (`netclient.c`, `docs/maps.md` M6b): a TCP
 * connection to another machine for code with no Lua - a server, a kit's C.
 * The Lua door is `net_kosmos.c`; this is the same conversation with the
 * network server (`netproto.h`) and the same shared rings (`tcpring.h`).
 *
 * Nothing here waits but `net_client_resolve`, which parks the caller for
 * as long as it is told to: a name is one question, asked once and kept.
 */

#ifndef KOSMOS_NET_CLIENT_H
#define KOSMOS_NET_CLIENT_H

#include <stddef.h>
#include <stdint.h>

#include "netproto.h"
#include "tcpring.h"

#ifdef __cplusplus
extern "C" {
#endif

struct net_conn {
    struct tcp_ring *ring;          /* shared with the stack */
    long             region;        /* its capability */
    uint64_t         handle;        /* the stack's name for it */
    uint64_t         received;      /* bytes read so far */
    int              open;
    uint8_t          peer[4];       /* accepted: who it is from (smbd's Connected now) */
};

/* The capability to the network server this process was given. Every
 * call below refuses until it has one. */
void     net_client_start(long net_cap);
/* The stack's capability the runner handed over, or -1: for a process
 * handing it on to one it starts (`docs/w7.md` W7a's launcher). */
long     net_client_cap(void);

/* This machine's address and netmask, as NET_OP_INFO says them: NET_OK, or
 * why not. All zeroes while it has none. */
uint32_t net_client_address(uint8_t address[4], uint8_t netmask[4]);


/*
 * A connection to `address` (four bytes, in order) at `port`, begun and
 * answered at once: the ring is there to write into while the handshake
 * goes on. `NET_OK`, or what the stack refused it with.
 */
uint32_t net_client_connect(struct net_conn *c, const uint8_t address[4], uint16_t port);

/* The same, with a ring of at least `ring_bytes` each way - 0 for the
 * default - for a connection that brings much from far away, since the
 * window a round trip is the ring (`netproto.h`, `ring_bytes`). */
uint32_t net_client_connect_ring(struct net_conn *c, const uint8_t address[4], uint16_t port,
                                 uint32_t ring_bytes);

/* The same, answered only when the connection is open - `NET_OK` - or has
 * failed: `NET_ERR_REFUSED`, `NET_ERR_TIMEOUT`, `NET_ERR_UNREACHABLE`. The
 * two above answer at once with the connection still opening, and a
 * refusal shows as a ring closed before anything arrived; this is the
 * blocking `connect` of the POSIX layer's sockets (W3e), which has to say
 * which it was. */
uint32_t net_client_connect_wait(struct net_conn *c, const uint8_t address[4], uint16_t port,
                                 uint32_t ring_bytes);

/* Bytes to send: how many the ring took (0 when it is full), -1 when the
 * connection is over. The stack is told there is something to send. */
long     net_client_write(struct net_conn *c, const void *p, size_t n);

/* Bytes that arrived, up to `max`: how many; 0 when none yet; -1 when the
 * connection is over and nothing is left to read. */
long     net_client_read(struct net_conn *c, void *buf, size_t max);

/* Whether the far end has finished (bytes may still be left to read). */
int      net_client_over(const struct net_conn *c);

/* This end done sending - a FIN, once the ring has gone out - with the
 * ring kept, so what the far end still says can be read: `shutdown`. */
void     net_client_shutdown(struct net_conn *c);

/* This end done, and the ring given back. */
void     net_client_close(struct net_conn *c);

/* A name's address, waiting at most `wait_ticks` scheduler ticks for the
 * resolver. A name that is four numbers is answered without asking. */
uint32_t net_client_resolve(const char *name, uint8_t address[4], uint32_t wait_ticks);

/*
 * **A server's half** (`docs/sharing.md` N12a, for `smbd`): answering on a
 * port, taking who arrives, and waiting on many connections at once - the
 * stack's `NET_OP_LISTEN`, `ACCEPT` and `POLL`, as `net_kosmos.c` asks them
 * for Lua.
 */

/* Answer on `port`: `NET_OK` and the listener's handle, or the refusal. */
uint32_t net_client_listen(uint16_t port, uint64_t *listener);

/* Stop answering: the port is free, and whoever was waiting is refused. */
void net_client_unlisten(uint64_t listener);

/* Who arrived on `listener`, waiting at most `wait_ticks` scheduler ticks
 * (0 for ever): `NET_OK` and an open connection with its rings, or the
 * stack's answer - `NET_ERR_TIMEOUT` when nobody came. */
uint32_t net_client_accept(uint64_t listener, uint32_t wait_ticks, struct net_conn *c);

/* Wait until any of `n` entries has what it wants, at most `wait_ticks`
 * (0 for ever): each entry's `got` written, and `NET_OK`; the entries are
 * the caller's, copied into a region kept here and grown as asked. */
uint32_t net_client_poll(struct net_poll_entry *set, uint32_t n, uint32_t wait_ticks);

/* **Waking a poll from another thread** (W7b). `net_client_poll_woken` is
 * `net_client_poll` whose set may hold one entry with `NET_WANT_WAKE`: that
 * entry is ready once `net_client_wake` has been called since `wakes` -
 * what `net_client_wakes` said before the caller looked at what it waits
 * on - so a wake between the looking and the parking is not lost.
 * `net_client_wake` marks every such poll this process has parked and asks
 * the stack to look again; it is what a pipe's writer calls. */
uint32_t net_client_wakes(void);
void     net_client_wake(void);
uint32_t net_client_poll_woken(struct net_poll_entry *set, uint32_t n, uint32_t wait_ticks,
                               uint32_t wakes);

#ifdef __cplusplus
}
#endif

#endif
