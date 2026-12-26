/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firewall's shapes (`docs/firewall.md`): what `firewalld` hands the
 * network stack, what the stack tells it back, and what `/Network/Firewall`
 * answers to the Firewall window and the `fw` program.
 */
#ifndef KOSMOS_FWPROTO_H
#define KOSMOS_FWPROTO_H

#include <stdint.h>

#include "netproto.h"

#define FW_PROGRAM_MAX 128u     /* the file a program runs, or a server's name */
#define FW_NAME_MAX     32u
#define FW_CHOSEN_MAX  256u     /* computers chosen for one program */

/* Who may reach a program. */
#define FW_NOBODY  0u
#define FW_CHOSEN  1u
#define FW_LOCAL   2u
#define FW_ANYONE  3u

/* Flags of the whole firewall. */
#define FW_ON      1u           /* it decides; without it everything comes in */
#define FW_PING    2u           /* ping answered on a Home network */
#define FW_GUARD   4u           /* an address that fails to sign in is blocked */
#define FW_CUT     8u           /* disconnected: nothing in and nothing out */
#define FW_FLAGS  15u

/* Why somebody was stopped. */
#define FW_YES           0u     /* was not */
#define FW_WHY_CLOSED    1u     /* no rules yet, or everything disconnected */
#define FW_WHY_BLOCKED   2u     /* the address is blocked */
#define FW_WHY_PUBLIC    3u     /* a Public network */
#define FW_WHY_NOBODY    4u     /* the program is for nobody */
#define FW_WHY_CHOSEN    5u     /* for chosen computers, and it is not one */
#define FW_WHY_OUTSIDE   6u     /* for the local network, and it is not on it */
#define FW_WHY_UNUSED    7u     /* nothing listens on that port */
#define FW_WHY_PASSWORDS 8u     /* too many wrong passwords */

/*
 * A network, as it is told from another. For a cable, its router's hardware
 * address; for Wi-Fi, that and the network's name; for a VPN, this machine's
 * address inside it, in `name`. A cable with no router has zeros.
 */
#define FW_NET_NONE  0u
#define FW_NET_CABLE 1u
#define FW_NET_WIFI  2u
#define FW_NET_VPN   3u

struct fw_network {
    uint8_t kind;
    uint8_t length;             /* of `name` */
    uint8_t router[6];
    uint8_t name[FW_NAME_MAX];
};

/*
 * The rules, whole, in a region: this, then `homes` networks, `programs`
 * rules, `chosen` addresses and `blocked` addresses.
 */
#define FW_RULES_MAGIC 0x4c525746u      /* `FWRL` */

struct fw_program {
    char     file[FW_PROGRAM_MAX];
    uint32_t reach;             /* FW_NOBODY to FW_ANYONE */
    uint32_t first, count;      /* its chosen computers */
    uint32_t reserved;
};

struct fw_rules {
    uint32_t magic;
    uint32_t flags;
    uint32_t homes, programs, chosen, blocked;
    uint32_t reserved[2];
};

/*
 * What the stack knows, written into a region it is handed: this, then
 * `listeners` programs waiting for others and `stops` rows of who was
 * stopped. `ruled` is false in a stack that has no rules.
 */
struct fw_listener {
    char     file[FW_PROGRAM_MAX];
    uint32_t port;
    uint32_t datagrams;         /* 1 for UDP, 0 for TCP */
};

struct fw_stop {
    char     program[FW_PROGRAM_MAX];   /* the one it tried to reach, or empty */
    struct net_addr from;
    uint32_t why;
    uint32_t id;                /* from 1, a new one for each row made */
    uint32_t count;
    uint32_t fresh;             /* of `count`, those since this was last asked */
    uint32_t port;              /* the last one tried; 0 for ping */
    uint32_t ports;             /* how many different ones, up to FW_STOP_PORTS */
    uint32_t ago_s;
};

struct fw_seen {
    uint32_t ruled;
    uint32_t home, vpn_home;    /* whether each network is a Home one */
    uint32_t listeners, stops;
    uint32_t reserved[3];
    struct fw_network here, vpn;
};

/*
 * `/Network/Firewall`. The lists are read a row at a time: `index` from 0,
 * and FW_ERR_END past the last.
 */
#define FW_OP_STATUS    1u
#define FW_OP_FLAGS     2u      /* `flags`, those of them in `mask` */
#define FW_OP_NETWORK   3u      /* `value` 1 for Home; `index` 1 for the VPN's */
#define FW_OP_PROGRAM   4u      /* `program`, `value` its reach, `chosen` */
#define FW_OP_BLOCK     5u      /* `address` */
#define FW_OP_UNBLOCK   6u
#define FW_OP_PROGRAMS  7u      /* a listener or a rule */
#define FW_OP_BLOCKS    8u
#define FW_OP_ACTIVITY  9u      /* the newest first */
#define FW_OP_CLEAR    10u      /* the activity forgotten */
#define FW_OP_RESET    11u      /* settings that cannot be read, put aside */

#define FW_ERR_BAD_OP   1u
#define FW_ERR_BAD      2u      /* a program, a reach or an address that cannot be */
#define FW_ERR_END      3u
#define FW_ERR_NETWORK  4u      /* it is on no network to mark */
#define FW_ERR_MEMORY   5u
#define FW_ERR_SETTINGS 6u      /* the settings cannot be read: `line` */

struct fw_request {
    uint32_t op;
    uint32_t flags, mask;
    uint32_t value;
    uint32_t index;
    uint32_t count;             /* of `chosen` */
    struct net_addr address;
    uint32_t reserved;
    char     program[FW_PROGRAM_MAX];
    struct net_addr chosen[FW_CHOSEN_MAX];
};

struct fw_reply {
    uint32_t error;
    uint32_t flags;             /* the firewall's, or a row's reach or why */
    uint32_t home, vpn_home;
    uint32_t stopped;           /* status: refused today, and from how many */
    uint32_t addresses;
    uint32_t line;              /* status: the settings' line that cannot be read */
    uint32_t count;             /* a row's: chosen computers, or times */
    uint32_t port;
    uint32_t ports;
    uint32_t datagrams;
    uint32_t left_s;            /* a block's, 0 for one that stays */
    uint32_t running;           /* a program's: it is listening now */
    struct net_addr address;
    uint64_t at_unix;
    struct fw_network here, vpn;
    char     program[FW_PROGRAM_MAX];
    struct net_addr chosen[FW_CHOSEN_MAX];
};

_Static_assert(sizeof(struct fw_network) == 40, "a network has no padding");
_Static_assert(sizeof(struct fw_program) == 144, "a rule has no padding");
_Static_assert(sizeof(struct fw_rules) == 32, "the rules' head has no padding");
_Static_assert(sizeof(struct fw_stop) == 160, "a stop has no padding");
_Static_assert(sizeof(struct fw_seen) == 112, "what the stack knows has no padding");
_Static_assert(sizeof(struct fw_request) == 1184, "a request has no padding");
_Static_assert(sizeof(struct fw_reply) == 1296, "a reply has no padding");

#endif
