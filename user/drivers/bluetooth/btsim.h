/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_BTSIM_H
#define KOSMOS_DRIVERS_BLUETOOTH_BTSIM_H

/*
 * **A Bluetooth controller in software** (`bluetooth.md` B2): what the
 * host stack is tested against, because QEMU has no Bluetooth adapter.
 *
 * It takes HCI packets as the stack sends them and gives back the packets
 * a controller would, in the ring's own form - a type byte first
 * (`hciring.h`). The USB driver puts it where an adapter would be under
 * `opt/kosmos/bluetooth=simulated`, so the stack, the rings and the pulses
 * are the real ones, and only the radio is pretended.
 *
 * It answers the controller's setup: Reset, the version, the address,
 * the features and the buffers, the event mask and the inquiry mode, and
 * Command Complete with Unknown HCI Command for anything else, as a real
 * controller does.
 *
 * **And it has neighbours** (B4), made up, each for a path the stack must
 * take: a Logitech K380 keyboard on Classic that names itself in its
 * extended inquiry response; a mouse on Low Energy that advertises HID and
 * its appearance; and headphones on Classic that say no name until a
 * Remote Name Request asks. An inquiry finds the two Classic ones, a scan
 * the mouse.
 *
 * **The K380 pairs, connects and types** (B5), as `bluetooth.md` lays it
 * out step by step: Create Connection answered with a handle; Secure
 * Simple Pairing with the passkey it is shown typed on it, a Keypress
 * Notification a digit, then its link key; encryption; HID's two L2CAP
 * channels, which it accepts only once the link is encrypted; and in boot
 * protocol, once asked for it, it types `text` - "bt" and Return unless
 * told otherwise, which reach the prompt and run `bt`. Paired, it can be
 * woken (`btsim_k380_wake`): it pages the host, authenticates with its
 * key, turns encryption on and opens the channels itself, as a K380 does
 * when a key is pressed. **And it calls back by itself** (B7): it keeps the
 * key it was paired with - btsim lives in the USB driver's process, so the
 * key outlives a restart of the stack's - and when the host turns page
 * scan on while it is paired and not connected, it pages the host at once,
 * as a K380 does whose host comes back. The host's key is checked against
 * the one it holds: a wrong one, or none, and the link is let go with
 * Authentication Failure. Its L2CAP is written here byte by byte from the
 * specification, apart from `l2cap.c`, so the two are not one reading of
 * it agreeing with itself.
 *
 * **It keeps the event mask** as a controller does: an event the host has
 * not unmasked is not sent - which is how a stack that forgot to unmask
 * Secure Simple Pairing's events would find out, by never hearing them.
 *
 * No hardware and no system calls: `tools/test_btdecode.c` holds it on the
 * Mac, against the same decoders the stack reads it with.
 */

#include <stdbool.h>
#include <stdint.h>

#include "hci_decode.h"

/* What it says it is: Bluetooth 5.1, company 0xFFFF - which Assigned
 * Numbers keeps for testing, so nothing real is ever taken for it - and a
 * locally administered address that reads "KOSMOS" in its last five. */
#define BTSIM_VERSION       10u
#define BTSIM_COMPANY       0xFFFFu
#define BTSIM_ACL_LENGTH    1021u
#define BTSIM_ACL_PACKETS   8u

/* Packets waiting to go up: a whole setup's answers, a scan's results and
 * more. */
#define BTSIM_QUEUE         48u
#define BTSIM_PACKET_MAX    260u

/* The passkey it is shown, and the handle its connection is given. */
#define BTSIM_PASSKEY       271828u
#define BTSIM_K380_HANDLE   0x0041u

/* Its own CIDs for HID's channels. */
#define BTSIM_K380_CONTROL  0x0050u
#define BTSIM_K380_INTERRUPT 0x0051u

/* DM1's payload: the most a basic-rate packet of one slot carries, and
 * the size the K380's frames reach the host in. */
#define BTSIM_ACL_PIECE     17u

struct btsim_k380 {
    bool     connected;
    bool     calling;           /* it paged the host, after a wake */
    bool     authenticated;
    bool     encrypted;
    bool     paired;            /* holds a link key, for this host */
    bool     self_auth;         /* it began this link's authentication */
    uint8_t  key[16];
    uint8_t  host_auth;         /* the host's authentication requirements */

    /* HID's channels: the host's CID of each, 0 until connected, and
     * whether each side's configuration was taken. */
    uint16_t control_host, interrupt_host;
    bool     control_ours, control_theirs;
    bool     interrupt_ours, interrupt_theirs;
    bool     asked_interrupt;   /* it opened the interrupt channel */
    bool     boot;              /* SET_PROTOCOL boot taken */
    uint8_t  ident;
    struct hci_acl_assembler rx;

    /* What the suites change. */
    const char *text;           /* typed once boot protocol is on */
    bool     wrong_passkey;     /* types the wrong digits */
    bool     eager;             /* opens a channel before any security */
    bool     lazy;              /* calling back, leaves security to the host:
                                 * opens control at once, and authenticates
                                 * only when the host asks */
    unsigned calls;             /* pages it made to the host */
    unsigned refused_keys;      /* link keys from the host it refused */
    unsigned piece;             /* the longest ACL packet it sends */
    unsigned reports;           /* input reports sent */
};

/*
 * **An Intel chip in its bootloader** (`bluetooth.md` B3), when it is told
 * to be one (`btsim_intel`): hardware variant 19, the AX201's, which says
 * revision 32 and firmware revision 4 - a name linux-firmware gives as a
 * link to `ibt-19-0-4`, so the stack must follow it. In its bootloader it
 * answers Intel Read Version (in the bootloader's variant), Intel Read Boot
 * Params and Intel Secure Send, and every other command with Unknown HCI
 * Command. It holds what is sent to **the file it was given byte for
 * byte**: the header, key and signature each at its place, the data in
 * order from byte 644, each fragment of the type its part is; and it takes
 * Secure Send only while the transport is in bootloader mode
 * (`btsim_intel_transport`), as Secure Send on USB goes on the bulk OUT.
 * Once the last byte is in, vendor event 0xff 0x06 with result 0, or 1 if
 * anything differed. Intel Reset with the file's boot address boots it -
 * vendor event 0xff 0x02 - and it is then a controller like any other,
 * whose Intel Read Version says the file's build. It stays booted across a
 * restart of the stack, as a chip does until it loses power.
 */
struct btsim_intel {
    bool           on;              /* this controller is an Intel one */
    bool           booted;          /* its firmware runs */
    bool           transport_boot;  /* the transport says bootloader mode */
    const uint8_t *file;            /* what must be sent */
    unsigned long  size;
    uint32_t       boot_address;    /* the file's Write Boot Params */
    uint8_t        build[3];
    unsigned       part;            /* 0 header, 1 key, 2 sign, 3 data */
    unsigned long  part_at;         /* the next byte of that part expected */
    unsigned long  data_at;         /* the next data byte expected */
    bool           wrong;           /* a byte or a type that differed */
    bool           loaded;          /* the result was said */
    unsigned       fragments;       /* Secure Sends taken */
    unsigned       refused;         /* ...and refused: not in bootloader mode */
    unsigned       ddc;             /* Write DDCs taken */
    unsigned       boots;           /* Intel Resets that booted it */
};

struct btsim {
    uint8_t  queue[BTSIM_QUEUE][BTSIM_PACKET_MAX];
    uint16_t length[BTSIM_QUEUE];
    unsigned head;                  /* the next to give */
    unsigned count;                 /* how many are waiting */
    unsigned dropped;               /* answers there was no room for */
    unsigned commands;              /* commands taken, since its start */
    bool     reset;                 /* a Reset has been taken */
    bool     scanning;              /* LE scanning is on */
    unsigned inquiries;             /* inquiries started */
    unsigned names_asked;           /* Remote Name Requests taken */

    uint64_t event_mask;            /* 7.3.1: the default until set */
    bool     ssp;                   /* Write Simple Pairing Mode taken */
    uint8_t  scan;                  /* Write Scan Enable's value */
    unsigned masked;                /* events the mask kept back */
    unsigned acl_taken;             /* ACL packets from the host */
    unsigned acl_refused;           /* ... that were not for the K380 */
    struct btsim_k380 k380;
    struct btsim_intel intel;
};

void btsim_start(struct btsim *s);

/* Make it the Intel chip, in its bootloader, expecting `file` - which must
 * outlive it. False when the file is not one it can read. */
bool btsim_intel(struct btsim *s, const uint8_t *file, unsigned long size);

/* What the transport says of Intel's bootloader mode. */
void btsim_intel_transport(struct btsim *s, bool bootloader);

/* One packet from the stack, its type byte first: a command, or ACL data
 * for the K380. Anything malformed is ignored, as a controller drops a
 * packet it cannot read. */
void btsim_take(struct btsim *s, const uint8_t *packet, unsigned length);

/* The K380 wakes - a key pressed - and pages the host: true when it can,
 * which is when it is paired, not connected, and the host scans pages.
 * Write Scan Enable with page scan on does this by itself. */
bool btsim_k380_wake(struct btsim *s);

/* The next packet for the stack into `out`, its type byte first; its
 * length, or 0 when there is none. `room` at least `BTSIM_PACKET_MAX`. */
unsigned btsim_next(struct btsim *s, uint8_t *out, unsigned room);

#endif
