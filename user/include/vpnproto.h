/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_VPNPROTO_H
#define KOSMOS_VPNPROTO_H

#include <stdint.h>

#include "netproto.h"

/*
 * What `/Network/VPN` is asked, and what it answers (`docs/vpn.md` V4):
 * `wgd`'s door, a declared shape as every server's is.
 *
 * **One VPN on at a time**, named: what `UP` carries is everything a
 * `.conf` says but its private key, which is kept in the keyring under the
 * VPN's name (the `vpn` door, wgd's alone) and never travels back out. So
 * Network and `vpn` at the prompt hand a private key over once - `KEEP_KEY`,
 * read from a provider's file, or `NEW_KEY`, made here - and are told its
 * public key, which is all they show.
 *
 * **The server's address may be a name** (`Endpoint = vpn.example.net:51820`,
 * as most providers write it): `wgd` asks the stack for it through the card,
 * before the tunnel exists, and routes it around the tunnel from then on.
 *
 * Times are seconds from `time()`, named `_unix` (`CLAUDE.md`, *Two
 * clocks*); counts are counts.
 */

#define VPN_OP_UP        1u     /* `config`: connect, the key from the keyring */
#define VPN_OP_DOWN      2u     /* the tunnel down, its keys forgotten */
#define VPN_OP_STATUS    3u     /* what is on, and how it is going */
#define VPN_OP_KEEP_KEY  4u     /* `key` kept for `config.name`; its public key answered */
#define VPN_OP_NEW_KEY   5u     /* a key pair made here for `config.name`; the same */
#define VPN_OP_PUBLIC    6u     /* the public key of what is kept for `config.name` */
#define VPN_OP_FORGET    7u     /* the key kept for `config.name`, forgotten */

#define VPN_NAME_MAX      32u
#define VPN_HOST_MAX      64u
#define VPN_ALLOWED_MAX    8u   /* the WireGuard Kit's WG_ALLOWED_MAX */
#define VPN_KEY_BYTES     32u

#define VPN_KILL_SWITCH   1u    /* nothing out while a full tunnel is down */
#define VPN_HAS_PSK       2u    /* `psk` is the `.conf`'s PresharedKey */
#define VPN_TUNNEL_OPEN   4u    /* a reply's: `tun0` is open, so the kill switch holds -
                                 * `UP` answers before it is (`wgd.c`) */

/* A network the peer's packets may come from and that is routed into the
 * tunnel: AllowedIPs. IPv4 alone, as the stack is. */
struct vpn_allowed {
    struct net_addr addr;
    uint8_t  prefix;            /* 0 to 32; 0.0.0.0/0 is a full tunnel */
    uint8_t  reserved[3];
};

struct vpn_config {
    char     name[VPN_NAME_MAX];        /* the VPN's, and its key's in the keyring */
    char     endpoint_host[VPN_HOST_MAX]; /* an address written out, or a name */
    uint8_t  peer_public[VPN_KEY_BYTES];
    uint8_t  psk[VPN_KEY_BYTES];
    struct net_addr address;            /* this machine's inside: Address */
    struct net_addr dns;                /* DNS, or 0 */
    uint16_t endpoint_port;
    uint16_t mtu;                       /* 0 for 1420 */
    uint16_t keepalive_s;               /* PersistentKeepalive, 0 off */
    uint16_t flags;                     /* VPN_* */
    uint32_t allowed_n;
    struct vpn_allowed allowed[VPN_ALLOWED_MAX];
};

struct vpn_request {
    uint32_t op;
    uint32_t key_bytes;                 /* 32 for KEEP_KEY, else 0 */
    uint8_t  key[VPN_KEY_BYTES];        /* KEEP_KEY's private key */
    struct vpn_config config;
};

/* What is so. */
#define VPN_STATE_OFF         0u
#define VPN_STATE_CONNECTING  1u    /* asked to be on; no session with the server yet */
#define VPN_STATE_UP          2u    /* a session, and the stack routing through it */

struct vpn_reply {
    uint32_t error;                     /* VPN_ERR_*, 0 when done */
    uint32_t state;                     /* VPN_STATE_* */
    char     name[VPN_NAME_MAX];        /* the VPN that is on, if any */
    uint8_t  public_key[VPN_KEY_BYTES]; /* the KEY ops', and STATUS's own */
    struct net_addr endpoint;           /* the server, its name resolved */
    struct net_addr address;
    uint16_t endpoint_port;
    uint16_t flags;                     /* VPN_* of what is on */
    uint32_t problem;                   /* VPN_ERR_* of the last try to connect, or 0 */
    uint64_t since_unix;                /* asked to be on */
    uint64_t handshake_unix;            /* the last session made, or 0 */
    uint64_t handshakes;
    uint64_t tx_bytes, rx_bytes;        /* inner packets' bytes, each way */
    uint64_t tx_packets, rx_packets;
    uint64_t refused;                   /* datagrams that failed WireGuard's checks */
    uint64_t killed;                    /* packets the kill switch dropped */
};

/* Errors are numbers; the sentence is the window's or the prompt's. */
#define VPN_ERR_BAD_OP       1u
#define VPN_ERR_BAD_CONFIG   2u     /* a name, a key or a network that cannot be */
#define VPN_ERR_NO_KEY       3u     /* nothing kept for that name */
#define VPN_ERR_KEYRING      4u     /* the keyring would not keep or give it */
#define VPN_ERR_NO_NETWORK   5u     /* no card, or no address on it yet */
#define VPN_ERR_NO_SERVER    6u     /* the server's name did not resolve */
#define VPN_ERR_TUNNEL       7u     /* the stack would not open tun0 */
#define VPN_ERR_PORT         8u     /* no UDP port for the server's datagrams */

_Static_assert(sizeof(struct vpn_allowed) == 8, "vpn_allowed has no padding");
_Static_assert(sizeof(struct vpn_config) == 244, "vpn_config has no padding");
_Static_assert(sizeof(struct vpn_request) == 284, "vpn_request has no padding");
_Static_assert(sizeof(struct vpn_reply) == 160, "vpn_reply has no padding");
_Static_assert(sizeof(struct vpn_request) <= 2048, "a request fits in one message");

/*
 * **The VPN that is on, kept past `wgd`** (`docs/restart.md`, step 4): a
 * page init makes and hands to `wgd` as its seventh capability, holding it
 * while `wgd` - and the network stack - come and go. `UP` writes the
 * configuration there, never the key, which the keyring keeps; `DOWN`
 * clears it; a `wgd` started again asks its own door for that `UP`, which
 * checks it as it checks any. It lived in the stack until the stack came
 * back from a death too (0.12.135-0.12.140).
 */
#define VPN_KEPT_MAGIC  0x4b4e5056u         /* `VPNK` */

struct vpn_kept {
    uint32_t magic;
    uint32_t on;                            /* 1 while `config` is the VPN that is on */
    struct vpn_config config;
};

_Static_assert(sizeof(struct vpn_kept) <= 4096, "what wgd keeps fits a page");

#endif /* KOSMOS_VPNPROTO_H */
