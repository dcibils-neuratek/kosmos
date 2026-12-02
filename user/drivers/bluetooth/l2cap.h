/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_L2CAP_H
#define KOSMOS_DRIVERS_BLUETOOTH_L2CAP_H

/*
 * **L2CAP on one Classic link** (`bluetooth.md` B5): the channels a HID
 * device's reports travel in, over the ACL data of one connection.
 *
 * The section numbers are the Bluetooth Core specification's, Volume 3
 * Part A: 3 for the frames, 4 for the signalling commands, 5 for the
 * configuration options, 6 for the channel's states.
 *
 * - **The signalling channel**, CID 1: every command read, several to a
 *   frame as BR/EDR allows, and answered - a connection asked for or
 *   accepted, configuration both ways, disconnection both ways, echo, and
 *   an information request answered with "no extended features".
 * - **Channels to HID's two PSMs**, 11h for control and 13h for interrupt,
 *   opened by the host or by the device: a keyboard that wakes and
 *   reconnects opens them itself.
 * - **Security before a channel opens.** A device that asks for a HID
 *   channel on a link not yet authenticated and encrypted is answered
 *   "pending, authentication", and `L2CAP_NOTE_SECURITY` tells the caller
 *   to start it; `l2cap_secured` then answers every waiting request. A PSM
 *   that is not HID's is refused, since nothing else listens.
 * - **Basic mode only**, an MTU of 672 - the default - asked of every
 *   channel, and the other side's MTU read and kept. A device that refuses
 *   our configuration has its channel closed: every HID device takes the
 *   default, and a second round of offers would be code for a device that
 *   does not exist.
 *
 * **Pure**: it is handed whole frames and writes the frames to send and
 * what happened into a `struct l2cap_out`. It knows nothing of HCI, ACL or
 * handles, so the caller fragments what it sends and reassembles what it
 * receives (`hci_acl_assemble`), and `tools/test_l2cap.c` walks it on the
 * Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#define L2CAP_HEADER              4u        /* length, channel ID (3.1) */

#define L2CAP_CID_SIGNALLING      0x0001u
#define L2CAP_CID_DYNAMIC         0x0040u   /* the first a channel may take */

#define L2CAP_PSM_HID_CONTROL     0x0011u
#define L2CAP_PSM_HID_INTERRUPT   0x0013u

#define L2CAP_MTU                 672u      /* the default, and ours (5.1) */
#define L2CAP_MTU_LEAST           48u       /* the least BR/EDR allows */

/* Signalling codes (4). */
#define L2CAP_COMMAND_REJECT      0x01u
#define L2CAP_CONNECTION_REQUEST  0x02u
#define L2CAP_CONNECTION_RESPONSE 0x03u
#define L2CAP_CONFIGURE_REQUEST   0x04u
#define L2CAP_CONFIGURE_RESPONSE  0x05u
#define L2CAP_DISCONNECT_REQUEST  0x06u
#define L2CAP_DISCONNECT_RESPONSE 0x07u
#define L2CAP_ECHO_REQUEST        0x08u
#define L2CAP_ECHO_RESPONSE       0x09u
#define L2CAP_INFO_REQUEST        0x0Au
#define L2CAP_INFO_RESPONSE       0x0Bu

/* Connection Response results (4.3). */
#define L2CAP_CONNECT_OK          0x0000u
#define L2CAP_CONNECT_PENDING     0x0001u
#define L2CAP_CONNECT_NO_PSM      0x0002u
#define L2CAP_CONNECT_SECURITY    0x0003u
#define L2CAP_CONNECT_NO_ROOM     0x0004u
#define L2CAP_CONNECT_BAD_SCID    0x0006u
#define L2CAP_CONNECT_SCID_TAKEN  0x0007u

/* Configuration Response results (4.5). */
#define L2CAP_CONFIG_OK           0x0000u
#define L2CAP_CONFIG_UNACCEPTABLE 0x0001u
#define L2CAP_CONFIG_REJECTED     0x0002u
#define L2CAP_CONFIG_UNKNOWN      0x0003u
#define L2CAP_CONFIG_PENDING      0x0004u

/* Command Reject reasons (4.1). */
#define L2CAP_REJECT_NOT_UNDERSTOOD 0x0000u
#define L2CAP_REJECT_BAD_CID        0x0002u

/* A link's channels at once: HID needs two; room for a device that closes
 * one and opens it again before the old one's answer comes. */
#define L2CAP_CHANNELS            4u

enum l2cap_state {
    L2CAP_CLOSED = 0,
    L2CAP_WAIT_CONNECT,         /* our Connection Request sent */
    L2CAP_WAIT_SECURE,          /* theirs answered pending, for security */
    L2CAP_CONFIG,               /* connected; configuring both ways */
    L2CAP_OPEN,
    L2CAP_WAIT_DISCONNECT,      /* our Disconnection Request sent */
};

struct l2cap_channel {
    uint8_t  state;             /* enum l2cap_state */
    bool     initiator;         /* we asked for it */
    bool     ours_done;         /* our configuration accepted */
    bool     theirs_done;       /* theirs accepted */
    uint8_t  ident;             /* of the request whose answer is awaited */
    uint16_t psm;
    uint16_t local;             /* our CID: what the device sends to */
    uint16_t remote;            /* theirs: what we send to */
    uint16_t remote_mtu;        /* the most we may send them */
};

struct l2cap_link {
    struct l2cap_channel ch[L2CAP_CHANNELS];
    uint8_t  next_ident;
    bool     secure;            /* authenticated and encrypted */
    unsigned refused;           /* frames or commands not read: malformed */
    unsigned dropped;           /* answers there was no room in `out` for */
};

/* What happened, for the caller. */
enum l2cap_note_kind {
    L2CAP_NOTE_OPEN = 1,        /* `cid`, `psm`: configured both ways */
    L2CAP_NOTE_CLOSED,          /* `cid`, `psm`; `result` when refused */
    L2CAP_NOTE_DATA,            /* `cid`, `psm`: `data`, `length` */
    L2CAP_NOTE_SECURITY,        /* a device waits for the link's security */
};

struct l2cap_note {
    uint8_t        kind;
    uint16_t       cid;
    uint16_t       psm;
    uint16_t       result;
    const uint8_t *data;        /* into the frame given to `l2cap_input` */
    unsigned       length;
};

/*
 * A step's frames and notes, in order. A frame holds the L2CAP header and
 * everything after it; ours are small - a signalling command, a byte of
 * HID - so 64 bytes is room for all of them.
 */
#define L2CAP_OUT_FRAMES          8u
#define L2CAP_OUT_FRAME           64u
#define L2CAP_OUT_NOTES           8u

struct l2cap_out {
    uint8_t           frame[L2CAP_OUT_FRAMES][L2CAP_OUT_FRAME];
    unsigned          length[L2CAP_OUT_FRAMES];
    unsigned          frames;
    struct l2cap_note note[L2CAP_OUT_NOTES];
    unsigned          notes;
};

void l2cap_start(struct l2cap_link *l);

/* `out` emptied, for the next step. */
void l2cap_out_clear(struct l2cap_out *out);

/* Ask the device for a channel to `psm`: our CID, or 0 when every channel
 * is taken or `out` is full. */
uint16_t l2cap_connect(struct l2cap_link *l, uint16_t psm,
                       struct l2cap_out *out);

/* One whole frame from the device, its header included. */
void l2cap_input(struct l2cap_link *l, const uint8_t *frame, unsigned length,
                 struct l2cap_out *out);

/* `length` bytes on our channel `cid`, which must be open; at most what a
 * frame of ours holds and the device's MTU allows. */
bool l2cap_send(struct l2cap_link *l, uint16_t cid, const uint8_t *data,
                unsigned length, struct l2cap_out *out);

/* Close our channel `cid`. */
void l2cap_disconnect(struct l2cap_link *l, uint16_t cid,
                      struct l2cap_out *out);

/* The link is now authenticated and encrypted: every request that waited
 * for it is answered and configured. */
void l2cap_secured(struct l2cap_link *l, struct l2cap_out *out);

/* Whether a channel to `psm` exists in any state but closed: opened by
 * either side, open or on its way. */
bool l2cap_has_psm(const struct l2cap_link *l, uint16_t psm);

/* Our channel `cid`, or 0. */
const struct l2cap_channel *l2cap_channel(const struct l2cap_link *l,
                                          uint16_t cid);

#endif
