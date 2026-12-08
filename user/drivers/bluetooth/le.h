/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_LE_H
#define KOSMOS_DRIVERS_BLUETOOTH_LE_H

/*
 * **An LE keyboard or mouse, connected, paired and typing** (`bluetooth.md`
 * B6): the host stack's decisions for Bluetooth Low Energy, beside
 * `classic.c`'s for BR/EDR and in the same shape - events and ACL data in,
 * commands, ACL data, keys and motion out, through a `struct classic_out`.
 *
 * For a device paired for the first time:
 *
 * 1. **Connection** (Volume 4 Part E 7.8.12): LE Create Connection to its
 *    address, as the central, and LE Connection Complete.
 * 2. **Pairing** (`smp.h`): LE Secure Connections, Just Works or a passkey
 *    shown here and typed there. The LTK it makes is kept, and the caller
 *    keeps it in the keyring as it keeps a Classic link key, marked LE.
 * 3. **Encryption** (7.8.24): LE Enable Encryption with the LTK, then
 *    Encryption Change.
 * 4. **HID over GATT** (`hogp.h`): the HID service found, its Report Map
 *    read into a `bthid` layout, notifications on. Each notification's
 *    report goes through `bthid_report`, as a Classic device's does.
 *
 * **A paired device comes back by itself.** While any paired device is not
 * connected, an LE Create Connection waits with the filter accept list
 * (7.8.12, Initiator_Filter_Policy 1) holding every one of them: the
 * controller connects the first that advertises, and the link is
 * encrypted with its kept LTK. The list cannot change while that waits, so
 * a change cancels it (7.8.13) and it is made again.
 *
 * **ACL buffers**: LE's own when LE Read Buffer Size gave some, and the
 * BR/EDR pool shared with `classic.c` when it said none (4.1.1).
 *
 * The other fixed channel, LE signalling (CID 5), answers a device's
 * Connection Parameter Update Request with a refusal: the parameters stay
 * ours. A device's own ATT requests are answered that this host has no
 * attributes.
 *
 * Pure: no clock, no system calls. The caller seeds its generator and says
 * when a connection has waited too long. `tools/test_btle.c` walks it
 * against `btsim`'s LE device on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#include "classic.h"
#include "smp.h"
#include "hogp.h"

/* Commands (Volume 4 Part E 7.8). */
#define HCI_LE_READ_BUFFER_SIZE     0x2002u
#define HCI_LE_CREATE_CONNECTION    0x200Du
#define HCI_LE_CREATE_CANCEL        0x200Eu
#define HCI_LE_CLEAR_ACCEPT_LIST    0x2010u
#define HCI_LE_ADD_ACCEPT_LIST      0x2011u
#define HCI_LE_ENABLE_ENCRYPTION    0x2019u

/* LE Meta subevents (7.7.65). */
#define HCI_LE_CONNECTION_COMPLETE  0x01u

#define HCI_ERROR_UNKNOWN_CONNECTION 0x02u

/* L2CAP's LE signalling channel (Volume 3 Part A 4). */
#define LE_SIGNAL_CID               0x0005u
#define LE_SIGNAL_REJECT            0x01u
#define LE_SIGNAL_UPDATE_REQUEST    0x12u
#define LE_SIGNAL_UPDATE_RESPONSE   0x13u

/* A key's type, as the keyring keeps it beside a Classic link key's: the
 * top bit says LE. */
#define LE_KEY_MARK                 0x80u
#define LE_KEY_RANDOM               0x01u   /* the device's address is random */
#define LE_KEY_AUTHENTICATED        0x02u   /* paired by passkey */

#define LE_LINKS                    4u
#define LE_KEYS_KEPT                CLASSIC_KEYS_KEPT
#define LE_TX                       16u
#define LE_LTK                      16u
#define LE_FRAME                    (4u + SMP_PDU_MAX)  /* a public key's */

enum le_connecting {
    LE_IDLE = 0,
    LE_DIRECT,                  /* LE Create Connection to the one paired */
    LE_BACKGROUND,              /* ...to whichever kept device advertises */
    LE_CANCELLING,              /* LE Create Connection Cancel sent */
};

struct le_link {
    bool     up;
    uint8_t  address[6];
    uint8_t  random;            /* its address type: 1 random, 0 public */
    uint16_t handle;
    bool     pairing;           /* the link the person asked to pair */
    bool     encrypted;
    bool     hid_up;
    bool     leaving;
    unsigned in_flight;
    struct hci_acl_assembler rx;
    struct smp  smp;
    struct hogp hogp;
    struct bthid hid;
};

struct le_frame {
    uint16_t handle;
    uint16_t length;
    uint16_t sent;              /* bytes already in ACL packets */
    uint8_t  bytes[LE_FRAME];
};

struct le_key {
    bool     used;
    uint8_t  address[6];
    uint8_t  type;              /* LE_KEY_MARK and the bits above */
    uint8_t  ltk[LE_LTK];       /* least significant byte first, as HCI's */
    unsigned age;
};

struct le {
    struct le_link link[LE_LINKS];
    struct le_key  keys[LE_KEYS_KEPT];
    unsigned       key_age;
    struct classic_pair pair;
    uint8_t        pair_random;     /* the address type being paired */
    uint8_t        own[6];          /* our public address */
    bool           started;
    bool           quiet;           /* turned off: nothing connects */
    uint8_t        connecting;      /* enum le_connecting */
    bool           give_up;         /* the direct connection cancelled */

    uint16_t       acl_length;
    uint16_t       acl_packets;
    uint16_t       own_free;
    uint16_t      *free;            /* `own_free`, or Classic's pool */

    struct le_frame tx[LE_TX];
    unsigned       tx_head, tx_count;
    struct drbg    rng;

    unsigned       acl_refused;
    unsigned       tx_dropped;
    unsigned       events_refused;
};

/* Started once the controller's LE buffers are known: `length` and
 * `packets` from LE Read Buffer Size, or 0 to share Classic's pool. Keys
 * kept stay; `seed` is 32 bytes of the machine's entropy. */
void le_start(struct le *l, const uint8_t own[6], uint16_t length,
              uint16_t packets, struct classic *shared, const uint8_t seed[32]);

/* The adapter gone: links and frames with it. Keys stay. */
void le_reset(struct le *l);

/* On or off: off ends every link and connects nothing (`classic_quiet`). */
void le_setup(struct le *l, struct classic_out *out);
void le_quiet(struct le *l, struct classic_out *out);

/* Pair with the LE device at `address`, of address type `random`. False
 * when a pairing is under way. */
bool le_pair(struct le *l, const uint8_t address[6], uint8_t random,
             struct classic_out *out);

/* A connection being made for a pairing given up on: it fails, no answer. */
void le_give_up(struct le *l, struct classic_out *out);

/* One event: true when it was LE's alone. Number Of Completed Packets is
 * read for LE's handles and left for Classic too. */
bool le_event(struct le *l, const struct hci_event *e, struct classic_out *out);

/* A command of LE's answered: false for another's. */
bool le_answered(struct le *l, const struct hci_answer *a,
                 struct classic_out *out);

/* One ACL packet: false when the handle is not an LE link's. */
bool le_acl(struct le *l, const uint8_t *packet, unsigned length,
            struct classic_out *out);

/* The next ACL packet to send, as `classic_next_acl`. */
unsigned le_next_acl(struct le *l, uint8_t *out, unsigned room);

/* Keys: as Classic's. A key handed back must be of an LE type. */
bool le_key_add(struct le *l, const uint8_t address[6],
                const uint8_t ltk[LE_LTK], uint8_t type, struct classic_out *out);
const struct le_key *le_key_for(const struct le *l, const uint8_t address[6]);
bool le_forget(struct le *l, const uint8_t address[6], struct classic_out *out);
bool le_disconnect(struct le *l, const uint8_t address[6],
                   struct classic_out *out);

const struct le_link *le_link_to(const struct le *l, const uint8_t address[6]);
uint32_t le_buttons(const struct le *l);

#endif
