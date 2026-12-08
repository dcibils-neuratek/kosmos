/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_CLASSIC_H
#define KOSMOS_DRIVERS_BLUETOOTH_CLASSIC_H

/*
 * **A Classic keyboard, connected, paired and typing** (`bluetooth.md` B5):
 * the host stack's decisions for Bluetooth BR/EDR, from the HCI events and
 * ACL data that come up to the commands and ACL data that go down and the
 * keys that reach the system.
 *
 * In the order it happens for a keyboard paired for the first time:
 *
 * 1. **Connection** (Volume 4 Part E 7.1.5): Create Connection, then
 *    Connection Complete with a handle. And the other way: a paired
 *    keyboard that wakes pages us - the controller says Connection Request
 *    - and is accepted (7.1.8), as is the one being paired; any other
 *    device is rejected, since nothing connects to Kosmos uninvited.
 * 2. **Secure Simple Pairing** (Volume 2 Part H 7, Volume 3 Part C 5.2):
 *    Authentication Requested; a Link Key Request answered with the key
 *    kept, or negatively the first time; IO Capability Request answered
 *    **DisplayOnly** - this machine shows six digits and the keyboard types
 *    them - with MITM protection and general bonding; User Passkey
 *    Notification, the digits kept for whoever shows them; a Keypress
 *    Notification as each is typed; Simple Pairing Complete; Link Key
 *    Notification, the key kept in memory; Authentication Complete; then
 *    Set Connection Encryption, and Encryption Change. The controller does
 *    the cryptography; this answers its questions. A device that asks for
 *    legacy pairing's PIN is refused: every keyboard since Bluetooth 2.1
 *    speaks SSP. Numeric comparison's question, which only a device with
 *    nothing to type on brings, is answered yes - Just Works, as a mouse
 *    pairs.
 * 3. **L2CAP** (`l2cap.h`): ACL put back together per connection
 *    (`hci_acl_assemble`), the signalling channel, and HID's two channels,
 *    control then interrupt - opened by us after pairing, or by the
 *    keyboard when it reconnects.
 * 4. **HID** (`bthid.h`): once both are open, the device's Report
 *    descriptor asked for by SDP (`sdp.h`), then SET_PROTOCOL - report
 *    protocol when the descriptor says where the input is, boot otherwise.
 *    Each input report's changed keys go into `out.keys`, for
 *    `kosmos_key_push`, and a mouse's movement into `out.dx` and the rest,
 *    for `kosmos_pointer_move` with `classic_buttons`. A link that goes
 *    lets go of every key and button it held.
 *
 * **ACL goes down within the controller's buffers.** Read Buffer Size said
 * how long a packet it takes and how many it holds; a frame is cut to that
 * length, one buffer is spent per packet, and Number Of Completed Packets
 * gives them back - as does a link's disconnection, for whatever it still
 * had in flight (Volume 4 Part E 4.3).
 *
 * **Keys are kept in memory, and the caller keeps them for good** (B7,
 * `bluetooth.md`): when `CLASSIC_NEWS_PAIRED` is said, `classic_key_for`
 * reads the key just made, for the caller to store in the keyring; at
 * start, before `classic_setup`'s page scan lets a keyboard call, the
 * caller hands back each key it stored with `classic_key_add`. A paired
 * keyboard that then pages us is let in, its controller asks for the key
 * and is given it - no passkey - and it opens HID's channels itself.
 * Nothing here prints one.
 *
 * **Pure**, as `station.h` is for Wi-Fi: handed one event, one ACL packet
 * or one request, it writes the commands to send, the keys and what to say
 * into a `struct classic_out`, and keeps the L2CAP frames to send until
 * `classic_next_acl` takes them. No clock, no system calls - the
 * controller times out what never comes, and says so in an event - so
 * `btsim`'s K380 and this are walked through whole pairings on the Mac by
 * `tools/test_l2cap.c`.
 */

#include <stdbool.h>
#include <stdint.h>

#include "hci_decode.h"
#include "l2cap.h"
#include "bthid.h"
#include "sdp.h"

/* Commands (Volume 4 Part E 7.1, 7.3). */
#define HCI_CREATE_CONNECTION       0x0405u
#define HCI_DISCONNECT              0x0406u
#define HCI_ACCEPT_CONNECTION       0x0409u
#define HCI_REJECT_CONNECTION       0x040Au
#define HCI_LINK_KEY_REPLY          0x040Bu
#define HCI_LINK_KEY_NEGATIVE       0x040Cu
#define HCI_PIN_CODE_NEGATIVE       0x040Eu
#define HCI_AUTH_REQUESTED          0x0411u
#define HCI_SET_ENCRYPTION          0x0413u
#define HCI_IO_CAPABILITY_REPLY     0x042Bu
#define HCI_USER_CONFIRM_REPLY      0x042Cu
#define HCI_USER_CONFIRM_NEGATIVE   0x042Du
#define HCI_USER_PASSKEY_NEGATIVE   0x042Fu
#define HCI_IO_CAPABILITY_NEGATIVE  0x0434u
#define HCI_WRITE_SCAN_ENABLE       0x0C1Au
#define HCI_WRITE_SSP_MODE          0x0C56u

/* Events (7.7). */
#define HCI_EVENT_CONNECTION_COMPLETE  0x03u
#define HCI_EVENT_CONNECTION_REQUEST   0x04u
#define HCI_EVENT_DISCONNECTED         0x05u
#define HCI_EVENT_AUTH_COMPLETE        0x06u
#define HCI_EVENT_ENCRYPTION_CHANGE    0x08u
#define HCI_EVENT_COMPLETED_PACKETS    0x13u
#define HCI_EVENT_PIN_CODE_REQUEST     0x16u
#define HCI_EVENT_LINK_KEY_REQUEST     0x17u
#define HCI_EVENT_LINK_KEY             0x18u
#define HCI_EVENT_IO_CAPABILITY_REQUEST  0x31u
#define HCI_EVENT_IO_CAPABILITY_RESPONSE 0x32u
#define HCI_EVENT_USER_CONFIRM_REQUEST 0x33u
#define HCI_EVENT_USER_PASSKEY_REQUEST 0x34u
#define HCI_EVENT_PAIRING_COMPLETE     0x36u
#define HCI_EVENT_PASSKEY_NOTIFICATION 0x3Bu
#define HCI_EVENT_KEYPRESS             0x3Cu

/* IO capabilities and authentication requirements (7.1.29). */
#define HCI_IO_DISPLAY_ONLY         0x00u
#define HCI_IO_DISPLAY_YES_NO       0x01u
#define HCI_IO_KEYBOARD_ONLY        0x02u
#define HCI_IO_NO_INPUT_OUTPUT      0x03u
#define HCI_AUTH_MITM_GENERAL       0x05u   /* MITM protection, general bonding */

/* Keypress notification types (7.7.63). */
#define HCI_KEYPRESS_STARTED        0u
#define HCI_KEYPRESS_ENTERED        1u
#define HCI_KEYPRESS_ERASED         2u
#define HCI_KEYPRESS_CLEARED        3u
#define HCI_KEYPRESS_COMPLETED      4u

/* Error codes this reads or sends (Volume 1 Part F 1.3). */
#define HCI_ERROR_PAGE_TIMEOUT      0x04u
#define HCI_ERROR_AUTH_FAILURE      0x05u
#define HCI_ERROR_KEY_MISSING       0x06u
#define HCI_ERROR_NO_RESOURCES      0x0Du
#define HCI_ERROR_BAD_ADDRESS       0x0Fu
#define HCI_ERROR_USER_ENDED        0x13u
#define HCI_ERROR_PAIRING_REFUSED   0x18u

#define CLASSIC_LINKS               4u      /* connections at once */
#define CLASSIC_KEYS_KEPT           8u      /* devices paired, in memory */
#define CLASSIC_TX                  16u     /* frames waiting for a buffer */
#define CLASSIC_COMMANDS_MAX        12u     /* commands one step may ask */
#define CLASSIC_COMMAND_PARAMS      32u     /* the longest: a link key reply, 22 */
#define CLASSIC_KEYS_MAX            32u     /* key changes one step may make */
#define CLASSIC_LINK_KEY            16u

/* Where a pairing the person asked for has got to. */
enum classic_pairing {
    CLASSIC_PAIR_NONE = 0,
    CLASSIC_PAIR_CONNECTING,
    CLASSIC_PAIR_AUTHENTICATING,
    CLASSIC_PAIR_PASSKEY,       /* `passkey` shown; `typed` digits so far */
    CLASSIC_PAIR_ENCRYPTING,
    CLASSIC_PAIR_CHANNELS,      /* HID's channels opening */
    CLASSIC_PAIR_DONE,          /* paired, and its keys reach the system */
    CLASSIC_PAIR_FAILED,        /* `why`, and `status` where HCI gave one */
};

/* Why a pairing failed. */
enum classic_why {
    CLASSIC_WHY_NONE = 0,
    CLASSIC_WHY_NO_ANSWER,      /* the device did not answer the page */
    CLASSIC_WHY_REFUSED,        /* it refused the connection */
    CLASSIC_WHY_PASSKEY,        /* authentication failed: the passkey wrong */
    CLASSIC_WHY_AUTHENTICATION, /* failed otherwise */
    CLASSIC_WHY_LEGACY,         /* it asked for a PIN: no SSP */
    CLASSIC_WHY_ENCRYPTION,
    CLASSIC_WHY_CHANNELS,       /* HID's channels refused or closed */
    CLASSIC_WHY_HID,            /* the protocol asked for refused */
    CLASSIC_WHY_GONE,           /* the link went before it was done */
    CLASSIC_WHY_NO_ROOM,        /* every connection in use */
};

struct classic_pair {
    uint8_t  state;             /* enum classic_pairing */
    uint8_t  why;               /* enum classic_why */
    uint8_t  status;            /* the HCI error, where one said it */
    uint8_t  address[6];
    uint32_t passkey;           /* 0 to 999999 */
    uint8_t  typed;             /* digits typed on the keyboard so far */
    uint8_t  remote_io;         /* what the device said it can do */
};

enum classic_link_state {
    CLASSIC_FREE = 0,
    CLASSIC_PAGING,             /* our Create Connection sent */
    CLASSIC_ACCEPTING,          /* its Connection Request accepted */
    CLASSIC_UP,
};

struct classic_link {
    uint8_t  state;             /* enum classic_link_state */
    uint8_t  address[6];
    uint16_t handle;
    bool     pairing;           /* the link the person asked to pair */
    bool     authenticating;
    bool     authenticated;
    bool     encrypted;
    bool     hid_up;            /* its protocol on: its input reaches us */
    bool     leaving;           /* our Disconnect sent */
    unsigned in_flight;         /* ACL packets the controller still holds */
    struct hci_acl_assembler rx;
    struct l2cap_link l2;
    struct bthid hid;
    uint16_t sdp_cid;           /* our SDP channel, 0 when none */
    struct sdp_query sdp;
};

struct classic_key {
    bool     used;
    uint8_t  address[6];
    uint8_t  key[CLASSIC_LINK_KEY];
    uint8_t  type;              /* 7.7.24: 4, 5 for P-192; 7, 8 for P-256 */
    unsigned age;
};

struct classic_frame {
    uint16_t handle;
    uint16_t length;
    uint16_t sent;              /* bytes already in ACL packets */
    uint8_t  bytes[L2CAP_OUT_FRAME];
};

struct classic {
    struct classic_link link[CLASSIC_LINKS];
    struct classic_key  keys[CLASSIC_KEYS_KEPT];
    unsigned            key_age;
    struct classic_pair pair;

    uint16_t acl_length;        /* from Read Buffer Size */
    uint16_t acl_packets;
    uint16_t acl_free;          /* buffers the controller has free now */

    struct classic_frame tx[CLASSIC_TX];
    unsigned tx_head, tx_count;

    struct l2cap_out scratch[2];

    unsigned acl_refused;       /* ACL packets not for a link, or malformed */
    unsigned tx_dropped;        /* frames with no room to wait */
    unsigned events_refused;    /* events too short for what they are */
};

struct classic_command {
    uint16_t opcode;
    uint8_t  length;
    uint8_t  params[CLASSIC_COMMAND_PARAMS];
};

/* What the caller may say: `news` bits, about `address`. */
#define CLASSIC_NEWS_CONNECTED      0x0001u
#define CLASSIC_NEWS_PASSKEY        0x0002u
#define CLASSIC_NEWS_KEYPRESS       0x0004u
#define CLASSIC_NEWS_PAIRED         0x0008u   /* a link key kept: `key_type` */
#define CLASSIC_NEWS_ENCRYPTED      0x0010u
#define CLASSIC_NEWS_KEYBOARD       0x0020u   /* HID on: its input reaches us */
#define CLASSIC_NEWS_FAILED         0x0040u   /* `pair.why` */
#define CLASSIC_NEWS_DISCONNECTED   0x0080u   /* `status`: its reason */
#define CLASSIC_NEWS_REJECTED       0x0100u   /* an uninvited device turned away */

struct classic_out {
    struct classic_command cmd[CLASSIC_COMMANDS_MAX];
    unsigned commands;
    unsigned commands_dropped;
    struct usb_key_change keys[CLASSIC_KEYS_MAX];
    unsigned key_count;
    bool     moved;             /* a mouse moved or its buttons changed */
    int32_t  dx, dy, wheel;
    uint32_t news;
    uint8_t  address[6];
    uint8_t  key_type;
    uint8_t  status;
};

/* Started, knowing the controller's ACL buffers. */
void classic_start(struct classic *c, uint16_t acl_length,
                   uint16_t acl_packets);

void classic_out_clear(struct classic_out *out);

/* What the controller needs before a keyboard can pair or call back:
 * Secure Simple Pairing on, and page scan - so a paired keyboard that
 * wakes can reach us - with inquiry scan off, since nothing looks for
 * Kosmos (7.3.18, 7.3.59). */
void classic_setup(struct classic_out *out);

/* Pair with the Classic device at `address`. False when a pairing is
 * already under way. A key kept for it is forgotten first: pairing again
 * makes a new one. */
bool classic_pair(struct classic *c, const uint8_t address[6],
                  struct classic_out *out);

/* One event. True when it was this module's to read. */
bool classic_event(struct classic *c, const struct hci_event *e,
                   struct classic_out *out);

/* A command of this module's answered by Command Status or Complete: a
 * refusal ends what it began. False for an opcode not its own. */
bool classic_answered(struct classic *c, const struct hci_answer *a,
                      struct classic_out *out);

/* One ACL packet from the controller, without the ring's type byte. */
void classic_acl(struct classic *c, const uint8_t *packet, unsigned length,
                 struct classic_out *out);

/* The next ACL packet to send into `out`, without a type byte, when the
 * controller has a buffer for it: its length, or 0. */
unsigned classic_next_acl(struct classic *c, uint8_t *out, unsigned room);

/* The adapter gone: every link and every frame with it. Keys stay. */
void classic_reset(struct classic *c);

/* A kept key, for a device: true and its type, or false. */
bool classic_paired(const struct classic *c, const uint8_t address[6]);

/*
 * **A key kept elsewhere, handed back** (B7): the keyring's key for the
 * device at `address`, of `type` (7.7.24), so a keyboard paired before a
 * restart is let in when it pages us and answered with it. Only the types
 * Secure Simple Pairing makes are taken - 4 and 5 for P-192, 7 and 8 for
 * P-256 - since legacy pairing is refused here and a debug key (3) is no
 * secret. A key already kept for `address` is replaced. False for another
 * type, or when every place is taken by another device: a key handed back
 * never pushes out one kept. Says nothing in news: the caller knows.
 */
bool classic_key_add(struct classic *c, const uint8_t address[6],
                     const uint8_t key[CLASSIC_LINK_KEY], uint8_t type);

/*
 * The key kept for `address`, or 0. When `CLASSIC_NEWS_PAIRED` is said,
 * `classic_key_for(c, out->address)` is the key the pairing just made, for
 * the caller to store; it is the stack's own memory, valid until the next
 * call into this module.
 */
const struct classic_key *classic_key_for(const struct classic *c,
                                          const uint8_t address[6]);

/*
 * **Forgetting a device** (B7): its key dropped, so it is turned away the
 * next time it calls, and its link, if one is up, ended - a Disconnect
 * into `out`, reason 0x13 (the user ended it). False when there was
 * neither a key nor a link: nothing to forget.
 */
bool classic_forget(struct classic *c, const uint8_t address[6],
                    struct classic_out *out);

/* The link to `address` ended - a Disconnect into `out`, reason 0x13 -
 * its key kept, so it is let back in when it calls. False when no link to
 * it is up. */
bool classic_disconnect(struct classic *c, const uint8_t address[6],
                        struct classic_out *out);

/* Bluetooth off: every link ended and page scan off, so nothing connects
 * until `classic_setup` turns it on again. */
void classic_quiet(struct classic *c, struct classic_out *out);

/* What a report or a release gave, into `out`: its keys and motion. LE's
 * reports go the same way (`le.c`). */
void classic_input(struct classic_out *out, const struct bthid_input *in);

/* Every Classic mouse's buttons, together, for the pointer. */
uint32_t classic_buttons(const struct classic *c);

/* The link to `address`, if one is up. */
const struct classic_link *classic_link_to(const struct classic *c,
                                           const uint8_t address[6]);

#endif
