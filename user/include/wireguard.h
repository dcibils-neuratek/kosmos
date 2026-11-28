/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The WireGuard Kit (`docs/vpn.md` V2): the protocol, and nothing that
 * reaches a device. It is handed bytes and the time and hands bytes back,
 * through the three functions in `struct wg_io`, so `wgd` runs it on
 * Kosmos with a tun ring and a UDP port, and `tools/test_wireguard.c` runs
 * it on the Mac against `wireguard-go` with a socket - the same code.
 *
 * **One interface, one peer.** A Kosmos tunnel is a client of one server,
 * which is what every `.conf` a provider hands out describes; a second
 * peer is a second `struct wg`. So there is no index table to search and
 * no peer to look up from a key: an initiation that is not from the one
 * peer configured is refused by its decryption, which is the check
 * WireGuard itself makes.
 *
 * **What it is**, from the WireGuard paper (Donenfeld, NDSS 2017, section
 * 5): Noise IKpsk2 for the handshake - two messages, one round trip, both
 * sides' static keys and an ephemeral pair each, an optional pre-shared
 * key mixed in last - then transport data under ChaCha20-Poly1305 with a
 * 64-bit counter as the nonce and a sliding window against replays; the
 * cookie reply as the answer to a flood; and the timers that rekey every
 * two minutes, retry a lost handshake, send a keepalive when the peer
 * would otherwise wonder, and forget every key after nine minutes alone.
 *
 * **The time** is two numbers the caller supplies on every call:
 * `ms`, a monotonic clock in milliseconds, which every timer reads; and
 * `unix_ns`, the wall clock, read only for the TAI64N timestamp an
 * initiation carries - a responder refuses one not newer than the last,
 * so it must not go backwards across a restart, and nothing else depends
 * on it being right.
 */
#ifndef KOSMOS_WIREGUARD_H
#define KOSMOS_WIREGUARD_H

#include <stddef.h>
#include <stdint.h>

/* The largest IP packet the kit carries, and the largest datagram it makes
 * of one: a 16-byte header, the packet padded to 16, and the tag. */
#define WG_PACKET_MAX   1500
#define WG_DATAGRAM_MAX (16 + WG_PACKET_MAX + 16 + 16)

/* Packets held while there is no session, sent when one arrives. */
#define WG_QUEUE        16

/* The addresses the peer may send from, its AllowedIPs. */
#define WG_ALLOWED_MAX  8

/* The replay window, in 64-bit words: 2048 counters below the greatest. */
#define WG_WINDOW_WORDS 32

/* The message types on the wire, in their first byte. */
enum {
    WG_INITIATION = 1,
    WG_RESPONSE   = 2,
    WG_COOKIE     = 3,
    WG_DATA       = 4,
};

struct wg_io {
    void *ctx;
    /* A datagram for the peer's endpoint. */
    void (*to_peer)(void *ctx, const uint8_t *datagram, size_t bytes);
    /* An IP packet that arrived through the tunnel, its padding removed. */
    void (*to_tunnel)(void *ctx, const uint8_t *packet, size_t bytes);
    /* Bytes from a generator fit for keys: ephemeral keys, indices, jitter. */
    void (*random)(void *ctx, void *out, size_t bytes);
};

struct wg_now {
    uint64_t ms;
    uint64_t unix_ns;
};

struct wg_allowed {
    uint8_t  addr[16];          /* IPv4 in the first four bytes */
    uint8_t  version;           /* 4 or 6 */
    uint8_t  prefix;
};

struct wg_config {
    uint8_t  private_key[32];
    uint8_t  peer_public[32];
    uint8_t  psk[32];           /* zeros when there is none, as Noise says */
    unsigned keepalive_s;       /* PersistentKeepalive; 0 is off */
    struct wg_allowed allowed[WG_ALLOWED_MAX];
    unsigned allowed_n;
};

/* A session's keys, and what is known of them. */
struct wg_keypair {
    int      valid;
    int      initiator;         /* we sent the initiation that made it */
    int      confirmed;         /* a responder's, once the peer used it */
    uint32_t local, remote;     /* receiver indices: ours, and the peer's */
    uint8_t  send[32], recv[32];
    uint64_t send_counter;
    uint64_t created_ms;
    /* The replay window, RFC 6479's shape: the greatest counter seen and a
     * ring of bits below it. */
    uint64_t recv_top;
    uint64_t window[WG_WINDOW_WORDS];
};

struct wg_handshake {
    int      state;             /* none, initiation sent, response sent */
    uint32_t local, remote;
    uint8_t  hash[32], chain[32];
    uint8_t  e_priv[32], e_pub[32];
    uint8_t  remote_e[32];
    uint64_t started_ms;        /* the first attempt of this round */
    uint64_t sent_ms;           /* the last initiation sent */
    uint64_t jitter_ms;
    uint8_t  last_mac1[16];     /* the mac1 a cookie reply answers */
};

struct wg_status {
    int      up;                /* a current keypair to send with */
    uint64_t handshake_ms;      /* when the current one was made, or 0 */
    uint64_t tx_bytes, rx_bytes;
    uint64_t tx_packets, rx_packets;
    uint64_t handshakes;        /* completed, either side */
    uint64_t refused;           /* datagrams dropped: forged, replayed, stale */
};

struct wg {
    struct wg_config cfg;
    struct wg_io     io;

    uint8_t  public_key[32];
    uint8_t  static_dh[32];         /* DH(our static, the peer's static) */
    uint8_t  mac1_key_peer[32];     /* HASH("mac1----" || peer's public) */
    uint8_t  mac1_key_self[32];     /* ... || ours, for what arrives */
    uint8_t  cookie_key_peer[32];   /* HASH("cookie--" || peer's public) */
    uint8_t  cookie_key_self[32];

    struct wg_handshake hs;
    struct wg_keypair   current, previous, next;

    uint8_t  greatest_timestamp[12];
    uint64_t last_initiation_ms;    /* the last one accepted, for floods */

    /* The cookie we were given, and the secret ours are made from. */
    uint8_t  cookie[16];
    uint64_t cookie_ms;
    int      have_cookie;
    uint8_t  cookie_secret[32];
    uint64_t cookie_secret_ms;
    int      under_load;            /* set by the caller: answer with cookies */

    uint64_t last_sent_ms, last_received_ms;    /* any datagram */
    uint64_t last_data_received_ms, last_data_sent_ms;
    uint64_t last_keepalive_ms;
    uint64_t last_handshake_ms;     /* the last one completed */
    int      want_handshake;        /* a packet is waiting for a session */

    uint8_t  queue[WG_QUEUE][WG_PACKET_MAX];
    uint16_t queue_bytes[WG_QUEUE];
    unsigned queue_n;

    struct wg_status st;
};

/* A public key from a private one. */
void wg_public_key(const uint8_t private_key[32], uint8_t public_key[32]);

/* 0, or -1 if the configuration cannot work: a private or public key whose
 * Diffie-Hellman result is all zeros. */
int  wg_init(struct wg *wg, const struct wg_config *cfg, const struct wg_io *io,
             struct wg_now now);

/* An IP packet to send through the tunnel: sealed and handed to `to_peer`,
 * or held and a handshake begun when there is no session yet. */
void wg_from_tunnel(struct wg *wg, struct wg_now now,
                    const uint8_t *packet, size_t bytes);

/* A datagram from the peer's endpoint. `source` is its address and port as
 * bytes, which only a cookie is made from. */
void wg_from_peer(struct wg *wg, struct wg_now now,
                  const uint8_t *datagram, size_t bytes,
                  const uint8_t *source, size_t source_bytes);

/* The timers. Called often enough - every 100 ms or so - and whenever
 * nothing else happened, it retries, rekeys, keeps alive and forgets. */
void wg_tick(struct wg *wg, struct wg_now now);

/* Begin a handshake now, as connecting does before any packet exists. */
void wg_connect(struct wg *wg, struct wg_now now);

/* Every key and every packet forgotten, as disconnecting does. */
void wg_clear(struct wg *wg);

#endif /* KOSMOS_WIREGUARD_H */
