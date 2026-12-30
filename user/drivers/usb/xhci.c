/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The USB host controllers, and every USB device this system drives.
 *
 * `docs/usb.md` builds USB in steps that each end in something visible, and
 * this file is all of them: controllers up, enumeration, a mouse and a
 * keyboard, bulk transfers, mass storage, game controllers, Ethernet, a
 * camera and MIDI. For every xHCI controller the board reports it maps the
 * registers, takes the controller from the firmware if the firmware held it,
 * halts and resets it, and reads which ports have something plugged in -
 * step one. Then it gives the controller its rings and its interrupter,
 * starts it, proves the command ring and the event ring with a No-Op, resets
 * each USB 2 port that has a device, gives every device a slot and an
 * address, and reads its descriptors: what it is and who made it - step two.
 * **And from there a device is driven as what it is**: a mouse's and a
 * keyboard's reports handed to the pointer and the keys, a pad's turned into
 * keys, a stick's blocks served to `/Devices/blocks`, an adapter's frames
 * carried for the network stack (`ethproto.h`), and a camera's pictures and
 * a MIDI device's events served as `/Devices/camera` and `/Devices/midi` -
 * each with its own section in `usb.md`.
 *
 * **Then it stays, and watches.** A device plugged in is reset, addressed and
 * named as the ones found at boot were, and one pulled out has its slot given
 * back, each with a line saying which port - which is how a socket on the
 * outside of a machine is matched to a port number inside it. A controller
 * that did not start is stopped, because its rings' pages go back to the
 * kernel with this process and a controller still running would write into
 * them.
 *
 * --------------------------------------------------------------------
 * Where the numbers come from.
 *
 * Every offset and bit below is from Intel's *eXtensible Host Controller
 * Interface for Universal Serial Bus* specification, revision 1.2, and the
 * table or section is named beside each. QEMU 11.1.1's `hw/usb/hcd-xhci.c`
 * is the model the tests run against and agrees with all of them; it was read
 * for how it behaves, and nothing here is taken from it.
 *
 * **The USB descriptors and requests are the USB 2.0 specification's**
 * (chapter 9), and the mouse's class request and report are HID 1.11's. Both
 * came into the references with the mouse and are named beside what they
 * give. Before that the descriptors' offsets here were remembered, and so
 * were the intervals a device is owed - which turned out to be missing.
 *
 * --------------------------------------------------------------------
 * The firmware, which QEMU does not have.
 *
 * On a real machine the firmware drives the controller before the operating
 * system does - that is how a USB keyboard works in a boot menu - and it has
 * to be asked for it back. The protocol is the USB Legacy Support capability
 * (7.1, 4.22.1): the OS sets its semaphore and waits, for no more than a
 * second, for the firmware to clear its own. The two semaphores sit in
 * adjacent bytes so each side can write its own without rewriting the
 * other's, which is why that write is a byte and not a word.
 *
 * QEMU's controller has no such capability, so under emulation this path
 * never runs and the log says so. The ThinkPad is where it runs first, and
 * the line it prints says which of the outcomes happened.
 *
 * --------------------------------------------------------------------
 * What QEMU cannot show of step two.
 *
 * QEMU's controller asks for no scratchpad buffers, uses 32-byte contexts and
 * addresses 64 bits. The ThinkPad's may do none of those, so all three paths
 * are written and all three are said aloud in the controller's line, and the
 * first place they run is there.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "mmio.h"
#include "init/say.h"
#include "blockproto.h"
#include "ethproto.h"
#include "ethring.h"
#include "notifyproto.h"
#include "servers/drives_decode.h"
#include "cameraproto.h"
#include "midiproto.h"
#include "usbproto.h"
#include "storage_decode.h"
#include "pad_decode.h"
#include "usb_decode.h"
#include "uvc_decode.h"
#include "uac_decode.h"
#include "uac_stream.h"
#include "usbaudioring.h"
#include "midi_decode.h"
#include "btusb_decode.h"
#include "../bluetooth/hci_decode.h"
#include "../bluetooth/btsim.h"
#include "../bluetooth/intelfw.h"
#include "../firmware.h"
#include "hciproto.h"
#include "hciring.h"
#include "ended.h"
#include "padring.h"
#include "../net/rtl8xxxu.h"
#include "servers/wifi/ieee80211.h"
#include "wifiring.h"

/* Capability registers, from the start of the BAR: Table 5-9. */
#define CAP_LENGTH_VERSION  0x00u   /* CAPLENGTH 7:0, HCIVERSION 31:16 (BCD) */
#define CAP_HCSPARAMS1      0x04u
#define CAP_HCSPARAMS2      0x08u
#define CAP_HCCPARAMS1      0x10u
#define CAP_DBOFF           0x14u   /* 5.3.7: 31:2, in bytes */
#define CAP_RTSOFF          0x18u   /* 5.3.8: 31:5, in bytes */

#define HCS1_SLOTS(v)       ((v) & 0xFFu)               /* Table 5-10 */
#define HCS1_PORTS(v)       (((v) >> 24) & 0xFFu)
#define HCS2_SCRATCHPADS(v) (((((v) >> 21) & 0x1Fu) << 5) \
                             | (((v) >> 27) & 0x1Fu))   /* Table 5-11 */
#define HCC1_AC64           (1u << 0)                   /* Table 5-13 */
#define HCC1_CSZ            (1u << 2)
#define HCC1_XECP(v)        (((v) >> 16) & 0xFFFFu)     /* 5.3.6, in Dwords */

/* Operational registers, from base + CAPLENGTH: Table 5-18. */
#define OP_USBCMD           0x00u
#define OP_USBSTS           0x04u
#define OP_PAGESIZE         0x08u                       /* 5.4.3 */
#define OP_CRCR             0x18u                       /* 5.4.5, 64 bits */
#define OP_DCBAAP           0x30u                       /* 5.4.6, 64 bits */
#define OP_CONFIG           0x38u                       /* 5.4.7 */
#define OP_PORTSC(n)        (0x400u + 0x10u * ((n) - 1u))   /* 5.4.8, n >= 1 */

#define USBCMD_RS           (1u << 0)                   /* 5.4.1 */
#define USBCMD_HCRST        (1u << 1)
#define USBCMD_INTE         (1u << 2)
#define USBSTS_HCH          (1u << 0)                   /* 5.4.2 */
#define USBSTS_EINT         (1u << 3)
#define USBSTS_CNR          (1u << 11)
#define PAGESIZE_4K         (1u << 0)
#define CRCR_RCS            (1u << 0)

/* PORTSC, Table 5-27. The change bits are write-1-to-clear. */
#define PORTSC_CCS          (1u << 0)
#define PORTSC_PED          (1u << 1)
#define PORTSC_PR           (1u << 4)
#define PORTSC_PP           (1u << 9)
#define PORTSC_SPEED(v)     (((v) >> 10) & 0xFu)
#define PORTSC_PRC          (1u << 21)
#define PORTSC_CSC          (1u << 17)
#define PORTSC_CHANGES      0x00FE0000u /* CSC PEC WRC OCC PRC PLC CEC, 17:23 */

/* Runtime registers, interrupter 0: Table 5-37. */
#define RT_IMAN             0x20u
#define RT_IMOD             0x24u
#define RT_ERSTSZ           0x28u
#define RT_ERSTBA           0x30u                       /* 64 bits */
#define RT_ERDP             0x38u                       /* 64 bits */

#define IMAN_IP             (1u << 0)                   /* 5.5.2.1 */
#define IMAN_IE             (1u << 1)
/*
 * **Interrupts at least 40 microseconds apart** (5.5.2.2, in 250 ns steps),
 * as Linux's xHCI driver sets them (`imod_interval`, 40000 ns). This was a
 * millisecond, and on the M700 that was the stick's speed: a SCSI command
 * over Bulk-Only is three transfers - the command, the data, the status -
 * each waited for by its interrupt, so each waited out the millisecond the
 * one before had started: 3 ms a command, 332 random 4 KB reads a second
 * and 31.9 MB/s in 124 KB reads on a SuperSpeed link (`testing.md` 18.371).
 * QEMU does not hold an interrupt back, which is why it never showed.
 */
#define IMOD_INTERVAL       160u
#define ERDP_EHB            (1u << 3)                   /* 5.5.2.3.3 */

/* Extended capabilities: Tables 7-1 and 7-2. */
#define XCAP_ID(v)          ((v) & 0xFFu)
#define XCAP_NEXT(v)        (((v) >> 8) & 0xFFu)        /* Dwords, from this one */
#define XCAP_LEGACY         1u
#define XCAP_PROTOCOL       2u

/* USB Legacy Support, Table 7-4: bits 16 and 24, as the bytes they sit in. */
#define LEGSUP_BIOS_BYTE    2u
#define LEGSUP_OS_BYTE      3u
#define LEGSUP_OWNED        0x01u

/* USBLEGCTLSTS, Table 7-5: the five SMI enables, bits 0, 4, 13, 14, 15. */
#define LEGCTLSTS           4u
#define LEGCTLSTS_ENABLES   0x0000E011u

/* Supported Protocol, Tables 7-6, 7-8 and 7-9. */
#define PROTO_MAJOR(v)      (((v) >> 24) & 0xFFu)       /* BCD: 02h, 03h */
#define PROTO_PORTS         8u
#define PROTO_FIRST(v)      ((v) & 0xFFu)
#define PROTO_COUNT(v)      (((v) >> 8) & 0xFFu)
#define PROTO_SLOT          0x0Cu
#define PROTO_SLOT_TYPE(v)  ((v) & 0x1Fu)

/*
 * TRBs: sixteen bytes, four little-endian words (6.4). The type is word 3's
 * 15:10 and the cycle bit its bit 0 (Table 6-91 for the numbers).
 */
#define TRB_C               (1u << 0)
#define TRB_TC              (1u << 1)                   /* Link: toggle cycle */
#define TRB_ISP             (1u << 2)                   /* Normal: short packet */
#define TRB_CH              (1u << 4)                   /* Normal: chained on */
#define TRB_IOC             (1u << 5)
#define TRB_TD_SIZE(n)      ((uint32_t)((n) > 31u ? 31u : (n)) << 17)
#define TRB_IDT             (1u << 6)                   /* Setup: data inline */
#define TRB_TYPE(t)         ((uint32_t)(t) << 10)
#define TRB_TYPE_OF(w)      (((w) >> 10) & 0x3Fu)
#define TRB_DIR_IN          (1u << 16)                  /* Data, Status: IN */
#define TRB_TRT_IN          (3u << 16)                  /* Setup: IN data stage */
#define TRB_SLOT(s)         ((uint32_t)(s) << 24)
#define TRB_SLOT_OF(w)      (((w) >> 24) & 0xFFu)
#define TRB_ENDPOINT_OF(w)  (((w) >> 16) & 0x1Fu)       /* word 3 of a transfer */
#define TRB_ENDPOINT(e)     ((uint32_t)(e) << 16)       /* ...and of a command */
#define TRB_CODE_OF(w)      (((w) >> 24) & 0xFFu)       /* word 2 of an event */
#define TRB_LEFT_OF(w)      ((w) & 0xFFFFFFu)           /* ...and bytes not sent */

#define TRB_NORMAL          1u
#define TRB_SETUP           2u
#define TRB_DATA            3u
#define TRB_STATUS          4u
#define TRB_LINK            6u
#define TRB_ENABLE_SLOT     9u
#define TRB_DISABLE_SLOT    10u
#define TRB_ADDRESS_DEVICE  11u
#define TRB_CONFIGURE       12u
#define TRB_EVALUATE        13u
#define TRB_RESET_ENDPOINT  14u
#define TRB_STOP_ENDPOINT   15u
#define TRB_SET_DEQUEUE     16u
#define TRB_NOOP            23u
#define TRB_TRANSFER        32u
#define TRB_COMPLETION      33u
#define TRB_PORT_CHANGE     34u

/* Completion codes, Table 6-90. */
#define CC_SUCCESS          1u
#define CC_SHORT_PACKET     13u
#define CC_CONTEXT_STATE    19u

#define PORTS_MAX           255u        /* MaxPorts is eight bits */
#define CAPS_MAX            64u         /* a list longer than this is a loop */

/*
 * **Memory**: one region a controller, one physical run, so every address
 * the controller is told is the region's bus address plus an offset. Pages:
 *
 *   0   the Device Context Base Address Array (5.4.6, 6.1)
 *   1   the command ring, 256 TRBs, the last a Link back to the first
 *   2   the event ring's one segment, 256 TRBs (6.5)
 *   3   the one-entry Event Ring Segment Table, and the scratchpad array
 *   4+  six pages a device: input context, output context, the default
 *       control endpoint's ring, a buffer for what it sends back, and - for
 *       a mouse - its interrupt endpoint's ring and the page its reports
 *       come back in, or - for a stick - its bulk OUT and bulk IN rings,
 *       with what it is sent and sends back in the buffer
 *   then a page for each scratchpad buffer the controller asks for (4.20)
 *
 * Sixteen devices a controller: the slots enabled are that many, so a slot
 * ID is also the device's place in the region. A dock alone is two hubs and
 * what is in it.
 */
#define PAGE                4096u
#define RING_TRBS           256u
#define DEVICES_MAX         16u
#define NAME_MAX_CHARS      48u         /* of a product string, kept */
#define PORT_FAILED         0xFFu       /* a port whose device was not named */
#define PAGES_A_DEVICE      13u
#define PAGE_DCBAA          0u
#define PAGE_COMMANDS       1u
#define PAGE_EVENTS         2u
#define PAGE_ERST           3u
#define PAGE_DEVICES        4u
#define DEVICE_PAGE_RING    4u          /* of a device's own eight: a mouse's */
#define DEVICE_PAGE_REPORT  5u          /* ...ring, and its reports */
#define DEVICE_PAGE_OUT     4u          /* ...or a stick's bulk OUT ring */
#define DEVICE_PAGE_IN      5u          /* ...and its bulk IN ring */
#define DEVICE_PAGE_PAD_OUT 6u          /* an Xbox One pad's OUT ring */
#define DEVICE_PAGE_PAD_SAY 7u          /* ...and what is sent on it */
#define DEVICE_PAGE_NOTIFY  6u          /* an Ethernet adapter's interrupt ring */
#define DEVICE_PAGE_NOTE    7u          /* ...and the notifications it reads */
#define DEVICE_PAGE_MIDI_OUT 6u         /* a MIDI device's bytes out */
#define DEVICE_PAGE_MIDI_IN  7u         /* ...and its events in */
#define DEVICE_PAGE_BT_EVENTS 4u        /* a Bluetooth adapter's event ring */
#define DEVICE_PAGE_BT_EVENT  5u        /* ...what each event read lands in,
                                         * and ACL in and out after it */
#define BT_EVENT_BYTES      1024u       /* an event read: one interrupt packet */
#define BT_ACL_IN_AT        1024u       /* an ACL read lands here, */
#define BT_ACL_OUT_AT       2560u       /* and a packet goes out from here */
#define BT_ACL_BYTES        1536u       /* each, in the page */
#define BT_ACL_TRIES        5u
#define BT_ACL_READ         1024u       /* one bulk read: a whole number of
                                         * packets of 64 or 512 */
#define DEVICE_PAGE_POINT_RING   8u   /* a keyboard's own mouse: its ring */
#define DEVICE_PAGE_POINT_REPORT 9u   /* ...and its reports */
#define DEVICE_PAGE_DRAIN       10u   /* two set-aside interfaces' rings */
#define DEVICE_PAGE_DRAINED     12u   /* ...and what both of them send */
#define DRAINS_MAX              2u
#define DEVICE_PAGE_BT_OUT    6u        /* ...its ACL OUT ring */
#define DEVICE_PAGE_BT_IN     7u        /* ...and its ACL IN ring */
#define PAD_SAY_SLOT        64u         /* bytes a message, a page of them */
#define SCRATCH_OFFSET      64u         /* the array, after the table's entry */
#define SCRATCHPADS_MAX     ((PAGE - SCRATCH_OFFSET) / 8u)

/*
 * **Waits in milliseconds**, turned into scheduler ticks by `ticks_for` once
 * the tick rate is known.
 *
 * They were written as ticks, "a hundredth of a second each", from a comment
 * in `kosmos.h` that had stopped being true when the kernel moved to 250 Hz.
 * So every wait here was two and a half times shorter than it said - the
 * second the specification gives the firmware among them - and the handoff
 * line would have printed its milliseconds two and a half times too long.
 */
#define HALT_MS             20u         /* 5.4.1 allows 16 ms */
#define FIRMWARE_MS         1000u       /* 4.22.1: no more than a second */
#define RESET_MS            1000u
#define SETTLE_MS           500u
#define ANSWER_MS           1000u       /* a command, a transfer, a port reset */

/*
 * **A stick is given what Linux gives a disk** (`testing.md` 18.354): thirty
 * seconds for each stage of a command - the wrapper, the data, the status -
 * as `sd.h`'s SD_TIMEOUT, and five for its class reset, as
 * `usb_stor_reset_common` sends it (v6.12, read on 3 October 2026). A flash
 * stick may hold a write off while it erases, and a second was too little:
 * the M700's Kingston DataTraveler took longer over a megabyte of
 * `diskbench`, its write was refused, and the reset after it went unanswered
 * because the stick was still busy. Mouse and keyboard reports are read as
 * they come throughout (`wait_serving`), so the wait holds nothing of theirs.
 */
#define STICK_MS            30000u
#define STICK_RESET_MS      5000u
#define EVENTS_MAX          64u         /* unrelated events borne while waiting */

/*
 * **USB 2.0's own intervals**, which a device is owed and which the driver did
 * not give until the specification was in the references. The ThinkPad showed
 * the cost: its mouse, plugged back in, failed its first request with a USB
 * Transaction Error 12 ms after its port's reset, and was named only at its
 * next plug.
 *
 *   ATTACH_MS          7.1.7.3, TATTDB: a connection stable this long before
 *                      the device is reset, started again by a disconnect
 *   RESET_RECOVERY_MS  7.1.7.5 and 9.2.6.2, TRSTRCY: after a reset and before
 *                      the first request, during which "the device may ignore
 *                      any data transfers"
 *   ADDRESS_MS         9.2.6.3: after SET_ADDRESS's status stage and before a
 *                      request to the new address. Address Device is what
 *                      sends it, and xHCI 1.2 4.6.5 leaves this to software
 *
 * `ATTACH_TRIES` is how many intervals a connection may bounce through before
 * it is left for its next change to try again.
 */
#define ATTACH_MS           100u
#define ATTACH_TRIES        5u
#define RESET_RECOVERY_MS   10u
#define ADDRESS_MS          2u

/*
 * The pause before a second attempt to address a device, on top of those:
 * 4.6.5's notes allow a failed Address Device to be tried again after a reset,
 * and a device that failed with USB 2.0's intervals given is given fifty
 * milliseconds more.
 */
#define RECOVERY_MS         50u

/*
 * How long the watch waits for any controller's interrupt before looking at
 * every port anyway. A plug, an unplug and a mouse's report all interrupt at
 * once, so this bounds only a controller whose interrupt never arrives, or
 * one whose interrupt could not be claimed and is polled.
 */
#define WATCH_MS            50u

struct ring {
    uint32_t *trbs;                     /* RING_TRBS of them, the last a Link */
    uint64_t  bus;
    unsigned  enqueue;
    uint32_t  cycle;                    /* what goes in C: TRB_C or 0 */
};

struct device {
    unsigned  slot;
    unsigned  port;
    unsigned  speed;
    uint32_t *input;
    uint32_t *output;
    uint8_t  *buffer;
    uint64_t  input_bus;
    uint64_t  output_bus;
    uint64_t  buffer_bus;
    struct ring ep0;

    /* bNumConfigurations, from its device descriptor (9.6.1), and the first
     * language its strings are offered in - 0 until one has been asked
     * for, since no LANGID is 0. */
    unsigned  configurations;
    uint16_t  language;

    /*
     * Where it is behind hubs (8.9, 6.2.2): its route string, how many hubs
     * deep, the hub slot and port it is on, and for a low- or full-speed
     * device behind a high-speed hub, the hub and port whose transaction
     * translator carries it. All 0 on a root port, whose number is `port`.
     */
    uint32_t  route;
    unsigned  tier;
    unsigned  hub_slot, hub_port;
    unsigned  tt_slot, tt_port;
};

/*
 * A USB 2 hub (USB 2.0 chapter 11, `usb.md` §13): its control pipe, its
 * ports, the time they take to power up, and the slot of the device on each
 * port, 0 for none or PORT_FAILED. Its ports are polled every `HUB_POLL_MS`.
 */
#define HUB_PORTS_MAX       15u         /* a route string's tier is four bits */

struct hub {
    bool          used;
    bool          superspeed;           /* a USB 3 hub, every device on it too */
    struct device dev;
    unsigned      ports;
    unsigned      power_ms;
    unsigned char child[HUB_PORTS_MAX + 1];
    unsigned long next_look;
};

/*
 * A mouse: its interrupt endpoint, the ring its requests go on, and the page
 * its reports come back in. One request is on the ring at a time, and the
 * next is queued when a report is read - so `reading` is whether there is one.
 */
struct mouse {
    bool          reading;

    /*
     * **A report that failed is asked for again** (`roadmap.md`, the
     * M700's mouse given up after one USB Transaction Error at 2,998 s):
     * `recover` set by the report's event, the endpoint made usable and the
     * request sent again by the watch, outside the event's handling;
     * `failures` in a row, and given up only past `REPORT_RETRIES`.
     */
    bool          recover;
    bool          recovered;
    unsigned      failures;
    unsigned      port;
    unsigned      dci;                  /* its endpoint's context index, 4.5.1 */
    unsigned      length;               /* a request's buffer: its packet */
    uint32_t      buttons;              /* what its last report held down */
    unsigned long reports;              /* read, for the line when it leaves */
    unsigned long looked;               /* of those, found without its interrupt */
    struct ring   ring;
    uint8_t      *report;
    uint64_t      report_bus;

    /* Where its buttons and movement are, by its Report descriptor; when
     * that is not `ok`, it is read as a boot mouse. */
    struct usb_mouse_report layout;

    /*
     * **Or a game controller**, read on the same ring the same way: an Xbox
     * 360 pad (`pad_decode.h`), whose reports become keys rather than
     * movement. `pressed` is what programs were last told is down, so a
     * report says only what changed; `said` counts the presses logged.
     */
    bool          pad;
    uint32_t      pressed;
    unsigned      said;

    /*
     * **Or a keyboard**, read on the same ring the same way: a boot
     * keyboard's report is eight fixed bytes (HID 1.11 B.1), so there is no
     * Report descriptor to read and nothing to work out. `was` is the report
     * before this one, which is what a change is measured against - a
     * keyboard sends its whole state every time.
     *
     * `held` is what this keyboard has told the system is down, so a
     * keyboard unplugged with a key held can have it let go. Without that a
     * Control taken out of its port is a Control held down for ever.
     */
    bool          keyboard;
    uint8_t       was[8];
    uint16_t      held[16];
    unsigned      holding;
    unsigned long keys;                 /* changes pushed, for its last line */
    unsigned long refused;              /* of them, refused by a full queue */

    /*
     * **And its media keys** (`usb.md` 9d): the keyboard's second HID
     * interface, read on an endpoint of its own beside the typing - mute,
     * the volume, play, next and previous, laid out by its Report
     * descriptor. `media_dci` is 0 when it has none this reads.
     *
     * **An Apple keyboard's top row** is its media keys unless Fn is held,
     * as a Mac has it: the keyboard sends F7 to F12 and the computer decides.
     * `apple_sent` is what each of those six went down as, so it comes up as
     * the same key even if Fn changed in between.
     */
    unsigned      media_dci;
    unsigned      media_length;
    bool          media_reading;
    unsigned long media_keys;
    struct ring   media_ring;
    uint8_t      *media;
    uint64_t      media_bus;
    struct usb_media_report media_layout;
    struct usb_media_held media_held;
    bool          apple;
    uint16_t      apple_sent[6];
    uint16_t      media_named[8];       /* unknown usages already said */
    unsigned      media_said;           /* raw reports said, the first six */

    /*
     * **An Xbox One or Series pad** (`xone`) is spoken to as well: its
     * interrupt OUT, a ring and a page of 64-byte messages taken in turn,
     * the sequence number of the next one, and the state its messages build
     * up - the Xbox button arrives in a message of its own. `announced` is
     * whether the start-up has been sent again after the pad said it had
     * arrived, which some pads wait for.
     */
    bool          xone;
    bool          announced;
    unsigned      out_dci;
    struct ring   out_ring;
    uint8_t      *say;
    uint64_t      say_bus;
    unsigned      say_next;
    uint8_t       seq;
    uint16_t      vendor, product;
    struct pad_state state;
    unsigned      pad_slot;     /* its slot in the pads' page, plus one; 0 none */
};

/*
 * A stick: its two bulk endpoints' context indexes and rings, its interface
 * for Bulk-Only's class reset, and the tag its next command goes out with -
 * which the stick sends back with the status, so an answer can be told from
 * the answer to something else. `spoil` is a test's (`transact_once`).
 */
struct stick {
    unsigned      out_dci;
    unsigned      in_dci;
    uint8_t       interface;
    bool          spoil;
    uint32_t      tag;
    struct ring   out;
    struct ring   in;

    /*
     * **Its device, kept.** `attach` holds a device in a variable of its own,
     * gone when the plug is done; a stick is spoken to long after that, when
     * a client asks, and Reset Recovery then goes on its endpoint 0 ring. So
     * `use_stick` works on this copy from its first line.
     */
    struct device dev;

    /*
     * **The buffer every command's data comes through**: a run of its own
     * that the controller reaches (`stick_buffer`), where the device's page is
     * 4 KB and the status comes through that. A client's reads are copied out
     * of it, so a client's pages are never the controller's to write.
     */
    long          transfer_cap;
    uintptr_t     transfer;             /* mapped here, or 0 for none */
    uint64_t      transfer_bus;

    /*
     * Once its size is known: a unit a client can name (`find_unit`), by a
     * number no other stick is ever given (`units_named`).
     */
    bool          ready;
    uint32_t      unit;
    uint64_t      blocks;
    uint32_t      block_size;
    char          vendor[8];
    char          product[16];

    /* Whether a flush it kept has been said yet (USB step 5e). */
    bool          flushed;

    /* The partitions a disk server serves - `/Home`, and `/Sandboxes`
     * since `docs/linux.md` L1 - refused to reads on `/Devices/blocks`
     * (`BLOCK_OP_GUARD`, keyring K7). As many as a disk server reads of a
     * stick's GPT, `DRIVES_PARTS_MAX` - a partition past those is never
     * served, so never guarded; `guards` of them used. */
    struct { uint64_t lba, count; uint32_t handle; } guard[DRIVES_PARTS_MAX];
    unsigned      guards;

    /* Its bulk endpoints' packets, for a chained transfer's TD Size. */
    unsigned      in_packet;
    unsigned      out_packet;

    /*
     * Whether it has said it does not do SYNCHRONIZE CACHE (10) at all
     * (`scsi_not_supported`), after which none is sent to it and a flush is
     * answered BLOCK_ERR_NO_FLUSH. The ThinkPad's Kingston said so to every
     * one - two a commit, each with a REQUEST SENSE and a line on the screen.
     */
    bool          no_flush;
};

/*
 * **An Ethernet adapter**, once it is configured - `usb.md` step 7b.
 *
 * Three endpoints: the two bulk ones a frame moves on, and an interrupt IN
 * the adapter says its link on. The notification is read the way a mouse's
 * report is - one request out at a time, the next queued when one comes back
 * - so a link that goes up an hour from now is noticed without anything
 * waiting for it, and nothing here blocks a plug on the other side of the
 * machine.
 *
 * `link_said` and `speed_said` are whether the adapter has ever said, which
 * is not the same as what it said: a link that is down and a link nothing
 * has reported are different things to a person reading the log.
 */
struct ether {
    bool          reading;              /* a notification request is out */
    unsigned      port;
    unsigned      in_dci;
    unsigned      out_dci;
    unsigned      out_packet;           /* its wMaxPacketSize, for ECM 3.3.1 */
    unsigned      notify_dci;
    unsigned      notify_length;        /* a request's buffer: its packet */
    struct ring   in;
    struct ring   out;
    struct ring   notify;
    uint8_t      *note;                 /* where a notification arrives */
    uint64_t      note_bus;

    uint8_t       mac[6];
    bool          have_mac;
    uint16_t      max_segment;          /* the largest frame it carries */

    bool          link;                 /* what NETWORK_CONNECTION said */
    bool          link_said;
    uint32_t      upstream;             /* bits a second, CONNECTION_SPEED */
    uint32_t      downstream;
    bool          speed_said;

    /*
     * Where frames go, a run of its own the controller can reach: the ones
     * being sent, then the ones being received. Several of each are with the
     * controller at a time, and nothing waits for one to go.
     */
    long          frames_cap;
    uintptr_t     frames;               /* mapped here, or 0 for none */
    uint64_t      frames_bus;
    bool          receiving;            /* reads are out on the bulk IN */
    unsigned      in_next;              /* the buffer the next frame lands in */
    uint32_t      out_sent, out_done;   /* frames queued, and gone; the buffer is modulo */
    bool          in_recover, out_recover;  /* an endpoint stopped on an error */
    unsigned      recoveries;
    unsigned long dropped;              /* arrived with the stack's ring full */
    unsigned      said_frames;          /* of those, written down */

    /* Its device, kept, for the same reason a stick keeps one. */
    struct device dev;
};

/*
 * **A MIDI keyboard or controller** (`usb.md` §12, `roadmap.md` 6zg): two
 * bulk endpoints, and on the IN one a read kept outstanding, as an Ethernet
 * adapter's is. Its rings are the slot's OUT and IN pages, and what moves on
 * them the slot's last two - a device is one class, so nothing else here
 * uses them.
 *
 * `id` is what `/Devices/midi` calls it: given when it arrives and never to
 * anything else, so a program's SEND cannot reach a keyboard plugged in
 * after the one it meant.
 */
struct usbmidi {
    bool          on;
    uint32_t      id;
    unsigned      port;
    unsigned      in_dci;
    unsigned      out_dci;
    unsigned      in_packet;
    unsigned      out_packet;
    struct ring   in;
    struct ring   out;
    uint8_t      *in_data;              /* the next read lands here */
    uint64_t      in_bus;
    uint8_t      *out_data;             /* and what is sent goes from here */
    uint64_t      out_bus;
    bool          receiving;            /* a read is out on the bulk IN */
    unsigned      nin;                  /* ports it sends on, by cable */
    unsigned      nout;
    char          in_names[MIDI_PORTS_NAMED][NAME_MAX_CHARS + 1];
    char          out_names[MIDI_PORTS_NAMED][NAME_MAX_CHARS + 1];
    unsigned long events;
    unsigned long sent;
    struct device dev;
};

/*
 * **A Bluetooth adapter** (`bluetooth.md` B1, B2): its three endpoints made
 * ready, an event read always out on its interrupt IN, and each whole event
 * put into the host stack's ring. What the adapter is, the stack asks it.
 */
struct btadapter {
    bool               on;
    bool               receiving;       /* an event read is out */
    unsigned           port;
    uint32_t           generation;      /* as the stack's pulses carry it */
    unsigned           event_dci;       /* interrupt IN: HCI events */
    unsigned           event_packet;
    unsigned           in_dci;          /* bulk IN and OUT: ACL (B5 step 5) */
    unsigned           out_dci;
    bool               acl_receiving;   /* an ACL read is out on the bulk IN */
    bool               acl_recover;     /* it failed, and is to start again */
    unsigned           acl_failures;    /* since the last read that worked */
    uint8_t           *acl_in_data;     /* where it lands */
    uint64_t           acl_in_bus;
    uint8_t           *acl_out_data;    /* and where a packet goes out from */
    uint64_t           acl_out_bus;
    struct hci_usb_acl acl;             /* packets put back together */
    struct hci_assembler boot_events;   /* Intel's bootloader's, on bulk IN */
    unsigned long      acl_up;          /* whole ACL packets into the ring */
    unsigned long      acl_sent;        /* and out on the bulk OUT */
    unsigned long      acl_failed;      /* sends that did not go */
    struct ring        events;
    struct ring        in;
    struct ring        out;
    uint8_t           *event_data;      /* the next event read lands here */
    uint64_t           event_bus;
    struct hci_assembler assembler;
    unsigned long      events_up;       /* whole events put in the ring */
    struct device      dev;
};

/*
 * **How many unit numbers have been given out.** A stick takes the next as it
 * becomes ready and keeps it until it leaves, and no other stick is ever given
 * it (USB step 5e). The disk server keeps the unit its partition is on, so a
 * number that could pass to another stick would be that stick written over.
 */
static uint32_t units_named;

struct controller {
    uintptr_t     base;                 /* the capability registers */
    uintptr_t     op;                   /* the operational registers */
    uintptr_t     rt;                   /* the runtime registers */
    uintptr_t     doorbells;
    unsigned long size;                 /* of the window, in bytes */
    unsigned      where;                /* bus << 8 | slot << 3 | function */
    unsigned      ports;
    unsigned char usb[PORTS_MAX + 1];   /* the USB major version, 0 unknown */
    unsigned char slot_type[PORTS_MAX + 1];

    unsigned      context;              /* bytes: 32, or 64 with CSZ */
    bool          ac64;                 /* it can reach memory above 4 GB */
    unsigned      slots;                /* MaxSlotsEn */
    unsigned      scratchpads;
    uintptr_t     mem;                  /* the region, mapped here */
    uint64_t      bus;                  /* and there, for the controller */
    unsigned long pages;

    uint64_t     *dcbaa;
    struct ring   commands;
    uint32_t     *events;               /* the segment */
    uint64_t      events_bus;
    unsigned      dequeue;
    uint32_t      event_cycle;

    long          irq;                  /* a capability, or negative */
    unsigned      intid;
    unsigned      interrupts;           /* arrived, and counted */
    unsigned      named;                /* devices whose descriptors were read */
    uint32_t      last_code;            /* the last answer's code; 0, none came */

    bool          running;              /* started, and watched */
    bool          woken;                /* this look is its own interrupt's */

    /* QEMU's xHCI: a camera's intervals go by Frame ID (`camera_queue`). */
    bool          frame_ids;

    /* Each port's device: 0 none, its slot, or PORT_FAILED - there, not named. */
    unsigned char port_slot[PORTS_MAX + 1];

    /* What each slot's device said it was, for the line when it leaves. */
    bool          described[DEVICES_MAX + 1];
    uint16_t      vendor[DEVICES_MAX + 1];
    uint16_t      product[DEVICES_MAX + 1];
    char          name[DEVICES_MAX + 1][NAME_MAX_CHARS + 1];

    /*
     * **What the driver made of each slot's device** (`docs/machine.md`
     * M1): its speed, the kind - a `USB_KIND_*` - whether it reads it, and
     * the class of the interface it chose or of the first; `USB_OP_LIST`
     * answers from these. Set where each decision is made, cleared when the
     * device leaves - the log said all of it already, and only the log.
     */
    uint8_t       speed_of[DEVICES_MAX + 1];
    uint8_t       kind_of[DEVICES_MAX + 1];
    bool          driven_of[DEVICES_MAX + 1];
    uint8_t       class_of[DEVICES_MAX + 1][3];

    /* Each slot's mouse, when its device is one. */
    struct mouse  mouse[DEVICES_MAX + 1];

    /* ...and its stick, when it is one of those. */
    struct stick  stick[DEVICES_MAX + 1];

    /* ...and its Ethernet adapter. */
    struct ether  ether[DEVICES_MAX + 1];

    /* ...and its MIDI keyboard. */
    struct usbmidi midi[DEVICES_MAX + 1];

    /* ...and its Bluetooth adapter. */
    struct btadapter bt[DEVICES_MAX + 1];

    /* ...and its hub. */
    struct hub    hub[DEVICES_MAX + 1];

    /* ...and the mouse on a keyboard's other interface: a receiver's, or a
     * cover's touchpad (`usb.md` 9f). */
    struct mouse  pointer[DEVICES_MAX + 1];

    /* ...and the interfaces of a keyboard nothing here uses, read and set
     * aside so nothing waits on them (`usb.md` 9g). */
    struct drain {
        unsigned      dci;
        unsigned      length;
        unsigned      interface;
        unsigned long reports;
        struct ring   ring;
    } drain[DEVICES_MAX + 1][DRAINS_MAX];
    uint8_t      *drained[DEVICES_MAX + 1];
    uint64_t      drained_bus[DEVICES_MAX + 1];
};

static long console = -1;
/*
 * **The network stack, once it has attached** - `usb.md` 7d.
 *
 * One stack and one adapter: `SPAWN_NET` means there is exactly one process
 * that may hold the wire, and the first adapter plugged in is the one it
 * gets. A second adapter is named and left alone, which is honest about what
 * this does rather than pretending to a generality it has not got.
 */
static long frames_endpoint = -1;

/* The device list's (`/Devices/usb`, `docs/machine.md` M1), on every wait. */
static long usb_endpoint = -1;
static struct eth_ring *frames_ring;    /* the stack's region, mapped here */
static long frames_ring_cap = -1;
static struct controller *frames_on;    /* whose adapter the stack has */
static unsigned frames_slot;
static bool frames_wifi;                /* ...or the Wi-Fi radio (`docs/wifi.md` W7) */

struct say_line;
static void serve_frames(struct say_line *line);

/*
 * As many controllers as the closing line names and the driver keeps. The
 * board keeps four, so the limit is never the one that stops the search. At
 * file scope because a mouse's buttons are the pointer's together with every
 * other mouse's, on whichever controller.
 */
#define NAMED_MAX           8u

static struct controller controllers[NAMED_MAX];
static unsigned controllers_found;

/* Asked of the machine when the driver starts; 250 only if it will not say. */
static unsigned long tick_hz = 250u;

/* And the counter's rate, which a wait's deadline is measured in: 62.5 MHz,
 * QEMU's on `virt`, only if the machine will not say. */
static unsigned long counter_hz = 62500000u;

/* Milliseconds as scheduler ticks, rounded up so no wait is shorter than
 * asked for. */
static unsigned ticks_for(unsigned long ms)
{
    return (unsigned)((ms * tick_hz + 999u) / 1000u);
}

/* Milliseconds in the counter's units, for a deadline that is measured
 * rather than slept (`wait_serving`). */
static unsigned long counter_for(unsigned long ms)
{
    return (unsigned long)((uint64_t)ms * counter_hz / 1000u);
}

/* A PCI address the way people write one: 00:0d.0. */
static void address(struct say_line *line, unsigned where)
{
    say_hex(line, (where >> 8) & 0xFFu, 2);
    say_text(line, ":");
    say_hex(line, (where >> 3) & 0x1Fu, 2);
    say_text(line, ".");
    say_dec(line, where & 7u);
}

/* "xhci: 00:0d.0" - the start of every line about one controller. */
static void about(struct say_line *line, const struct controller *c)
{
    say_begin(line);
    say_text(line, "xhci: ");
    address(line, c->where);
}

/* Whether (reg & mask) == want within `ticks`, polling once a tick. */
static bool settles(uintptr_t reg, uint32_t mask, uint32_t want,
                    unsigned ticks)
{
    unsigned waited = 0;

    for (;;) {
        if ((mmio_read32(reg) & mask) == want) {
            return true;
        }

        if (waited++ >= ticks) {
            return false;
        }

        kosmos_sleep(1);
    }
}

/*
 * A 64-bit register as two Dword writes, **low half first and high half
 * second** - 5.1's words for every register with a 64-bit address in it are
 * "low Dword-first, high-Dword second". ERSTBA's high half is what arms the
 * event ring in QEMU's model. ERDP comes through here too, from
 * `event_dequeue_to`, and for a while it did not.
 */
static void write64(uintptr_t reg, uint64_t value)
{
    mmio_write32(reg, (uint32_t)value);
    mmio_write32(reg + 4u, (uint32_t)(value >> 32));
}

/*
 * The OS semaphore set, and a second for the firmware to let go (4.22.1).
 *
 * Used either way when the second is up, and said so: the specification
 * gives the firmware no way to refuse, only to be slow, and a machine whose
 * firmware never answers is better told than hung.
 */
static void take_from_firmware(const struct controller *c, uintptr_t legsup,
                               struct say_line *line)
{
    uint32_t enables;
    unsigned waited = 0;
    bool held = (mmio_read8(legsup + LEGSUP_BIOS_BYTE) & LEGSUP_OWNED) != 0;

    mmio_write8(legsup + LEGSUP_OS_BYTE,
                (uint8_t)(mmio_read8(legsup + LEGSUP_OS_BYTE) | LEGSUP_OWNED));

    while ((mmio_read8(legsup + LEGSUP_BIOS_BYTE) & LEGSUP_OWNED) != 0
           && waited < ticks_for(FIRMWARE_MS)) {
        kosmos_sleep(1);
        waited++;
    }

    about(line, c);

    if (!held) {
        say_text(line, " was not the firmware's; claimed");
    } else if ((mmio_read8(legsup + LEGSUP_BIOS_BYTE) & LEGSUP_OWNED) != 0) {
        say_text(line, " is still the firmware's after a second of asking; "
                       "used anyway");
    } else {
        say_text(line, " taken from the firmware after ");
        say_dec(line, (unsigned long)waited * 1000u / tick_hz);
        say_text(line, " ms");
    }

    enables = mmio_read32(legsup + LEGCTLSTS) & LEGCTLSTS_ENABLES;

    if (enables != 0) {
        say_text(line, ", with its SMI enables 0x");
        say_hex(line, enables, 4);
        say_text(line, " still set");
    }

    say_send(console, line);
}

/*
 * The extended capabilities: the firmware handoff, and which ports speak
 * which USB with which slot type. Every read is checked against the window
 * first, because the pointers are the device's to set and a wrong one would
 * fault this process.
 */
static void walk_capabilities(struct controller *c, struct say_line *line)
{
    unsigned long at = (unsigned long)HCC1_XECP(
        mmio_read32(c->base + CAP_HCCPARAMS1)) * 4u;
    unsigned guard;
    bool legacy = false;

    for (guard = 0; at != 0 && guard < CAPS_MAX; guard++) {
        uint32_t head;

        if (at + 16u > c->size) {
            break;
        }

        head = mmio_read32(c->base + at);

        if (XCAP_ID(head) == XCAP_LEGACY) {
            take_from_firmware(c, c->base + at, line);
            legacy = true;
        } else if (XCAP_ID(head) == XCAP_PROTOCOL) {
            uint32_t ports = mmio_read32(c->base + at + PROTO_PORTS);
            uint32_t slot = mmio_read32(c->base + at + PROTO_SLOT);
            unsigned p;

            /*
             * The slot type is the controller's own number for this protocol
             * (Table 7-9, and its footnote: software shall not assume one),
             * and Enable Slot has to be given it for a device on these ports.
             */
            for (p = PROTO_FIRST(ports);
                 p < PROTO_FIRST(ports) + PROTO_COUNT(ports) && p <= PORTS_MAX;
                 p++) {
                c->usb[p] = (unsigned char)PROTO_MAJOR(head);
                c->slot_type[p] = (unsigned char)PROTO_SLOT_TYPE(slot);
            }
        }

        if (XCAP_NEXT(head) == 0) {
            break;
        }

        at += (unsigned long)XCAP_NEXT(head) * 4u;
    }

    if (!legacy) {
        about(line, c);
        say_text(line, " has no firmware handoff to make");
        say_send(console, line);
    }
}

/*
 * Halted, then reset, then ready (4.2, 5.4.1, 5.4.2).
 *
 * Nothing operational is written until Controller Not Ready clears, a reset
 * is only asked of a halted controller, and the reset is over when the
 * controller clears HCRST itself and is ready again.
 */
static bool reset(const struct controller *c, struct say_line *line)
{
    const char *why = NULL;

    if (!settles(c->op + OP_USBSTS, USBSTS_CNR, 0, ticks_for(RESET_MS))) {
        why = " never became ready";
    } else {
        if ((mmio_read32(c->op + OP_USBSTS) & USBSTS_HCH) == 0) {
            mmio_write32(c->op + OP_USBCMD,
                         mmio_read32(c->op + OP_USBCMD)
                         & ~(USBCMD_RS | USBCMD_INTE));

            if (!settles(c->op + OP_USBSTS, USBSTS_HCH, USBSTS_HCH,
                         ticks_for(HALT_MS))) {
                why = " would not halt";
            }
        }

        if (why == NULL) {
            mmio_write32(c->op + OP_USBCMD,
                         mmio_read32(c->op + OP_USBCMD) | USBCMD_HCRST);

            if (!settles(c->op + OP_USBCMD, USBCMD_HCRST, 0,
                         ticks_for(RESET_MS))
                || !settles(c->op + OP_USBSTS, USBSTS_CNR, 0,
                            ticks_for(RESET_MS))) {
                why = " did not finish resetting";
            }
        }
    }

    if (why != NULL) {
        about(line, c);
        say_text(line, why);
        say_send(console, line);
        return false;
    }

    return true;
}

/*
 * Table 7-13's default speeds. A controller that defines its own Protocol
 * Speed IDs (PSIC nonzero) may number them differently; the number is
 * printed alongside for that reason.
 */
static const char *speed_name(unsigned id)
{
    switch (id) {
    case 1:  return "Full-speed";
    case 2:  return "Low-speed";
    case 3:  return "High-speed";
    case 4:  return "SuperSpeed";
    case 5:
    case 6:
    case 7:  return "SuperSpeedPlus";
    default: return "unnamed-speed";
    }
}

/*
 * The default control endpoint's packet size, by speed (4.3.3, 5): 8 for low
 * and full speed - full speed's real size is read from the device and set
 * afterwards - 64 for high speed, 512 for SuperSpeed.
 */
static unsigned default_packet(unsigned speed)
{
    switch (speed) {
    case 1:
    case 2:  return 8u;
    case 3:  return 64u;
    default: return 512u;
    }
}

/* ------------------------------------------------------------------ rings */

/*
 * A ring of RING_TRBS in one page, the last a Link back to the first with
 * Toggle Cycle set (4.9.2, 6.4.4.1). The cycle bit starts at 1, which is what
 * CRCR's RCS and an endpoint context's DCS tell the controller.
 */
static void ring_start(struct ring *r, uint32_t *trbs, uint64_t bus)
{
    uint32_t *link = trbs + (RING_TRBS - 1u) * 4u;

    memset(trbs, 0, PAGE);

    r->trbs = trbs;
    r->bus = bus;
    r->enqueue = 0;
    r->cycle = TRB_C;

    link[0] = (uint32_t)bus;
    link[1] = (uint32_t)(bus >> 32);
    link[3] = TRB_TYPE(TRB_LINK) | TRB_TC | TRB_C;
}

/*
 * One TRB onto a ring, and where it went in the controller's addresses.
 *
 * **Word 3 last**, because it carries the cycle bit, and a TRB whose cycle bit
 * matches is one the controller may take: the other three words have to be
 * in place first.
 *
 * At the Link the cycle bit turns over (4.9.2): the Link is given the current
 * value, so the controller follows it, and everything written after carries
 * the other - which is what makes last time round's TRBs stale.
 */
static uint64_t ring_push(struct ring *r, uint32_t w0, uint32_t w1,
                          uint32_t w2, uint32_t w3)
{
    uint32_t *trb = r->trbs + r->enqueue * 4u;
    uint64_t at = r->bus + (uint64_t)r->enqueue * 16u;

    trb[0] = w0;
    trb[1] = w1;
    trb[2] = w2;
    trb[3] = (w3 & ~TRB_C) | r->cycle;

    r->enqueue++;

    if (r->enqueue == RING_TRBS - 1u) {
        uint32_t *link = r->trbs + r->enqueue * 4u;

        link[3] = (link[3] & ~TRB_C) | r->cycle;
        r->cycle ^= TRB_C;
        r->enqueue = 0;
    }

    return at;
}

/*
 * ERDP, with Event Handler Busy written as 1 once events are taken, so the
 * controller clears it and interrupts again if more are waiting behind the
 * pointer (5.5.2.3.3, 4.17.2) - and like every 64-bit register, low half
 * first and high half second (`write64`, 5.1).
 *
 * **It was the other way round from 0.10.54 until the ThinkPad**, under a
 * comment saying the low half's write is where the controller looks. That is
 * QEMU's model, which acts on the low write (`hcd-xhci.c`), and not the
 * specification. What the ThinkPad showed on 13 September fits a controller
 * that takes the register when its high half arrives, and so cleared Busy one
 * write late: once events had been taken, no interrupt came for the next -
 * a second for each step of naming its mouse, and 882 reports read in 25
 * minutes from a mouse that offers one a millisecond while it moves. QEMU
 * cannot show the order's effect, so `run_x86.py`'s `usb` reads the order out
 * of QEMU's own trace of the writes.
 */
static void event_dequeue_to(const struct controller *c, uint64_t at,
                             bool busy)
{
    write64(c->rt + RT_ERDP, at | (busy ? ERDP_EHB : 0u));
}

/*
 * The next event, if there is one: a TRB whose cycle bit is the one this side
 * expects (4.9.4). Taken, the dequeue moves on - turning the cycle bit over
 * where the segment wraps, as the controller does - and the controller is
 * told how far this side has read.
 */
static bool take_event(struct controller *c, uint32_t *out)
{
    uint32_t *trb = c->events + c->dequeue * 4u;

    if ((trb[3] & TRB_C) != c->event_cycle) {
        return false;
    }

    memcpy(out, trb, 4u * sizeof(uint32_t));

    if (++c->dequeue == RING_TRBS) {
        c->dequeue = 0;
        c->event_cycle ^= TRB_C;
    }

    event_dequeue_to(c, c->events_bus + (uint64_t)c->dequeue * 16u, true);
    return true;
}

/*
 * A controller's interrupt acknowledged: EINT cleared before IP, the order
 * 5.4.2 gives, and the line unmasked - before its ring is emptied, so an event
 * written after the emptying raises it again rather than waiting for a look.
 */
static void acknowledge(const struct controller *c)
{
    if (c->irq >= 0) {
        mmio_write32(c->op + OP_USBSTS, USBSTS_EINT);
        mmio_write32(c->rt + RT_IMAN, IMAN_IE | IMAN_IP);
        (void)kosmos_irq_ack(c->irq);
    }
}

/* Whether an event is a mouse's report: a transfer on the endpoint of a mouse
 * that is being read. */
static bool is_report(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
           && slot <= DEVICES_MAX && c->mouse[slot].reading
           && TRB_ENDPOINT_OF(event[3]) == c->mouse[slot].dci;
}

/*
 * The same for an Ethernet adapter's notification, which arrives whenever the
 * link changes and must not be mistaken for the answer to whatever a plug on
 * another port is waiting for.
 */
static bool is_note(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
           && slot <= DEVICES_MAX && c->ether[slot].reading
           && TRB_ENDPOINT_OF(event[3]) == c->ether[slot].notify_dci;
}

/*
 * And a frame off an adapter's bulk IN, for the same reason: it arrives
 * whenever something on the wire sends one, which is not when anything here
 * asked.
 */
static bool is_frame(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
           && slot <= DEVICES_MAX && c->ether[slot].receiving
           && TRB_ENDPOINT_OF(event[3]) == c->ether[slot].in_dci;
}

static void take_report(struct controller *c, const uint32_t *event);
static void take_note(struct controller *c, const uint32_t *event);
static void take_frame(struct controller *c, const uint32_t *event);
static bool is_sent(const struct controller *c, const uint32_t *event);
static void take_sent(struct controller *c, const uint32_t *event);
static void serve_frames(struct say_line *line);
static void serve_usb(void);
static bool wifi_attached(void);
static void eth_drain_out(struct controller *c, unsigned slot, struct ether *e, unsigned packet);

/* True while a stick's block is read or written for a caller. The network
 * stack's frames and the list of devices are then answered inside the wait:
 * a slow stick takes seconds over one write. */
static bool serving_blocks;

/* A camera's TDs coming back (`usb.md` §11), and the doorbells they owe. */
static bool is_video(const struct controller *c, const uint32_t *event);
static void take_video(struct controller *c, const uint32_t *event);
static void camera_bells(const struct controller *c);

/* A speaker's TDs coming back (`usbaudio.md` U2), and their doorbells. */
static bool is_audio(const struct controller *c, const uint32_t *event);
static void take_audio(struct controller *c, const uint32_t *event);
static void speaker_bells(const struct controller *c);

/* A MIDI device's events coming in (`usb.md` §12). */
static bool is_midi(const struct controller *c, const uint32_t *event);
static void take_midi(struct controller *c, const uint32_t *event);
static void take_bt(struct controller *c, const uint32_t *event);
static bool is_bt(const struct controller *c, const uint32_t *event);
static bool is_bt_acl(const struct controller *c, const uint32_t *event);

/* A Realtek Wi-Fi chip's bulk IN coming back (`docs/wifi.md` W7). */
static bool is_wifi(const struct controller *c, const uint32_t *event);
static void take_wifi(struct controller *c, const uint32_t *event);

/*
 * **A wait that goes on reading mice.** Until `c` has an event that is not a
 * mouse's report - put in `out`, and true - or until `ms` have passed, and
 * false; with `out` NULL, only the time. Meanwhile every running controller's
 * mice have their reports read as they come, `c`'s among them.
 *
 * Every wait a plug or an unplug makes comes through here: USB 2.0's
 * debounce, a port's reset and its recovery, and every command and control
 * transfer. They waited on `c`'s interrupt alone, and kept a report that came
 * meanwhile to read afterwards - so a plug held every mouse, on every
 * controller, for as long as naming the device took. QEMU's trace put that at
 * 104 and 107 ms, the debounce; on the ThinkPad a stick that dropped off its
 * bus took 2.3 seconds to be named again, and a mouse would have waited all
 * of it.
 *
 * **The deadline is the counter's**, not a count of wakes: a mouse interrupts
 * a thousand times a second, and a wait counted in wakes would give a command
 * a quarter of the second it is owed. When it passes, every ring is looked at
 * once more, so a missing interrupt costs the time rather than the device.
 * A controller that is polled is looked at every tick.
 *
 * **Nothing here attaches or detaches.** A port that changes meanwhile keeps
 * its change bits, and the watch reads them when the plug in hand is done.
 */
static bool wait_serving(struct controller *c, unsigned long ms,
                         uint32_t *out)
{
    unsigned long start = kosmos_ticks();
    unsigned long span = counter_for(ms);
    long lines[IRQ_WAIT_ANY_MAX];
    struct controller *owner[IRQ_WAIT_ANY_MAX];
    unsigned count = 0, i;
    bool polled = false;
    long woke = SYS_NO_INTERRUPT;
    /* The radio's frames wait for their transfer, so they are not served here. */
    const bool serve = serving_blocks && !wifi_attached();
    const long ends[2] = { frames_endpoint, usb_endpoint };

    for (i = 0; i < controllers_found; i++) {
        struct controller *o = &controllers[i];

        if (o->events == NULL || !(o->running || o == c)) {
            continue;
        }

        if (o->irq < 0 || count == IRQ_WAIT_ANY_MAX) {
            polled = true;
        } else {
            owner[count] = o;
            lines[count++] = o->irq;
        }
    }

    for (;;) {
        unsigned long passed, ticks;

        for (i = 0; i < controllers_found; i++) {
            struct controller *o = &controllers[i];
            uint32_t event[4];

            if (o->events == NULL || !(o->running || o == c)) {
                continue;
            }

            o->woken = woke >= 0 && (unsigned long)woke < count
                       && owner[woke] == o;

            while (take_event(o, event)) {
                /*
                 * Every kind that arrives when the device says, not when
                 * anything here asked, is served below and never handed to
                 * the wait as its answer. A Bluetooth adapter's ACL data
                 * on its bulk IN is one of them: it was missing, so an ACL
                 * completion that came while a plug or a command waited
                 * was taken as that wait's answer and dropped - the read
                 * never asked again, and the HCI stack lost the link's
                 * data (the T14). `take_bt` hands it to `take_bt_acl`.
                 */
                if (o == c && out != NULL && !is_report(o, event)
                    && !is_note(o, event) && !is_frame(o, event)
                    && !is_sent(o, event)
                    && !is_video(o, event) && !is_midi(o, event)
                    && !is_bt(o, event) && !is_bt_acl(o, event)
                    && !is_audio(o, event)
                    && !is_wifi(o, event)) {
                    camera_bells(o);
                    speaker_bells(o);
                    memcpy(out, event, sizeof(event));
                    return true;
                }

                take_report(o, event);
                take_note(o, event);
                take_frame(o, event);
                take_sent(o, event);
                take_video(o, event);
                take_midi(o, event);
                take_bt(o, event);
                take_audio(o, event);
                take_wifi(o, event);
            }

            camera_bells(o);
            speaker_bells(o);
        }

        if (serve) {
            struct say_line line;

            serve_frames(&line);
            serve_usb();
        }

        passed = kosmos_ticks() - start;

        if (passed >= span) {
            return false;
        }

        ticks = (unsigned long)(((uint64_t)(span - passed) * tick_hz
                                 + counter_hz - 1u) / counter_hz);

        if (polled || ticks == 0) {
            ticks = 1;
        }

        woke = count > 0 ? kosmos_irq_wait_any(lines, count, ticks, ends, serve ? 2u : 0u)
                         : SYS_NO_INTERRUPT;

        /* Nothing to wait on, or a wait refused: slept instead, never spun. */
        if (count == 0 || (woke < 0 && woke != SYS_NO_INTERRUPT)) {
            kosmos_sleep(1);
            woke = SYS_NO_INTERRUPT;
        }

        if (woke >= 0 && (unsigned long)woke < count) {
            owner[woke]->interrupts++;
        }

        for (i = 0; i < count; i++) {
            acknowledge(owner[i]);
        }
    }
}

/*
 * A command, and its Command Completion Event (4.6, 6.4.2.2). Events for
 * anything else that arrive first - a port changing - are passed over: the
 * port registers are what this driver reads for ports. A mouse's report, on
 * this controller or another, is read as it comes (`wait_serving`).
 */
static bool command(struct controller *c, uint32_t w0, uint32_t w1,
                    uint32_t w3, uint32_t *done)
{
    uint64_t at = ring_push(&c->commands, w0, w1, 0, w3);
    unsigned seen;

    mmio_write32(c->doorbells, 0);      /* doorbell 0, target 0: commands */
    c->last_code = 0;

    for (seen = 0; seen < EVENTS_MAX; seen++) {
        if (!wait_serving(c, ANSWER_MS, done)) {
            return false;
        }

        if (TRB_TYPE_OF(done[3]) == TRB_COMPLETION
            && (((uint64_t)done[1] << 32) | done[0]) == at) {
            c->last_code = TRB_CODE_OF(done[2]);
            return c->last_code == CC_SUCCESS;
        }
    }

    return false;
}

/* --------------------------------------------------------------- starting */

/*
 * The region, the rings and the interrupter, then Run (4.2).
 *
 * Every write here is one 4.2 lists before Run/Stop, in its order: slots
 * enabled, the context array, the command ring, the interrupter's event ring
 * with ERSTBA's high half last, moderation, and the two interrupt enables.
 */
static bool start(struct controller *c, const struct dev_info *dev,
                  struct say_line *line)
{
    uint32_t hcs1 = mmio_read32(c->base + CAP_HCSPARAMS1);
    uint32_t hcs2 = mmio_read32(c->base + CAP_HCSPARAMS2);
    uint32_t hcc1 = mmio_read32(c->base + CAP_HCCPARAMS1);
    uint32_t *erst;
    uint64_t *scratch;
    const char *why = NULL;
    long region, mapped, bus;
    unsigned i;

    c->rt = c->base + (mmio_read32(c->base + CAP_RTSOFF) & ~0x1Fu);
    c->doorbells = c->base + (mmio_read32(c->base + CAP_DBOFF) & ~0x3u);
    c->context = (hcc1 & HCC1_CSZ) != 0 ? 64u : 32u;
    c->scratchpads = HCS2_SCRATCHPADS(hcs2);
    c->slots = HCS1_SLOTS(hcs1) < DEVICES_MAX ? HCS1_SLOTS(hcs1) : DEVICES_MAX;
    c->pages = PAGE_DEVICES + DEVICES_MAX * PAGES_A_DEVICE + c->scratchpads;
    c->irq = -1;

    if (c->rt + RT_ERDP + 8u > c->base + c->size
        || c->doorbells + 4u * (DEVICES_MAX + 1u) > c->base + c->size) {
        why = "'s runtime registers or doorbells lie outside its window";
    } else if ((mmio_read32(c->op + OP_PAGESIZE) & PAGESIZE_4K) == 0) {
        why = " does not take 4K pages; not driven";
    } else if (c->scratchpads > SCRATCHPADS_MAX) {
        why = " asks for more scratchpad buffers than one page lists; not driven";
    } else if (c->slots == 0) {
        why = " has no device slots";
    }

    if (why == NULL) {
        region = kosmos_mem_create_flags(c->pages, MEM_CONTIGUOUS);
        mapped = region < 0 ? region : kosmos_mem_map(region);
        bus = region < 0 ? region : kosmos_mem_phys(region);

        if (region < 0 || mapped < 0 || bus <= 0) {
            why = " could not have memory it can reach";
        } else {
            c->mem = (uintptr_t)mapped;
            c->bus = (uint64_t)bus;

            c->ac64 = (hcc1 & HCC1_AC64) != 0;

            /* 5.3.6: without AC64 the controller ignores the high half. */
            if ((hcc1 & HCC1_AC64) == 0
                && c->bus + (uint64_t)c->pages * PAGE > 0x100000000ull) {
                why = " addresses 32 bits and its memory is above 4 GB; "
                      "not driven";
            }
        }
    }

    if (why != NULL) {
        about(line, c);
        say_text(line, why);
        say_send(console, line);
        return false;
    }

    /* The context array, and its entry 0 for the scratchpads (4.20, 6.6). */
    c->dcbaa = (uint64_t *)(c->mem + PAGE_DCBAA * PAGE);
    erst = (uint32_t *)(c->mem + PAGE_ERST * PAGE);
    scratch = (uint64_t *)(c->mem + PAGE_ERST * PAGE + SCRATCH_OFFSET);

    if (c->scratchpads > 0) {
        c->dcbaa[0] = c->bus + PAGE_ERST * PAGE + SCRATCH_OFFSET;

        for (i = 0; i < c->scratchpads; i++) {
            scratch[i] = c->bus + ((uint64_t)PAGE_DEVICES
                                   + DEVICES_MAX * PAGES_A_DEVICE + i) * PAGE;
        }
    }

    mmio_write32(c->op + OP_CONFIG,
                 (mmio_read32(c->op + OP_CONFIG) & ~0xFFu) | c->slots);
    write64(c->op + OP_DCBAAP, c->bus + PAGE_DCBAA * PAGE);

    ring_start(&c->commands, (uint32_t *)(c->mem + PAGE_COMMANDS * PAGE),
               c->bus + PAGE_COMMANDS * PAGE);
    write64(c->op + OP_CRCR, c->commands.bus | CRCR_RCS);

    /* The event ring: one segment, the table's one entry (6.5), then the
     * registers in 4.9.4's order. */
    c->events = (uint32_t *)(c->mem + PAGE_EVENTS * PAGE);
    c->events_bus = c->bus + PAGE_EVENTS * PAGE;
    c->dequeue = 0;
    c->event_cycle = TRB_C;

    erst[0] = (uint32_t)c->events_bus;
    erst[1] = (uint32_t)(c->events_bus >> 32);
    erst[2] = RING_TRBS;

    mmio_write32(c->rt + RT_ERSTSZ, 1u);
    event_dequeue_to(c, c->events_bus, false);
    write64(c->rt + RT_ERSTBA, c->bus + PAGE_ERST * PAGE);

    /*
     * The interrupt, if it can be had: a claim refused is a controller driven
     * by looking at its ring, which works, and is said.
     */
    c->intid = dev->intid;
    c->irq = kosmos_irq_claim(dev->intid);

    mmio_write32(c->rt + RT_IMOD, IMOD_INTERVAL);
    mmio_write32(c->rt + RT_IMAN, IMAN_IE | IMAN_IP);
    mmio_write32(c->op + OP_USBCMD,
                 mmio_read32(c->op + OP_USBCMD) | USBCMD_INTE | USBCMD_RS);

    if (!settles(c->op + OP_USBSTS, USBSTS_HCH, 0, ticks_for(HALT_MS))) {
        about(line, c);
        say_text(line, " would not run");
        say_send(console, line);
        return false;
    }

    about(line, c);
    say_text(line, " runs: contexts of ");
    say_dec(line, c->context);
    say_text(line, " bytes, ");
    say_dec(line, c->scratchpads);
    say_text(line, c->scratchpads == 1 ? " scratchpad page, "
                                       : " scratchpad pages, ");
    say_dec(line, c->slots);
    say_text(line, " slots enabled, ");

    if (c->irq >= 0) {
        say_text(line, "interrupt ");
        say_dec(line, c->intid);
    } else {
        say_text(line, "interrupt ");
        say_dec(line, c->intid);
        say_text(line, " not claimed, so polled");
    }

    say_send(console, line);

    if (c->frame_ids) {
        about(line, c);
        say_text(line, " is QEMU's (1b36:000d): a camera's intervals go by "
                       "Frame ID, not Start ASAP");
        say_send(console, line);
    }

    return true;
}

/*
 * The first proof that the rings work: a No-Op command (4.6.2), answered on
 * the event ring - and whether its interrupt reached this process, which on
 * x86 is the first MSI to do so.
 *
 * **Whether it arrived is asked, not inferred from how the answer was
 * found.** QEMU completes a command inside the doorbell write, so the event
 * is on the ring before anybody looks, and a driver that credits only an
 * interrupt it waited for reports none while one sits pending on its line.
 * The first run did exactly that, with a probe in the kernel saying the
 * interrupt had been delivered to this claim. So once the answer is taken
 * the line is asked, with the same deadline: an interrupt that arrived is
 * there at once, and one that never did costs the second.
 */
static bool no_op(struct controller *c, struct say_line *line)
{
    uint32_t done[4];
    unsigned before = c->interrupts;
    bool answered = command(c, 0, 0, TRB_TYPE(TRB_NOOP), done);
    bool arrived = c->interrupts > before;

    if (answered && !arrived && c->irq >= 0) {
        arrived = kosmos_irq_wait_for(c->irq, ticks_for(ANSWER_MS)) == 0;
        acknowledge(c);

        if (arrived) {
            c->interrupts++;
        }
    }

    about(line, c);

    if (!answered) {
        say_text(line, " did not answer a No-Op command on its event ring");
        say_send(console, line);
        return false;
    }

    say_text(line, " answered a No-Op command on its event ring");

    if (arrived) {
        say_text(line, ", by interrupt");
    } else if (c->irq >= 0) {
        say_text(line, ", found by looking: no interrupt within a second");
    } else {
        say_text(line, ", found by looking");
    }

    say_send(console, line);
    return true;
}

/*
 * A USB 2 port reset (4.3.1): Port Reset written with Port Power and nothing
 * else - the change bits are write-1-to-clear and must not be echoed back -
 * then Port Reset Change awaited and cleared. Enabled after it, or not; and
 * when it is, USB 2.0's reset recovery before anything is asked of the device
 * (`RESET_RECOVERY_MS`).
 */
/* A device's root port, and its hub port when it is behind a hub. */
static void say_where(struct say_line *line, const struct device *d)
{
    say_dec(line, d->port);

    if (d->hub_port != 0) {
        say_text(line, ", hub port ");
        say_dec(line, d->hub_port);
    }
}

static bool reset_port(struct controller *c, unsigned port)
{
    uintptr_t reg = c->op + OP_PORTSC(port);
    unsigned long start = kosmos_ticks();

    mmio_write32(reg, PORTSC_PP | PORTSC_PR);

    while ((mmio_read32(reg) & PORTSC_PRC) == 0) {
        if (kosmos_ticks() - start >= counter_for(ANSWER_MS)) {
            return false;
        }

        (void)wait_serving(c, 1u, NULL);
    }

    mmio_write32(reg, PORTSC_PP | PORTSC_PRC);

    if ((mmio_read32(reg) & PORTSC_PED) == 0) {
        return false;
    }

    (void)wait_serving(c, RESET_RECOVERY_MS, NULL);
    return true;
}

/* ------------------------------------------------------------ a device */

/*
 * A completion code's name, for the ones Table 6-90 gives here legibly: 1 to 9.
 * The number is printed beside every one, so a code past those is still
 * exact, only unnamed. 0 is this driver's own: nothing answered in time.
 */
static const char *completion_name(uint32_t code)
{
    switch (code) {
    case 0u: return "no answer in the time allowed";
    case 1u: return "Success";
    case 2u: return "Data Buffer Error";
    case 3u: return "Babble Detected Error";
    case 4u: return "USB Transaction Error";
    case 5u: return "TRB Error";
    case 6u: return "Stall Error";
    case 7u: return "Resource Error";
    case 8u: return "Bandwidth Error";
    case 9u: return "No Slots Available Error";
    case 19u: return "Context State Error";
    case 26u: return "Stopped";
    default: return "completion code";
    }
}

/*
 * "xhci: 00:14.0 port 7: Address Device failed: USB Transaction Error (4)",
 * with what attempt it was when there was more than one. A step whose command
 * succeeded and answered something unusable has no code to give, and its name
 * says the whole of it.
 */
static void say_failure(struct controller *c, unsigned port, const char *step,
                        const char *note, struct say_line *line)
{
    about(line, c);
    say_text(line, " port ");
    say_dec(line, port);
    say_text(line, ": ");
    say_text(line, step);

    if (c->last_code != CC_SUCCESS) {
        say_text(line, " failed: ");
        say_text(line, completion_name(c->last_code));

        if (c->last_code != 0) {
            say_text(line, " (");
            say_dec(line, c->last_code);
            say_text(line, ")");
        }
    }

    say_text(line, note);
    say_send(console, line);
}

/* Entry `index` of a context: 0 the input control context, 1 the slot, 2
 * endpoint 0 (6.2.5) - each 32 or 64 bytes. */
static uint32_t *context(const struct controller *c, uint32_t *base,
                         unsigned index)
{
    return base + index * (c->context / 4u);
}

/*
 * A slot given back (4.6.4). Its entry in the context array goes to 0, what an
 * unallocated slot's entry holds (6.1) - once the controller has said the slot
 * is disabled, because software shall not modify the entry of a slot that is
 * still enabled.
 */
static void disable_slot(struct controller *c, unsigned slot)
{
    uint32_t done[4];

    if (command(c, 0, 0, TRB_TYPE(TRB_DISABLE_SLOT) | TRB_SLOT(slot), done)) {
        c->dcbaa[slot] = 0;
    }
}

/*
 * One attempt at a slot and an address (4.3.2 to 4.3.4): Enable Slot, then an
 * input context naming the port and the default control endpoint, an output
 * context in the array, and Address Device. NULL when it worked, and otherwise
 * the step that failed, with its code in `last_code`.
 */
static const char *address_once(struct controller *c, struct device *d)
{
    uintptr_t page;
    uint32_t done[4];
    uint32_t *icc, *slot, *ep0;

    d->slot = 0;

    if (!command(c, 0, 0, TRB_TYPE(TRB_ENABLE_SLOT)
                          | ((uint32_t)c->slot_type[d->port] << 16), done)) {
        return "Enable Slot";
    }

    d->slot = TRB_SLOT_OF(done[3]);

    /*
     * A slot past the ones enabled has no pages here, and should never come:
     * MaxSlotsEn makes slots 1 to that number the active ones (5.4.7). QEMU
     * gives one anyway - it looks for a free slot among all it has - so a
     * driver that kept its slots would meet this. It is given back, without
     * an array entry, which 6.1 sizes to the slots enabled; and the line says
     * what came, not a failure code for a command that succeeded.
     */
    if (d->slot == 0 || d->slot > c->slots) {
        if (d->slot != 0) {
            (void)command(c, 0, 0, TRB_TYPE(TRB_DISABLE_SLOT)
                                   | TRB_SLOT(d->slot), done);
        }

        c->last_code = CC_SUCCESS;
        d->slot = 0;
        return "Enable Slot gave a slot past the ones enabled";
    }

    page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;

    d->input = (uint32_t *)(c->mem + page * PAGE);
    d->output = (uint32_t *)(c->mem + (page + 1u) * PAGE);
    d->buffer = (uint8_t *)(c->mem + (page + 3u) * PAGE);
    d->input_bus = c->bus + page * PAGE;
    d->output_bus = c->bus + (page + 1u) * PAGE;
    d->buffer_bus = c->bus + (page + 3u) * PAGE;

    memset(d->input, 0, PAGE);
    memset(d->output, 0, PAGE);
    ring_start(&d->ep0, (uint32_t *)(c->mem + (page + 2u) * PAGE),
               c->bus + (page + 2u) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);
    ep0 = context(c, d->input, 2);

    icc[1] = 0x3u;                          /* A0, A1: slot and endpoint 0 */

    /*
     * Context Entries 1, the speed in 23:20 - which 1.2 calls deprecated
     * and reserved (Table 6-4), and which controllers written to earlier
     * revisions still read - and the route string, 0 on a root port. The
     * root port in 23:16 of the next word, and the transaction translator's
     * hub slot and port in the third (6.2.2).
     */
    slot[0] = (1u << 27) | (d->speed << 20) | d->route;
    slot[1] = d->port << 16;
    slot[2] = d->tt_slot | (d->tt_port << 8);

    /* Control endpoint, three errors allowed, the default packet (6.2.3). */
    ep0[1] = (default_packet(d->speed) << 16) | (4u << 3) | (3u << 1);
    ep0[2] = (uint32_t)d->ep0.bus | 1u;     /* and DCS */
    ep0[3] = (uint32_t)(d->ep0.bus >> 32);
    ep0[4] = 8u;                            /* average TRB length, control */

    c->dcbaa[d->slot] = d->output_bus;

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_ADDRESS_DEVICE) | TRB_SLOT(d->slot), done)) {
        return "Address Device";
    }

    /* The command sent SET_ADDRESS, and the device has 9.2.6.3's interval
     * before it answers to its new address. */
    (void)wait_serving(c, ADDRESS_MS, NULL);
    return NULL;
}

/*
 * ...and a second, once, when the first fails - the way 4.6.5's notes put it:
 * a failed Address Device leaves the slot in Default, and software may disable
 * it or reset the device and try again; a Transaction Error may be a stall,
 * for which Disable Slot then Enable Slot. So: the slot given back, the port
 * reset again if it is USB 2, RECOVERY_MS, and the whole attempt once more.
 *
 * **The first attempt waits only what USB 2.0 asks for** - the reset's
 * recovery and the address's - so that a photograph of the ThinkPad still
 * says which of the two a device needed.
 */
static bool hub_reset(struct controller *c, struct hub *h, unsigned port,
                      unsigned *speed);

static bool address_device(struct controller *c, struct device *d,
                           struct say_line *line)
{
    const char *failed = address_once(c, d);

    if (failed == NULL) {
        return true;
    }

    say_failure(c, d->port, failed, "", line);

    if (d->slot != 0) {
        disable_slot(c, d->slot);
    }

    if (d->route != 0) {
        if (!hub_reset(c, &c->hub[d->hub_slot], d->hub_port, &d->speed)) {
            say_failure(c, d->port, "the hub port's reset for a second "
                        "attempt", "", line);
            return false;
        }
    } else if (c->usb[d->port] == 2 && !reset_port(c, d->port)) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": would not reset for a second attempt");
        say_send(console, line);
        return false;
    }

    (void)wait_serving(c, RECOVERY_MS, NULL);

    if (d->route == 0) {
        d->speed = PORTSC_SPEED(mmio_read32(c->op + OP_PORTSC(d->port)));
    }

    failed = address_once(c, d);

    /*
     * **And given back after the second failure too.** The port records no
     * slot for a device it could not address, so nothing later would disable
     * this one: the ThinkPad's two such ports would have held two of the
     * eight slots from boot, and a device that fails every time one more on
     * each plug.
     */
    if (failed != NULL) {
        say_failure(c, d->port, failed, ", again after a reset and a pause",
                    line);

        if (d->slot != 0) {
            disable_slot(c, d->slot);
        }

        return false;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": addressed at a second attempt, after a reset and a pause");
    say_send(console, line);
    return true;
}

/*
 * The rest of a control transfer once its stages are on the ring: endpoint
 * 0's doorbell, and its events until the Status stage's. True when that
 * succeeded. A stage before it that failed ends the wait; a short Data stage
 * is no error - a descriptor says how long it is.
 *
 * Endpoint 0's events only: a mouse's report, from this device or any other,
 * is read as it comes (`wait_serving`).
 */
static bool control_wait(struct controller *c, struct device *d,
                         uint64_t status, unsigned ms)
{
    uint32_t done[4];
    unsigned seen;

    mmio_write32(c->doorbells + 4u * d->slot, 1u);  /* target 1: endpoint 0 */
    c->last_code = 0;

    for (seen = 0; seen < EVENTS_MAX; seen++) {
        uint32_t code;

        if (!wait_serving(c, ms, done)) {
            return false;
        }

        if (TRB_TYPE_OF(done[3]) != TRB_TRANSFER
            || TRB_SLOT_OF(done[3]) != d->slot
            || TRB_ENDPOINT_OF(done[3]) != 1u) {
            continue;
        }

        code = TRB_CODE_OF(done[2]);
        c->last_code = code;

        if ((((uint64_t)done[1] << 32) | done[0]) == status) {
            return code == CC_SUCCESS;
        }

        if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
            return false;
        }
    }

    return false;
}

/*
 * A control transfer that reads (4.11.2.2, 6.4.1.2): Setup with its eight
 * bytes inline, an IN Data stage into the device's buffer, and a Status stage
 * - OUT, the other way from the data (Table 4-7) - that interrupts on
 * completion.
 */
static bool control_in(struct controller *c, struct device *d,
                       uint32_t request, uint16_t value, uint16_t index,
                       uint16_t length)
{
    uint64_t status;

    memset(d->buffer, 0, length);

    (void)ring_push(&d->ep0, request | ((uint32_t)value << 16),
                    index | ((uint32_t)length << 16), 8u,
                    TRB_TYPE(TRB_SETUP) | TRB_IDT | TRB_TRT_IN);
    (void)ring_push(&d->ep0, (uint32_t)d->buffer_bus,
                    (uint32_t)(d->buffer_bus >> 32), length,
                    TRB_TYPE(TRB_DATA) | TRB_DIR_IN);
    status = ring_push(&d->ep0, 0, 0, 0, TRB_TYPE(TRB_STATUS) | TRB_IOC);

    return control_wait(c, d, status, ANSWER_MS);
}

static bool control_out(struct controller *c, struct device *d,
                        uint32_t request, uint16_t value, uint16_t index,
                        const uint8_t *bytes, uint16_t length);
static void ep0_recover(struct controller *c, struct device *d);

/*
 * A control transfer with nothing to read or write - SET_CONFIGURATION,
 * HID's SET_PROTOCOL, CLEAR_FEATURE and Bulk-Only's reset: Setup with a
 * length of 0 and a Transfer Type of no data stage, which is 0 (Table 6-26),
 * then a Status stage that is IN, because with no data stage it is the
 * device that answers (Table 4-7).
 */
static bool control_nodata_within(struct controller *c, struct device *d,
                                  uint32_t request, uint16_t value,
                                  uint16_t index, unsigned ms)
{
    uint64_t status;

    (void)ring_push(&d->ep0, request | ((uint32_t)value << 16), index, 8u,
                    TRB_TYPE(TRB_SETUP) | TRB_IDT);
    status = ring_push(&d->ep0, 0, 0, 0,
                       TRB_TYPE(TRB_STATUS) | TRB_DIR_IN | TRB_IOC);

    return control_wait(c, d, status, ms);
}

static bool control_nodata(struct controller *c, struct device *d,
                           uint32_t request, uint16_t value, uint16_t index)
{
    return control_nodata_within(c, d, request, value, index, ANSWER_MS);
}

/*
 * Requests, as bmRequestType and bRequest in the Setup stage's first word
 * (Table 9-2). GET_DESCRIPTOR and SET_CONFIGURATION are standard requests to
 * the device (9.4.3, 9.4.7, Table 9-4); SET_PROTOCOL is HID's, a class
 * request to an interface (HID 1.11 7.2.6, its bRequest from 7.2's table).
 * A descriptor's type is wValue's high byte (Table 9-5). A HID class
 * descriptor is GET_DESCRIPTOR asked of the interface instead - 10000001,
 * the interface in wIndex - and the Report descriptor is its type 0x22
 * (HID 1.11 7.1, 7.1.1). CLEAR_FEATURE to an endpoint is 00000010, with
 * ENDPOINT_HALT in wValue and the endpoint's address in wIndex (9.4.1, Table
 * 9-6); Bulk-Only Transport's class reset is 00100001 and FFh, to the stick's
 * interface (Bulk-Only 1.0 3.1).
 */
#define GET_DESCRIPTOR      (0x80u | (6u << 8))
#define GET_HID_DESCRIPTOR  (0x81u | (6u << 8))
#define SET_CONFIGURATION   (0x00u | (9u << 8))
#define SET_PROTOCOL        (0x21u | (0x0Bu << 8))
#define SET_IDLE            (0x21u | (0x0Au << 8))
#define CLEAR_FEATURE       (0x02u | (1u << 8))
#define MASS_STORAGE_RESET  (0x21u | (0xFFu << 8))
/*
 * SET_INTERFACE is a standard request to an *interface* - 00000001, the
 * setting in wValue and the interface in wIndex (9.4.9) - and it is what
 * takes an ECM Data interface off its empty setting 0.
 * SET_ETHERNET_PACKET_FILTER is CDC's class request to the Communications
 * interface, 00100001 and 43h, the filter bits in wValue (ECM 6.2.4).
 */
#define SET_INTERFACE       (0x01u | (11u << 8))
#define GET_INTERFACE       (0x81u | (10u << 8))
#define SET_ETH_FILTER      (0x21u | (0x43u << 8))
/*
 * The RTL8153's registers, by vendor requests to the device: the address in
 * wValue, and in wIndex the bank with the bytes a write changes. Names and
 * values are from OpenBSD's if_urereg.h.
 */
#define RTL_READ            (0xC0u | (5u << 8))
#define RTL_WRITE           (0x40u | (5u << 8))
#define RTL_PLA             0x0100u
#define RTL_PLA_IDR         0xC000u     /* the address it answers to */
#define RTL_PLA_RCR         0xC010u     /* which frames it takes */
#define RTL_PLA_CRWECR      0xE81Cu     /* 0xC0 lets PLA_IDR be written */
#define RTL_RCR_MATCH       0x0Eu       /* its own, multicast and broadcast */
#define RTL_RCR_ACCEPT      0x0Fu
#define DESC_DEVICE         0x0100u
#define DESC_CONFIGURATION  0x0200u
#define DESC_STRING         0x0300u
#define DESC_REPORT         0x2200u
#define PROTOCOL_BOOT       0u          /* 7.2.6: 0 boot, 1 report */
#define PROTOCOL_REPORT     1u
#define ENDPOINT_HALT       0u

/*
 * A string descriptor as ASCII: UTF-16LE after a two-byte header, anything
 * that is not printable ASCII shown as '?', and no longer than a line has
 * room for.
 */
static void as_ascii(char *out, const uint8_t *desc)
{
    unsigned chars = desc[0] >= 2u ? (unsigned)(desc[0] - 2u) / 2u : 0u;
    unsigned i;

    if (chars > NAME_MAX_CHARS) {
        chars = NAME_MAX_CHARS;
    }

    for (i = 0; i < chars; i++) {
        unsigned code = desc[2u + 2u * i] | (unsigned)desc[3u + 2u * i] << 8;

        out[i] = (code >= 0x20u && code < 0x7Fu) ? (char)code : '?';
    }

    out[i] = '\0';
}

/*
 * What it is and who made it: the device descriptor's first eight bytes, the
 * packet size corrected for a full-speed device (4.3.4, step 7a), the whole
 * eighteen, and the product string in the first language the device offers.
 */
static bool describe(struct controller *c, struct device *d,
                     struct say_line *line)
{
    char name[NAME_MAX_CHARS + 1];
    unsigned vendor, product, bcd, class, subclass, protocol, iproduct;

    name[0] = '\0';

    if (!control_in(c, d, GET_DESCRIPTOR, DESC_DEVICE, 0, 8u)) {
        say_failure(c, d->port, "GET_DESCRIPTOR for 8 bytes", "", line);
        return false;
    }

    if (d->speed == 1 && d->buffer[7] != default_packet(d->speed)
        && (d->buffer[7] == 16u || d->buffer[7] == 32u
            || d->buffer[7] == 64u)) {
        uint32_t done[4];
        uint32_t *icc = context(c, d->input, 0);
        uint32_t *ep0 = context(c, d->input, 2);

        icc[0] = 0;
        icc[1] = 0x2u;                      /* A1: endpoint 0 alone */
        ep0[1] = (ep0[1] & 0xFFFFu) | ((uint32_t)d->buffer[7] << 16);

        if (!command(c, (uint32_t)d->input_bus,
                     (uint32_t)(d->input_bus >> 32),
                     TRB_TYPE(TRB_EVALUATE) | TRB_SLOT(d->slot), done)) {
            say_failure(c, d->port, "Evaluate Context", "", line);
            return false;
        }
    }

    if (!control_in(c, d, GET_DESCRIPTOR, DESC_DEVICE, 0, 18u)) {
        say_failure(c, d->port, "GET_DESCRIPTOR for 18 bytes", "", line);
        return false;
    }

    if (d->buffer[0] < 18u || d->buffer[1] != 1u) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": answered with something that is not a device "
                       "descriptor");
        say_send(console, line);
        return false;
    }

    bcd = d->buffer[2] | (unsigned)d->buffer[3] << 8;
    class = d->buffer[4];
    subclass = d->buffer[5];
    protocol = d->buffer[6];
    d->configurations = d->buffer[17];
    vendor = d->buffer[8] | (unsigned)d->buffer[9] << 8;
    product = d->buffer[10] | (unsigned)d->buffer[11] << 8;
    iproduct = d->buffer[15];

    if (iproduct != 0
        && control_in(c, d, GET_DESCRIPTOR, DESC_STRING, 0, 255u)
        && d->buffer[0] >= 4u && d->buffer[1] == 3u) {
        uint16_t language = (uint16_t)(d->buffer[2]
                                       | (unsigned)d->buffer[3] << 8);

        d->language = language;

        if (control_in(c, d, GET_DESCRIPTOR,
                       (uint16_t)(DESC_STRING | iproduct), language, 255u)
            && d->buffer[1] == 3u) {
            as_ascii(name, d->buffer);
        }
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": ");
    say_hex(line, vendor, 4);
    say_text(line, ":");
    say_hex(line, product, 4);
    say_text(line, ", USB ");
    say_dec(line, ((bcd >> 12) & 0xFu) * 10u + ((bcd >> 8) & 0xFu));
    say_text(line, ".");
    say_dec(line, (bcd >> 4) & 0xFu);
    say_text(line, ", class ");
    say_dec(line, class);

    if (name[0] != '\0') {
        say_text(line, ", \"");
        say_text(line, name);
        say_text(line, "\"");
    }

    say_send(console, line);
    c->named++;

    c->described[d->slot] = true;
    c->speed_of[d->slot] = (uint8_t)d->speed;
    c->kind_of[d->slot] = USB_KIND_NONE;
    c->driven_of[d->slot] = false;
    c->class_of[d->slot][0] = (uint8_t)class;
    c->class_of[d->slot][1] = (uint8_t)subclass;
    c->class_of[d->slot][2] = (uint8_t)protocol;
    c->vendor[d->slot] = (uint16_t)vendor;
    c->product[d->slot] = (uint16_t)product;
    memcpy(c->name[d->slot], name, sizeof(c->name[d->slot]));

    return true;
}

/* ---------------------------------------------------------------- a mouse */

/*
 * An endpoint descriptor's bInterval as an endpoint context's Interval, a
 * power of two in steps of 125 microseconds (6.2.3.6, Table 6-12). A full- or
 * low-speed device says milliseconds, 1 to 255, and the power is rounded down
 * so the endpoint is asked at least as often as it said: 3 to 10. A high-speed
 * device says the power already, plus one.
 */
static unsigned interval_for(unsigned speed, unsigned interval)
{
    unsigned power = 3u;                    /* 8 x 125 us: a millisecond */

    if (speed == 1u || speed == 2u) {
        unsigned steps = (interval == 0u ? 1u : interval) * 8u;

        while (power < 10u && (2u << power) <= steps) {
            power++;
        }

        return power;
    }

    if (interval < 1u) {
        interval = 1u;
    }

    return (interval > 16u ? 16u : interval) - 1u;
}

/*
 * Every mouse's buttons, on every controller, together. The pointer holds this
 * driver's buttons as one source's (`hal_pointer_move`), so a release on one
 * mouse must not let go of a button another is holding down.
 */
static uint32_t all_buttons(void)
{
    uint32_t held = 0;
    unsigned i, slot;

    for (i = 0; i < controllers_found; i++) {
        for (slot = 1; slot <= DEVICES_MAX; slot++) {
            held |= controllers[i].mouse[slot].buttons
                    | controllers[i].pointer[slot].buttons;
        }
    }

    return held;
}

/*
 * A movement and every mouse's buttons, to the pointer. Said once if the
 * pointer will not take them - on a board whose pointer is a tablet - and
 * after that only tried.
 */
static void to_pointer(int dx, int dy, int wheel)
{
    static bool said;
    long refused = kosmos_pointer_move(dx, dy, all_buttons(), wheel);
    struct say_line line;

    if (refused == 0 || said) {
        return;
    }

    said = true;
    say_begin(&line);
    say_text(&line, refused == SYS_ERR_NO_DEVICE
                    ? "xhci: this machine's pointer is absolute, and a "
                      "mouse's movement is not added to it"
                    : "xhci: the kernel would not take a mouse's movement");
    say_send(console, &line);
}

/*
 * A request for one report (6.4.1.1): a Normal TRB over the mouse's report
 * page, as long as its packet, that interrupts when it completes and when a
 * report comes back shorter - then the endpoint's doorbell, whose target is
 * its context index, as endpoint 0's is 1.
 */
static void ask_for_report(struct controller *c, unsigned slot)
{
    struct mouse *m = &c->mouse[slot];

    (void)ring_push(&m->ring, (uint32_t)m->report_bus,
                    (uint32_t)(m->report_bus >> 32), m->length,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, m->dci);
}

/* A report's X or Y: a signed byte, -127 to 127 (HID 1.11 B.2). */
static int count_of(uint8_t byte)
{
    return byte < 0x80u ? (int)byte : (int)byte - 256;
}

static void say_count(struct say_line *line, int n)
{
    if (n < 0) {
        say_text(line, "-");
    }

    say_dec(line, (unsigned long)(n < 0 ? -n : n));
}

/*
 * What one report says: by the mouse's Report descriptor when it gave one
 * that `usb_decode.c` could lay out, and otherwise as a boot report (HID 1.11
 * B.2) - byte 0 the buttons, bytes 1 and 2 the movement. False for a report
 * about something else, under another Report ID (6.2.2.7), and for a boot
 * report too short to be one.
 *
 * Buttons 1 to 3 are the pointer's, in the order the boot report has them:
 * primary, secondary, tertiary. A field past what arrived reads as 0.
 */
static bool read_report(const struct mouse *m, unsigned got,
                        uint32_t *buttons, int *dx, int *dy, int *wheel)
{
    const struct usb_mouse_report *l = &m->layout;
    const uint8_t *r = m->report;

    *wheel = 0;

    if (!l->ok) {
        if (got < 3u) {
            return false;
        }

        *buttons = r[0] & 0x07u;
        *dx = count_of(r[1]);
        *dy = count_of(r[2]);

        /*
         * **A fourth byte is the wheel**, on the mice that send one in a
         * boot report - most wheel mice do, though B.2 describes three.
         * One that sends three leaves this at nothing.
         */
        if (got >= 4u) {
            *wheel = count_of(r[3]);
        }

        return true;
    }

    if (l->id != 0) {
        if (got == 0 || r[0] != l->id) {
            return false;
        }

        r++;
        got--;
    }

    *buttons = (uint32_t)usb_report_field(r, got, l->buttons_at,
                                          l->buttons < 3u ? l->buttons : 3u,
                                          false) & 0x07u;
    *dx = usb_report_field(r, got, l->x_at, l->x_bits, l->x_signed);
    *dy = usb_report_field(r, got, l->y_at, l->y_bits, l->y_signed);

    if (l->wheel_bits != 0) {
        *wheel = usb_report_field(r, got, l->wheel_at, l->wheel_bits,
                                  l->wheel_signed);
    }
    return true;
}

/*
 * **A game controller's report, as keys.** What programs see down - the
 * pad's buttons, its triggers past half-way, its left stick as the D-pad
 * (`pad_pressed`) - is compared with what they were last told, and each
 * change goes to the kernel as a key pressed or let go (`SYS_KEY_PUSH`),
 * which puts it in the focused window's events beside the keyboard's.
 *
 * The first thirty-two changes are said: enough for a photograph of the
 * ThinkPad to show which button arrived as which, and not a line for every
 * press of a game.
 */
/*
 * A message to an Xbox One pad: into the next 64-byte slot of its page, a
 * Normal TRB for it on the OUT ring, and the OUT endpoint's doorbell. Not
 * waited for - the pad's answer is in what it sends next - and a slot is
 * reused only after sixty-three more, far past the one or two in flight.
 */
static void pad_say(struct controller *c, unsigned slot, const uint8_t *bytes,
                    unsigned length)
{
    struct mouse *m = &c->mouse[slot];
    unsigned at = (m->say_next++ % (PAGE / PAD_SAY_SLOT)) * PAD_SAY_SLOT;

    memcpy(m->say + at, bytes, length);
    (void)ring_push(&m->out_ring, (uint32_t)(m->say_bus + at),
                    (uint32_t)((m->say_bus + at) >> 32), length,
                    TRB_TYPE(TRB_NORMAL) | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, m->out_dci);
}

/* What the host says first (`pad_xone_init`), each with the next sequence. */
static void pad_start(struct controller *c, unsigned slot)
{
    struct mouse *m = &c->mouse[slot];
    uint8_t bytes[16];
    unsigned step, length;

    for (step = 0; step < PAD_XONE_STEPS; step++) {
        length = pad_xone_init(m->vendor, m->product, step, m->seq, bytes);

        if (length != 0) {
            pad_say(c, slot, bytes, length);
            m->seq++;
        }
    }
}

static void pad_keys(struct controller *c, struct mouse *m, uint32_t now)
{
    uint32_t changed = now ^ m->pressed;
    struct say_line line;
    unsigned bit;

    for (bit = 0; bit < PAD_BITS; bit++) {
        bool down = (now & (1u << bit)) != 0;

        if ((changed & (1u << bit)) == 0) {
            continue;
        }

        if (kosmos_key_push(pad_codes[bit], down) != 0) {
            continue;                   /* refused: told again next change */
        }

        m->pressed ^= 1u << bit;

        if (m->said < 32u) {
            m->said++;
            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, m->port);
            say_text(&line, ": the pad's ");
            say_text(&line, pad_names[bit]);
            say_text(&line, down ? " down" : " up");
            say_send(console, &line);
        }
    }
}

/*
 * **The pads' page** (`padring.h`, `docs/flight.md` F7): init's, mapped
 * once, and written with each report - the latest state only, a slot a
 * pad, so a report costs the window manager no message. NULL when init
 * had none to give.
 */
static volatile struct pad_ring *pads;
static bool pad_taken[PAD_RING_PADS];

static void pads_map(long cap)
{
    long at = cap < 0 ? -1 : kosmos_mem_map(cap);

    if (at < 0) {
        return;
    }

    pads = (volatile struct pad_ring *)(uintptr_t)at;
    pads->pads = PAD_RING_PADS;
    RING_BARRIER();
    pads->magic = PAD_RING_MAGIC;
}

/* Its state into its slot, a slot given the first time; none when all
 * four are taken, and then the pad is keys alone, as before. */
static void pad_publish(struct mouse *m, const struct pad_state *s)
{
    if (pads == NULL) {
        return;
    }

    if (m->pad_slot == 0) {
        for (unsigned i = 0; i < PAD_RING_PADS; i++) {
            if (!pad_taken[i]) {
                pad_taken[i] = true;
                m->pad_slot = i + 1u;
                break;
            }
        }

        if (m->pad_slot == 0) {
            return;
        }
    }

    pad_ring_write(pads, m->pad_slot - 1u, s->buttons, s->lx, s->ly, s->rx, s->ry,
                   s->lt, s->rt, 1);
}

/* A pad gone: its slot says so, and is free for the next. */
static void pad_unpublish(struct mouse *m)
{
    if (pads == NULL || m->pad_slot == 0) {
        return;
    }

    pad_ring_write(pads, m->pad_slot - 1u, 0, 0, 0, 0, 0, 0, 0, 0);
    pad_taken[m->pad_slot - 1u] = false;
    m->pad_slot = 0;
}

static void pad_report(struct controller *c, unsigned slot, unsigned got)
{
    struct mouse *m = &c->mouse[slot];
    struct pad_state s;

    if (m->xone) {
        uint8_t bytes[16], seq = 0;
        bool ack = false;
        enum pad_xone_kind kind = pad_decode_xone(m->report, got, &m->state,
                                                  &ack, &seq);

        if (ack) {
            pad_say(c, slot, bytes, pad_xone_ack(seq, bytes));
        }

        if (kind == PAD_XONE_ANNOUNCE && !m->announced) {
            m->announced = true;
            pad_start(c, slot);
            return;
        }

        if (kind != PAD_XONE_INPUT && kind != PAD_XONE_GUIDE) {
            return;
        }

        s = m->state;
    } else if (!pad_decode_x360(m->report, got, &s)) {
        return;                         /* its lights' status, not input */
    }

    if (++m->reports == 1u) {
        struct say_line line;

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": the pad's first report: buttons ");
        say_hex(&line, s.buttons, 4);
        say_text(&line, ", left stick ");
        say_count(&line, s.lx);
        say_text(&line, ",");
        say_count(&line, s.ly);
        say_send(console, &line);
    }

    pad_publish(m, &s);
    pad_keys(c, m, pad_pressed(&s, m->pressed));
}

/*
 * A report, read by `read_report`. The movement and the
 * buttons go to the pointer when there is something new in them, and the
 * next request goes on the ring whatever there was. The first report is said,
 * which is how a photograph of the ThinkPad tells a mouse that sends nothing
 * from a pointer that does nothing with what it sends.
 *
 * **A report that failed stops the mouse**, and says so. The endpoint is
 * halted by then (4.10.2.1, 4.10.2.3), and bringing it back is a Reset
 * Endpoint, a CLEAR_FEATURE to the device and a new dequeue pointer - none of
 * which QEMU's mouse can be made to need, so none of which a test here could
 * reach. A mouse unplugged and plugged in again is read from the start.
 */
/*
 * **What this keyboard has told the system is down, let go of.**
 *
 * A keyboard unplugged with Control held is a machine holding Control for
 * ever: nothing else will ever send the release, because the thing that
 * would have is gone. So the driver keeps what it pushed and undoes it -
 * the same reason the pad lets go of its buttons and the mouse of its own.
 */
static void keyboard_release(struct mouse *m)
{
    unsigned i;

    for (i = 0; i < m->holding; i++) {
        (void)kosmos_key_push(m->held[i], 0);
    }

    m->holding = 0;
    memset(m->was, 0, sizeof(m->was));
    memset(&m->media_held, 0, sizeof(m->media_held));
    memset(m->apple_sent, 0, sizeof(m->apple_sent));
}

static void keyboard_hold(struct mouse *m, uint16_t code, bool down)
{
    unsigned i;

    for (i = 0; i < m->holding; i++) {
        if (m->held[i] == code) {
            if (!down) {
                m->held[i] = m->held[--m->holding];
            }

            return;
        }
    }

    if (down && m->holding < sizeof(m->held) / sizeof(m->held[0])) {
        m->held[m->holding++] = code;
    }
}

/*
 * **An Apple keyboard's F7 to F12, as the media keys printed on them**,
 * unless Fn is held (`usb_decode_apple_fkey`). What a key went down as is
 * what it comes up as.
 */
static unsigned apple_slot(uint16_t code)
{
    return code >= 65u && code <= 68u ? code - 65u     /* F7 to F10 */
         : code == 87u ? 4u : code == 88u ? 5u : 6u;    /* F11, F12 */
}

static uint16_t apple_top_row(struct mouse *m, uint16_t code, bool down)
{
    uint16_t media = usb_decode_apple_fkey(code);
    unsigned k = apple_slot(code);
    uint16_t sent;

    if (media == 0 || k >= 6u) {
        return code;
    }

    if (down) {
        sent = m->media_held.fn ? code : media;
        m->apple_sent[k] = sent;
        return sent;
    }

    sent = m->apple_sent[k] != 0 ? m->apple_sent[k] : code;
    m->apple_sent[k] = 0;
    return sent;
}

/*
 * **One report off a boot keyboard, as changes.**
 *
 * `usb_decode_keys` does the comparing - it is arithmetic over two
 * eight-byte reports and lives where a host test can hold it - and this
 * pushes what it says. Eight modifiers and six slots cannot produce more
 * than fourteen changes at once.
 *
 * The first report is read against all-up, so a keyboard plugged in with a
 * key already held says so rather than saying nothing until it is let go.
 */
static void keyboard_report(struct controller *c, unsigned slot, unsigned got)
{
    struct mouse *m = &c->mouse[slot];
    struct usb_key_change changes[14];
    struct say_line line;
    unsigned n, i;

    n = usb_decode_keys(m->report, got, m->was, sizeof(m->was),
                        changes, sizeof(changes) / sizeof(changes[0]));

    for (i = 0; i < n; i++) {
        if (m->apple) {
            changes[i].code = apple_top_row(m, changes[i].code,
                                            changes[i].down != 0);
        }

        keyboard_hold(m, changes[i].code, changes[i].down != 0);

        /* Refused when the kernel's queue of key events is full: said, the
         * first five and then at each power of ten (`testing.md` 18.657). */
        if (kosmos_key_push(changes[i].code, changes[i].down) != 0) {
            m->refused++;

            if (m->refused <= 5 || m->refused == 100 || m->refused == 1000
                || m->refused == 10000) {
                about(&line, c);
                say_text(&line, " port ");
                say_dec(&line, m->port);
                say_text(&line, ": a key refused, the kernel's queue full; ");
                say_dec(&line, m->refused);
                say_text(&line, " so far");
                say_send(console, &line);
            }
        }
    }

    if (n > 0 && m->keys == 0) {
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": the keyboard's first key: ");
        say_dec(&line, changes[0].code);
        say_text(&line, changes[0].down ? " down" : " up");
        say_send(console, &line);
    }

    m->keys += n;

    if (got >= sizeof(m->was)) {
        memcpy(m->was, m->report, sizeof(m->was));
    }
}

/*
 * How many reports in a row may fail before a device is given up. A cable
 * that glitches once - the M700's mouse, after 48,726 good reports - is a
 * report asked for again; a device that fails every time is one that is
 * going, and its port says so when it has gone.
 */
#define REPORT_RETRIES      5u
#define CC_TRANSACTION      4u

/*
 * `opt/kosmos/mousefault=once`: the first good report of a mouse taken for
 * a USB Transaction Error, so `run_x86.py` can watch the recovery under
 * QEMU, whose mouse never fails one. The driver says when it takes it.
 */
static bool mouse_fault;

/* A request for one media report, as `ask_for_report` is for the typing. */
static void ask_for_media(struct controller *c, unsigned slot)
{
    struct mouse *m = &c->mouse[slot];

    (void)ring_push(&m->media_ring, (uint32_t)m->media_bus,
                    (uint32_t)(m->media_bus >> 32), m->media_length,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, m->media_dci);
}

/*
 * **A media key Kosmos has no code for, named once**, so one boot with a
 * keyboard says what its unmarked keys send (`usb.md` 9d).
 */
static void unknown_media(struct controller *c, struct mouse *m,
                          uint16_t usage, struct say_line *line)
{
    unsigned i;

    for (i = 0; i < 8u; i++) {
        if (m->media_named[i] == usage) {
            return;
        }

        if (m->media_named[i] == 0) {
            m->media_named[i] = usage;
            break;
        }
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, m->port);
    say_text(line, ": a media key Kosmos has no code for, Consumer usage ");
    say_text(line, "0x");
    say_hex(line, usage, 3);
    say_send(console, line);
}

/*
 * **A media report, as key changes** (`usb_decode_media_changes`), pushed as
 * the typing's are and held with them, so an unplugged keyboard lets go of
 * its volume key too. A report that fails stops the media keys, and says so;
 * the typing goes on.
 */
static void media_report(struct controller *c, unsigned slot,
                         const uint32_t *event)
{
    struct mouse *m = &c->mouse[slot];
    struct usb_key_change changes[USB_MEDIA_HELD * 2u];
    struct say_line line;
    uint32_t code = TRB_CODE_OF(event[2]), left = TRB_LEFT_OF(event[2]);
    unsigned n, i;

    if (!m->media_reading) {
        return;
    }

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        m->media_reading = false;

        for (i = 0; i < m->media_held.n; i++) {
            keyboard_hold(m, m->media_held.code[i], false);
            (void)kosmos_key_push(m->media_held.code[i], 0);
        }

        memset(&m->media_held, 0, sizeof(m->media_held));
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": the media keys' report failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, "; they are not read again until it is plugged in again");
        say_send(console, &line);
        return;
    }

    /* The first few reports as they came, so a keyboard whose keys are read
     * as nothing says what it sent (`usb.md` 9d). */
    if (left < m->media_length && m->media_said < 6u) {
        unsigned got = m->media_length - left, k;

        m->media_said++;
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": a media report:");

        for (k = 0; k < got && k < 16u; k++) {
            say_text(&line, " ");
            say_hex(&line, m->media[k], 2);
        }

        say_send(console, &line);
    }

    if (left < m->media_length) {
        n = usb_decode_media_changes(&m->media_layout, m->media,
                                     m->media_length - left, &m->media_held,
                                     changes, sizeof(changes) / sizeof(changes[0]));

        for (i = 0; i < n; i++) {
            keyboard_hold(m, changes[i].code, changes[i].down != 0);
            (void)kosmos_key_push(changes[i].code, changes[i].down);
        }

        if (n > 0 && m->media_keys == 0) {
            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, m->port);
            say_text(&line, ": the first media key: ");
            say_dec(&line, changes[0].code);
            say_text(&line, changes[0].down ? " down" : " up");
            say_send(console, &line);
        }

        m->media_keys += n;

        if (m->media_held.unknown != 0) {
            unknown_media(c, m, m->media_held.unknown, &line);
            m->media_held.unknown = 0;
        }
    }

    ask_for_media(c, slot);
}

/* A request for one report of a keyboard's own mouse. */
static void ask_for_pointer(struct controller *c, unsigned slot)
{
    struct mouse *p = &c->pointer[slot];

    (void)ring_push(&p->ring, (uint32_t)p->report_bus,
                    (uint32_t)(p->report_bus >> 32), p->length,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, p->dci);
}

/*
 * A report of a keyboard's own mouse, moving the pointer as a mouse's does.
 * One that fails stops it and says so; the typing goes on.
 */
static void pointer_report(struct controller *c, unsigned slot,
                           const uint32_t *event)
{
    struct mouse *p = &c->pointer[slot];
    struct say_line line;
    uint32_t code = TRB_CODE_OF(event[2]), left = TRB_LEFT_OF(event[2]);
    uint32_t buttons;
    int dx, dy, wheel;

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        bool held = p->buttons != 0;

        p->reading = false;
        p->buttons = 0;

        if (held) {
            to_pointer(0, 0, 0);
        }

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, p->port);
        say_text(&line, ": its mouse's report failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, "; not read again until it is plugged in again");
        say_send(console, &line);
        return;
    }

    if (left < p->length
        && read_report(p, p->length - left, &buttons, &dx, &dy, &wheel)) {
        if (++p->reports == 1u) {
            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, p->port);
            say_text(&line, ": its mouse's first report: buttons ");
            say_dec(&line, buttons);
            say_text(&line, ", moved ");
            say_count(&line, dx);
            say_text(&line, ",");
            say_count(&line, dy);
            say_send(console, &line);
        }

        if (dx != 0 || dy != 0 || wheel != 0 || buttons != p->buttons) {
            p->buttons = buttons;
            to_pointer(dx, dy, wheel);
        }
    }

    ask_for_pointer(c, slot);
}

/* A request for one report of an interface set aside. */
static void ask_for_drain(struct controller *c, unsigned slot, unsigned k)
{
    struct drain *dr = &c->drain[slot][k];

    (void)ring_push(&dr->ring, (uint32_t)c->drained_bus[slot],
                    (uint32_t)(c->drained_bus[slot] >> 32), dr->length,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, dr->dci);
}

/*
 * A report of an interface set aside: its first three said, so a log shows
 * what the device was sending, and the next asked for. One that fails stops
 * that interface.
 */
static void drain_report(struct controller *c, unsigned slot, unsigned k,
                         const uint32_t *event)
{
    struct drain *dr = &c->drain[slot][k];
    struct say_line line;
    uint32_t code = TRB_CODE_OF(event[2]), left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, c->mouse[slot].port);
        say_text(&line, ": interface ");
        say_dec(&line, dr->interface);
        say_text(&line, "'s report failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, "; it is not read again");
        say_send(console, &line);
        dr->dci = 0;
        return;
    }

    if (++dr->reports <= 3u && left < dr->length) {
        unsigned got = dr->length - left;

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, c->mouse[slot].port);
        say_text(&line, ": interface ");
        say_dec(&line, dr->interface);
        say_text(&line, " sent:");

        for (unsigned i = 0; i < got && i < 16u; i++) {
            say_text(&line, " ");
            say_hex(&line, c->drained[slot][i], 2);
        }

        say_send(console, &line);
    }

    ask_for_drain(c, slot, k);
}

static void take_report(struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);
    struct say_line line;
    struct mouse *m;
    uint32_t code, left, buttons;
    int dx, dy, wheel;

    if (TRB_TYPE_OF(event[3]) != TRB_TRANSFER || slot == 0
        || slot > DEVICES_MAX) {
        return;
    }

    m = &c->mouse[slot];

    if (m->keyboard && m->media_dci != 0
        && TRB_ENDPOINT_OF(event[3]) == m->media_dci) {
        media_report(c, slot, event);
        return;
    }

    if (c->pointer[slot].reading
        && TRB_ENDPOINT_OF(event[3]) == c->pointer[slot].dci) {
        pointer_report(c, slot, event);
        return;
    }

    for (unsigned k = 0; k < DRAINS_MAX; k++) {
        if (c->drain[slot][k].dci != 0
            && TRB_ENDPOINT_OF(event[3]) == c->drain[slot][k].dci) {
            drain_report(c, slot, k, event);
            return;
        }
    }

    if (!m->reading || TRB_ENDPOINT_OF(event[3]) != m->dci) {
        return;
    }

    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (mouse_fault && code == CC_SUCCESS && !m->keyboard && !m->pad) {
        mouse_fault = false;
        code = CC_TRANSACTION;
    }

    /*
     * **Asked for again, rather than given up.** A failure on an interrupt
     * endpoint halts the controller's side of it, and a Transaction Error is
     * the bus's, not the device's: the endpoint reset and pointed past the
     * failed request, and the report asked for again (xHCI 1.2 4.6.8) - by
     * the watch, `recover_reports`, since the commands that takes wait on the
     * very ring this event came from.
     */
    if (code != CC_SUCCESS && code != CC_SHORT_PACKET
        && m->failures < REPORT_RETRIES) {
        m->failures++;
        m->reading = false;
        m->recover = true;

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, m->keyboard ? ": the keyboard's report failed: "
                       : m->pad ? ": the pad's report failed: "
                       : ": the mouse's report failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); asked for again, ");
        say_dec(&line, m->failures);
        say_text(&line, " of ");
        say_dec(&line, REPORT_RETRIES);
        say_send(console, &line);
        return;
    }

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        bool held = m->buttons != 0;

        m->reading = false;
        m->buttons = 0;

        if (held) {
            to_pointer(0, 0, 0);
        }

        if (m->pad) {
            pad_keys(c, m, 0);          /* let go of whatever it held */
        }

        if (m->keyboard) {
            keyboard_release(m);
        }

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, m->pad ? ": the pad's report failed: "
                               : ": the mouse's report failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); it failed ");
        say_dec(&line, REPORT_RETRIES);
        say_text(&line, " times in a row - not read again until it is plugged in again");
        say_send(console, &line);
        return;
    }

    m->failures = 0;

    if (m->recovered) {
        m->recovered = false;
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": read again after its report failed");
        say_send(console, &line);
    }

    if (m->keyboard) {
        if (left < m->length) {
            keyboard_report(c, slot, m->length - left);
        }

        ask_for_report(c, slot);
        return;
    }

    if (m->pad) {
        if (left < m->length) {
            pad_report(c, slot, m->length - left);
        }

        ask_for_report(c, slot);
        return;
    }

    if (left < m->length
        && read_report(m, m->length - left, &buttons, &dx, &dy, &wheel)) {
        if (++m->reports == 1u) {
            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, m->port);
            say_text(&line, ": the mouse's first report: buttons ");
            say_dec(&line, buttons);
            say_text(&line, ", moved ");
            say_count(&line, dx);
            say_text(&line, ",");
            say_count(&line, dy);
            say_send(console, &line);
        }

        if (!c->woken) {
            m->looked++;
        }

        if (dx != 0 || dy != 0 || wheel != 0 || buttons != m->buttons) {
            m->buttons = buttons;
            to_pointer(dx, dy, wheel);
        }
    }

    ask_for_report(c, slot);
}

/*
 * A descriptor's bytes, thirty-two to a line and `most` of them at most,
 * under `what`. What a mouse declared is what turns the next one read
 * wrongly into a reading rather than a guess: the ThinkPad's gaming mouse
 * was worked out from a photograph of its first report, and this would have
 * said it. A speaker's whole configuration is said the same way, so a real
 * one becomes a fixture in `tools/test_uacdecode.c` (`usbaudio.md` U1).
 */
static void say_descriptor(const struct controller *c, unsigned port,
                           const char *what, const uint8_t *bytes,
                           unsigned length, unsigned most,
                           struct say_line *line)
{
    unsigned from, i;

    for (from = 0; from < length && from < most; from += 32u) {
        about(line, c);
        say_text(line, " port ");
        say_dec(line, port);

        if (from == 0) {
            say_text(line, ": ");
            say_text(line, what);
            say_text(line, ", ");
            say_dec(line, length);
            say_text(line, " bytes:");
        } else {
            say_text(line, ":   from byte ");
            say_dec(line, from);
            say_text(line, ":");
        }

        for (i = from; i < length && i < from + 32u; i++) {
            say_text(line, " ");
            say_hex(line, bytes[i], 2u);
        }

        if (from + 32u >= most && length > most) {
            say_text(line, " ...");
        }

        say_send(console, line);
    }
}

/* ---------------------------------------------------------------- a stick */

/*
 * Bulk-Only Transport's two wrappers and SCSI's command blocks are laid out,
 * and what comes back is read, in `storage_decode.c` - where
 * `tools/test_storagedecode.c` hands them what QEMU's stick never sends.
 *
 * What stays here is where INQUIRY's standard data keeps its fields, as the
 * Seagate SCSI Commands Reference Manual (rev. J, SPC-5) gives them: at least
 * 36 bytes (Table 59), the peripheral qualifier and device type in byte 0,
 * then eight bytes of vendor, sixteen of product and four of revision, in
 * ASCII padded with spaces. And how long a stick is given to become ready,
 * and the largest block read - one page, because a block comes through the
 * device's buffer page.
 */
#define INQUIRY_LENGTH      36u
#define INQUIRY_VENDOR      8u
#define INQUIRY_PRODUCT     16u
#define INQUIRY_REVISION    32u
#define READY_TRIES         8u
#define READY_WAIT_MS       250u        /* between tries, when NOT READY */
#define BLOCK_MOST          4096u

/*
 * A bulk endpoint's context (4.8.2.3): Bulk OUT or Bulk IN from Table 6-9,
 * three errors allowed, its packet and - at SuperSpeed - its burst, its ring,
 * and no streams. 4.14.1.1 gives three kilobytes as a reasonable first
 * Average TRB Length for one.
 */
#define EP_TYPE_BULK_OUT    2u
#define EP_TYPE_BULK_IN     6u
#define BULK_TRB_AVERAGE    3072u

/*
 * One bulk transfer (4.11.2.1, 6.4.1.1): a Normal TRB over `length` bytes at
 * `bus` on a stick's ring - interrupting when it completes, and when an IN
 * comes back short - then the endpoint's doorbell, its context index the
 * target, and the Transfer Event for that TRB. `moved` is how many bytes
 * went: the length, less what the event says was left. True for Success and
 * for a short IN; anything else leaves the code in `last_code` - and after a
 * stall or a transaction error the endpoint halted, which `reset_pipe` clears.
 */
static bool bulk(struct controller *c, unsigned slot, unsigned dci,
                 struct ring *r, uint64_t bus, unsigned length,
                 unsigned *moved, unsigned ms)
{
    uint64_t at = ring_push(r, (uint32_t)bus, (uint32_t)(bus >> 32), length,
                            TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    uint32_t done[4];
    unsigned seen;

    mmio_write32(c->doorbells + 4u * slot, dci);
    c->last_code = 0;
    *moved = 0;

    for (seen = 0; seen < EVENTS_MAX; seen++) {
        uint32_t left;

        if (!wait_serving(c, ms, done)) {
            return false;
        }

        if (TRB_TYPE_OF(done[3]) != TRB_TRANSFER
            || TRB_SLOT_OF(done[3]) != slot
            || TRB_ENDPOINT_OF(done[3]) != dci
            || (((uint64_t)done[1] << 32) | done[0]) != at) {
            continue;
        }

        c->last_code = TRB_CODE_OF(done[2]);

        if (c->last_code != CC_SUCCESS && c->last_code != CC_SHORT_PACKET) {
            return false;
        }

        left = TRB_LEFT_OF(done[2]);
        *moved = left < length ? length - left : 0;
        return true;
    }

    return false;
}

/*
 * **One bulk transfer of any length a stick's buffer holds**, as a chain of
 * Normal TRBs (4.11.2.1, 6.4.1.1): each over at most 64 KB and never across
 * a 64 KB boundary (4.11.7.1), all but the last chained on (CH), and only
 * the last interrupting when it completes. Every one may end it early with a
 * short IN (ISP), and the event then names the TRB it ended at, so what moved
 * is what the TRBs before it held and what that one took. TD Size, the
 * packets left after each TRB (4.11.2.4), as Linux's `xhci_td_remainder`
 * reckons it, from the endpoint's packet.
 *
 * `bulk` above was one TRB, so a read was at most 124 KB - and that one TRB
 * already crossed a 64 KB boundary, which Intel's controller let pass. On
 * the M700, with the interrupts 40 microseconds apart, a 124 KB read was
 * 2 ms of which most was the command around it (`testing.md` 18.371): larger
 * reads are what is left to take.
 */
#define PIECE_MOST          65536u
#define TD_TRBS_MOST        (BLOCK_TRANSFER_MOST / PIECE_MOST + 2u)

static bool bulk_chain(struct controller *c, unsigned slot, unsigned dci,
                       struct ring *r, uint64_t bus, unsigned length,
                       unsigned packet, unsigned *moved, unsigned ms)
{
    uint64_t at[TD_TRBS_MOST];
    unsigned len[TD_TRBS_MOST];
    unsigned n = 0, off = 0, packets, seen;
    uint32_t done[4];

    if (length > BLOCK_TRANSFER_MOST || packet == 0u) {
        return false;
    }

    packets = (length + packet - 1u) / packet;

    do {
        uint64_t here = bus + off;
        unsigned room = PIECE_MOST - (unsigned)(here & (PIECE_MOST - 1u));
        unsigned piece = length - off < room ? length - off : room;
        bool last = off + piece >= length;
        unsigned after = last ? 0u : packets - (off + piece) / packet;

        len[n] = piece;
        at[n] = ring_push(r, (uint32_t)here, (uint32_t)(here >> 32),
                          piece | TRB_TD_SIZE(after),
                          TRB_TYPE(TRB_NORMAL) | TRB_ISP
                          | (last ? TRB_IOC : TRB_CH));
        n++;
        off += piece;
    } while (off < length);

    mmio_write32(c->doorbells + 4u * slot, dci);
    c->last_code = 0;
    *moved = 0;

    for (seen = 0; seen < EVENTS_MAX; seen++) {
        uint64_t trb;
        unsigned k, before = 0, left;

        if (!wait_serving(c, ms, done)) {
            return false;
        }

        if (TRB_TYPE_OF(done[3]) != TRB_TRANSFER
            || TRB_SLOT_OF(done[3]) != slot
            || TRB_ENDPOINT_OF(done[3]) != dci) {
            continue;
        }

        trb = ((uint64_t)done[1] << 32) | done[0];

        for (k = 0; k < n && at[k] != trb; k++) {
            before += len[k];
        }

        if (k == n) {
            continue;                   /* an older transfer's, already done */
        }

        c->last_code = TRB_CODE_OF(done[2]);

        if (c->last_code != CC_SUCCESS && c->last_code != CC_SHORT_PACKET) {
            return false;
        }

        left = TRB_LEFT_OF(done[2]);
        *moved = before + (left < len[k] ? len[k] - left : 0u);
        return true;
    }

    return false;
}

/*
 * **A stick's transfer buffer**: `TRANSFER_PAGES` in one physical run, mapped
 * here and told to the controller by its bus address - the same three calls
 * that give a controller its memory, and the same refusal for a controller
 * that cannot reach above 4 GB when the run is there (xHCI 1.2 5.3.6).
 */
#define TRANSFER_PAGES      (BLOCK_TRANSFER_MOST / 4096u)   /* 1 MB */

static bool stick_buffer(const struct controller *c, struct stick *s)
{
    long region = kosmos_mem_create_flags(TRANSFER_PAGES, MEM_CONTIGUOUS);
    long mapped = region < 0 ? region : kosmos_mem_map(region);
    long bus = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region >= 0 && (mapped < 0 || bus <= 0
                        || (!c->ac64 && (uint64_t)bus
                            + (uint64_t)TRANSFER_PAGES * PAGE
                            > 0x100000000ull))) {
        if (mapped >= 0) {
            (void)kosmos_share_unmap((unsigned long)mapped, TRANSFER_PAGES);
        }

        (void)kosmos_cap_drop(region);
        return false;
    }

    if (region < 0) {
        return false;
    }

    s->transfer_cap = region;
    s->transfer = (uintptr_t)mapped;
    s->transfer_bus = (uint64_t)bus;
    return true;
}

/* Unmapped before the capability goes, as `sys.release` does it and for its
 * reason: dropped first, the pages could be freed under this mapping. */
static void stick_release_buffer(struct stick *s)
{
    if (s->transfer != 0) {
        (void)kosmos_share_unmap((unsigned long)s->transfer, TRANSFER_PAGES);
        (void)kosmos_cap_drop(s->transfer_cap);
        s->transfer = 0;
    }
}

/*
 * The step a command stopped at, for `say_failure`: "the READ (10)'s data".
 * One at a time - the driver has one thread - so one buffer does.
 */
static const char *named(const char *command, const char *part)
{
    static char step[80];
    const char *pieces[3] = { "the ", command, part };
    size_t at = 0;
    unsigned i;

    for (i = 0; i < 3u; i++) {
        size_t n = strlen(pieces[i]);

        if (n > sizeof(step) - 1u - at) {
            n = sizeof(step) - 1u - at;
        }

        memcpy(step + at, pieces[i], n);
        at += n;
    }

    step[at] = '\0';
    return step;
}

/*
 * **One SCSI command, through Bulk-Only Transport** (5.1 to 5.3.3), once: its
 * wrapper out; when it expects data, up to `length` bytes in, copied to
 * `into`, with how many came in `got`; then its status in, held to what 6.3
 * asks of a host by `bot_status_of`.
 *
 * NULL when the status says what happened - `*status` passed, or failed, which
 * REQUEST SENSE can explain - and otherwise the step that did not, for
 * `say_failure`. The data comes through the stick's transfer buffer and the
 * status through the device's page, so neither is written over the other;
 * the data is copied to `into` when there is one, and otherwise left in the
 * transfer buffer for the caller. With `out` it goes the other way: from the
 * transfer buffer, where the caller has put it, to the stick's bulk OUT
 * endpoint - all of it, or the data phase failed.
 *
 * **`spoil` is a test's, and nothing else's.** QEMU's stick stalls nothing a
 * driver sends it well, and nothing in QEMU can make it; a wrapper with the
 * wrong signature it stalls at once (`hw/usb/dev-storage.c`). So a machine
 * started with `opt/kosmos/stickfault=signature` sends each stick's first
 * wrapper with its signature's first byte turned over, and `run_x86.py`'s
 * `usb` watches the recovery. The driver says so when it takes the option, so
 * a log with that stall in it also says why.
 */
static const char *transact_once(struct controller *c, struct device *d,
                                 struct stick *s, const char *command,
                                 const uint8_t *cdb, unsigned cdb_length,
                                 bool out, uint8_t *into, unsigned length,
                                 unsigned *got, enum bot_status *status)
{
    uint8_t *b = d->buffer;
    uint32_t tag = ++s->tag, residue;
    unsigned moved;

    *got = 0;
    *status = BOT_NOT_VALID;
    (void)bot_wrap(b, tag, length, length > 0u && !out, 0, cdb, cdb_length);

    if (s->spoil) {
        b[0] ^= 0xFFu;
        s->spoil = false;
    }

    if (!bulk(c, d->slot, s->out_dci, &s->out, d->buffer_bus, BOT_CBW_LENGTH,
              &moved, STICK_MS) || moved != BOT_CBW_LENGTH) {
        return named(command, "'s command");
    }

    if (length > 0u && out) {
        if (!bulk_chain(c, d->slot, s->out_dci, &s->out, s->transfer_bus,
                        length, s->out_packet, got, STICK_MS)
            || *got != length) {
            return named(command, "'s data");
        }
    } else if (length > 0u) {
        memset((void *)s->transfer, 0, length);

        if (!bulk_chain(c, d->slot, s->in_dci, &s->in, s->transfer_bus,
                        length, s->in_packet, got, STICK_MS)) {
            return named(command, "'s data");
        }

        if (into != NULL) {
            memcpy(into, (void *)s->transfer, length);
        }
    }

    if (!bulk(c, d->slot, s->in_dci, &s->in, d->buffer_bus, BOT_CSW_LENGTH,
              &moved, STICK_MS)) {
        return named(command, "'s status");
    }

    c->last_code = CC_SUCCESS;
    *status = bot_status_of(b, moved, tag, length, &residue);

    switch (*status) {
    case BOT_PASSED:
    case BOT_FAILED:
        return NULL;
    case BOT_PHASE_ERROR:
        return named(command, ", which ended in a phase error");
    case BOT_NOT_MEANINGFUL:
        return named(command, "'s status, which is not a meaningful one");
    default:
        return named(command, "'s status, which is not a valid one");
    }
}

/*
 * xHCI 1.2 6.2.3: an Endpoint Context's EP State, bits 2:0 of its first
 * dword, which the controller keeps in the device's output context. The
 * values are the specification's - read from FreeBSD's `xhci.h`, which
 * states them, on 22 September, when Intel's copy of the specification
 * would not download.
 */
#define EP_STATE_MASK       0x7u
#define EP_STATE_RUNNING    1u
#define EP_STATE_HALTED     2u
#define EP_STATE_STOPPED    3u
#define EP_STATE_ERROR      4u

/* What the controller says an endpoint is in, as of its last command. */
static unsigned ep_state(const struct controller *c, struct device *d,
                         unsigned dci)
{
    const volatile uint32_t *ep = context(c, d->output, dci);

    return ep[0] & EP_STATE_MASK;
}

/*
 * **One endpoint made usable again**, from whatever a failure left it in, by
 * xHCI 1.2 4.6.8's "reset a pipe": the endpoint Stopped - with Stop Endpoint
 * if it is Running (4.6.9), Reset Endpoint if it is Halted - then the
 * device's halt cleared, ENDPOINT_HALT to the endpoint's address (USB 2.0
 * 9.4.1), and the controller's dequeue pointer moved to where the next TRB
 * will go, with the cycle bit it will carry (4.6.10) - so nothing left on
 * the ring from before is tried again. NULL when it worked, and otherwise the
 * step.
 *
 * **By the state the controller says the endpoint is in**, and not by
 * trying Reset Endpoint and reading its refusal. That was this, and it was
 * wrong in one order of events: Reset Endpoint refused because the endpoint
 * was Running, then the stick stalled it before Stop Endpoint arrived, so
 * Stop was refused too - which this read as "already stopped" - and Set TR
 * Dequeue Pointer, which takes only Stopped or Error, found a Halted
 * endpoint. On the ThinkPad on 22 September: "the bulk OUT's Set TR Dequeue
 * Pointer failed: Context State Error (19)", on the pipe every write to the
 * stick goes through, minutes before Appearance could not save to it.
 *
 * So the state is read, acted on, and read again - a stall can land while
 * an endpoint is being stopped - and Set TR Dequeue Pointer is sent only to
 * an endpoint that is Stopped or Error, or the failure says which it was.
 */
static const char *reset_pipe(struct controller *c, struct device *d,
                              struct ring *r, unsigned dci, uint8_t address,
                              const char *which)
{
    uint64_t next = r->bus + (uint64_t)r->enqueue * 16u;
    uint32_t target = TRB_ENDPOINT(dci) | TRB_SLOT(d->slot);
    uint32_t done[4];
    unsigned state = ep_state(c, d, dci);

    if (state == EP_STATE_RUNNING) {
        if (!command(c, 0, 0, TRB_TYPE(TRB_STOP_ENDPOINT) | target, done)
            && c->last_code != CC_CONTEXT_STATE) {
            return named(which, "'s Stop Endpoint");
        }

        state = ep_state(c, d, dci);
    }

    if (state == EP_STATE_HALTED) {
        if (!command(c, 0, 0, TRB_TYPE(TRB_RESET_ENDPOINT) | target, done)) {
            return named(which, "'s Reset Endpoint");
        }

        state = ep_state(c, d, dci);
    }

    if (!control_nodata(c, d, CLEAR_FEATURE, ENDPOINT_HALT, address)) {
        return named(which, "'s CLEAR_FEATURE");
    }

    if (state != EP_STATE_STOPPED && state != EP_STATE_ERROR) {
        return named(which, state == EP_STATE_RUNNING
                            ? ", still running after Stop Endpoint"
                            : state == EP_STATE_HALTED
                            ? ", still halted after Reset Endpoint"
                            : ", in a state Set TR Dequeue Pointer refuses");
    }

    if (!command(c, (uint32_t)next | (r->cycle == TRB_C ? 1u : 0u),
                 (uint32_t)(next >> 32), TRB_TYPE(TRB_SET_DEQUEUE) | target,
                 done)) {
        return named(which, "'s Set TR Dequeue Pointer");
    }

    return NULL;
}

/*
 * **Reset Recovery** (Bulk-Only 1.0 5.3.4): the class reset to the stick's
 * interface (3.1), then the halt cleared on bulk IN and then on bulk OUT - on
 * the controller as well as the stick, which is `reset_pipe`. What a host does
 * after a stall, a status that is not valid, or a phase error (6.4 to 6.6);
 * done here after a transfer that never answered as well, because the other
 * choice is a stick left in the middle of a command.
 */
static const char *recover(struct controller *c, struct device *d,
                           struct stick *s)
{
    const char *failed;

    if (!control_nodata_within(c, d, MASS_STORAGE_RESET, 0, s->interface,
                               STICK_RESET_MS)) {
        return "the Bulk-Only Mass Storage Reset";
    }

    failed = reset_pipe(c, d, &s->in, s->in_dci,
                        (uint8_t)(0x80u | (s->in_dci / 2u)), "bulk IN");

    if (failed == NULL) {
        failed = reset_pipe(c, d, &s->out, s->out_dci,
                            (uint8_t)(s->out_dci / 2u), "bulk OUT");
    }

    return failed;
}

/*
 * **A command, and a second chance.** `transact_once`; and when no status
 * came back that says what happened, the failure is said, the stick is put
 * through Reset Recovery, and the command is sent once more - so one stall is
 * a line in the log rather than a stick left unused. A second failure is the
 * caller's to say. A command the stick answered with a failed status is not
 * the transport's fault and is not sent again: `say_why_failed` asks why.
 */
static const char *transact(struct controller *c, struct device *d,
                            struct stick *s, const char *command,
                            const uint8_t *cdb, unsigned cdb_length,
                            bool out, uint8_t *into, unsigned length,
                            unsigned *got, enum bot_status *status,
                            struct say_line *line)
{
    const char *failed = transact_once(c, d, s, command, cdb, cdb_length,
                                       out, into, length, got, status);

    if (failed == NULL) {
        return NULL;
    }

    say_failure(c, d->port, failed, ", so the stick is reset", line);
    failed = recover(c, d, s);

    if (failed != NULL) {
        return failed;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": the stick is reset, and the ");
    say_text(line, command);
    say_text(line, " sent again");
    say_send(console, line);

    return transact_once(c, d, s, command, cdb, cdb_length, out, into, length,
                         got, status);
}

/* An ASCII field of INQUIRY's data in quotes: its padding off the end, and
 * anything unprintable a '?'. */
static void say_field(struct say_line *line, const uint8_t *bytes, unsigned n)
{
    char text[INQUIRY_PRODUCT + 1u];
    unsigned i, end = 0;

    for (i = 0; i < n && i < INQUIRY_PRODUCT; i++) {
        text[i] = (bytes[i] >= 0x20u && bytes[i] < 0x7Fu) ? (char)bytes[i]
                                                          : '?';

        if (bytes[i] != ' ' && bytes[i] != 0) {
            end = i + 1u;
        }
    }

    text[end] = '\0';
    say_text(line, "\"");
    say_text(line, text);
    say_text(line, "\"");
}

/*
 * "UNIT ATTENTION (29h/00h)": a sense key's name, and the additional sense
 * code and its qualifier when the stick sent them.
 */
static void say_sense(struct say_line *line, const struct scsi_sense *sense)
{
    say_text(line, scsi_sense_key_name(sense->key));

    if (sense->coded) {
        say_text(line, " (");
        say_hex(line, sense->asc, 2u);
        say_text(line, "h/");
        say_hex(line, sense->ascq, 2u);
        say_text(line, "h)");
    }
}

/*
 * Why a command failed. REQUEST SENSE is what a failed command leaves its
 * reason in, so it is asked before any line about the failure is begun. True
 * when what came back is sense data, which is then in `sense`.
 */
static bool why_failed(struct controller *c, struct device *d, struct stick *s,
                       struct scsi_sense *sense, struct say_line *line)
{
    uint8_t cdb[16], data[SCSI_SENSE_LENGTH];
    enum bot_status status;
    unsigned got;

    memset(sense, 0, sizeof(*sense));

    return transact(c, d, s, "REQUEST SENSE", cdb,
                    scsi_request_sense(cdb, SCSI_SENSE_LENGTH), false,
                    data, SCSI_SENSE_LENGTH, &got, &status, line) == NULL
           && status == BOT_PASSED && scsi_sense(data, got, sense);
}

/*
 * The line for a command the stick failed: the command and, when `known`, the
 * stick's reason for it.
 */
static void say_failed(struct controller *c, struct device *d,
                       const char *command, bool known,
                       const struct scsi_sense *sense, struct say_line *line)
{
    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": the ");
    say_text(line, command);
    say_text(line, ", which the stick failed");

    if (known) {
        say_text(line, ": ");
        say_sense(line, sense);
    }

    say_send(console, line);
}

/* A command the stick failed, and why. */
static void say_why_failed(struct controller *c, struct device *d,
                           struct stick *s, const char *command,
                           struct say_line *line)
{
    struct scsi_sense sense;
    bool known = why_failed(c, d, s, &sense, line);

    say_failed(c, d, command, known, &sense, line);
}

/*
 * **Whether the stick is ready**, by TEST UNIT READY, asked up to READY_TRIES
 * times. A failure is asked why with REQUEST SENSE, which also clears what it
 * reports, and a stick that says NOT READY is given READY_WAIT_MS before the
 * next try. A unit attention is what a device says first after a reset, and
 * this one's port has just been reset, so a first try that fails is not a
 * surprise. `first` and `last` are what the stick said and `asked` whether it
 * said anything; `tries` is how many it took.
 */
static const char *ready(struct controller *c, struct device *d,
                         struct stick *s, struct scsi_sense *first,
                         struct scsi_sense *last, unsigned *tries,
                         bool *asked, struct say_line *line)
{
    uint8_t cdb[16], data[SCSI_SENSE_LENGTH];
    enum bot_status status;
    const char *failed;
    unsigned got;

    memset(first, 0, sizeof(*first));
    memset(last, 0, sizeof(*last));
    *asked = false;

    for (*tries = 1u; ; ++*tries) {
        failed = transact(c, d, s, "TEST UNIT READY", cdb,
                          scsi_test_unit_ready(cdb), false, NULL, 0u, &got,
                          &status, line);

        if (failed != NULL || status == BOT_PASSED) {
            return failed;
        }

        failed = transact(c, d, s, "REQUEST SENSE", cdb,
                          scsi_request_sense(cdb, SCSI_SENSE_LENGTH), false,
                          data, SCSI_SENSE_LENGTH, &got, &status, line);

        if (failed != NULL) {
            return failed;
        }

        if (status != BOT_PASSED || !scsi_sense(data, got, last)) {
            return named("REQUEST SENSE", ", which answered no sense data");
        }

        if (!*asked) {
            *first = *last;
            *asked = true;
        }

        if (*tries == READY_TRIES) {
            return named("TEST UNIT READY",
                         ", which the stick failed every time");
        }

        if (last->key == SCSI_KEY_NOT_READY) {
            (void)wait_serving(c, READY_WAIT_MS, NULL);
        }
    }
}

/* One block, read into `stick_block`. */
static uint8_t stick_block[BLOCK_MOST];

static const char *read_block(struct controller *c, struct device *d,
                              struct stick *s, uint32_t lba, unsigned size,
                              enum bot_status *status, struct say_line *line)
{
    uint8_t cdb[16];
    unsigned got;
    const char *failed = transact(c, d, s, "READ (10)", cdb,
                                  scsi_read_10(cdb, lba, 1u), false,
                                  stick_block, size, &got, status, line);

    if (failed == NULL && *status == BOT_PASSED && got != size) {
        return named("READ (10)", ", which sent less than a block");
    }

    return failed;
}

/* "16 MB", or "119 GB" from ten gigabytes up. */
static void say_size(struct say_line *line, uint64_t bytes)
{
    if (bytes < (10ull << 30)) {
        say_dec(line, (unsigned long)(bytes >> 20));
        say_text(line, " MB");
    } else {
        say_dec(line, (unsigned long)(bytes >> 30));
        say_text(line, " GB");
    }
}

/*
 * **USB step 5a: the stick's size, and its first blocks read.** Ready, by
 * `ready`; how many blocks and how big, by READ CAPACITY (10); then block 1
 * and the last block, by READ (10), asked whether they hold a GUID partition
 * table's header and its backup - which a stick made by `mkusb_image.py` does,
 * and which is the first thing a filesystem will be looked for by (`usb.md`
 * §7).
 *
 * READ CAPACITY (10) counts to 2^32 blocks, about 2 TB; a stick past that is
 * said, and READ CAPACITY (16) waits for one. A block larger than a page is
 * said and not read.
 */
static void first_blocks(struct controller *c, struct device *d,
                         struct stick *s, struct say_line *line)
{
    uint8_t cdb[16], data[SCSI_CAPACITY_10_LENGTH];
    struct scsi_sense first, last;
    struct scsi_capacity capacity;
    enum bot_status status;
    unsigned tries, got;
    bool asked, primary = false, backup = false;
    const char *failed;
    uint32_t end;

    failed = ready(c, d, s, &first, &last, &tries, &asked, line);

    if (asked) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": the stick said ");
        say_sense(line, &first);

        if (failed == NULL) {
            say_text(line, ", and was ready on try ");
            say_dec(line, tries);
        } else {
            say_text(line, ", and last ");
            say_sense(line, &last);
        }

        say_send(console, line);
    }

    if (failed != NULL) {
        say_failure(c, d->port, failed, "", line);
        return;
    }

    failed = transact(c, d, s, "READ CAPACITY (10)", cdb,
                      scsi_read_capacity_10(cdb), false, data,
                      SCSI_CAPACITY_10_LENGTH, &got, &status, line);

    if (failed == NULL && status != BOT_PASSED) {
        say_why_failed(c, d, s, "READ CAPACITY (10)", line);
        return;
    }

    if (failed == NULL && !scsi_capacity_10(data, got, &capacity)) {
        failed = named("READ CAPACITY (10)", ", which answered no capacity");
    }

    if (failed != NULL) {
        say_failure(c, d->port, failed, "", line);
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);

    if (capacity.too_many) {
        say_text(line, ": the stick has more blocks than READ CAPACITY (10) "
                       "counts, and READ CAPACITY (16) is not asked yet");
        say_send(console, line);
        return;
    }

    say_text(line, ": the stick holds ");
    say_dec(line, (unsigned long)capacity.blocks);
    say_text(line, " blocks of ");
    say_dec(line, capacity.block_size);
    say_text(line, " bytes, ");
    say_size(line, capacity.blocks * capacity.block_size);

    /*
     * A unit from here: its size is known, and a block fits one read. Its
     * number is the next never given out, kept until the stick leaves.
     */
    if (capacity.block_size <= BLOCK_TRANSFER_MOST) {
        s->blocks = capacity.blocks;
        s->guards = 0;              /* a stick of its own: guarded by nobody yet */
        s->block_size = capacity.block_size;

        if (!s->ready) {
            s->unit = units_named++;
            s->ready = true;
        }
    }

    if (capacity.block_size > BLOCK_MOST || capacity.blocks < 3u) {
        say_text(line, ", and its blocks are not read");
        say_send(console, line);
        return;
    }

    say_send(console, line);

    end = (uint32_t)(capacity.blocks - 1u);
    failed = read_block(c, d, s, 1u, capacity.block_size, &status, line);

    if (failed == NULL && status == BOT_PASSED) {
        primary = part_header_check(stick_block, capacity.block_size, 1u,
                                    capacity.blocks, NULL) == PART_OK;
        failed = read_block(c, d, s, end, capacity.block_size, &status, line);
        backup = failed == NULL && status == BOT_PASSED
                 && part_header_check(stick_block, capacity.block_size, end,
                                      capacity.blocks, NULL) == PART_OK;
    }

    if (failed == NULL && status != BOT_PASSED) {
        say_why_failed(c, d, s, "READ (10)", line);
        return;
    }

    if (failed != NULL) {
        say_failure(c, d->port, failed, "", line);
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, primary ? ": block 1 holds a" : ": block 1 holds no");
    say_text(line, " GUID partition table's header, and block ");
    say_dec(line, end);
    say_text(line, backup ? " its backup" : " no backup");
    say_send(console, line);
}

/*
 * **A stick, and USB step 4: bytes each way on its bulk endpoints.** Its two
 * endpoints given to the controller in one Configure Endpoint - bulk OUT at
 * context index twice its number, bulk IN at one more (4.5.1) - then
 * SET_CONFIGURATION, the order the mouse's comment gives; then INQUIRY, and
 * what the stick says it is; then step 5a's, in `first_blocks`.
 *
 * Its rings are the device's pages 4 and 5, which a mouse would have used, and
 * what it is sent and sends back goes in the device's buffer page, which
 * enumeration is finished with by now. LUN 0 only: Get Max LUN is left
 * unasked, because a stick with one unit may stall it (Bulk-Only 1.0 3.2),
 * and a stall on endpoint 0 is not recovered from here (`roadmap.md`).
 */
static void use_stick(struct controller *c, struct device *d,
                      const struct usb_config *found, struct say_line *line)
{
    struct stick *s = &c->stick[d->slot];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    uint8_t cdb[16], data[INQUIRY_LENGTH];
    enum bot_status status;
    char fault[16];
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned got = 0, last;
    const char *failed;

    memset(s, 0, sizeof(*s));
    s->dev = *d;
    d = &s->dev;                        /* the kept device, from here on */
    s->interface = found->storage_interface;
    s->out_dci = 2u * found->bulk_out;
    s->in_dci = 2u * found->bulk_in + 1u;
    s->out_packet = found->bulk_out_packet;
    s->in_packet = found->bulk_in_packet;
    last = s->in_dci > s->out_dci ? s->in_dci : s->out_dci;

    ring_start(&s->out,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_OUT) * PAGE),
               c->bus + (page + DEVICE_PAGE_OUT) * PAGE);
    ring_start(&s->in,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_IN) * PAGE),
               c->bus + (page + DEVICE_PAGE_IN) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    /* Both endpoints and the slot added, nothing dropped, endpoint 0 left
     * out; the slot's Context Entries raised to the higher of the two. */
    icc[0] = 0;
    icc[1] = 1u | (1u << s->out_dci) | (1u << s->in_dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (last << 27);

    ep = context(c, d->input, s->out_dci + 1u);
    memset(ep, 0, c->context);
    ep[1] = ((uint32_t)found->bulk_out_packet << 16)
          | ((uint32_t)found->bulk_out_burst << 8)
          | (EP_TYPE_BULK_OUT << 3) | (3u << 1);
    ep[2] = (uint32_t)s->out.bus | 1u;
    ep[3] = (uint32_t)(s->out.bus >> 32);
    ep[4] = BULK_TRB_AVERAGE;

    ep = context(c, d->input, s->in_dci + 1u);
    memset(ep, 0, c->context);
    ep[1] = ((uint32_t)found->bulk_in_packet << 16)
          | ((uint32_t)found->bulk_in_burst << 8)
          | (EP_TYPE_BULK_IN << 3) | (3u << 1);
    ep[2] = (uint32_t)s->in.bus | 1u;
    ep[3] = (uint32_t)(s->in.bus >> 32);
    ep[4] = BULK_TRB_AVERAGE;

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Configure Endpoint",
                    "; the stick is not spoken to", line);
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, found->configuration, 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; the stick is not spoken to", line);
        return;
    }

    if (!stick_buffer(c, s)) {
        c->last_code = CC_SUCCESS;
        say_failure(c, d->port, "a transfer buffer the controller can reach",
                    " could not be had; the stick is not spoken to", line);
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": a stick: SCSI over Bulk-Only, bulk IN endpoint ");
    say_dec(line, found->bulk_in);
    say_text(line, " and OUT endpoint ");
    say_dec(line, found->bulk_out);
    say_text(line, ", up to ");
    say_dec(line, found->bulk_in_packet);
    say_text(line, " bytes a packet");

    if (found->bulk_in_burst > 0) {
        say_text(line, " in bursts of ");
        say_dec(line, found->bulk_in_burst + 1u);
    }

    say_send(console, line);

    if (kosmos_boot_option("opt/kosmos/stickfault", fault, sizeof(fault)) == 9
        && memcmp(fault, "signature", 9u) == 0) {
        s->spoil = true;
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": its first command goes out with a wrong signature, "
                       "as opt/kosmos/stickfault asks");
        say_send(console, line);
    }

    failed = transact(c, d, s, "INQUIRY", cdb,
                      scsi_inquiry(cdb, INQUIRY_LENGTH), false, data,
                      INQUIRY_LENGTH, &got, &status, line);

    if (failed == NULL && status != BOT_PASSED) {
        say_why_failed(c, d, s, "INQUIRY", line);
        return;
    }

    if (failed == NULL) {
        memcpy(s->vendor, data + INQUIRY_VENDOR, sizeof(s->vendor));
        memcpy(s->product, data + INQUIRY_PRODUCT, sizeof(s->product));
    }

    if (failed != NULL) {
        say_failure(c, d->port, failed, "", line);
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": the stick says it is ");
    say_field(line, data + INQUIRY_VENDOR, 8u);
    say_text(line, " ");
    say_field(line, data + INQUIRY_PRODUCT, 16u);
    say_text(line, ", revision ");
    say_field(line, data + INQUIRY_REVISION, 4u);
    say_text(line, ", device type ");
    say_dec(line, data[0] & 0x1Fu);

    if (got < INQUIRY_LENGTH) {
        say_text(line, ", in ");
        say_dec(line, got);
        say_text(line, " bytes of 36");
    }

    say_send(console, line);
    first_blocks(c, d, s, line);
}

/* ------------------------------------------------------- USB Ethernet */

/*
 * **The packet filter an adapter is asked for** (ECM 6.2.4, Table 8): frames
 * addressed to this machine, broadcast, and multicast - D2, D3 and D4.
 *
 * Not promiscuous, which is D0: a stack that is handed every frame on the
 * wire has to throw most of them away, and on a switch it would be handed
 * very few extra ones anyway. Multicast is in because IPv6's neighbour
 * discovery and mDNS are multicast and both are things this will want; ECM
 * 6.2.4 says a device with no multicast filter table takes D4 as "all of
 * them", which is the answer we would give it.
 */
#define ETH_FILTER_DIRECTED   0x04u
#define ETH_FILTER_BROADCAST  0x08u
#define ETH_FILTER_MULTICAST  0x10u
#define ETH_FILTER_WANTED     (ETH_FILTER_DIRECTED | ETH_FILTER_BROADCAST \
                               | ETH_FILTER_MULTICAST)

/*
 * **Where an adapter's frames live**: a run of its own the controller can
 * reach, made with the same three calls a stick's transfer buffer is
 * (`stick_buffer`), and refused for the same reason when the controller
 * addresses 32 bits and the run is above 4 GB.
 *
 * A frame is at most 1514 bytes, so a buffer is 2048.
 */
#define ETHER_SLOT          2048u
#define ETHER_OUTS          16u
#define ETHER_INS           16u
#define ETHER_PAGES         ((ETHER_OUTS + ETHER_INS) * ETHER_SLOT / 4096u)
#define ETHER_OUT_AT(i)     (((i) % ETHER_OUTS) * ETHER_SLOT)
#define ETHER_IN_AT(i)      ((ETHER_OUTS + (i) % ETHER_INS) * ETHER_SLOT)
#define ETHER_RECOVERIES    20u         /* errors put right before it is given up */

static bool ether_buffer(const struct controller *c, struct ether *e)
{
    long region = kosmos_mem_create_flags(ETHER_PAGES, MEM_CONTIGUOUS);
    long mapped = region < 0 ? region : kosmos_mem_map(region);
    long bus = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region < 0 || mapped < 0 || bus <= 0) {
        return false;
    }

    if (!c->ac64 && (uint64_t)bus + ETHER_PAGES * PAGE > 0x100000000ull) {
        return false;
    }

    e->frames_cap = region;
    e->frames = (uintptr_t)mapped;
    e->frames_bus = (uint64_t)bus;
    return true;
}

/*
 * Puts buffer `i` out to be read into. A frame is one transfer, ended by a
 * packet shorter than the endpoint's, so a short completion is success
 * (ECM 1.2 3.3.1).
 */
static void ask_for_frame(struct controller *c, unsigned slot, unsigned i)
{
    struct ether *e = &c->ether[slot];
    uint64_t bus = e->frames_bus + ETHER_IN_AT(i);

    (void)ring_push(&e->in, (uint32_t)bus, (uint32_t)(bus >> 32),
                    ETHER_SLOT, TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, e->in_dci);
}

/* Every buffer out, which is how frames start to arrive. */
static void ask_for_frames(struct controller *c, unsigned slot)
{
    struct ether *e = &c->ether[slot];
    unsigned i;

    if (e->frames == 0) {
        return;
    }

    e->receiving = true;
    e->in_next = 0;

    for (i = 0; i < ETHER_INS; i++) {
        ask_for_frame(c, slot, i);
    }
}

/*
 * Queues a frame to go out, and does not wait for it. False when every
 * buffer is still on its way or the endpoint has stopped.
 *
 * A frame whose length is a whole number of packets is followed by an empty
 * one, or the adapter goes on waiting for the rest of it (ECM 1.2 3.3.1).
 */
static bool ether_send(struct controller *c, unsigned slot,
                       const uint8_t *frame, unsigned length,
                       unsigned packet)
{
    struct ether *e = &c->ether[slot];
    unsigned at = ETHER_OUT_AT(e->out_sent);
    uint64_t bus = e->frames_bus + at;

    if (e->frames == 0 || length == 0 || length > ETHER_SLOT || e->out_recover
        || e->out_sent - e->out_done >= ETHER_OUTS) {
        return false;
    }

    memcpy((uint8_t *)(e->frames + at), frame, length);
    (void)ring_push(&e->out, (uint32_t)bus, (uint32_t)(bus >> 32), length,
                    TRB_TYPE(TRB_NORMAL) | TRB_IOC);

    if (packet != 0 && length % packet == 0) {
        (void)ring_push(&e->out, (uint32_t)bus, (uint32_t)(bus >> 32), 0,
                        TRB_TYPE(TRB_NORMAL));
    }

    e->out_sent++;
    mmio_write32(c->doorbells + 4u * slot, e->out_dci);
    return true;
}

static bool is_sent(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
           && slot <= DEVICES_MAX && c->ether[slot].frames != 0
           && TRB_ENDPOINT_OF(event[3]) == c->ether[slot].out_dci;
}

/* An error on one of an adapter's bulk endpoints, said, for
 * `recover_frames` to put right. */
static void frames_stopped(struct controller *c, struct ether *e, bool out,
                           uint32_t code)
{
    struct say_line line;

    *(out ? &e->out_recover : &e->in_recover) = true;
    about(&line, c);
    say_text(&line, " port ");
    say_dec(&line, e->port);
    say_text(&line, out ? ": a frame failed to go: " : ": a frame failed to arrive: ");
    say_text(&line, completion_name(code));
    say_text(&line, " (");
    say_dec(&line, code);
    say_text(&line, ")");
    say_send(console, &line);
}

/* A frame gone: its buffer is free, and the stack's next ones follow. */
static void take_sent(struct controller *c, const uint32_t *event)
{
    struct ether *e;
    uint32_t code;

    if (!is_sent(c, event)) {
        return;
    }

    e = &c->ether[TRB_SLOT_OF(event[3])];
    code = TRB_CODE_OF(event[2]);

    if (e->out_recover) {
        return;
    }

    if (code != CC_SUCCESS) {
        frames_stopped(c, e, true, code);
        return;
    }

    if (e->out_sent != e->out_done) {
        e->out_done++;
    }

    if (frames_ring != NULL && frames_on == c
        && frames_slot == TRB_SLOT_OF(event[3]) && !frames_wifi) {
        eth_drain_out(c, frames_slot, e, e->out_packet);
    }
}

/* Starts an adapter's stopped endpoints again, from the main loop, since it
 * sends commands to the controller. What was on its way is lost, as on any
 * wire. */
static void recover_frames(struct controller *c, struct say_line *line)
{
    unsigned slot;

    for (slot = 1; slot <= DEVICES_MAX; slot++) {
        struct ether *e = &c->ether[slot];
        const char *failed = NULL;

        if (e->frames == 0 || !(e->in_recover || e->out_recover)
            || e->recoveries >= ETHER_RECOVERIES) {
            continue;
        }

        e->recoveries++;

        if (e->out_recover) {
            failed = reset_pipe(c, &e->dev, &e->out, e->out_dci,
                                (uint8_t)(e->out_dci / 2u), "Ethernet bulk OUT");
            e->out_done = e->out_sent;
            e->out_recover = failed != NULL;
        }

        if (failed == NULL && e->in_recover) {
            failed = reset_pipe(c, &e->dev, &e->in, e->in_dci,
                                (uint8_t)(0x80u | e->in_dci / 2u),
                                "Ethernet bulk IN");
            e->in_recover = failed != NULL;

            if (failed == NULL) {
                ask_for_frames(c, slot);
            }
        }

        if (failed != NULL) {
            e->recoveries = ETHER_RECOVERIES;
            say_failure(c, e->port, failed,
                        "; no frame goes through it until it is plugged in again", line);
        }
    }
}

/*
 * **A frame in.**
 *
 * Today it is written down and dropped: the first four with what they are,
 * and the rest counted. Step 7d hands them to `net.c` through a ring, and
 * this is where that will happen - the point of doing it in two steps is
 * that a frame that never arrives is a fault in the adapter, the endpoint or
 * the setting, and a frame that arrives and is not understood is a fault
 * somewhere else entirely.
 */
static void take_frame(struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);
    struct say_line line;
    struct ether *e;
    const uint8_t *frame;
    uint32_t code, left;
    unsigned got, type, i;

    if (TRB_TYPE_OF(event[3]) != TRB_TRANSFER || slot == 0
        || slot > DEVICES_MAX) {
        return;
    }

    e = &c->ether[slot];

    if (!e->receiving || TRB_ENDPOINT_OF(event[3]) != e->in_dci) {
        return;
    }

    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        e->receiving = false;
        frames_stopped(c, e, false, code);
        return;
    }

    got = left < ETHER_SLOT ? ETHER_SLOT - left : 0u;
    frame = (const uint8_t *)(e->frames + ETHER_IN_AT(e->in_next));

    /* A zero-length packet is the end of the one before it, not a frame. */
    if (got >= 14u) {
        /*
         * **To the stack, if it is holding this adapter** - into its ring
         * and a wake, which is all the driver does with a frame from here
         * on (`usb.md` 7d). A ring with no room is a frame dropped, which is
         * what a full receive queue means on any card: the stack is behind,
         * and the far end will send it again.
         */
        if (frames_ring != NULL && frames_on == c && frames_slot == slot
            && got <= ETH_RING_SLOT) {
            uint32_t write = frames_ring->in_write;
            uint32_t read = eth_ring_acquire(&frames_ring->in_read);

            if (eth_ring_space(write, read) > 0) {
                memcpy(eth_ring_in(frames_ring, write), frame, got);
                frames_ring->in_length[write % ETH_RING_SLOTS] = got;
                eth_ring_publish(&frames_ring->in_write, write + 1u);

                /*
                 * And the stack, if it is asleep. It is often not - a reply
                 * to something it just sent lands while it is still busy,
                 * which is what `drain` before the receive is for - so this
                 * is the other case: a frame nobody here asked for.
                 */

                /*
                 * And the stack, if it is asleep. It often is not - a reply
                 * to something it just sent lands while it is still busy,
                 * which is what draining before the receive is for - so this
                 * is the other case: a frame nobody here asked for.
                 */
                (void)kosmos_net_wake();
            } else {
                e->dropped++;
            }
        }

        /*
         * **The first four, and only while nobody is holding the adapter.**
         * Before the stack attaches these are the whole of what a person can
         * see - `opt/kosmos/ethprobe` is read by them - and after it they are
         * a driver narrating traffic that belongs to somebody else.
         */
        if (e->said_frames < 4u && frames_ring == NULL) {
            e->said_frames++;
            type = ((unsigned)frame[12] << 8) | frame[13];

            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, e->port);
            say_text(&line, ": a frame of ");
            say_dec(&line, got);
            say_text(&line, " bytes from ");

            for (i = 0; i < 6u; i++) {
                if (i != 0) {
                    say_text(&line, ":");
                }

                say_hex(&line, frame[6u + i], 2);
            }

            say_text(&line, ", type ");
            say_hex(&line, type, 4);

            if (type == 0x0806u) {
                say_text(&line, " (ARP)");
            } else if (type == 0x0800u) {
                say_text(&line, " (IPv4)");
            } else if (type == 0x86DDu) {
                say_text(&line, " (IPv6)");
            }

            say_send(console, &line);
        }
    }

    ask_for_frame(c, slot, e->in_next);
    e->in_next = (e->in_next + 1u) % ETHER_INS;
}

/*
 * **Two ARP requests, when `opt/kosmos/ethprobe` asks for them.**
 *
 * `opt/kosmos/ethprobe=10.0.2.15,10.0.2.2`: this machine's address, then the
 * one to ask about. A frame goes out and something on the other end answers
 * without being asked twice, which is the smallest useful traffic there is
 * and is what step 7c is proved with (RFC 826).
 *
 * **Two, and the second one is the zero-length packet's test.** The first is
 * 60 bytes, Ethernet's shortest frame, which no endpoint's packet size
 * divides. The second is padded to a multiple of the bulk OUT endpoint's
 * packet - 64 bytes on QEMU's adapter, 512 on a high-speed one - which is
 * exactly the length that needs a zero-length packet after it (ECM 1.2
 * 3.3.1), because otherwise the adapter is still waiting for the rest of a
 * frame that has already ended. A driver without that rule gets one answer
 * and not two, which is a test rather than a specification quoted in a
 * comment. Padding an ARP request is legal and every receiver ignores it.
 *
 * **It is a diagnostic and it stays one.** The stack sends the real ARP from
 * 7d on; what this is for afterwards is the question a person standing in
 * front of the ThinkPad wants answered - is the *adapter* moving frames -
 * separately from whether the stack above it is. It is off unless the option
 * is there, so nothing this machine has not been told to send goes out.
 */
static bool dotted_quad(const char **at, const char *end, uint8_t out[4])
{
    unsigned part;

    for (part = 0; part < 4u; part++) {
        unsigned value = 0, digits = 0;

        while (*at < end && **at >= '0' && **at <= '9' && digits < 3u) {
            value = value * 10u + (unsigned)(*(*at)++ - '0');
            digits++;
        }

        if (digits == 0 || value > 255u) {
            return false;
        }

        out[part] = (uint8_t)value;

        if (part < 3u) {
            if (*at >= end || **at != '.') {
                return false;
            }

            (*at)++;
        }
    }

    return true;
}

#define ETHER_LEAST         60u         /* Ethernet's shortest frame, less FCS */

static void ether_probe(struct controller *c, unsigned slot, unsigned packet,
                        struct say_line *line)
{
    struct ether *e = &c->ether[slot];
    char option[40];
    uint8_t frame[ETHER_SLOT], mine[4], theirs[4];
    const char *at, *end;
    unsigned padded, i;
    long length = kosmos_boot_option("opt/kosmos/ethprobe", option,
                                     sizeof(option));

    if (length <= 0 || (unsigned long)length >= sizeof(option)
        || !e->have_mac) {
        return;
    }

    at = option;
    end = option + length;

    if (!dotted_quad(&at, end, mine) || at >= end || *at != ','
        || (at++, !dotted_quad(&at, end, theirs))) {
        about(line, c);
        say_text(line, " port ");
        say_dec(line, e->port);
        say_text(line, ": opt/kosmos/ethprobe wants two addresses, "
                       "<mine>,<theirs>, and no frame is sent");
        say_send(console, line);
        return;
    }

    memset(frame, 0, ETHER_SLOT);
    memset(frame, 0xFF, 6u);                    /* to everyone */
    memcpy(frame + 6u, e->mac, 6u);
    frame[12] = 0x08;
    frame[13] = 0x06;                           /* ARP */
    frame[15] = 1u;                             /* Ethernet */
    frame[16] = 0x08;                           /* IPv4 */
    frame[18] = 6u;                             /* a hardware address */
    frame[19] = 4u;                             /* a protocol address */
    frame[21] = 1u;                             /* a request */
    memcpy(frame + 22u, e->mac, 6u);
    memcpy(frame + 28u, mine, 4u);
    memcpy(frame + 38u, theirs, 4u);

    about(line, c);
    say_text(line, " port ");
    say_dec(line, e->port);
    /*
     * The second one's length: the smallest multiple of the endpoint's
     * packet that holds a request, so it is the case ECM 3.3.1 is about.
     * An endpoint whose packet is larger than a frame gets one frame only.
     */
    padded = packet != 0 ? ((ETHER_LEAST + packet - 1u) / packet) * packet : 0u;

    if (padded > ETHER_SLOT) {
        padded = 0;
    }

    say_text(line, ": asking who has ");

    for (i = 0; i < 4u; i++) {
        if (i != 0) {
            say_text(line, ".");
        }

        say_dec(line, theirs[i]);
    }

    say_text(line, ", twice - ");
    say_dec(line, ETHER_LEAST);
    say_text(line, " bytes and ");
    say_dec(line, padded);
    say_text(line, " - as opt/kosmos/ethprobe asks");

    /*
     * Said before they are sent, not after. `ether_send` waits for the
     * transfer, and a wait goes on serving every device on the machine - so
     * the answer to the first request is read, and written down, while this
     * line is still being composed. The log showed the reply above the
     * question.
     */
    say_send(console, line);

    for (i = 0; i < 2u; i++) {
        unsigned bytes = i == 0 ? ETHER_LEAST : padded;

        if (bytes == 0) {
            continue;
        }

        if (!ether_send(c, slot, frame, bytes, packet)) {
            about(line, c);
            say_text(line, " port ");
            say_dec(line, e->port);
            say_text(line, ": the ");
            say_dec(line, bytes);
            say_text(line, "-byte frame would not go out: ");
            say_text(line, completion_name(c->last_code));
            say_send(console, line);
        }
    }
}

/*
 * One request out on the adapter's interrupt endpoint, for the next thing it
 * has to say about its link. A mouse's reports work the same way and for the
 * same reason (`ask_for_report`): one request is outstanding, and the next
 * goes out when that one comes back, so nothing polls and nothing waits.
 */
static void ask_for_note(struct controller *c, unsigned slot)
{
    struct ether *e = &c->ether[slot];

    e->reading = true;
    (void)ring_push(&e->notify, (uint32_t)e->note_bus,
                    (uint32_t)(e->note_bus >> 32), e->notify_length,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, e->notify_dci);
}

/* A rate in bits a second, as the unit a person reads it in. */
static void say_rate(struct say_line *line, uint32_t bits)
{
    if (bits >= 1000000000u) {
        say_dec(line, bits / 1000000000u);
        say_text(line, " Gb/s");
    } else if (bits >= 1000000u) {
        say_dec(line, bits / 1000000u);
        say_text(line, " Mb/s");
    } else if (bits >= 1000u) {
        say_dec(line, bits / 1000u);
        say_text(line, " kb/s");
    } else {
        say_dec(line, bits);
        say_text(line, " b/s");
    }
}

/*
 * **What the adapter said about its link.**
 *
 * A transfer may carry more than one notification, so this walks what
 * arrived rather than reading the first and stopping: QEMU's adapter sends
 * NETWORK_CONNECTION and CONNECTION_SPEED_CHANGE, and a device is free to
 * put both in one transfer. `usb_decode_notify` says how long each is.
 *
 * **Only a change is said.** The link is reported when it is first heard and
 * whenever it turns over, not on every notification: an adapter that repeats
 * itself would otherwise fill the log.
 */
/*
 * **What an ECM adapter said, for the stack** (`ethring.h`): its link, and
 * its speed - the slower of its two ways, in Mb/s - and no duplex, which
 * ECM does not say. Only while the stack holds this adapter's frames.
 */
static void ecm_link_said(struct controller *c, unsigned slot)
{
    struct ether *e = &c->ether[slot];
    uint32_t bits = e->upstream < e->downstream ? e->upstream : e->downstream;

    if (frames_ring == NULL || frames_wifi || frames_on != c || frames_slot != slot) {
        return;
    }

    if (e->link_said) {
        frames_ring->link = e->link ? ETH_LINK_UP : ETH_LINK_DOWN;
    }

    frames_ring->link_mbps = e->link && e->speed_said ? bits / 1000000u : 0u;
    frames_ring->link_duplex = ETH_DUPLEX_UNSAID;
}

static void take_note(struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);
    struct say_line line;
    struct ether *e;
    struct usb_notify note;
    uint32_t code, left;
    unsigned got, at;

    if (TRB_TYPE_OF(event[3]) != TRB_TRANSFER || slot == 0
        || slot > DEVICES_MAX) {
        return;
    }

    e = &c->ether[slot];

    if (!e->reading || TRB_ENDPOINT_OF(event[3]) != e->notify_dci) {
        return;
    }

    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        e->reading = false;

        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, e->port);
        say_text(&line, ": the adapter's link notification failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); its link is not watched until it is plugged in "
                        "again");
        say_send(console, &line);
        return;
    }

    got = left < e->notify_length ? e->notify_length - left : 0u;

    for (at = 0; at < got; at += note.length) {
        usb_decode_notify(e->note + at, got - at, &note);

        if (note.kind == USB_NOTIFY_MALFORMED || note.length == 0) {
            break;
        }

        if (note.kind == USB_NOTIFY_CONNECTION
            && (!e->link_said || e->link != note.up)) {
            e->link = note.up;
            e->link_said = true;

            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, e->port);
            say_text(&line, note.up ? ": its link is up" : ": its link is down");
            say_send(console, &line);
        } else if (note.kind == USB_NOTIFY_SPEED
                   && (!e->speed_said || e->upstream != note.upstream
                       || e->downstream != note.downstream)) {
            e->upstream = note.upstream;
            e->downstream = note.downstream;
            e->speed_said = true;

            about(&line, c);
            say_text(&line, " port ");
            say_dec(&line, e->port);
            say_text(&line, ": its link runs at ");
            say_rate(&line, note.downstream);
            say_text(&line, " in and ");
            say_rate(&line, note.upstream);
            say_text(&line, " out");
            say_send(console, &line);
        }

        ecm_link_said(c, slot);
    }

    ask_for_note(c, slot);
}

/*
 * Sets the RTL8153's own address and receive filter, and says what they were.
 * Firmware that started the machine over the network can leave the adapter
 * dropping every frame addressed to it, and the ECM requests do not undo that.
 */
static void rtl8153_receive(struct controller *c, struct ether *e,
                            struct say_line *line)
{
    static const uint8_t unlock[4] = { 0xC0u }, lock[4] = { 0 };
    struct device *d = &e->dev;
    uint8_t was[6], address[8] = { 0 }, filter[4];
    uint32_t rcr;
    unsigned i;
    bool ok;

    ok = control_in(c, d, RTL_READ, RTL_PLA_IDR, RTL_PLA, 8u);
    memcpy(was, d->buffer, sizeof(was));
    ok = ok && control_in(c, d, RTL_READ, RTL_PLA_RCR, RTL_PLA, 4u);
    memcpy(filter, d->buffer, sizeof(filter));

    if (!ok) {
        say_failure(c, d->port, "reading the adapter's receive filter",
                    "; it is left as it was", line);
        ep0_recover(c, d);
        return;
    }

    rcr = filter[0] | (uint32_t)filter[1] << 8 | (uint32_t)filter[2] << 16
        | (uint32_t)filter[3] << 24;

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": it was answering to ");

    for (i = 0; i < 6u; i++) {
        say_text(line, i != 0 ? ":" : "");
        say_hex(line, was[i], 2);
    }

    say_text(line, " with receive filter ");
    say_hex(line, rcr, 8);
    say_send(console, line);

    if (e->have_mac) {
        memcpy(address, e->mac, sizeof(e->mac));
        ok = control_out(c, d, RTL_WRITE, RTL_PLA_CRWECR, RTL_PLA | 0x11u,
                         unlock, 4u)
          && control_out(c, d, RTL_WRITE, RTL_PLA_IDR, RTL_PLA | 0x3Fu,
                         address, 8u)
          && control_out(c, d, RTL_WRITE, RTL_PLA_CRWECR, RTL_PLA | 0x11u,
                         lock, 4u);
    }

    filter[0] = (uint8_t)((filter[0] & ~RTL_RCR_ACCEPT) | RTL_RCR_MATCH);
    ok = ok && control_out(c, d, RTL_WRITE, RTL_PLA_RCR, RTL_PLA | 0xFFu,
                           filter, 4u);

    if (!ok) {
        say_failure(c, d->port, "setting the adapter's receive filter",
                    "; frames addressed to it may not arrive", line);
        ep0_recover(c, d);
    }
}

/*
 * **A USB Ethernet adapter, configured** - `usb.md` steps 7a and 7b.
 *
 * `usb_decode_ecm` found a CDC-ECM function in one of its configurations.
 * This reads the MAC address out of the string that function names, puts the
 * adapter's three endpoints in the controller's hands, chooses the
 * configuration, takes the Data interface off its empty setting, asks for the
 * frames this machine wants, and starts listening for what it says about its
 * link.
 *
 * **The order matters and is the specification's.** Configure Endpoint gives
 * the *controller* the three endpoints - which is xHCI's business and has
 * nothing to do with what the device thinks - and SET_CONFIGURATION then puts
 * the device in that configuration, with every interface at setting 0.
 * ECM's Data interface at setting 0 has no endpoints at all (ECM 3.3), which
 * is the trap this specification is known for: a driver that stops here has
 * a device that answers every request and never delivers a frame. SET_INTERFACE
 * is what turns the endpoints on at the device's end.
 *
 * **The filter is asked for and not insisted on.** ECM 6.2.4 makes
 * SET_ETHERNET_PACKET_FILTER mandatory, and a device that refuses it is
 * likely to be passing everything anyway; a refusal is said and the adapter
 * is used. The link, on the other hand, is only ever heard about - nothing
 * is asked of it.
 *
 * The buffer is cleared before the MAC string is asked for, so a device that
 * answers with fewer bytes than its string's length claims is read as a short
 * string rather than as whatever the last request left behind.
 */
static void use_ethernet(struct controller *c, struct device *d,
                         const struct usb_ecm *ecm, struct say_line *line)
{
    struct ether *e = &c->ether[d->slot];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned last, i, on;
    bool filtered, confirmed;

    memset(e, 0, sizeof(*e));
    e->dev = *d;
    d = &e->dev;                        /* the kept device, from here on */
    e->port = d->port;
    e->max_segment = ecm->max_segment;

    if (d->language == 0
        && control_in(c, d, GET_DESCRIPTOR, DESC_STRING, 0, 255u)
        && d->buffer[0] >= 4u && d->buffer[1] == 3u) {
        d->language = (uint16_t)(d->buffer[2] | (unsigned)d->buffer[3] << 8);
    }

    if (d->language != 0) {
        memset(d->buffer, 0, 256u);
        e->have_mac = control_in(c, d, GET_DESCRIPTOR,
                                 (uint16_t)(DESC_STRING | ecm->mac_string),
                                 d->language, 255u)
                   && usb_decode_mac(d->buffer, 256u, e->mac);
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": USB Ethernet, CDC-ECM, in configuration ");
    say_dec(line, ecm->configuration);

    if (e->have_mac) {
        say_text(line, ": MAC ");

        for (i = 0; i < 6u; i++) {
            if (i != 0) {
                say_text(line, ":");
            }

            say_hex(line, e->mac[i], 2);
        }
    } else {
        say_text(line, ": its MAC address string would not read");
    }

    say_text(line, ", frames up to ");
    say_dec(line, ecm->max_segment);
    say_text(line, " bytes");
    say_send(console, line);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": its frames on interface ");
    say_dec(line, ecm->data);
    say_text(line, " setting ");
    say_dec(line, ecm->data_alternate);
    say_text(line, ", bulk IN ");
    say_dec(line, ecm->bulk_in);
    say_text(line, " and OUT ");
    say_dec(line, ecm->bulk_out);
    say_text(line, " of ");
    say_dec(line, ecm->bulk_in_packet);
    say_text(line, " bytes");

    if (ecm->notify != 0) {
        say_text(line, "; its link on interrupt IN ");
        say_dec(line, ecm->notify);
    }

    say_send(console, line);

    /*
     * The three endpoints, by their context indexes (4.5.1): twice the
     * number for an OUT, and one more for an IN.
     */
    e->out_dci = 2u * ecm->bulk_out;
    e->out_packet = ecm->bulk_out_packet;
    e->in_dci = 2u * ecm->bulk_in + 1u;
    e->notify_dci = ecm->notify != 0 ? 2u * ecm->notify + 1u : 0u;
    last = e->in_dci > e->out_dci ? e->in_dci : e->out_dci;

    if (e->notify_dci > last) {
        last = e->notify_dci;
    }

    ring_start(&e->out,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_OUT) * PAGE),
               c->bus + (page + DEVICE_PAGE_OUT) * PAGE);
    ring_start(&e->in,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_IN) * PAGE),
               c->bus + (page + DEVICE_PAGE_IN) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    icc[0] = 0;
    icc[1] = 1u | (1u << e->out_dci) | (1u << e->in_dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (last << 27);

    ep = context(c, d->input, e->out_dci + 1u);
    memset(ep, 0, c->context);
    ep[1] = ((uint32_t)ecm->bulk_out_packet << 16)
          | ((uint32_t)ecm->bulk_out_burst << 8)
          | (EP_TYPE_BULK_OUT << 3) | (3u << 1);
    ep[2] = (uint32_t)e->out.bus | 1u;
    ep[3] = (uint32_t)(e->out.bus >> 32);
    ep[4] = ecm->max_segment;

    ep = context(c, d->input, e->in_dci + 1u);
    memset(ep, 0, c->context);
    ep[1] = ((uint32_t)ecm->bulk_in_packet << 16)
          | ((uint32_t)ecm->bulk_in_burst << 8)
          | (EP_TYPE_BULK_IN << 3) | (3u << 1);
    ep[2] = (uint32_t)e->in.bus | 1u;
    ep[3] = (uint32_t)(e->in.bus >> 32);
    ep[4] = ecm->max_segment;

    /*
     * And its interrupt IN, the way a mouse's is (4.8.2.4): three errors
     * allowed, its packet, its interval, and its largest payload an interval.
     */
    if (e->notify_dci != 0) {
        e->notify_length = ecm->notify_packet;
        e->note = (uint8_t *)(c->mem + (page + DEVICE_PAGE_NOTE) * PAGE);
        e->note_bus = c->bus + (page + DEVICE_PAGE_NOTE) * PAGE;
        ring_start(&e->notify,
                   (uint32_t *)(c->mem + (page + DEVICE_PAGE_NOTIFY) * PAGE),
                   c->bus + (page + DEVICE_PAGE_NOTIFY) * PAGE);

        icc[1] |= 1u << e->notify_dci;

        ep = context(c, d->input, e->notify_dci + 1u);
        memset(ep, 0, c->context);
        ep[0] = interval_for(d->speed, ecm->notify_interval) << 16;
        ep[1] = ((uint32_t)ecm->notify_packet << 16) | (7u << 3) | (3u << 1);
        ep[2] = (uint32_t)e->notify.bus | 1u;
        ep[3] = (uint32_t)(e->notify.bus >> 32);
        ep[4] = ((uint32_t)ecm->notify_packet << 16) | ecm->notify_packet;
    }

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Configure Endpoint",
                    "; the adapter is not driven", line);
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, ecm->configuration, 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; the adapter is not driven", line);
        return;
    }

    if (!control_nodata(c, d, SET_INTERFACE, ecm->data_alternate, ecm->data)) {
        say_failure(c, d->port, "SET_INTERFACE",
                    "; its Data interface is on setting 0, which has no "
                    "endpoints, so no frame would ever arrive", line);
        return;
    }

    /*
     * **And the device is asked which setting it is on** (GET_INTERFACE,
     * 9.4.4), rather than the line printing what it was told to choose.
     *
     * This is the one request in the sequence whose effect is invisible: a
     * configuration that failed stops everything after it, and a filter that
     * was refused says so, but an interface left on setting 0 behaves
     * exactly like one that was set - until a frame is expected, which is
     * step 7c. So the number in the line is the device's answer, and a
     * driver that never sent SET_INTERFACE at all prints a 0.
     */
    on = ecm->data_alternate;
    confirmed = control_in(c, d, GET_INTERFACE, 0, ecm->data, 1u);

    if (confirmed) {
        on = d->buffer[0];
    }

    filtered = control_nodata(c, d, SET_ETH_FILTER, ETH_FILTER_WANTED,
                              ecm->control);

    if (c->vendor[d->slot] == 0x0BDAu && c->product[d->slot] == 0x8153u) {
        rtl8153_receive(c, e, line);
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": configured, ");
    say_text(line, confirmed ? "on setting " : "setting ");
    say_dec(line, on);
    say_text(line, confirmed ? " as it says itself, " : " chosen, ");

    if (filtered) {
        say_text(line, "taking frames addressed to it, broadcast and "
                       "multicast");
    } else {
        say_text(line, "and it refused a packet filter, so it decides what "
                       "reaches this machine");
    }

    if (e->notify_dci != 0) {
        say_text(line, "; listening for its link");
    } else {
        say_text(line, "; it has no interrupt endpoint, so nothing will say "
                       "whether its link is up");
    }

    say_send(console, line);

    if (e->notify_dci != 0) {
        ask_for_note(c, d->slot);
    }

    /*
     * And the frames: somewhere to put them, a read outstanding for the next
     * one to arrive, and - only if `opt/kosmos/ethprobe` asks - one ARP
     * request, which is the smallest traffic that makes something answer.
     */
    if (!ether_buffer(c, e)) {
        c->last_code = CC_SUCCESS;
        say_failure(c, d->port, "a frame buffer the controller can reach",
                    " could not be had; no frame moves", line);
        return;
    }

    ask_for_frames(c, d->slot);
    ether_probe(c, d->slot, ecm->bulk_out_packet, line);
}

/* ---------------------------------------------------------------- MIDI */

/*
 * **A MIDI keyboard or controller** (`usb.md` §12, `roadmap.md` 6zg): the
 * simplest class this driver has met. Two bulk endpoints; on the IN one a
 * read always out, as an adapter's frames are, and each that comes back
 * taken apart into four-byte packets by `midi_decode.c` and handed to
 * `/Devices/midi`'s listeners with the counter's time on it.
 */
static uint32_t midi_ids;               /* the last id given */

static void midi_deliver(uint32_t id, const struct midi_event *e, uint64_t counter);

/* One read out on the bulk IN, for whatever the device says next. */
static void midi_ask(struct controller *c, unsigned slot)
{
    struct usbmidi *m = &c->midi[slot];

    if (!m->on || m->in_dci == 0) {
        return;
    }

    m->receiving = true;
    (void)ring_push(&m->in, (uint32_t)m->in_bus, (uint32_t)(m->in_bus >> 32),
                    m->in_packet, TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, m->in_dci);
}

static bool is_midi(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
        && slot <= DEVICES_MAX && c->midi[slot].on && c->midi[slot].receiving
        && TRB_ENDPOINT_OF(event[3]) == c->midi[slot].in_dci;
}

/*
 * **What the device said**, a packet at a time, and the next read asked for.
 * A transfer is as many packets as the device had ready, and ends short -
 * which is `TRB_ISP`'s success, not a fault; the zeros padding one out are
 * packets that carry nothing, and `midi_decode_packet` says so.
 */
static void take_midi(struct controller *c, const uint32_t *event)
{
    struct say_line line;
    struct usbmidi *m;
    unsigned slot, got, i;
    uint32_t code, left;
    uint64_t now;

    if (!is_midi(c, event)) {
        return;
    }

    slot = TRB_SLOT_OF(event[3]);
    m = &c->midi[slot];
    m->receiving = false;
    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, m->port);
        say_text(&line, ": a MIDI read failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); nothing is read from it until it is plugged in "
                        "again");
        say_send(console, &line);
        return;
    }

    got = left < m->in_packet ? m->in_packet - left : 0u;
    now = kosmos_ticks();

    for (i = 0; i + 4u <= got; i += 4u) {
        struct midi_event e;

        if (midi_decode_packet(m->in_data + i, &e)) {
            m->events++;
            midi_deliver(m->id, &e, now);
        }
    }

    midi_ask(c, slot);
}

/* Its ports' names, by their `iJack` strings, in the language it named. */
static void midi_names(struct controller *c, struct device *d,
                       const struct midi_port *ports, unsigned n,
                       char (*names)[NAME_MAX_CHARS + 1])
{
    unsigned i;

    for (i = 0; i < n && i < MIDI_PORTS_NAMED; i++) {
        names[i][0] = '\0';

        if (ports[i].name != 0 && d->language != 0
            && control_in(c, d, GET_DESCRIPTOR,
                          (uint16_t)(DESC_STRING | ports[i].name), d->language,
                          255u)
            && d->buffer[1] == 3u) {
            as_ascii(names[i], d->buffer);
        }
    }
}

/*
 * **The device made ready**, in the order an adapter is (4.3.5): its
 * endpoints' contexts, Configure Endpoint, SET_CONFIGURATION, and its
 * setting if that is not the first; then the first read.
 */
static void use_midi(struct controller *c, struct device *d,
                     const struct usb_midi *info, struct say_line *line)
{
    struct usbmidi *m = &c->midi[d->slot];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned last, i;

    memset(m, 0, sizeof(*m));
    m->dev = *d;
    d = &m->dev;                        /* the kept device, from here on */
    m->port = d->port;

    if (d->language == 0
        && control_in(c, d, GET_DESCRIPTOR, DESC_STRING, 0, 255u)
        && d->buffer[0] >= 4u && d->buffer[1] == 3u) {
        d->language = (uint16_t)(d->buffer[2] | (unsigned)d->buffer[3] << 8);
    }

    m->nin = info->nin;
    m->nout = info->nout;
    midi_names(c, d, info->in, info->nin, m->in_names);
    midi_names(c, d, info->out, info->nout, m->out_names);

    m->in_dci = info->in_endpoint != 0 ? 2u * info->in_endpoint + 1u : 0u;
    m->out_dci = info->out_endpoint != 0 ? 2u * info->out_endpoint : 0u;
    m->in_packet = info->in_packet != 0 ? info->in_packet : 64u;
    m->out_packet = info->out_packet != 0 ? info->out_packet : 64u;
    last = m->in_dci > m->out_dci ? m->in_dci : m->out_dci;

    ring_start(&m->out,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_OUT) * PAGE),
               c->bus + (page + DEVICE_PAGE_OUT) * PAGE);
    ring_start(&m->in,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_IN) * PAGE),
               c->bus + (page + DEVICE_PAGE_IN) * PAGE);
    m->out_data = (uint8_t *)(c->mem + (page + DEVICE_PAGE_MIDI_OUT) * PAGE);
    m->out_bus = c->bus + (page + DEVICE_PAGE_MIDI_OUT) * PAGE;
    m->in_data = (uint8_t *)(c->mem + (page + DEVICE_PAGE_MIDI_IN) * PAGE);
    m->in_bus = c->bus + (page + DEVICE_PAGE_MIDI_IN) * PAGE;

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    icc[0] = 0;
    icc[1] = 1u;
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (last << 27);

    if (m->out_dci != 0) {
        icc[1] |= 1u << m->out_dci;
        ep = context(c, d->input, m->out_dci + 1u);
        memset(ep, 0, c->context);
        ep[1] = ((uint32_t)m->out_packet << 16) | (EP_TYPE_BULK_OUT << 3)
              | (3u << 1);
        ep[2] = (uint32_t)m->out.bus | 1u;
        ep[3] = (uint32_t)(m->out.bus >> 32);
        ep[4] = m->out_packet;
    }

    if (m->in_dci != 0) {
        icc[1] |= 1u << m->in_dci;
        ep = context(c, d->input, m->in_dci + 1u);
        memset(ep, 0, c->context);
        ep[1] = ((uint32_t)m->in_packet << 16) | (EP_TYPE_BULK_IN << 3)
              | (3u << 1);
        ep[2] = (uint32_t)m->in.bus | 1u;
        ep[3] = (uint32_t)(m->in.bus >> 32);
        ep[4] = m->in_packet;
    }

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Configure Endpoint",
                    "; the MIDI device is not read", line);
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, info->configuration, 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; the MIDI device is not read", line);
        return;
    }

    if (info->alternate != 0
        && !control_nodata(c, d, SET_INTERFACE, info->alternate,
                           info->interface)) {
        say_failure(c, d->port, "SET_INTERFACE",
                    "; the MIDI device is not read", line);
        return;
    }

    m->id = ++midi_ids;
    m->on = true;

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": MIDI, device ");
    say_dec(line, m->id);
    say_text(line, ", ");
    say_dec(line, m->nin);
    say_text(line, m->nin == 1 ? " port in" : " ports in");

    for (i = 0; i < m->nin && i < MIDI_PORTS_NAMED; i++) {
        say_text(line, i == 0 ? " (" : ", ");
        say_text(line, m->in_names[i][0] != '\0' ? m->in_names[i] : "unnamed");
        if (i + 1u == m->nin || i + 1u == MIDI_PORTS_NAMED) say_text(line, ")");
    }

    say_text(line, " and ");
    say_dec(line, m->nout);
    say_text(line, " out, bulk IN ");
    say_dec(line, info->in_endpoint);
    say_text(line, " and OUT ");
    say_dec(line, info->out_endpoint);
    say_text(line, " of ");
    say_dec(line, m->in_packet);
    say_text(line, " bytes");
    say_send(console, line);

    midi_ask(c, d->slot);
}

/* A device gone: nothing more read from it, and its id never given again. */
static void midi_gone(struct controller *c, unsigned slot,
                      struct say_line *line)
{
    struct usbmidi *m = &c->midi[slot];

    if (!m->on) {
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, m->port);
    say_text(line, ": MIDI device ");
    say_dec(line, m->id);
    say_text(line, " gone, after ");
    say_dec(line, m->events);
    say_text(line, m->events == 1 ? " event in and " : " events in and ");
    say_dec(line, m->sent);
    say_text(line, " out");
    say_send(console, line);

    memset(m, 0, sizeof(*m));
}

/*
 * **A Bluetooth adapter, carried for the host stack** (`bluetooth.md` B1,
 * B2; Core Volume 4 Part B 2.1, Part E 5.4). This driver is the transport
 * and nothing more: the stack is a process of its own and speaks HCI
 * through a ring (`hciring.h`), and what an adapter is, the stack asks it.
 *
 * - A **command** from the ring goes on the control endpoint as a class
 *   request to the device - bmRequestType 20h, bRequest 0, the packet as
 *   the data - synchronously, as every control transfer here is.
 * - An **event** comes on the interrupt IN, cut into packets of that
 *   endpoint's size: a read is always out, `hci_assemble` puts each event
 *   back together, and a whole one goes into the ring with the stack
 *   pulsed - "more" - which never waits.
 * - **ACL data** (B5 step 5) goes out on the bulk OUT, one packet a
 *   transfer and synchronously, as a command does; and comes in on the
 *   bulk IN, where a read of `BT_ACL_READ` is always out and
 *   `hci_usb_acl_take` puts packets back together, a read being able to
 *   cut one or to carry two, as `btusb_recv_bulk` reassembles.
 *
 * **One adapter for the one stack.** A second plugged in beside the first
 * is said and left alone. Under `opt/kosmos/bluetooth=simulated`, `btsim`
 * is the adapter and a USB one is left alone, so a suite always has the
 * same controller to talk to.
 */
static long hci_endpoint = -1;          /* the stack asks on this */
static long bluetooth_endpoint = -1;    /* and is pulsed on this */
static struct hci_ring *hci_ring;       /* the stack's, once attached */
static long hci_ring_cap = -1;          /* the share it came in */
static uint32_t hci_attacher;           /* the stack's process */
static uint32_t hci_generation;         /* the last adapter's number */
static struct controller *hci_on;       /* the USB adapter, or none */
static unsigned hci_slot;
static bool hci_simulated;              /* `btsim` is the adapter */
static uint64_t hci_type_at;            /* when its slow keyboard types, or 0 */

#define HCI_SLOW_MS          5000u
static bool hci_intel_sim;              /* ...and it is an Intel chip (B3) */
static bool hci_bootloader;             /* the stack says: Intel's bootloader */
static struct btsim hci_sim;
static unsigned long hci_acl_dropped;   /* ACL with no adapter to take it */

#define HCI_COMMAND_REQUEST  0x20u      /* class, host to device; bRequest 0 */

static void hci_options(void)
{
    char option[16] = { 0 };
    long n = kosmos_boot_option("opt/kosmos/bluetooth", option, sizeof(option));

    hci_simulated = (n == 9 && memcmp(option, "simulated", 9) == 0)
                 || (n == 14 && memcmp(option, "simulated-slow", 14) == 0)
                 || (n == 15 && memcmp(option, "simulated-intel", 15) == 0);

    if (hci_simulated) {
        btsim_start(&hci_sim);
        hci_sim.k380.slow = n == 14;
        hci_generation = 1;
    }

    /* `simulated-intel`: an AX201 in its bootloader, held to the image's
     * own firmware file (`btsim.h`, `bluetooth.md` B3). */
    if (n == 15) {
        size_t size = 0;
        const uint8_t *file = firmware_find("intel/ibt-19-0-4.sfi", &size);

        hci_intel_sim = btsim_intel(&hci_sim, file, size);
    }
}

/* News for the stack, about the adapter there is now. */
static void hci_pulse(uint32_t code)
{
    if (bluetooth_endpoint >= 0) {
        (void)kosmos_pulse(bluetooth_endpoint, code, hci_generation);
    }
}

/* One packet into the ring's `up`, its type first; false when the stack
 * has no ring yet or no room, which the ring counts. */
static bool hci_up(uint8_t type, const uint8_t *bytes, unsigned length)
{
    uint32_t write, read;
    uint8_t *slot;

    if (hci_ring == NULL) {
        return false;
    }

    write = hci_ring->up_write;
    read = hci_ring_acquire(&hci_ring->up_read);

    if (hci_ring_space(write, read) == 0 || 1u + length > HCI_RING_SLOT) {
        hci_ring->up_dropped++;
        return false;
    }

    slot = hci_ring_up(hci_ring, write);
    slot[0] = type;
    memcpy(slot + 1, bytes, length);
    hci_ring->up_length[write % HCI_RING_SLOTS] = 1u + length;
    hci_ring_publish(&hci_ring->up_write, write + 1u);

    return true;
}

/* Whatever `btsim` has said since it was last asked, into the ring. */
static void hci_sim_up(void)
{
    uint8_t packet[BTSIM_PACKET_MAX];
    unsigned n;
    bool any = false;

    while ((n = btsim_next(&hci_sim, packet, sizeof(packet))) != 0) {
        any |= hci_up(packet[0], packet + 1, n - 1u);
    }

    if (any) {
        hci_pulse(HCI_PULSE_MORE);
    }
}

/* One event read out on the interrupt IN, for whatever comes next. */
static void bt_ask(struct controller *c, unsigned slot)
{
    struct btadapter *a = &c->bt[slot];

    if (!a->on) {
        return;
    }

    a->receiving = true;
    (void)ring_push(&a->events, (uint32_t)a->event_bus,
                    (uint32_t)(a->event_bus >> 32), a->event_packet,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, a->event_dci);
}

/* One ACL read out on the bulk IN, for whatever the adapter sends next. */
static void bt_acl_ask(struct controller *c, unsigned slot)
{
    struct btadapter *a = &c->bt[slot];

    if (!a->on || a->in_dci == 0) {
        return;
    }

    a->acl_receiving = true;
    (void)ring_push(&a->in, (uint32_t)a->acl_in_bus,
                    (uint32_t)(a->acl_in_bus >> 32), BT_ACL_READ,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(c->doorbells + 4u * slot, a->in_dci);
}

static bool is_bt_acl(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
        && slot <= DEVICES_MAX && c->bt[slot].on && c->bt[slot].acl_receiving
        && TRB_ENDPOINT_OF(event[3]) == c->bt[slot].in_dci;
}

/*
 * **ACL data from the adapter**, put back into packets, each whole one into
 * the ring with the stack told; and the next read out. A read that failed is
 * started again by `recover_bt_acl`, up to BT_ACL_TRIES times in a row: an
 * Intel adapter fails one as it restarts into its firmware.
 */
static void take_bt_acl(struct controller *c, const uint32_t *event)
{
    struct say_line line;
    struct btadapter *a;
    unsigned slot, got, off = 0;
    uint32_t code, left;
    bool any = false;

    if (!is_bt_acl(c, event)) {
        return;
    }

    slot = TRB_SLOT_OF(event[3]);
    a = &c->bt[slot];
    a->acl_receiving = false;
    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, a->port);
        say_text(&line, ": a Bluetooth ACL read failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        a->acl_recover = ++a->acl_failures <= BT_ACL_TRIES;
        say_text(&line, a->acl_recover ? "); it is started again"
                 : "); no data is read from it until it is plugged in again");
        say_send(console, &line);
        return;
    }

    a->acl_failures = 0;
    got = left < BT_ACL_READ ? BT_ACL_READ - left : 0u;

    /* In Intel's bootloader the bulk IN carries events, as the interrupt
     * IN does (`btusb_recv_bulk_intel`): there is no link to carry data. */
    while (hci_bootloader && off < got) {
        unsigned used;

        if (hci_assemble(&a->boot_events, a->acl_in_data + off, got - off,
                         &used)
            && hci_on == c && hci_slot == slot && !hci_simulated
            && hci_up(HCI_PACKET_EVENT, a->boot_events.bytes,
                      a->boot_events.have)) {
            a->events_up++;
            any = true;
        }
        off += used;
    }

    while (off < got) {
        unsigned used;
        int r = hci_usb_acl_take(&a->acl, a->acl_in_data + off, got - off,
                                 &used);

        if (r == HCI_USB_ACL_WHOLE && hci_on == c && hci_slot == slot
            && !hci_simulated
            && hci_up(HCI_PACKET_ACL, a->acl.bytes, a->acl.have)) {
            a->acl_up++;
            any = true;
        }
        off += used;
    }

    if (any) {
        hci_pulse(HCI_PULSE_MORE);
    }

    bt_acl_ask(c, slot);
}

/*
 * Starts a failed bulk IN again, from the main loop, since it sends commands
 * to the controller. An adapter still in its bootloader is left until the
 * firmware runs.
 */
static void recover_bt_acl(struct controller *c, struct say_line *line)
{
    unsigned slot;

    for (slot = 1; slot <= DEVICES_MAX; slot++) {
        struct btadapter *a = &c->bt[slot];
        const char *failed;

        if (!a->on || !a->acl_recover || hci_bootloader) {
            continue;
        }

        a->acl_recover = false;
        failed = reset_pipe(c, &a->dev, &a->in, a->in_dci,
                            (uint8_t)(0x80u | a->in_dci / 2u),
                            "Bluetooth bulk IN");

        if (failed != NULL) {
            say_failure(c, a->port, failed, "; no data is read from it", line);
            continue;
        }

        bt_acl_ask(c, slot);
    }
}

/* One ACL packet out on the bulk OUT; false when it did not go. */
static bool bt_acl_send(struct controller *c, unsigned slot,
                        const uint8_t *packet, unsigned length)
{
    struct btadapter *a = &c->bt[slot];
    unsigned moved = 0;

    if (!a->on || a->out_dci == 0 || length == 0 || length > BT_ACL_BYTES) {
        return false;
    }

    memcpy(a->acl_out_data, packet, length);

    if (!bulk(c, slot, a->out_dci, &a->out, a->acl_out_bus, length, &moved,
              ANSWER_MS) || moved != length) {
        a->acl_failed++;
        return false;
    }

    a->acl_sent++;
    return true;
}

static bool is_bt(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && slot != 0
        && slot <= DEVICES_MAX && c->bt[slot].on && c->bt[slot].receiving
        && TRB_ENDPOINT_OF(event[3]) == c->bt[slot].event_dci;
}

/*
 * **A piece of an event**, put together with the pieces before it; a whole
 * event into the ring, and the stack told. An interrupt read is one packet
 * at most, and the end of one event and the start of the next can share
 * it, so whatever is left after a whole event is the next one's start.
 */
static void take_bt(struct controller *c, const uint32_t *event)
{
    struct say_line line;
    struct btadapter *a;
    unsigned slot, got, off = 0;
    uint32_t code, left;
    bool any = false;

    if (is_bt_acl(c, event)) {
        take_bt_acl(c, event);
        return;
    }

    if (!is_bt(c, event)) {
        return;
    }

    slot = TRB_SLOT_OF(event[3]);
    a = &c->bt[slot];
    a->receiving = false;
    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        about(&line, c);
        say_text(&line, " port ");
        say_dec(&line, a->port);
        say_text(&line, ": a Bluetooth event read failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); nothing is read from it until it is plugged in "
                        "again");
        say_send(console, &line);
        return;
    }

    got = left < a->event_packet ? a->event_packet - left : 0u;

    while (off < got) {
        unsigned used;

        if (hci_assemble(&a->assembler, a->event_data + off, got - off,
                         &used)) {
            /* Only the adapter the stack has: a second is read, and its
             * events go nowhere. */
            if (hci_on == c && hci_slot == slot && !hci_simulated
                && hci_up(HCI_PACKET_EVENT, a->assembler.bytes,
                          a->assembler.have)) {
                a->events_up++;
                any = true;
            }
        }
        off += used;
    }

    if (any) {
        hci_pulse(HCI_PULSE_MORE);
    }

    bt_ask(c, slot);
}

/* Everything the stack has put in `down`, sent. */
static void hci_down(void)
{
    uint32_t read, write;

    if (hci_ring == NULL) {
        return;
    }

    read = hci_ring->down_read;
    write = hci_ring_acquire(&hci_ring->down_write);

    while (read != write) {
        const uint8_t *packet = hci_ring_down(hci_ring, read);
        uint32_t length = hci_ring->down_length[read % HCI_RING_SLOTS];

        if (hci_ring_length_ok(length)) {
            if (hci_simulated) {
                btsim_take(&hci_sim, packet, length);
            } else if (hci_on != NULL && packet[0] == HCI_PACKET_COMMAND
                       && length >= 4u && hci_bootloader
                       && packet[1] == (uint8_t)INTEL_SECURE_SEND
                       && packet[2] == (uint8_t)(INTEL_SECURE_SEND >> 8)) {
                /* Intel Secure Send, in the bootloader, goes on the bulk
                 * OUT (`btusb_send_frame_intel`). */
                (void)bt_acl_send(hci_on, hci_slot, packet + 1, length - 1u);
            } else if (hci_on != NULL && packet[0] == HCI_PACKET_COMMAND
                       && length >= 4u) {
                struct btadapter *a = &hci_on->bt[hci_slot];

                (void)control_out(hci_on, &a->dev, HCI_COMMAND_REQUEST, 0, 0,
                                  packet + 1, (uint16_t)(length - 1u));
            } else if (hci_on != NULL && packet[0] == HCI_PACKET_ACL
                       && length > 1u + HCI_ACL_HEADER) {
                (void)bt_acl_send(hci_on, hci_slot, packet + 1, length - 1u);
            } else if (packet[0] == HCI_PACKET_ACL) {
                hci_acl_dropped++;
            }
        }

        read++;
        hci_ring_publish(&hci_ring->down_read, read);
    }

    if (hci_simulated) {
        hci_sim_up();
    }
}

/* What the stack is told of the adapter there is now. */
static void hci_about(struct hci_reply *rep)
{
    rep->generation = hci_generation;

    if (hci_simulated) {
        rep->present = 1;
        rep->bus = HCI_BUS_SIMULATED;

        if (hci_intel_sim) {
            rep->vendor = 0x8087u;      /* Intel, the AX201's Bluetooth */
            rep->product = 0x0026u;
        }
    } else if (hci_on != NULL) {
        rep->present = 1;
        rep->bus = HCI_BUS_USB;
        rep->port = (uint16_t)hci_on->bt[hci_slot].port;
        rep->vendor = hci_on->vendor[hci_slot];
        rep->product = hci_on->product[hci_slot];
    }
}

static void hci_answer(const struct message *msg, uint64_t sender, long cap)
{
    struct hci_request req;
    struct hci_reply rep;
    struct message out;

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    }

    switch (msg->length >= sizeof(req) ? req.op : 0u) {
    case HCI_OP_ATTACH: {
        long at;

        /*
         * One stack - but a stack that has ended attaches no more, and the
         * one init started in its place (`bluetooth.md` B7) is given the
         * adapter: the old ring let go and the new one taken, as e1000
         * does for the network stack.
         */
        if (hci_ring != NULL) {
            if (!kosmos_process_ended(hci_attacher)) {
                rep.error = HCI_ERR_TAKEN;
                break;
            }

            if (kosmos_share_unmap((unsigned long)(uintptr_t)hci_ring,
                                   (HCI_RING_REGION + 4095u) / 4096u) == 0
                && hci_ring_cap >= 0) {
                (void)kosmos_cap_drop(hci_ring_cap);
            }

            hci_ring = NULL;
            hci_ring_cap = -1;
        }

        /* A new stack says for itself whether the chip is in its
         * bootloader. */
        hci_bootloader = false;

        at = cap < 0 ? -1 : kosmos_mem_map(cap);

        if (at < 0 || !hci_ring_valid((struct hci_ring *)(uintptr_t)at)) {
            rep.error = HCI_ERR_NO_RING;
            break;
        }

        hci_ring = (struct hci_ring *)(uintptr_t)at;
        hci_ring_cap = cap;

        {
            struct sender_info who;

            hci_attacher = kosmos_sender(&who) == 0 ? who.id : 0;
        }
        hci_about(&rep);

        /* Nothing said: the stack says what came of it, and a machine
         * with no controller hears nothing from this driver. */
        break;
    }

    case HCI_OP_SEND:
        if (hci_ring == NULL) {
            rep.error = HCI_ERR_NO_RING;
            break;
        }
        hci_down();
        hci_about(&rep);
        break;

    case HCI_OP_ABOUT:
        hci_about(&rep);
        break;

    case HCI_OP_BOOTLOADER:
        if (hci_ring == NULL) {
            rep.error = HCI_ERR_NO_RING;
            break;
        }
        hci_bootloader = req.value != 0;
        if (hci_simulated) {
            btsim_intel_transport(&hci_sim, hci_bootloader);
        }
        hci_about(&rep);
        break;

    default:
        rep.error = HCI_ERR_BAD_OP;
        break;
    }

    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

/* `simulated-slow`: its keyboard types the digits HCI_SLOW_MS after it was
 * shown them, as a person would. */
static void hci_slow_typing(void)
{
    uint64_t now = kosmos_ticks();

    if (!hci_sim.k380.waiting) {
        hci_type_at = 0;
    } else if (hci_type_at == 0) {
        hci_type_at = now + (uint64_t)HCI_SLOW_MS * counter_hz / 1000u;
    } else if (now >= hci_type_at) {
        btsim_type(&hci_sim);
        hci_sim_up();
    }
}

/* Whatever the stack has asked for since the last look, answered. */
static void serve_hci(void)
{
    struct message msg;
    uint64_t sender = 0;

    if (hci_simulated) {
        hci_slow_typing();
    }

    while (hci_endpoint >= 0
           && kosmos_receive(hci_endpoint, &msg, &sender, 1, 0) == 0) {
        long cap = msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1;

        hci_answer(&msg, sender, cap);

        if (cap >= 0 && cap != hci_ring_cap) {
            (void)kosmos_cap_drop(cap);         /* a share not taken */
        }
    }
}

/* An endpoint's context, for a bulk endpoint or an interrupt IN (6.2.3). */
static void bt_endpoint(struct controller *c, struct device *d, unsigned dci,
                        unsigned type, unsigned packet, unsigned interval,
                        const struct ring *r)
{
    uint32_t *ep = context(c, d->input, dci + 1u);

    memset(ep, 0, c->context);
    ep[0] = type == 7u ? interval_for(d->speed, interval) << 16 : 0u;
    ep[1] = ((uint32_t)packet << 16) | (type << 3) | (3u << 1);
    ep[2] = (uint32_t)r->bus | 1u;
    ep[3] = (uint32_t)(r->bus >> 32);
    ep[4] = type == 7u ? ((uint32_t)packet << 16) | packet : packet;
}

/*
 * **The adapter made ready**, in the order an adapter of any class is
 * (4.3.5): its endpoints' contexts, Configure Endpoint, SET_CONFIGURATION;
 * then the first event read, and the stack told it is there.
 */
static void use_bluetooth(struct controller *c, struct device *d,
                          const struct usb_bluetooth *info,
                          struct say_line *line)
{
    struct btadapter *a = &c->bt[d->slot];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    uint32_t done[4];
    uint32_t *icc, *slot;
    unsigned last;
    bool ours;

    memset(a, 0, sizeof(*a));

    /* An event read and both ACL buffers share one page: an interrupt
     * endpoint is 16 or 64 bytes on every adapter seen, and one larger
     * than its share is said and left alone. */
    if (info->event_packet > BT_EVENT_BYTES) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": a Bluetooth adapter whose event endpoint is ");
        say_dec(line, info->event_packet);
        say_text(line, " bytes, more than this driver reads; not driven");
        say_send(console, line);
        return;
    }

    a->dev = *d;
    d = &a->dev;                        /* the kept device, from here on */
    a->port = d->port;

    a->event_dci = 2u * info->event_endpoint + 1u;
    a->in_dci = 2u * info->acl_in + 1u;
    a->out_dci = 2u * info->acl_out;
    a->event_packet = info->event_packet;
    last = a->event_dci;
    if (a->in_dci > last) last = a->in_dci;
    if (a->out_dci > last) last = a->out_dci;

    ring_start(&a->events,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_BT_EVENTS) * PAGE),
               c->bus + (page + DEVICE_PAGE_BT_EVENTS) * PAGE);
    ring_start(&a->out,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_BT_OUT) * PAGE),
               c->bus + (page + DEVICE_PAGE_BT_OUT) * PAGE);
    ring_start(&a->in,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_BT_IN) * PAGE),
               c->bus + (page + DEVICE_PAGE_BT_IN) * PAGE);
    a->event_data = (uint8_t *)(c->mem + (page + DEVICE_PAGE_BT_EVENT) * PAGE);
    a->event_bus = c->bus + (page + DEVICE_PAGE_BT_EVENT) * PAGE;
    a->acl_in_data = a->event_data + BT_ACL_IN_AT;
    a->acl_in_bus = a->event_bus + BT_ACL_IN_AT;
    a->acl_out_data = a->event_data + BT_ACL_OUT_AT;
    a->acl_out_bus = a->event_bus + BT_ACL_OUT_AT;

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    icc[0] = 0;
    icc[1] = 1u | (1u << a->event_dci) | (1u << a->in_dci)
           | (1u << a->out_dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (last << 27);

    bt_endpoint(c, d, a->event_dci, 7u, info->event_packet,
                info->event_interval, &a->events);
    bt_endpoint(c, d, a->in_dci, EP_TYPE_BULK_IN, info->acl_in_packet, 0,
                &a->in);
    bt_endpoint(c, d, a->out_dci, EP_TYPE_BULK_OUT, info->acl_out_packet, 0,
                &a->out);

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Configure Endpoint",
                    "; the Bluetooth adapter is not driven", line);
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, info->configuration, 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; the Bluetooth adapter is not driven", line);
        return;
    }

    a->on = true;
    ours = hci_on == NULL && !hci_simulated;

    if (ours) {
        hci_on = c;
        hci_slot = d->slot;
        a->generation = ++hci_generation;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": a Bluetooth adapter, events on ");
    say_dec(line, info->event_endpoint);
    say_text(line, " and ACL on ");
    say_dec(line, info->acl_in);
    say_text(line, " and ");
    say_dec(line, info->acl_out);
    say_text(line, ours ? "; the host stack is told"
                        : hci_simulated ? "; left alone, the simulated one is in use"
                                        : "; left alone, another is in use");
    say_send(console, line);

    bt_ask(c, d->slot);
    bt_acl_ask(c, d->slot);

    if (ours) {
        hci_pulse(HCI_PULSE_ADAPTER);
    }
}

static void bluetooth_gone(struct controller *c, unsigned slot,
                           struct say_line *line)
{
    struct btadapter *a = &c->bt[slot];

    if (!a->on) {
        return;
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, a->port);
    say_text(line, ": the Bluetooth adapter gone, after ");
    say_dec(line, a->events_up);
    say_text(line, a->events_up == 1 ? " event" : " events");
    say_text(line, ", ");
    say_dec(line, a->acl_up);
    say_text(line, " ACL packets in and ");
    say_dec(line, a->acl_sent);
    say_text(line, " out");
    if (a->acl_failed != 0 || a->acl.lost != 0) {
        say_text(line, " (");
        say_dec(line, a->acl_failed);
        say_text(line, " sends failed, ");
        say_dec(line, a->acl.lost);
        say_text(line, " reads lost)");
    }
    say_send(console, line);

    if (hci_on == c && hci_slot == slot) {
        hci_pulse(HCI_PULSE_GONE);
        hci_on = NULL;
        hci_slot = 0;
        hci_bootloader = false;
    }

    memset(a, 0, sizeof(*a));
}

/*
 * **Packets out**, on the device's bulk OUT: as many as fit in the page
 * they go from. Synchronous, as an adapter's frame is: `wait_serving` goes
 * on reading everything else while it waits.
 */
static bool midi_usb_send(struct controller *c, unsigned slot,
                          const uint8_t (*packets)[4], unsigned n)
{
    struct usbmidi *m = &c->midi[slot];
    unsigned moved = 0;

    if (!m->on || m->out_dci == 0 || n == 0 || n * 4u > PAGE) {
        return false;
    }

    memcpy(m->out_data, packets, n * 4u);

    if (!bulk(c, slot, m->out_dci, &m->out, m->out_bus, n * 4u, &moved,
              ANSWER_MS) || moved != n * 4u) {
        return false;
    }

    m->sent += n;
    return true;
}

/* ---------------------------------------------------------------- a camera */

/*
 * **A USB Video Class camera** (`usb.md` §11, `roadmap.md` 6d): the stream
 * negotiated with it, an isochronous IN endpoint kept full of transfers, and
 * each transfer's payload put back into frames by `uvc_decode.c`.
 *
 * **Isochronous is the first of its kind in this driver.** A mouse, a stick
 * and an adapter are interrupt and bulk: a transfer is asked for, and comes
 * when the device has something. An isochronous endpoint is a slot on the
 * bus every interval whether or not anybody asked - 125 us at high speed -
 * and a slot with no transfer waiting in it is a picture's worth of bytes
 * lost. So `CAMERA_TDS` of them are kept on the ring, each one interval's
 * worth, and each is queued again the moment it comes back.
 *
 * **One event each, one interrupt in eight** (`TRB_BEI`, 4.17.5). A payload's
 * length is only known from its Transfer Event, so every TD asks for one;
 * but eight thousand interrupts a second would be the whole of this process,
 * so seven in eight are blocked and the events wait on the ring for the
 * eighth. A millisecond between looks; the event ring's 256 are 32 of them.
 */
/*
 * **QEMU's xHCI, and the one quirk in this driver.** A TD with Start Isoch
 * ASAP (6.4.1.3) is what a real controller is given, and what Linux gives
 * one unless it has CFC. QEMU schedules each such TD one interval after the
 * last, and when it has fallen behind - its timer fires about once a
 * millisecond on the Mac - it jumps to the present and serves one
 * (`xhci_calc_iso_kick`, hcd-xhci.c, 11.1.1). So a high-speed camera got
 * about 2,000 of its 8,000 intervals a second, and on 24 September the
 * C920 made no whole frame: QEMU's USB host holds 16 ms of the camera and
 * drops what the guest does not take in time.
 *
 * A TD with a Frame ID it serves the moment that frame has come, as many as
 * are due in one pass. So on QEMU's controller (1b36:000d - its PCI vendor
 * is QEMU's, and nothing real has it) each TD is given a microframe: seven
 * eighths of an interval after the last, so that the schedule runs an
 * eighth faster than the camera and a backlog drains. Every other
 * controller is given SIA.
 *
 * **And QEMU reads a Frame ID in the window it is in when it first looks.**
 * Eleven bits of frame wrap every 2.048 s, and QEMU puts the TD in the
 * current window (`mfindex & ~0x3fff`) - so a frame just before the wrap,
 * first looked at just after it, reads as almost two seconds ahead, and
 * the endpoint waits for it. So did everything behind it: on 24 September
 * the C920 streamed for half a minute and then stopped at 30 intervals a
 * second, every TD still coming back with bytes. Two rules keep QEMU away
 * from it:
 *
 *   - the schedule may lag the present by up to `CAMERA_BEHIND` - which is
 *     how a backlog is caught up, a burst of TDs all due at once - but the
 *     frame QEMU is handed is never one that has passed;
 *   - none is handed a frame in the last `CAMERA_WRAP_GUARD` before the
 *     wrap: those wait for the first frame after it, which QEMU reads the
 *     same on either side. A TD QEMU looks at later than that - its timer
 *     that late - would still be misread, and `camera_report` says so.
 */
#define XHCI_QEMU_ID        0x1b36000du
#define CAMERA_BEHIND       256u        /* microframes: QEMU's USB host holds 32 ms */
#define CAMERA_WRAP_GUARD   128u        /* microframes: 16 ms */
#define CAMERA_LATE         0x100u      /* past this QEMU reads a frame as ahead */
#define TRB_FRAME_ID(f)     (((uint32_t)(f) & 0x7FFu) << 20)
#define RT_MFINDEX          0x00u       /* 5.5.1: microframes, 14 bits */

#define CAMERAS_MAX         2u
#define CAMERA_TDS          64u         /* 8 ms of intervals in flight */
#define CAMERA_BELL_EVERY   8u          /* an interrupt a millisecond */
#define CAMERA_SAY_SECONDS  5u

/*
 * Its requests (UVC 1.1 4.2.1, A.8, A.9.8): SET_CUR and GET_CUR, class
 * requests to an interface, the control selector in wValue's high byte -
 * VS_PROBE_CONTROL 1 and VS_COMMIT_CONTROL 2 - and the interface in wIndex.
 */
#define UVC_SET_CUR         (0x21u | (0x01u << 8))
#define UVC_GET_CUR         (0xA1u | (0x81u << 8))
#define UVC_PROBE           0x0100u
#define UVC_COMMIT          0x0200u

/* The Isoch TRB and its fields (6.4.1.3), and the endpoint's type (6.2.3). */
#define TRB_ISOCH           5u
#define TRB_BEI             (1u << 9)
#define TRB_SIA             (1u << 31)
#define TRB_TBC(n)          ((uint32_t)(n) << 7)
#define TRB_TLBPC(n)        ((uint32_t)(n) << 16)
#define EP_TYPE_ISOCH_IN    5u

/* Completion codes an isochronous endpoint gives (6.4.5). */
#define CC_RING_UNDERRUN    14u
#define CC_RING_OVERRUN     15u
#define CC_MISSED_SERVICE   23u
#define CC_STOPPED          26u         /* ...and 27, 28: stopped mid-TD */

struct camera {
    bool          used;
    bool          streaming;
    bool          stopping;             /* no TD goes back on the ring */
    struct controller *c;
    unsigned      slot;
    struct device dev;
    struct uvc_camera info;

    /* What is streaming: its size, the camera's answer, and the setting. */
    int           size;                 /* index in `info.frames` */
    struct uvc_probe agreed;
    unsigned      alt;                  /* index in `info.alts` */
    unsigned      dci;
    uint32_t      td_bytes;             /* one TD: the setting's bytes */
    unsigned      uframes;              /* microframes an interval */

    /* By Frame ID (QEMU): the controller's microframe, counted on past its
     * 14 bits, and where the next TD goes - in eighths of a microframe. */
    uint32_t      mfindex;
    uint32_t      sched8;

    struct ring   ring;
    unsigned char td_of[RING_TRBS];     /* which buffer each place points at */
    uint32_t      at_of[RING_TRBS];     /* and the microframe it was given */
    unsigned      oldest;               /* the place of the oldest TD out */
    unsigned      queued;               /* TDs put on the ring, ever */
    bool          bell;                 /* queued since the doorbell */

    long          tds_cap;              /* CAMERA_TDS buffers, contiguous */
    uintptr_t     tds;
    uint64_t      tds_bus;
    unsigned long tds_pages;

    long          frame_cap;            /* where a frame is put together */
    uintptr_t     frame;
    unsigned long frame_pages;
    struct uvc_assembly as;

    /* Counted, and said every CAMERA_SAY_SECONDS while it streams. */
    unsigned long intervals, missed, errors, overruns;
    unsigned long frames, said_frames, said_dropped, said_missed;
    unsigned long said_at;

    /*
     * **What the intervals carried**, frames or not. The C920's first run
     * with root streamed for three seconds at a time and made no frames,
     * and the driver said only that - its line came with a frame, and there
     * were none. So these are counted from the first interval and said
     * every CAMERA_SAY_SECONDS and when it stops, whatever arrived.
     */
    unsigned long carried;              /* intervals with any bytes */
    unsigned long bytes;
    unsigned long header_only;          /* a payload header and nothing */
    unsigned long eofs, fid_changes, flagged, not_payloads;
    int           last_fid;

    /* TDs whose Transfer Event never came, and were put back (take_video). */
    unsigned long lost;

    /* By Frame ID: how late the latest TD back was, in microframes, since
     * the last report - past CAMERA_LATE, QEMU misread its frame. */
    uint32_t      latest;
};

static struct camera cameras[CAMERAS_MAX];

static struct camera *camera_on(const struct controller *c, unsigned slot)
{
    unsigned i;

    for (i = 0; i < CAMERAS_MAX; i++) {
        if (cameras[i].used && cameras[i].c == c && cameras[i].slot == slot) {
            return &cameras[i];
        }
    }

    return NULL;
}

/* Whether an event is a TD coming back off a streaming camera. */
static bool is_video(const struct controller *c, const uint32_t *event)
{
    struct camera *k;

    if (TRB_TYPE_OF(event[3]) != TRB_TRANSFER) {
        return false;
    }

    k = camera_on(c, TRB_SLOT_OF(event[3]));

    return k != NULL && k->streaming
           && TRB_ENDPOINT_OF(event[3]) == k->dci;
}

/*
 * A region the controller can reach, `pages` long and contiguous when it has
 * to be, mapped here - the three calls a stick's buffer is made with, and
 * refused whole if any of them is.
 */
static bool camera_region(const struct controller *c, unsigned long pages,
                          bool contiguous, long *cap, uintptr_t *at,
                          uint64_t *bus)
{
    long region = contiguous ? kosmos_mem_create_flags(pages, MEM_CONTIGUOUS)
                             : kosmos_mem_create(pages);
    long mapped = region < 0 ? region : kosmos_mem_map(region);
    long phys = (mapped < 0 || !contiguous) ? 1 : kosmos_mem_phys(region);

    if (region >= 0 && (mapped < 0 || phys <= 0
                        || (contiguous && !c->ac64
                            && (uint64_t)phys + (uint64_t)pages * PAGE
                               > 0x100000000ull))) {
        if (mapped >= 0) {
            (void)kosmos_share_unmap((unsigned long)mapped, pages);
        }

        (void)kosmos_cap_drop(region);
        return false;
    }

    if (region < 0) {
        return false;
    }

    *cap = region;
    *at = (uintptr_t)mapped;

    if (bus != NULL) {
        *bus = (uint64_t)phys;
    }

    return true;
}

static void camera_release(struct camera *k)
{
    if (k->tds != 0) {
        (void)kosmos_share_unmap((unsigned long)k->tds, k->tds_pages);
        (void)kosmos_cap_drop(k->tds_cap);
        k->tds = 0;
    }

    if (k->frame != 0) {
        (void)kosmos_share_unmap((unsigned long)k->frame, k->frame_pages);
        (void)kosmos_cap_drop(k->frame_cap);
        k->frame = 0;
    }
}

/*
 * One TD onto the ring: an interval's worth into buffer `which` (4.11.2.5,
 * 6.4.1.3). Start Isoch ASAP, so each is scheduled after the last rather
 * than at a frame number; an event for every one, and an interrupt for one
 * in CAMERA_BELL_EVERY.
 *
 * **The bursts, at high speed** (4.14.1): a high-bandwidth endpoint moves up
 * to three packets an interval, and the context's Max Burst says how many
 * more than one. So a TD is ceil(bytes / packet) packets, in bursts of
 * `extra + 1`: TBC is the bursts less one, and TLBPC the packets in the last
 * less one. For the C920's setting 11, three packets of 1024 in one burst.
 */
/* The controller's microframe now, unwrapped: MFINDEX is 14 bits, 2 s. */
static uint32_t camera_now(struct camera *k)
{
    uint32_t m = mmio_read32(k->c->rt + RT_MFINDEX) & 0x3FFFu;

    k->mfindex += (m - k->mfindex) & 0x3FFFu;
    return k->mfindex;
}

/* The place after `place` on a transfer ring: the last is the Link. */
static unsigned ring_next(unsigned place)
{
    return place + 1u == RING_TRBS - 1u ? 0u : place + 1u;
}

static void camera_queue(struct camera *k, unsigned which)
{
    const struct uvc_alt *a = &k->info.alts[k->alt];
    unsigned packet = a->packet != 0 ? a->packet : 1u;
    unsigned packets = (k->td_bytes + packet - 1u) / packet;
    unsigned burst = a->extra + 1u;
    unsigned bursts = (packets + burst - 1u) / burst;
    uint64_t at = k->tds_bus + (uint64_t)which * k->td_bytes;
    uint32_t w3;

    if (packets == 0) {
        packets = 1;
        bursts = 1;
    }

    w3 = TRB_TYPE(TRB_ISOCH) | TRB_ISP | TRB_IOC
       | TRB_TBC(bursts - 1u) | TRB_TLBPC((packets - 1u) % burst);

    if (k->c->frame_ids) {
        uint32_t now = camera_now(k), at;

        k->sched8 += k->uframes * 7u;
        at = k->sched8 >> 3;

        if ((int32_t)(now - at) > (int32_t)CAMERA_BEHIND) {
            at = now - CAMERA_BEHIND;
            k->sched8 = at << 3;
        }

        /* Handed to QEMU: never a frame that has passed, never one just
         * before the wrap (above). The schedule itself may lag. */
        if ((int32_t)(at - now) < 0) {
            at = now;
        }

        if ((at & 0x3FFFu) >= 0x4000u - CAMERA_WRAP_GUARD) {
            at = (at | 0x3FFFu) + 1u;
        }

        k->at_of[k->ring.enqueue] = at;
        w3 |= TRB_FRAME_ID(at >> 3);
    } else {
        w3 |= TRB_SIA;
    }

    if (k->queued % CAMERA_BELL_EVERY != CAMERA_BELL_EVERY - 1u) {
        w3 |= TRB_BEI;
    }

    k->td_of[k->ring.enqueue] = (unsigned char)which;
    (void)ring_push(&k->ring, (uint32_t)at, (uint32_t)(at >> 32),
                    k->td_bytes, w3);
    k->queued++;
    k->bell = true;
}

/* The doorbells owed after a pass over the event ring: one each, not one a
 * TD - an MMIO write is what QEMU pays for most. */
static void camera_bells(const struct controller *c)
{
    unsigned i;

    for (i = 0; i < CAMERAS_MAX; i++) {
        struct camera *k = &cameras[i];

        if (k->used && k->c == c && k->streaming && k->bell) {
            k->bell = false;
            mmio_write32(c->doorbells + 4u * k->slot, k->dci);
        }
    }
}

static void stream_frame(struct camera *k, uint32_t length);

static void say_camera_size(struct say_line *line, const struct uvc_frame *f)
{
    say_text(line, f->pixels == UVC_PIXELS_YUY2 ? "YUY2 "
                 : f->pixels == UVC_PIXELS_MJPEG ? "MJPEG " : "? ");
    say_dec(line, f->width);
    say_text(line, "x");
    say_dec(line, f->height);
}

/*
 * A whole frame: counted, and handed to whoever opened the camera.
 */
static void camera_frame(struct camera *k)
{
    k->frames++;
    stream_frame(k, k->as.length);
}

/* What the intervals carried, a line of its own - with the periodic line
 * and the last one, which together would not fit in SAY_LINE_MAX. */
static void say_carried(struct say_line *line, const struct camera *k)
{
    about(line, k->c);
    say_text(line, " camera: ");
    say_dec(line, k->carried);
    say_text(line, " carried bytes (");
    say_dec(line, k->bytes / 1024u);
    say_text(line, " KB), ");
    say_dec(line, k->header_only);
    say_text(line, " only a header, ");
    say_dec(line, k->not_payloads);
    say_text(line, " not a payload; ");
    say_dec(line, k->eofs);
    say_text(line, " EOF, ");
    say_dec(line, k->fid_changes);
    say_text(line, " FID changes, ");
    say_dec(line, k->flagged);
    say_text(line, " flagged ERR");
    say_send(console, line);
}

/*
 * Every CAMERA_SAY_SECONDS, from every interval and not only from a frame:
 * how many frames, how many dropped, how many intervals the controller could
 * not serve, and what they carried - which is what a live test is read by.
 */
static void camera_report(struct camera *k)
{
    unsigned long now = kosmos_ticks();
    unsigned long span = counter_hz * CAMERA_SAY_SECONDS;
    struct say_line line;

    if (now - k->said_at < span) {
        return;
    }

    about(&line, k->c);
    say_text(&line, " camera: ");
    say_dec(&line, k->frames - k->said_frames);
    say_text(&line, " frames in ");
    say_dec(&line, CAMERA_SAY_SECONDS);
    say_text(&line, " s, ");
    say_dec(&line, k->as.dropped - k->said_dropped);
    say_text(&line, " dropped, ");
    say_dec(&line, k->missed - k->said_missed);
    say_text(&line, " intervals missed; ");
    say_dec(&line, k->intervals);
    say_text(&line, " intervals, ");
    say_dec(&line, k->errors);
    say_text(&line, " in error, ");
    say_dec(&line, k->overruns);
    say_text(&line, " overruns, ");
    say_dec(&line, k->lost);
    say_text(&line, " events lost so far");
    say_send(console, &line);
    say_carried(&line, k);

    if (k->latest > CAMERA_LATE) {
        about(&line, k->c);
        say_text(&line, " camera: a TD came back ");
        say_dec(&line, k->latest);
        say_text(&line, " microframes after its frame - QEMU read it as ahead");
        say_send(console, &line);
    }

    k->latest = 0;

    k->said_at = now;
    k->said_frames = k->frames;
    k->said_dropped = k->as.dropped;
    k->said_missed = k->missed;
}

/*
 * **A TD back.** Its place on the ring says which buffer it was; its event
 * says how much of the interval came - the payload, header and all - which
 * goes to `uvc_payload` to be put into the frame. Then the same buffer goes
 * straight back on the ring for a later interval.
 *
 * A missed interval (the controller could not serve it) carries nothing and
 * is counted; an error loses a payload, so the frame it was part of is
 * broken. An overrun has no TD: the ring ran dry, and the queueing below is
 * what refills it.
 */
static void take_video(struct controller *c, const uint32_t *event)
{
    struct camera *k;
    uint64_t at;
    uint32_t code, left, got;
    unsigned place, which;
    const uint8_t *payload;

    if (!is_video(c, event)) {
        return;
    }

    k = camera_on(c, TRB_SLOT_OF(event[3]));
    code = TRB_CODE_OF(event[2]);
    at = ((uint64_t)event[1] << 32) | event[0];

    if (code == CC_RING_OVERRUN || code == CC_RING_UNDERRUN) {
        k->overruns++;
        return;
    }

    /* The endpoint stopped with this TD in hand (4.6.9): not an error, and
     * not a TD to put back - the stream is ending. */
    if (code >= CC_STOPPED && code <= CC_STOPPED + 2u) {
        return;
    }

    if (at < k->ring.bus || at >= k->ring.bus + (uint64_t)RING_TRBS * 16u
        || (at - k->ring.bus) % 16u != 0) {
        k->errors++;
        return;
    }

    place = (unsigned)((at - k->ring.bus) / 16u);

    /*
     * **Every TD before this one is done too, event or no event.** An
     * isochronous endpoint completes its TDs in order, and a controller
     * whose event ring is full drops the events it cannot write - QEMU
     * does exactly that (`xhci_event`, "drop event"). A TD whose event was
     * dropped was never put back on the ring, so each such loss took one
     * away for good: on 24 September the C920 froze for a few seconds at a
     * time and then for good, at the 50 ms watch's 21 intervals a second,
     * with one or two TDs left of 64. So they are put back here, as the
     * next event passes them, and their payloads - unknown - break the
     * frame they were part of.
     *
     * A place further on than there are TDs out is not one of ours - taken
     * already, or never queued - and is counted rather than walked to.
     */
    if ((place + (RING_TRBS - 1u) - k->oldest) % (RING_TRBS - 1u)
        >= CAMERA_TDS) {
        k->errors++;
        return;
    }

    while (k->oldest != place) {
        k->lost++;

        if (k->as.length > 0) {
            k->as.broken = true;
        }

        if (!k->stopping) {
            camera_queue(k, k->td_of[k->oldest]);
        }

        k->oldest = ring_next(k->oldest);
    }

    k->oldest = ring_next(place);
    which = k->td_of[place];
    k->intervals++;

    if (k->c->frame_ids) {
        uint32_t late = camera_now(k) - k->at_of[place];

        if ((int32_t)late > (int32_t)k->latest) {
            k->latest = late;
        }
    }

    if (code == CC_SUCCESS || code == CC_SHORT_PACKET) {
        left = TRB_LEFT_OF(event[2]);
        got = left < k->td_bytes ? k->td_bytes - left : 0;
        payload = (const uint8_t *)(k->tds + (uintptr_t)which * k->td_bytes);

        k->bytes += got;
        k->carried += got > 0 ? 1u : 0u;

        if (got >= 2 && payload[0] >= 2 && payload[0] <= got) {
            k->header_only += got == payload[0] ? 1u : 0u;
            k->eofs += (payload[1] & 2u) ? 1u : 0u;
            k->flagged += (payload[1] & 0x40u) ? 1u : 0u;

            if (k->last_fid >= 0 && (int)(payload[1] & 1u) != k->last_fid) {
                k->fid_changes++;
            }

            k->last_fid = payload[1] & 1;
        } else if (got > 0) {
            k->not_payloads++;
        }

        for (;;) {
            enum uvc_step step = uvc_payload(&k->as, payload, got);

            if (step == UVC_WHOLE) {
                camera_frame(k);
                uvc_next(&k->as);
                break;
            }

            if (step == UVC_BEFORE) {
                camera_frame(k);
                uvc_next(&k->as);
                continue;               /* the same payload begins the next */
            }

            break;
        }
    } else if (code == CC_MISSED_SERVICE) {
        k->missed++;
    } else {
        k->errors++;

        if (k->as.length > 0) {
            k->as.broken = true;
        }
    }

    if (!k->stopping) {
        camera_queue(k, which);
    }

    camera_report(k);
}

/*
 * **A control transfer that writes** (4.11.2.2): Setup with its Transfer
 * Type an OUT data stage (Table 6-26), an OUT Data stage from the device's
 * buffer, and a Status stage that is IN, the other way from the data
 * (Table 4-7). What the probe and commit are sent with.
 */
static bool control_out(struct controller *c, struct device *d,
                        uint32_t request, uint16_t value, uint16_t index,
                        const uint8_t *bytes, uint16_t length)
{
    uint64_t status;

    memcpy(d->buffer, bytes, length);

    (void)ring_push(&d->ep0, request | ((uint32_t)value << 16),
                    index | ((uint32_t)length << 16), 8u,
                    TRB_TYPE(TRB_SETUP) | TRB_IDT | (2u << 16));
    (void)ring_push(&d->ep0, (uint32_t)d->buffer_bus,
                    (uint32_t)(d->buffer_bus >> 32), length,
                    TRB_TYPE(TRB_DATA));
    status = ring_push(&d->ep0, 0, 0, 0,
                       TRB_TYPE(TRB_STATUS) | TRB_DIR_IN | TRB_IOC);

    return control_wait(c, d, status, ANSWER_MS);
}

/*
 * **The stream, agreed and started** (UVC 1.1 4.3.1.1, 2.4.3; xHCI 4.6.6):
 *
 *   1. PROBE: SET_CUR with the size, the format and its interval, and
 *      GET_CUR for what the camera will actually do - the largest frame, and
 *      the largest payload an interval, which decides the setting;
 *   2. COMMIT: SET_CUR with the camera's own answer;
 *   3. the setting that carries that payload, least of those that do;
 *   4. the controller first - Configure Endpoint with the isochronous
 *      endpoint's context - then SET_INTERFACE, the order 4.6.6.1 gives;
 *   5. somewhere for the TDs and somewhere for a frame, and the ring full.
 */
static bool camera_start(struct camera *k, int size, uint8_t *target,
                         uint32_t room, struct say_line *line)
{
    struct controller *c = k->c;
    struct device *d = &k->dev;
    const struct uvc_frame *f = &k->info.frames[size];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    struct uvc_probe want = { 0 }, got;
    uint8_t block[UVC_PROBE_MAX];
    unsigned length = uvc_probe_length(k->info.uvc);
    uint32_t done[4], *icc, *slot, *ep, esit, expect, capacity;
    const struct uvc_alt *a;
    int alt;
    unsigned i;

    want.hint = 1;                      /* keep the interval */
    want.format = f->format;
    want.frame = f->frame;
    want.interval = f->interval;
    uvc_encode_probe(&want, block, length);

    if (!control_out(c, d, UVC_SET_CUR, UVC_PROBE, k->info.streaming,
                     block, (uint16_t)length)) {
        say_failure(c, d->port, "the camera's PROBE (SET_CUR)",
                    "; it streams nothing", line);
        return false;
    }

    if (!control_in(c, d, UVC_GET_CUR, UVC_PROBE, k->info.streaming,
                    (uint16_t)length)
        || !uvc_decode_probe(d->buffer, length, &got)) {
        say_failure(c, d->port, "the camera's answer to PROBE (GET_CUR)",
                    "; it streams nothing", line);
        return false;
    }

    uvc_encode_probe(&got, block, length);

    if (!control_out(c, d, UVC_SET_CUR, UVC_COMMIT, k->info.streaming,
                     block, (uint16_t)length)) {
        say_failure(c, d->port, "the camera's COMMIT (SET_CUR)",
                    "; it streams nothing", line);
        return false;
    }

    alt = uvc_pick_alternate(&k->info, got.max_payload);

    if (alt < 0) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": camera: no isochronous setting carries its ");
        say_dec(line, got.max_payload);
        say_text(line, "-byte payload");
        say_text(line, k->info.bulk ? " - it streams on bulk, which this "
                                      "does not read yet" : "");
        say_send(console, line);
        return false;
    }

    k->size = size;
    k->agreed = got;
    k->alt = (unsigned)alt;
    a = &k->info.alts[alt];
    k->dci = 2u * a->endpoint + 1u;
    k->td_bytes = a->bytes;
    esit = a->bytes;

    /* A YUY2 frame is exactly width by height by two; MJPEG is as it comes. */
    expect = f->pixels == UVC_PIXELS_YUY2
           ? (uint32_t)f->width * f->height * 2u : 0u;
    capacity = got.max_frame > f->max_bytes ? got.max_frame : f->max_bytes;
    capacity = capacity > expect ? capacity : expect;

    k->tds_pages = ((unsigned long)CAMERA_TDS * k->td_bytes + PAGE - 1u)
                   / PAGE;
    k->frame_pages = target != NULL ? 0
                   : ((unsigned long)capacity + PAGE - 1u) / PAGE;

    /* Into the program's region when one opened it (8d); into a frame of
     * its own when it streams only to be counted. */
    if (capacity == 0
        || !camera_region(c, k->tds_pages, true, &k->tds_cap, &k->tds,
                          &k->tds_bus)
        || (target == NULL
            && !camera_region(c, k->frame_pages, false, &k->frame_cap,
                              &k->frame, NULL))) {
        camera_release(k);
        c->last_code = CC_SUCCESS;
        say_failure(c, d->port, "memory for the camera's stream",
                    " could not be had; it streams nothing", line);
        return false;
    }

    ring_start(&k->ring, (uint32_t *)(c->mem + (page + DEVICE_PAGE_RING) * PAGE),
               c->bus + (page + DEVICE_PAGE_RING) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    icc[0] = 0;
    icc[1] = 1u | (1u << k->dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | ((uint32_t)k->dci << 27);

    /*
     * The endpoint (6.2.3): its interval, and the high byte of its largest
     * payload an interval (Max ESIT Payload Hi, xHCI 1.1); its packet, the
     * extra transactions as Max Burst - which is what they are at high
     * speed (6.2.3.4) - its type, and no retries, which an isochronous
     * endpoint may not have; the ring; and the payload's low half and the
     * average TD, which are the same thing here.
     */
    ep = context(c, d->input, k->dci + 1u);
    memset(ep, 0, c->context);
    ep[0] = (interval_for(d->speed, a->interval) << 16)
          | ((esit >> 16) << 24);
    ep[1] = ((uint32_t)a->packet << 16) | ((uint32_t)a->extra << 8)
          | (EP_TYPE_ISOCH_IN << 3);
    ep[2] = (uint32_t)k->ring.bus | 1u;
    ep[3] = (uint32_t)(k->ring.bus >> 32);
    ep[4] = ((esit & 0xFFFFu) << 16) | (esit & 0xFFFFu);

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        camera_release(k);
        say_failure(c, d->port, "Configure Endpoint for the camera's stream",
                    "; it streams nothing", line);
        return false;
    }

    if (!control_nodata(c, d, SET_INTERFACE, a->alternate,
                        k->info.streaming)) {
        camera_release(k);
        say_failure(c, d->port, "SET_INTERFACE for the camera's stream",
                    "; it streams nothing", line);
        return false;
    }

    if (target != NULL) {
        uvc_assembly_init(&k->as, target, room, expect);
    } else {
        uvc_assembly_init(&k->as, (uint8_t *)k->frame, k->frame_pages * PAGE,
                          expect);
    }

    k->queued = 0;
    k->stopping = false;
    k->uframes = 1u << interval_for(d->speed, a->interval);
    k->mfindex = mmio_read32(c->rt + RT_MFINDEX) & 0x3FFFu;
    k->sched8 = k->mfindex << 3;
    k->said_at = kosmos_ticks();
    k->frames = k->said_frames = k->said_dropped = k->said_missed = 0;
    k->intervals = k->missed = k->errors = k->overruns = 0;
    k->carried = k->bytes = k->header_only = 0;
    k->eofs = k->fid_changes = k->flagged = k->not_payloads = 0;
    k->last_fid = -1;
    k->lost = 0;
    k->oldest = k->ring.enqueue;
    k->streaming = true;

    for (i = 0; i < CAMERA_TDS; i++) {
        camera_queue(k, i);
    }

    camera_bells(c);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": camera: streaming ");
    say_camera_size(line, f);
    say_text(line, ", ");
    say_dec(line, got.interval != 0 ? 10000000u / got.interval : 0u);
    say_text(line, " a second; frames up to ");
    say_dec(line, got.max_frame);
    say_text(line, " bytes, payloads up to ");
    say_dec(line, got.max_payload);
    say_text(line, " - setting ");
    say_dec(line, a->alternate);
    say_text(line, ", ");
    say_dec(line, a->bytes);
    say_text(line, " bytes an interval");
    say_send(console, line);
    return true;
}

/*
 * **A camera plugged in.** Said and configured, and then left until a
 * program opens it through `/Devices/camera` - or, with `opt/kosmos/camera=count`
 * (`tools/usbhost.sh`), streamed at once at 640x480 with nobody watching, so
 * a test with no window has frames to count.
 */
static void use_camera(struct controller *c, struct device *d,
                       const struct uvc_camera *info, struct say_line *line)
{
    struct camera *k = NULL;
    unsigned i, yuy2 = 0, mjpeg = 0;
    uint32_t most = 0;
    int size;

    for (i = 0; i < CAMERAS_MAX; i++) {
        if (!cameras[i].used) {
            k = &cameras[i];
            break;
        }
    }

    for (i = 0; i < info->nframes; i++) {
        yuy2 += info->frames[i].pixels == UVC_PIXELS_YUY2;
        mjpeg += info->frames[i].pixels == UVC_PIXELS_MJPEG;
    }

    for (i = 0; i < info->nalts; i++) {
        most = info->alts[i].bytes > most ? info->alts[i].bytes : most;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": a camera, USB Video Class ");
    say_dec(line, info->uvc >> 8);
    say_text(line, ".");
    say_dec(line, (info->uvc >> 4) & 0xFu);
    say_text(line, ": ");
    say_dec(line, yuy2);
    say_text(line, " sizes in YUY2 and ");
    say_dec(line, mjpeg);
    say_text(line, " in MJPEG, streaming on interface ");
    say_dec(line, info->streaming);

    if (info->bulk) {
        say_text(line, " on bulk");
    } else {
        say_text(line, " in ");
        say_dec(line, info->nalts);
        say_text(line, " settings up to ");
        say_dec(line, most);
        say_text(line, " bytes an interval");
    }

    say_send(console, line);

    if (k == NULL) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": camera: two are driven already; this one is not");
        say_send(console, line);
        return;
    }

    memset(k, 0, sizeof(*k));
    k->used = true;
    k->c = c;
    k->slot = d->slot;
    k->dev = *d;
    k->info = *info;

    if (!control_nodata(c, &k->dev, SET_CONFIGURATION, info->configuration,
                        0)) {
        say_failure(c, d->port, "SET_CONFIGURATION for the camera",
                    "; it is not driven", line);
        k->used = false;
        return;
    }

    {
        char option[16] = { 0 };

        if (kosmos_boot_option("opt/kosmos/camera", option,
                               sizeof(option)) != 5
            || memcmp(option, "count", 5) != 0) {
            return;                     /* until a program opens it */
        }
    }

    size = uvc_find_frame(info, 0, 640, 480);

    if (size < 0) {
        size = uvc_find_frame(info, 0, 0xFFFFu, 0xFFFFu);
    }

    if (size < 0) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": camera: no size in YUY2 or MJPEG; it is not driven");
        say_send(console, line);
        return;
    }

    (void)camera_start(k, size, NULL, 0, line);
}

/*
 * **A stream ended** (4.6.9, 4.6.6): the endpoint stopped, the camera told to
 * send nothing (setting 0), the endpoint dropped from the controller's
 * context, and its buffers given back. `stopping` first, so a TD the
 * controller hands back meanwhile is not put on the ring again.
 */
static void camera_stop(struct camera *k, struct say_line *line)
{
    struct controller *c = k->c;
    struct device *d = &k->dev;
    uint32_t done[4], *icc;

    if (!k->streaming) {
        return;
    }

    k->stopping = true;

    (void)command(c, 0, 0, TRB_TYPE(TRB_STOP_ENDPOINT) | TRB_SLOT(d->slot)
                           | TRB_ENDPOINT(k->dci), done);
    (void)control_nodata(c, d, SET_INTERFACE, 0, k->info.streaming);

    icc = context(c, d->input, 0);
    icc[0] = 1u << k->dci;
    icc[1] = 1u;
    (void)command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                  TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done);

    k->streaming = false;
    k->bell = false;
    camera_release(k);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": camera: stopped after ");
    say_dec(line, k->frames);
    say_text(line, k->frames == 1 ? " frame" : " frames");
    say_text(line, ": ");
    say_dec(line, k->intervals);
    say_text(line, " intervals, ");
    say_dec(line, k->missed);
    say_text(line, " missed, ");
    say_dec(line, k->errors);
    say_text(line, " in error, ");
    say_dec(line, k->overruns);
    say_text(line, " overruns");
    say_send(console, line);
    say_carried(line, k);
}

/* A camera unplugged: forgotten, and its memory given back. */
static void stream_lost(struct camera *k);

static void camera_gone(struct controller *c, unsigned slot)
{
    struct camera *k = camera_on(c, slot);

    if (k != NULL) {
        stream_lost(k);
        camera_release(k);
        memset(k, 0, sizeof(*k));
    }
}

/*
 * One configuration descriptor, whole, into the device's buffer: nine bytes
 * for its total length (9.4.3), then all of it, up to a page. `index` is the
 * descriptor's index, 0 to bNumConfigurations - 1, which is not its
 * bConfigurationValue.
 */
static bool read_configuration(struct controller *c, struct device *d,
                               unsigned index, struct say_line *line,
                               unsigned *total)
{
    uint16_t which = (uint16_t)(DESC_CONFIGURATION | (index & 0xFFu));

    if (!control_in(c, d, GET_DESCRIPTOR, which, 0, 9u)) {
        say_failure(c, d->port, "GET_DESCRIPTOR for its configuration", "",
                    line);
        return false;
    }

    *total = d->buffer[2] | (unsigned)d->buffer[3] << 8;
    *total = *total > PAGE ? PAGE : *total;

    if (*total > 9u && !control_in(c, d, GET_DESCRIPTOR, which, 0,
                                   (uint16_t)*total)) {
        say_failure(c, d->port, "GET_DESCRIPTOR for all its configuration",
                    "", line);
        return false;
    }

    return true;
}

/* --------------------------------------------------------------- a speaker */

/*
 * **A USB speaker played** (`docs/usbaudio.md` U2): the setting chosen, its
 * rate set, and its isochronous OUT endpoint kept fed - the camera's ring
 * turned round. A camera's TDs come back holding what arrived; a speaker's
 * go out holding what is to be heard, and each one back is the next
 * interval's, filled and queued again. `uac_stream.c` says how many frames
 * each carries, so a second is the rate to the frame.
 *
 * U2 plays one thing: under `opt/kosmos/usbaudio=tone`, ten beeps of
 * 440 Hz, 400 ms each a second, from the driver itself - which is how a
 * speaker is heard before the audio server has a way to it (U3). Then the
 * ring runs out, the endpoint says so, and it is left until U3.
 *
 * **Scheduled as the camera's are.** QEMU's controller is given a frame for
 * each TD, one interval after the last - not seven eighths of one, as the
 * camera's, since a speaker fed faster than it plays only overflows - and
 * every other controller Start Isoch ASAP. The camera's rules about
 * QEMU's wrap and lag hold the same.
 */
#define EP_TYPE_ISOCH_OUT   1u
#define UAC1_SET_CUR_EP     (0x22u | (0x01u << 8))
#define UAC1_SAM_FREQ       0x0100u     /* SAMPLING_FREQ_CONTROL << 8 */

#define SPEAKERS_MAX        2u
#define SPEAKER_TDS         16u         /* 16 ms in flight at full speed */
#define SPEAKER_BELL_EVERY  8u
#define SPEAKER_SILENT_MS   60u         /* nothing back for this long is said */
#define SPEAKER_MIX_RATE    44100u      /* the audio server's, today */
#define SPEAKER_TONE_HZ     440u
#define SPEAKER_TONE_LEVEL  4096        /* -18 dB: a test tone, not a test */
#define SPEAKER_BEEPS       10u
#define SPEAKER_BEEP_TENTHS 4u          /* of each second */

struct speaker {
    bool          used;
    bool          streaming;
    bool          tone;                 /* the beeps, not the ring (U2) */
    bool          pulse;                /* the server is owed a look */
    bool          stopping;             /* no TD goes back on the ring */
    struct controller *c;
    unsigned      slot;
    struct device dev;
    struct uac_device info;             /* every setting it offers (U10d) */
    int           which;                /* the one playing, in info.alts */
    struct uac_alt alt;
    uint32_t      rate;
    unsigned      dci;
    unsigned      frame_bytes;          /* channels x subframe */

    /* **Following the best stream** (U10d): what the server last asked
     * for, and a switch under way - the setting and rate it goes to, and
     * when the drain began. */
    uint32_t      want_rate, want_bits;
    bool          draining;
    int           to_which;
    uint32_t      to_rate;
    unsigned long drain_began;
    uint32_t      td_room;              /* the most one TD carries */
    unsigned      uframes;

    struct ring   ring;
    unsigned char td_of[RING_TRBS];
    unsigned      oldest;
    unsigned      out;                  /* TDs on the ring */
    unsigned      queued;
    bool          bell;

    long          tds_cap;
    uintptr_t     tds;
    uint64_t      tds_bus;
    unsigned long tds_pages;

    struct uac_clock clock;
    struct uac_tone  beeps;
    uint16_t      taken[SPEAKER_TDS];   /* frames each TD took from the ring */
    uint32_t      played;               /* frames, since the first */
    uint32_t      tone_frames;          /* how many the beeps take */

    unsigned long intervals, missed, errors, underruns, lost;
    unsigned long last_back;            /* when a TD last came back */
    bool          stall_said;           /* and a silence since, said */

    /* **The master on its own volume** (U10g): the range asked once, and
     * what was last set - the ring's count followed, the level and mute it
     * said, the value sent and whether the mute is on. Kept across a switch
     * of setting; `speaker_start` clears it for a speaker new. */
    bool          vol_read, vol_ok;
    struct uac_volume_range vol_range;
    int16_t       vol_top, vol_value;
    bool          vol_muted, vol_mute_on, vol_sent;
    uint32_t      vol_seen, vol_level;
};

static struct speaker speakers[SPEAKERS_MAX];

/*
 * **The ring from the audio server** (`usbaudioring.h`, U3), handed to this
 * driver by init, and the server's door, which this only ever pulses. One
 * ring: the first speaker with the mix is the one that plays it, until U4
 * chooses.
 */
static struct usb_audio_ring *usb_ring;
static long audio_door = -1;
static struct speaker *usb_ring_owner;

static void usb_ring_map(long audio, long cap)
{
    long at = cap < 0 ? -1 : kosmos_mem_map(cap);

    if (at < 0) {
        return;
    }

    audio_door = audio;
    usb_ring = (struct usb_audio_ring *)(uintptr_t)at;
    usb_ring->present = 0;
    RING_BARRIER();
    usb_ring->magic = USB_AUDIO_MAGIC;
}

static struct speaker *speaker_on(const struct controller *c, unsigned slot)
{
    unsigned i;

    for (i = 0; i < SPEAKERS_MAX; i++) {
        if (speakers[i].used && speakers[i].c == c
            && speakers[i].slot == slot) {
            return &speakers[i];
        }
    }

    return NULL;
}

static bool is_audio(const struct controller *c, const uint32_t *event)
{
    struct speaker *s;

    if (TRB_TYPE_OF(event[3]) != TRB_TRANSFER) {
        return false;
    }

    s = speaker_on(c, TRB_SLOT_OF(event[3]));

    return s != NULL && s->streaming && TRB_ENDPOINT_OF(event[3]) == s->dci;
}

/* An isochronous endpoint's interval as the slot context takes it
 * (6.2.3.6): 2^(bInterval - 1) frames at full speed, microframes at high. */
static unsigned iso_interval(unsigned speed, unsigned interval)
{
    interval = interval < 1u ? 1u : interval > 16u ? 16u : interval;
    return (speed == 1u || speed == 2u) ? interval + 2u : interval - 1u;
}

/*
 * The next interval's frames into buffer `which`, from the audio server's
 * ring: as many as it has, up to what the interval carries, and silence for
 * the rest - a short interval is counted, and the server is behind.
 */
static uint32_t speaker_from_ring(struct speaker *s, unsigned which,
                                  uint8_t *at, uint32_t frames)
{
    struct usb_audio_ring *r = usb_ring;
    uint64_t read = r->read;
    uint64_t ready = usb_audio_load(&r->write) - read;
    uint32_t take = ready < frames ? (uint32_t)ready : frames, f;

    for (f = 0; f < take; f++) {
        memcpy(at, usb_audio_at(r, read + f), s->frame_bytes);
        at += s->frame_bytes;
    }

    if (take < frames) {
        memset(at, 0, (frames - take) * s->frame_bytes);

        if (read != 0) {
            r->starved++;               /* not before the first period */
        }
    }

    usb_audio_store(&r->read, read + take);
    s->taken[which] = (uint16_t)take;
    s->pulse = s->pulse || take > 0;
    return frames * s->frame_bytes;
}

/* The next interval's frames into buffer `which`: the ring's, or the
 * beeps' or silence. */
static uint32_t speaker_fill(struct speaker *s, unsigned which)
{
    uint8_t *at = (uint8_t *)(s->tds + (uintptr_t)which * s->td_room);
    uint32_t frames = uac_clock_next(&s->clock), f;
    uint32_t beep = s->rate / 10u * SPEAKER_BEEP_TENTHS;

    if (!s->tone) {
        return speaker_from_ring(s, which, at, frames);
    }

    for (f = 0; f < frames; f++, s->played++) {
        if (s->played < s->tone_frames && s->played % s->rate < beep) {
            (void)uac_tone_fill(&s->beeps, at, 1, s->alt.channels,
                                s->alt.subframe);
        } else {
            memset(at, 0, s->frame_bytes);
            s->beeps.phase = 0;         /* each beep begins at nought */
        }

        at += s->frame_bytes;
    }

    return frames * s->frame_bytes;
}

static void speaker_queue(struct speaker *s, unsigned which)
{
    unsigned packet = s->alt.packet != 0 ? s->alt.packet : 1u;
    unsigned burst = s->alt.extra + 1u;
    uint32_t bytes = speaker_fill(s, which);
    unsigned packets = (bytes + packet - 1u) / packet;
    unsigned bursts;
    uint64_t at = s->tds_bus + (uint64_t)which * s->td_room;
    uint32_t w3;

    packets = packets == 0 ? 1u : packets;
    bursts = (packets + burst - 1u) / burst;

    /* As soon as possible, on QEMU as elsewhere: a Frame ID more than 32 ms
     * late is read there as the next one, 2 s away, and TDs numbered out of
     * order after that go on waiting for ever. */
    w3 = TRB_TYPE(TRB_ISOCH) | TRB_IOC | TRB_SIA
       | TRB_TBC(bursts - 1u) | TRB_TLBPC((packets - 1u) % burst);

    if (s->queued % SPEAKER_BELL_EVERY != SPEAKER_BELL_EVERY - 1u) {
        w3 |= TRB_BEI;
    }

    s->td_of[s->ring.enqueue] = (unsigned char)which;
    (void)ring_push(&s->ring, (uint32_t)at, (uint32_t)(at >> 32), bytes, w3);
    s->queued++;
    s->out++;
    s->bell = true;
}

static void speaker_bells(const struct controller *c)
{
    unsigned i;

    for (i = 0; i < SPEAKERS_MAX; i++) {
        struct speaker *s = &speakers[i];

        if (s->used && s->c == c && s->streaming && s->bell) {
            s->bell = false;
            mmio_write32(c->doorbells + 4u * s->slot, s->dci);
        }

        /* And the server woken, once a pass, to fill what was taken. */
        if (s->used && s->c == c && s->pulse && audio_door >= 0) {
            s->pulse = false;
            (void)kosmos_pulse(audio_door, AUDIO_PULSE_USB, 0);
        }
    }
}

static void speaker_said(struct speaker *s, const char *what)
{
    struct say_line line;

    about(&line, s->c);
    say_text(&line, " port ");
    say_dec(&line, s->dev.port);
    say_text(&line, ": speaker: ");
    say_text(&line, what);
    say_dec(&line, s->played);
    say_text(&line, " frames in ");
    say_dec(&line, s->intervals);
    say_text(&line, " intervals; ");
    say_dec(&line, s->missed);
    say_text(&line, " missed, ");
    say_dec(&line, s->lost);
    say_text(&line, " lost, ");
    say_dec(&line, s->underruns);
    say_text(&line, " ran dry, ");
    say_dec(&line, s->errors);
    say_text(&line, " errors");
    say_send(console, &line);
}

/* What a TD that came back took from the ring has been heard. */
static void speaker_played(struct speaker *s, unsigned which)
{
    if (!s->tone && usb_ring != NULL && usb_ring_owner == s) {
        usb_audio_store(&usb_ring->played,
                        usb_ring->played + s->taken[which]);
    }
}

/* A TD back off a speaker's ring: counted, and the next interval queued. */
static void take_audio(struct controller *c, const uint32_t *event)
{
    struct speaker *s;
    uint64_t at;
    uint32_t code;
    unsigned place;

    if (!is_audio(c, event)) {
        return;
    }

    s = speaker_on(c, TRB_SLOT_OF(event[3]));
    code = TRB_CODE_OF(event[2]);
    at = ((uint64_t)event[1] << 32) | event[0];

    /* Ran out (4.10.3.1): every TD it had was played. The end of the
     * beeps, or the ring not kept full in time. */
    if (code == CC_RING_UNDERRUN || code == CC_RING_OVERRUN) {
        s->underruns++;

        if (s->tone && s->stopping && s->out == 0) {
            s->streaming = false;
            speaker_said(s, "the beeps played - ");
        }
        return;
    }

    if (code >= CC_STOPPED && code <= CC_STOPPED + 2u) {
        return;
    }

    if (at < s->ring.bus || at >= s->ring.bus + (uint64_t)RING_TRBS * 16u
        || (at - s->ring.bus) % 16u != 0) {
        s->errors++;
        return;
    }

    place = (unsigned)((at - s->ring.bus) / 16u);

    if ((place + (RING_TRBS - 1u) - s->oldest) % (RING_TRBS - 1u)
        >= SPEAKER_TDS) {
        s->errors++;
        return;
    }

    /* Those before it are done too, their events dropped (take_video). */
    while (s->oldest != place) {
        s->lost++;
        s->out--;
        speaker_played(s, s->td_of[s->oldest]);

        if (!s->stopping) {
            speaker_queue(s, s->td_of[s->oldest]);
        }

        s->oldest = ring_next(s->oldest);
    }

    s->oldest = ring_next(place);
    s->out--;
    s->intervals++;
    s->last_back = kosmos_ticks();
    speaker_played(s, s->td_of[place]);

    if (code == CC_MISSED_SERVICE) {
        s->missed++;
    } else if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        s->errors++;
    }

    if (s->tone && !s->stopping && s->played >= s->tone_frames) {
        s->stopping = true;
    }

    if (!s->stopping) {
        speaker_queue(s, s->td_of[place]);
    } else if (s->tone && s->out == 0) {
        s->streaming = false;
        speaker_said(s, "the beeps played - ");
    }
}

static void speaker_gone(struct controller *c, unsigned slot)
{
    struct speaker *s = speaker_on(c, slot);

    if (s != NULL) {
        if (s->tds != 0) {
            (void)kosmos_share_unmap((unsigned long)s->tds, s->tds_pages);
            (void)kosmos_cap_drop(s->tds_cap);
        }

        /* The mix goes back to the machine's own device (`audio.c`). */
        if (usb_ring_owner == s) {
            usb_ring_owner = NULL;
            usb_audio_store((volatile uint64_t *)(void *)&usb_ring->played,
                            usb_ring->played);
            usb_ring->present = 0;
            RING_BARRIER();
            usb_ring->switching = 0;    /* nor is it changing any more */
            usb_ring->master_hw = 0;    /* nor carrying the master (U10g) */
            RING_BARRIER();

            if (audio_door >= 0) {
                (void)kosmos_pulse(audio_door, AUDIO_PULSE_USB, 0);
            }
        }

        memset(s, 0, sizeof(*s));
    }
}

/*
 * **Who the speaker is, in the ring** (U4, `usbaudioring.h`): its product
 * string - "USB speaker" where it says none - its numbers, and what every
 * setting that plays offers: the sizes as a bit set, and the rates, each
 * once, the first six. A continuous range says its two ends.
 */
static void speaker_named(const struct controller *c, const struct device *d,
                          const struct uac_device *info,
                          struct usb_audio_ring *r)
{
    unsigned i, k, n = 0, at;

    memset(r->name, 0, sizeof(r->name));
    memset(r->rates, 0, sizeof(r->rates));
    r->bits_offered = 0;

    for (at = 0; at + 1u < sizeof(r->name) && c->name[d->slot][at] != 0; at++) {
        r->name[at] = c->name[d->slot][at];
    }

    if (at == 0) {
        memcpy(r->name, "USB speaker", sizeof("USB speaker"));
    }

    r->vendor = c->vendor[d->slot];
    r->product = c->product[d->slot];

    for (i = 0; i < info->nalts; i++) {
        const struct uac_alt *a = &info->alts[i];

        if (a->in) {
            continue;
        }

        r->bits_offered |= a->subframe == 2 ? 0x1u : a->subframe == 3 ? 0x2u
                         : a->subframe == 4 ? 0x4u : 0u;

        for (k = 0; k < a->nrates; k++) {
            unsigned j;
            bool seen = false;

            for (j = 0; j < n; j++) {
                seen = seen || r->rates[j] == a->rates[k];
            }

            if (!seen && n < USB_AUDIO_RATES) {
                r->rates[n++] = a->rates[k];
            }
        }
    }
}

/*
 * **The stream started** (xHCI 4.6.6, UAC1 5.2.3.2.3.1): the setting's
 * configuration, the endpoint's context by Configure Endpoint, then
 * SET_INTERFACE - the order 4.6.6.1 gives, as the camera's - then its rate
 * by SET_CUR to the endpoint where it takes one, and the ring full.
 */
static bool speaker_open(struct speaker *s, int which, uint32_t rate,
                         struct say_line *line);

/*
 * **`opt/kosmos/usbaudio`, read once**: `tone` (U2) or `switch` (U10d), or
 * nothing - which is every real machine. `full` (U10f) set QEMU's speaker's
 * own volume at its top; since U10g the master at 256 does that on every
 * speaker, and the word means nothing any more.
 */
static bool speaker_option_is(const char *word)
{
    static char option[8];
    static int read = -1;
    size_t n = strlen(word);

    if (read < 0) {
        read = (int)kosmos_boot_option("opt/kosmos/usbaudio", option,
                                       sizeof(option) - 1u);
    }

    return read == (int)n && memcmp(option, word, n) == 0;
}

/*
 * ---- **The master on the speaker's own volume** (`docs/usbaudio.md` U10g) ----
 *
 * Where a speaker has a volume control it will take - the feature unit
 * `uac_decode` found on the path to its output terminal - Kosmos's master
 * drives it and the audio server mixes at unity, so a stream alone at its
 * own full gain reaches the speaker bit for bit at any level (macOS's way,
 * and PipeWire's where a device has a control). The control's range is
 * asked once (GET_MIN, GET_MAX and GET_RES on UAC1, GET RANGE on UAC2), the
 * level set when the speaker is opened, so it starts at the master's rather
 * than at whatever it held, and again whenever the ring's `master_set`
 * moves. Every request is made here, in this driver's own loop
 * (`serve_speakers`) or while a speaker is being opened - never inside the
 * server's call, which only writes the ring (CLAUDE.md: nothing waits on
 * hardware).
 *
 * The master's level goes onto the control on `uac_volume_value`'s curve:
 * 20 log10(level / 256) dB below the control's top, which is the loudness
 * the server's multiplication gave the same level. A muted master, or one at
 * nought, is the control's mute where it has one; the server sends silence
 * as well, whatever the speaker does.
 *
 * Where the speaker has no volume, only one it will not take, or refuses a
 * request, `master_hw` stays nought and the master stays in the mix, said.
 */

/* **QEMU's speaker, a quirk named as one.** `hw/usb/dev-audio.c` maps its
 * control linearly onto 0..255 - -128 dB at 0, +8 dB at 255 - and its
 * mixing engine scales every sample by that over 255, so it is unity only at
 * its MAX, +8 dB, and 0 dB is 240/255 of the sample (`testing.md` 18.1014).
 * So its top is its MAX. A real speaker's top is 0 dB, clamped into its
 * range (`uac_volume_unity`). The curve below the top is the same for both,
 * which on QEMU's - linear in its code, not in decibels - is quieter than
 * the number says only a little: half is 244/255 there. */
#define QEMU_SPEAKER_VENDOR     0x46F4u
#define QEMU_SPEAKER_PRODUCT    0x0002u

/* A volume's value in decibels, to two places: +8.00, -5.81 - or a step,
 * which has no sign: 0.53. */
static void say_db_as(struct say_line *line, int32_t value, bool sign)
{
    uint32_t mag = (uint32_t)(value < 0 ? -value : value);
    uint32_t hundredths = (mag * 100u + 128u) / 256u;

    say_text(line, value < 0 ? "-" : sign ? "+" : "");
    say_dec(line, hundredths / 100u);
    say_text(line, hundredths % 100u < 10u ? ".0" : ".");
    say_dec(line, hundredths % 100u);
}

static void say_db(struct say_line *line, int32_t value)
{
    say_db_as(line, value, true);
}

static void say_speaker(struct say_line *line, const struct speaker *s)
{
    about(line, s->c);
    say_text(line, " port ");
    say_dec(line, s->dev.port);
    say_text(line, ": speaker: ");
}

/*
 * **A control on endpoint 0 made usable after it stalled** (xHCI 1.2
 * 4.6.8, 4.10.2.1): a request the speaker does not take is answered with a
 * STALL, which halts the default control endpoint on the controller's side
 * as well; Reset Endpoint and the dequeue pointer moved to where the next
 * TRB goes, past what was left of the refused one. The device's side needs
 * nothing: a protocol stall clears at the next SETUP (USB 2.0 8.5.3.4). So
 * a refused volume request costs that request, and not the rate a switch
 * sets next - and a keyboard that refuses SET_IDLE, the requests after it.
 */
static void ep0_recover(struct controller *c, struct device *d)
{
    uint32_t target = TRB_ENDPOINT(1u) | TRB_SLOT(d->slot), done[4];
    uint64_t next;

    if (ep_state(c, d, 1u) != EP_STATE_HALTED
        || !command(c, 0, 0, TRB_TYPE(TRB_RESET_ENDPOINT) | target, done)) {
        return;
    }

    next = d->ep0.bus + (uint64_t)d->ep0.enqueue * 16u;
    (void)command(c, (uint32_t)next | (d->ep0.cycle == TRB_C ? 1u : 0u),
                  (uint32_t)(next >> 32), TRB_TYPE(TRB_SET_DEQUEUE) | target,
                  done);
}

static void speaker_ep0_recover(struct speaker *s)
{
    ep0_recover(s->c, &s->dev);
}

/* One request to the speaker's feature unit, as `uac_fu_request` lays it
 * out: `bytes` sent with a set, the answer into `answer` with a get. */
static bool speaker_fu(struct speaker *s, unsigned selector,
                       enum uac_attribute attribute, bool set, uint8_t channel,
                       const uint8_t *bytes, uint8_t *answer)
{
    struct uac_setup u;
    uint32_t request;
    bool ok;

    if (!uac_fu_request(&s->info, selector, attribute, set, channel, &u)) {
        return false;
    }

    request = u.request_type | ((uint32_t)u.request << 8);

    if (set) {
        ok = control_out(s->c, &s->dev, request, u.value, u.index, bytes,
                         u.length);
    } else {
        ok = control_in(s->c, &s->dev, request, u.value, u.index, u.length);

        if (ok) {
            memcpy(answer, s->dev.buffer, u.length);
        }
    }

    /* Recovered, with the refusal's code kept for whoever says it. */
    if (!ok) {
        uint32_t code = s->c->last_code;

        speaker_ep0_recover(s);
        s->c->last_code = code;
    }

    return ok;
}

/* Its range, asked of the first channel the volume is on; true when it
 * has one this can drive, written into the ring and said. */
static bool speaker_volume_range(struct speaker *s, struct say_line *line)
{
    const struct uac_feature *f = &s->info.volume;
    struct usb_audio_ring *r = usb_ring;
    uint8_t ch[UAC_FU_CHANNELS_MAX], a[2 + 6 * UAC_VOLUME_SUBRANGES_MAX];
    unsigned n = uac_fu_channels(f, UAC_FU_VOLUME, ch, UAC_FU_CHANNELS_MAX);
    bool ok, qemu;

    r->volume_min = r->volume_max = r->volume_res = r->volume_top = 0;

    if (n == 0) {
        say_speaker(line, s);
        say_text(line, f->read_only
                       ? "its own volume will not be set; the master stays in the mix"
                       : "no volume of its own; the master stays in the mix");
        say_send(console, line);
        return false;
    }

    if (s->info.version == 2) {
        ok = speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_RANGE, false, ch[0], NULL, a)
             && uac_volume_range_v2(a, sizeof(a), &s->vol_range);
    } else {
        int16_t min = 0, max = 0, res = 1;

        ok = speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_MIN, false, ch[0], NULL, a)
             && (min = uac_volume_get(a), true)
             && speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_MAX, false, ch[0], NULL, a)
             && (max = uac_volume_get(a), true);

        /* A GET_RES refused is a step of one (Linux's get_ctl_range_v1). */
        if (ok && speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_RES, false, ch[0], NULL, a)) {
            res = uac_volume_get(a);
        }

        ok = ok && uac_volume_range_v1(min, max, res, &s->vol_range);
    }

    if (!ok) {
        say_failure(s->c, s->dev.port, "speaker: asking its own volume's range",
                    "; the master stays in the mix", line);
        return false;
    }

    qemu = s->c->vendor[s->slot] == QEMU_SPEAKER_VENDOR
           && s->c->product[s->slot] == QEMU_SPEAKER_PRODUCT;
    s->vol_top = qemu ? s->vol_range.max : uac_volume_unity(&s->vol_range);

    r->volume_min = s->vol_range.min;
    r->volume_max = s->vol_range.max;
    r->volume_res = s->vol_range.res;
    r->volume_top = s->vol_top;

    say_speaker(line, s);
    say_text(line, "its own volume carries the master: unit ");
    say_dec(line, f->unit);
    say_text(line, ", ");
    say_db(line, s->vol_range.min);
    say_text(line, " to ");
    say_db(line, s->vol_range.max);
    say_text(line, " dB in steps of ");
    say_db_as(line, s->vol_range.res, false);
    say_text(line, " dB, its top ");
    say_db(line, s->vol_top);
    say_text(line, " dB");
    /* Two lines: a line is SAY_LINE_MAX, and the whole of it was cut off
     * at QEMU's note. */
    say_send(console, line);
    say_speaker(line, s);
    say_text(line, "its own volume is on ");
    say_text(line, f->volume == UAC_CONTROL_MASTER ? "its master" : "each of ");

    if (f->volume != UAC_CONTROL_MASTER) {
        say_dec(line, n);
        say_text(line, " channels");
    }

    say_text(line, f->mute == UAC_CONTROL_NONE ? ", no mute"
                   : f->mute == UAC_CONTROL_MASTER ? ", a mute on its master"
                   : ", a mute on each channel");
    say_text(line, qemu ? " (QEMU's speaker: unity at its MAX)" : "");
    say_send(console, line);
    return true;
}

/* Its mute, on every channel it is on. */
static bool speaker_mute(struct speaker *s, bool on)
{
    uint8_t ch[UAC_FU_CHANNELS_MAX], one = on ? 1u : 0u;
    unsigned n = uac_fu_channels(&s->info.volume, UAC_FU_MUTE, ch,
                                 UAC_FU_CHANNELS_MAX), i;
    bool ok = n > 0;

    for (i = 0; ok && i < n; i++) {
        ok = speaker_fu(s, UAC_FU_MUTE, UAC_ATTR_CUR, true, ch[i], &one, NULL);
    }

    return ok;
}

/*
 * **The master's level and mute onto the control**: muted first when it
 * goes quiet, the volume, unmuted last when it comes back - so nothing is
 * heard loud for a moment either way - and the first channel's volume read
 * back, which is what the speaker says it took. A request refused gives the
 * master back to the mix. `first` is a speaker just opened, which is set
 * whatever it held.
 */
static void speaker_volume_apply(struct speaker *s, unsigned level, bool muted,
                                 bool first, struct say_line *line)
{
    struct usb_audio_ring *r = usb_ring;
    struct uac_volume_set set;
    uint8_t ch[UAC_FU_CHANNELS_MAX], bytes[2], back[2];
    unsigned n = uac_fu_channels(&s->info.volume, UAC_FU_VOLUME, ch,
                                 UAC_FU_CHANNELS_MAX), i;
    bool has_mute = s->info.volume.mute != UAC_CONTROL_NONE;
    bool ok = true, sent = false, read = false;

    uac_volume_for(&s->info, &s->vol_range, s->vol_top, level, muted, &set);

    if (has_mute && set.mute && (first || !s->vol_mute_on)) {
        ok = speaker_mute(s, true);
        sent = true;
    }

    /* Silence on a control that is not made to take it (UAC1 without a
     * mute, `uac_volume_for`) is not sent: the mix is silence already, and
     * the level is set again when it comes back. */
    if (ok && !(set.value == UAC_VOLUME_SILENCE && !set.silent)
        && (first || !s->vol_sent || set.value != s->vol_value)) {
        uac_volume_put(set.value, bytes);

        for (i = 0; ok && i < n; i++) {
            ok = speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_CUR, true, ch[i], bytes, NULL);
        }

        s->vol_value = set.value;
        s->vol_sent = true;
        sent = true;
    }

    if (ok && has_mute && !set.mute && (first || s->vol_mute_on)) {
        ok = speaker_mute(s, false);
        sent = true;
    }

    if (!ok) {
        s->vol_ok = false;
        RING_BARRIER();
        r->master_hw = 0;
        say_failure(s->c, s->dev.port, "speaker: setting its own volume",
                    "; the master goes back into the mix", line);
        return;
    }

    if (!sent) {
        return;
    }

    s->vol_mute_on = has_mute && set.mute;
    read = n > 0 && speaker_fu(s, UAC_FU_VOLUME, UAC_ATTR_CUR, false, ch[0], NULL, back);

    r->volume_cur = s->vol_value;
    r->volume_sets++;
    RING_BARRIER();
    r->master_hw = 1;

    say_speaker(line, s);
    say_text(line, "master ");
    say_dec(line, level);
    say_text(line, muted ? " muted" : "");
    say_text(line, " on its own volume, ");
    say_db(line, s->vol_value);
    say_text(line, " dB (");
    say_text(line, s->vol_value < 0 ? "-" : "");
    say_dec(line, (unsigned long)(s->vol_value < 0 ? -(int32_t)s->vol_value
                                                    : s->vol_value));
    say_text(line, s->vol_mute_on ? ", its mute on" : "");
    say_text(line, "), read back ");

    if (read) {
        int16_t v = uac_volume_get(back);

        say_text(line, v < 0 ? "-" : "");
        say_dec(line, (unsigned long)(v < 0 ? -(int32_t)v : v));
    } else {
        say_text(line, "nothing");
    }

    say_text(line, "; ");
    say_dec(line, r->volume_sets);
    say_text(line, r->volume_sets == 1 ? " set" : " sets");
    say_send(console, line);
}

/*
 * **The ring's master followed**: read after its count, behind the barrier,
 * so the level and the mute are one change's (`usbaudioring.h`). A count of
 * nought is a server that has not said, and its own start is 256, unmuted.
 */
static void speaker_volume_follow(struct speaker *s, bool first,
                                  struct say_line *line)
{
    struct usb_audio_ring *r = usb_ring;
    uint32_t count = r->master_set, level;
    bool muted;

    if (!s->vol_ok || (!first && count == s->vol_seen)) {
        return;
    }

    RING_BARRIER();
    level = count == 0 ? 256u : r->master;
    muted = count != 0 && r->master_muted != 0;
    level = level > 256u ? 256u : level;
    s->vol_seen = count;

    if (!first && level == s->vol_level && muted == s->vol_muted) {
        return;
    }

    s->vol_level = level;
    s->vol_muted = muted;
    speaker_volume_apply(s, level, muted, first, line);
}

/* As a speaker is opened, with the ring absent: its range asked the first
 * time, and the master's level set every time - a switch of setting too,
 * since a setting can come up at a level of its own. */
static void speaker_volume_open(struct speaker *s, struct say_line *line)
{
    if (!s->vol_read) {
        s->vol_read = true;
        s->vol_ok = speaker_volume_range(s, line);
    }

    usb_ring->master_hw = 0;
    speaker_volume_follow(s, true, line);
}

static bool speaker_start(struct controller *c, struct device *d,
                          const struct uac_device *info, int which,
                          uint32_t rate, bool tone, struct say_line *line)
{
    struct speaker *s = NULL;
    unsigned i;

    for (i = 0; i < SPEAKERS_MAX; i++) {
        if (!speakers[i].used) {
            s = &speakers[i];
            break;
        }
    }

    if (s == NULL) {
        return false;
    }

    if (!tone && (usb_ring == NULL || usb_ring_owner != NULL)) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, usb_ring == NULL
                       ? ": speaker: no ring from the audio server; it plays nothing"
                       : ": speaker: another speaker has the mix; it plays nothing");
        say_send(console, line);
        return false;
    }

    memset(s, 0, sizeof(*s));
    s->tone = tone;
    s->c = c;
    s->slot = d->slot;
    s->dev = *d;
    s->info = *info;

    if (!control_nodata(c, &s->dev, SET_CONFIGURATION, info->configuration,
                        0)) {
        say_failure(c, d->port, "SET_CONFIGURATION for the speaker",
                    "; it plays nothing", line);
        return false;
    }

    return speaker_open(s, which, rate, line);
}

/*
 * One setting of the speaker's, at one rate, made to play: its TDs'
 * memory, the endpoint's context, SET_INTERFACE, SET_CUR of the rate, the
 * ring said to be this speaker's in this format, and every TD queued. What
 * `speaker_start` does after it has a slot, and what a switch does again
 * (U10d) once the last setting is stopped.
 */
static bool speaker_open(struct speaker *s, int which, uint32_t rate,
                         struct say_line *line)
{
    struct controller *c = s->c;
    struct device *d = &s->dev;
    const struct uac_device *info = &s->info;
    bool tone = s->tone;
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    uint32_t done[4], *icc, *slot, *ep, esit;
    uint8_t rate_bytes[3];
    unsigned i;

    s->which = which;
    s->alt = info->alts[which];
    s->rate = rate;
    s->dci = 2u * s->alt.endpoint;
    s->frame_bytes = (unsigned)s->alt.channels * s->alt.subframe;
    s->uframes = 1u << iso_interval(d->speed, s->alt.interval);
    s->td_room = uac_clock_most(rate, s->uframes) * s->frame_bytes;
    s->out = 0;
    s->queued = 0;
    s->stopping = false;
    s->bell = false;
    s->tds = 0;
    esit = (uint32_t)s->alt.packet * (s->alt.extra + 1u);

    if (s->frame_bytes == 0 || s->td_room > esit) {
        say_failure(c, d->port, "a speaker's setting that carries its rate",
                    "; it plays nothing", line);
        return false;
    }

    s->tds_pages = ((unsigned long)SPEAKER_TDS * s->td_room + PAGE - 1u)
                   / PAGE;

    if (!camera_region(c, s->tds_pages, true, &s->tds_cap, &s->tds,
                       &s->tds_bus)) {
        c->last_code = CC_SUCCESS;
        say_failure(c, d->port, "memory for the speaker's stream",
                    " could not be had; it plays nothing", line);
        return false;
    }

    s->used = true;

    ring_start(&s->ring, (uint32_t *)(c->mem + (page + DEVICE_PAGE_RING) * PAGE),
               c->bus + (page + DEVICE_PAGE_RING) * PAGE);

    icc = context(c, s->dev.input, 0);
    slot = context(c, s->dev.input, 1);
    icc[0] = 0;
    icc[1] = 1u | (1u << s->dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | ((uint32_t)s->dci << 27);

    /* As the camera's (6.2.3), OUT: no retries, its packet and bursts, the
     * ring, and the average TD - the nominal interval's bytes. */
    ep = context(c, s->dev.input, s->dci + 1u);
    memset(ep, 0, c->context);
    ep[0] = (iso_interval(d->speed, s->alt.interval) << 16)
          | ((esit >> 16) << 24);
    ep[1] = ((uint32_t)s->alt.packet << 16) | ((uint32_t)s->alt.extra << 8)
          | (EP_TYPE_ISOCH_OUT << 3);
    ep[2] = (uint32_t)s->ring.bus | 1u;
    ep[3] = (uint32_t)(s->ring.bus >> 32);
    ep[4] = ((esit & 0xFFFFu) << 16) | (s->td_room & 0xFFFFu);

    if (!command(c, (uint32_t)s->dev.input_bus,
                 (uint32_t)(s->dev.input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(s->dev.slot), done)) {
        speaker_gone(c, d->slot);
        say_failure(c, d->port, "Configure Endpoint for the speaker's stream",
                    "; it plays nothing", line);
        return false;
    }

    if (!control_nodata(c, &s->dev, SET_INTERFACE, s->alt.alternate,
                        s->alt.interface)) {
        speaker_gone(c, d->slot);
        say_failure(c, d->port, "SET_INTERFACE for the speaker's stream",
                    "; it plays nothing", line);
        return false;
    }

    rate_bytes[0] = (uint8_t)rate;
    rate_bytes[1] = (uint8_t)(rate >> 8);
    rate_bytes[2] = (uint8_t)(rate >> 16);

    if (s->alt.sets_rate
        && !control_out(c, &s->dev, UAC1_SET_CUR_EP, UAC1_SAM_FREQ,
                        s->alt.endpoint, rate_bytes, 3u)) {
        speaker_gone(c, d->slot);
        say_failure(c, d->port, "SET_CUR of the speaker's rate",
                    "; it plays nothing", line);
        return false;
    }

    uac_clock_init(&s->clock, rate, s->uframes);
    uac_tone_init(&s->beeps, SPEAKER_TONE_HZ, rate, SPEAKER_TONE_LEVEL);
    s->tone_frames = tone ? rate * SPEAKER_BEEPS : 0;

    /*
     * **The ring said to be this speaker's** (`usbaudioring.h`): absent
     * while it is set up, its format, its indices at nought, a new
     * generation, then present - each behind the barrier, so the server
     * never sees a format half written. Then the server is told to look.
     */
    if (!tone) {
        struct usb_audio_ring *r = usb_ring;

        r->present = 0;
        RING_BARRIER();
        speaker_volume_open(s, line);   /* before the server may send (U10g) */
        speaker_named(c, d, info, r);
        r->rate = rate;
        r->channels = s->alt.channels;
        r->subframe = s->alt.subframe;
        r->frames = USB_AUDIO_RING_BYTES / s->frame_bytes;
        r->starved = 0;
        r->write = r->read = r->played = 0;
        RING_BARRIER();
        r->generation++;
        RING_BARRIER();
        r->present = 1;
        RING_BARRIER();
        r->switching = 0;               /* a switch's last word (U10d) */
        usb_ring_owner = s;
        s->pulse = true;
    }
    s->oldest = s->ring.enqueue;
    s->streaming = true;

    for (i = 0; i < SPEAKER_TDS; i++) {
        speaker_queue(s, i);
    }

    s->last_back = kosmos_ticks();
    s->stall_said = false;

    speaker_bells(c);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    if (tone) {
        say_text(line, ": speaker: playing ");
        say_dec(line, SPEAKER_BEEPS);
        say_text(line, " beeps of ");
        say_dec(line, SPEAKER_TONE_HZ);
        say_text(line, " Hz on ");
    } else {
        say_text(line, ": speaker: playing the mix on ");
    }
    say_dec(line, s->alt.interface);
    say_text(line, ".");
    say_dec(line, s->alt.alternate);
    say_text(line, " at ");
    say_dec(line, rate);
    say_text(line, " Hz, ");
    say_dec(line, s->td_room);
    say_text(line, " bytes an interval at most");
    say_text(line, s->alt.sets_rate ? ", its rate set" : "");
    say_send(console, line);
    return true;
}

/*
 * **The setting changed under a speaker that plays** (U10d): the endpoint
 * stopped (4.6.9), the speaker told to send nothing (setting 0), the
 * endpoint dropped from the controller's context and its TDs' memory given
 * back - `camera_stop`'s order - and then the new setting opened as the
 * first one was, which writes the new format and generation into the ring
 * and clears `switching` last. Timed from the drain's start and said.
 */
static void speaker_switch(struct speaker *s, struct say_line *line)
{
    struct controller *c = s->c;
    struct device *d = &s->dev;
    uint32_t done[4], *icc;
    uint32_t from_rate = s->rate;
    unsigned from_alt = s->alt.alternate, from_bits = s->alt.bits;
    unsigned long began = kosmos_ticks(), drained = began - s->drain_began;
    unsigned slot = d->slot;

    s->stopping = true;
    s->draining = false;

    (void)command(c, 0, 0, TRB_TYPE(TRB_STOP_ENDPOINT) | TRB_SLOT(d->slot)
                           | TRB_ENDPOINT(s->dci), done);
    (void)control_nodata(c, d, SET_INTERFACE, 0, s->alt.interface);

    icc = context(c, d->input, 0);
    icc[0] = 1u << s->dci;
    icc[1] = 1u;
    (void)command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                  TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done);

    s->streaming = false;
    s->bell = false;

    if (s->tds != 0) {
        (void)kosmos_share_unmap((unsigned long)s->tds, s->tds_pages);
        (void)kosmos_cap_drop(s->tds_cap);
        s->tds = 0;
    }

    if (!speaker_open(s, s->to_which, s->to_rate, line)) {
        speaker_gone(c, slot);          /* the machine's own plays again */
        return;
    }

    if (usb_ring != NULL) {
        usb_ring->switches++;
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": speaker: switched ");
    say_dec(line, s->alt.interface);
    say_text(line, ".");
    say_dec(line, from_alt);
    say_text(line, " ");
    say_dec(line, from_rate);
    say_text(line, "/");
    say_dec(line, from_bits);
    say_text(line, " to ");
    say_dec(line, s->alt.interface);
    say_text(line, ".");
    say_dec(line, s->alt.alternate);
    say_text(line, " ");
    say_dec(line, s->rate);
    say_text(line, "/");
    say_dec(line, s->alt.bits);
    say_text(line, " for ");
    say_dec(line, s->want_rate);
    say_text(line, "/");
    say_dec(line, s->want_bits);
    say_text(line, ": drained in ");
    say_dec(line, (unsigned long)((uint64_t)drained * 1000u / counter_hz));
    say_text(line, " ms, switched in ");
    say_dec(line, (unsigned long)((uint64_t)(kosmos_ticks() - began) * 1000u
                                  / counter_hz));
    say_text(line, " ms");
    say_send(console, line);
}

/* How long a drain may take before the switch goes ahead regardless: the
 * ring's 23 ms and the controller's 16, and room to spare. */
#define SPEAKER_DRAIN_MS    200u
#define SPEAKER_DRAIN_LEAST_MS  6u

/*
 * **Each pass, whether a speaker should follow the server** (U10d). What it
 * asks for is held to the settings the speaker offers (`uac_pick_for`);
 * where that is not the setting and rate playing, `switching` is said, the
 * server stops writing, and the switch waits for what the ring held to be
 * heard - `played` up to `write` - before it stops anything, so a change of
 * setting costs a moment's quiet rather than the end of a sound. Under
 * `opt/kosmos/usbaudio=switch` a speaker switches even to the setting it
 * has, which is how a speaker with one setting - QEMU's - exercises all of
 * this (`tools/run_x86.py`, `usb_audio_switch`).
 */
static void serve_speakers(struct say_line *line)
{
    bool always = speaker_option_is("switch");
    unsigned i;

    for (i = 0; i < SPEAKERS_MAX; i++) {
        struct speaker *s = &speakers[i];
        struct usb_audio_ring *r = usb_ring;

        if (!s->used || !s->streaming || s->tone || r == NULL
            || usb_ring_owner != s) {
            continue;
        }

        /*
         * **A speaker nothing comes back from**, said once and again when
         * it plays. It holds 16 ms in flight and refills only as a TD
         * returns, so one that stops answering stops for good, and the
         * server's ring with it. Only said: nothing is restarted here
         * (`testing.md` 18.1302).
         */
        if (!s->draining && kosmos_ticks() - s->last_back
                            > counter_for(SPEAKER_SILENT_MS)) {
            if (!s->stall_said) {
                s->stall_said = true;
                say_speaker(line, s);
                say_text(line, "nothing back from the controller for ");
                say_dec(line, (unsigned long)((uint64_t)(kosmos_ticks() - s->last_back)
                                              * 1000u / counter_hz));
                say_text(line, " ms; out ");
                say_dec(line, s->out);
                say_text(line, ", oldest ");
                say_dec(line, s->oldest);
                say_text(line, ", enqueue ");
                say_dec(line, s->ring.enqueue);
                say_text(line, ", ran dry ");
                say_dec(line, s->underruns);
                say_text(line, ", errors ");
                say_dec(line, s->errors);
                say_text(line, ", lost ");
                say_dec(line, s->lost);
                say_send(console, line);
            }
        } else if (s->stall_said) {
            s->stall_said = false;
            say_speaker(line, s);
            say_text(line, "TDs coming back again");
            say_send(console, line);
        }

        /* The master, where the speaker carries it (U10g). */
        if (!s->draining) {
            speaker_volume_follow(s, false, line);
        }

        if (!s->draining) {
            uint32_t want_rate = r->want_rate, want_bits, rate = 0;
            int which;

            RING_BARRIER();
            want_bits = r->want_bits;

            if (want_rate == 0 || (want_rate == s->want_rate
                                   && want_bits == s->want_bits)) {
                continue;
            }

            s->want_rate = want_rate;
            s->want_bits = want_bits;
            which = uac_pick_for(&s->info, false, want_rate, want_bits, &rate);

            if (which < 0 || rate == 0
                || (!always && which == s->which && rate == s->rate)) {
                continue;
            }

            s->to_which = which;
            s->to_rate = rate;
            s->draining = true;
            s->drain_began = kosmos_ticks();
            r->switching = 1;
            RING_BARRIER();
            continue;
        }

        /* A period at least, so a server that was mid-write when it was
         * told has stored its last `write` before this reads it. */
        if (kosmos_ticks() - s->drain_began < counter_for(SPEAKER_DRAIN_LEAST_MS)
            || (usb_audio_load(&r->played) < r->write
                && kosmos_ticks() - s->drain_began < counter_for(SPEAKER_DRAIN_MS))) {
            continue;                   /* still being heard */
        }

        speaker_switch(s, line);
    }
}

/*
 * **A speaker, headphones, a microphone or a headset** - USB Audio Class 1
 * or 2 (`docs/usbaudio.md` U1). Named, and each setting that carries sound
 * said with what it offers: its direction, channels, bits, rates, how it
 * keeps time and how much it carries a frame. A UAC2 device keeps its rates
 * behind its clock source, so they are asked for (GET RANGE of the clock's
 * sampling frequency, UAC2 5.2.3.3 and 5.2.5.1.1) - two bytes for how many
 * subranges, then the whole. Under `opt/kosmos/usbaudio=tone` it is then
 * played (U2, above).
 */
#define UAC2_GET_RANGE      (0xA1u | (0x02u << 8))
#define UAC2_SAM_FREQ       0x0100u     /* CS_SAM_FREQ_CONTROL << 8 */
#define UAC2_RANGES_MAX     21u         /* 2 + 12 x 21 = 254 bytes */

static void use_audio(struct controller *c, struct device *d,
                      struct uac_device *info, struct say_line *line)
{
    static const char *const SYNC[] = {
        "with no sync", "asynchronous", "adaptive", "synchronous",
    };
    const struct uac_alt *a;
    uint16_t index = (uint16_t)((unsigned)info->clock << 8 | info->control);
    unsigned i, k, n;

    if (info->version == 2 && info->clock != 0
        && control_in(c, d, UAC2_GET_RANGE, UAC2_SAM_FREQ, index, 2u)) {
        n = (unsigned)d->buffer[0] | (unsigned)d->buffer[1] << 8;
        n = n > UAC2_RANGES_MAX ? UAC2_RANGES_MAX : n;

        if (n > 0 && control_in(c, d, UAC2_GET_RANGE, UAC2_SAM_FREQ, index,
                                (uint16_t)(2u + 12u * n))) {
            d->buffer[0] = (uint8_t)n;
            d->buffer[1] = 0;

            for (i = 0; i < info->nalts; i++) {
                (void)uac_rates_from_range(d->buffer, 2u + 12u * n,
                                           &info->alts[i]);
            }
        }
    }

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": a ");
    say_text(line, uac_kind(info));
    say_text(line, ", USB Audio Class ");
    say_dec(line, info->version);
    say_text(line, ": ");
    say_dec(line, info->nalts);
    say_text(line, info->nalts == 1 ? " setting" : " settings");

    if (info->skipped != 0 || info->alts_dropped != 0) {
        say_text(line, " (");
        say_dec(line, info->skipped + info->alts_dropped);
        say_text(line, " more not read)");
    }

    say_send(console, line);

    for (i = 0; i < info->nalts; i++) {
        a = &info->alts[i];
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, a->in ? ":   records on " : ":   plays on ");
        say_dec(line, a->interface);
        say_text(line, ".");
        say_dec(line, a->alternate);
        say_text(line, ": ");
        say_dec(line, a->channels);
        say_text(line, " channels, ");
        say_dec(line, a->bits);
        say_text(line, " bits, ");

        if (a->continuous && a->nrates == 2) {
            say_dec(line, a->rates[0]);
            say_text(line, " to ");
            say_dec(line, a->rates[1]);
        } else if (a->nrates == 0) {
            say_text(line, "rates not said");
        } else {
            for (k = 0; k < a->nrates; k++) {
                if (k != 0) {
                    say_text(line, " ");
                }
                say_dec(line, a->rates[k]);
            }
        }

        say_text(line, " Hz, ");
        say_text(line, SYNC[a->sync & 3u]);

        if (a->feedback != 0) {
            say_text(line, " (feedback on ");
            say_dec(line, a->feedback);
            say_text(line, ")");
        }

        say_text(line, ", ");
        say_dec(line, (unsigned)a->packet * (1u + a->extra));
        say_text(line, " bytes an interval");
        say_send(console, line);
    }

    {
        uint32_t rate = 0;
        int which;
        bool tone = speaker_option_is("tone");

        /* **Any speaker plugged in streams** (U4): silence until the audio
         * server writes, which it does when the speaker is the one chosen
         * (`audio.c`). One with nothing written pulses nobody, so an
         * unchosen speaker costs a TD's copy a millisecond and no more. */
        /* What the server asks for, where it has asked (U10d): a speaker
         * plugged in while a 96/24 stream plays starts at 96/24. */
        which = usb_ring != NULL && usb_ring->want_rate != 0 && !tone
                ? uac_pick_for(info, false, usb_ring->want_rate,
                               usb_ring->want_bits, &rate)
                : uac_pick(info, false, SPEAKER_MIX_RATE, &rate);

        if (which < 0 || rate == 0) {
            about(line, c);
            say_text(line, " port ");
            say_where(line, d);
            say_text(line, ": speaker: nothing it plays at a rate it said");
            say_send(console, line);
            return;
        }

        (void)speaker_start(c, d, info, which, rate, tone, line);
    }
}

/* ----------------------------------------------------- a Realtek Wi-Fi chip */

/*
 * **An RTL8188EUS on USB** (`docs/wifi.md` W7): the chip's half is
 * `user/drivers/net/rtl8xxxu.c`, which knows the order of register writes
 * and nothing of xHCI; this is the other half - the device matched, its
 * endpoints made ready, the chip's registers reached through vendor control
 * transfers on endpoint 0 (`struct rtl_bus`), and a read kept outstanding
 * on its bulk IN, walked with `rtl_rx_next`.
 *
 * **One chip at a time**, held here rather than in a slot's table: a
 * `struct rtl_dev` is the chip's whole state, efuse map and all, and a
 * second dongle has nowhere to go until the radio's door (W8e) says what
 * two radios would mean. A second is named and left alone.
 *
 * **The bring-up never holds the watch.** `use_wifi` makes the endpoints
 * ready and begins it; the watch runs it a step a pass (`serve_wifi`,
 * `struct rtl_stepper` in `rtl8xxxu.h`): at most RTL_STEP_TRANSFERS
 * register transfers, or RTL_STEP_US once one is sent, and a pause the
 * chip asks for is a time to come back, which the watch's wait honours.
 * So `/Devices/blocks`, the stack's frames, Bluetooth's ring and every
 * other endpoint are answered between steps, as they are between the
 * sweep's tunes, which are stepped the same way. Each register transfer
 * is one control transfer waited for in `wait_serving` - which reads every
 * controller's events meanwhile but answers no endpoint - for as long as
 * the chip takes, a fraction of a millisecond, and WIFI_CONTROL_MS at most
 * for a chip that stops answering, which ends the bring-up.
 *
 * **The first proof, before the radio's door exists**: once up, the radio
 * is stepped through channels 1 to 13, `WIFI_DWELL_MS` each, one channel a
 * pass of the watch - never a sleep - and every beacon or probe response
 * heard is read with `ieee80211_parse_beacon` and each network said once.
 * That holds the firmware, the tables, the tuning and the receive path to
 * the real dongle with no protocol of its own.
 */
#define WIFI_OUTS_MAX       3u          /* bulk OUTs: device pages 5 to 7 */
#define WIFI_RX_BYTES       4096u       /* one read: aggregation is off */
#define WIFI_CONTROL_MS     500u        /* RTW_USB_CONTROL_MSG_TIMEOUT */
#define WIFI_DWELL_MS       300u        /* on each channel of the sweep */
#define WIFI_CHANNELS       13u
#define WIFI_HEARD_MAX      32u         /* networks said once each a sweep */
#define DEVICE_PAGE_WIFI_IN  4u         /* its bulk IN ring */
#define DEVICE_PAGE_WIFI_OUT 5u         /* ...and its OUT rings from here */

/* The stepper's journal (`rtl8xxxu.h`): a region of its own while a
 * bring-up or a tune runs, given back after. The model's bring-up takes
 * about two thousand entries; a real efuse is longer, and 32 pages hold
 * 16384. One that would need more stops and says so. */
#define WIFI_JOURNAL_PAGES  32u

struct wifi_usb {
    bool              on;               /* configured; the slot is ours */
    bool              stepping;         /* a bring-up or a tune under way */
    bool              up;               /* the bring-up answered RTL_OK */
    bool              receiving;        /* a read is out on the bulk IN */
    struct controller *c;
    unsigned          slot;
    unsigned          port;
    uint16_t          vendor, product;
    unsigned          in_dci;
    unsigned          outs;
    unsigned          out_dci[WIFI_OUTS_MAX];
    struct ring       in;
    struct ring       out[WIFI_OUTS_MAX];
    long              rx_cap;           /* the read's page, its own region */
    uint8_t          *rx;
    uint64_t          rx_bus;
    unsigned long     last_io;          /* the counter at the last transfer */
    unsigned long     refused;          /* control transfers that failed */
    bool              lost;             /* its port is empty: nothing sent */
    struct device     dev;
    struct rtl_dev    rtl;
    struct rtl_stepper stepper;
    struct rtl_journal *journal;        /* mapped while stepping, or NULL */
    long              journal_cap;
    uint64_t          wake_us;          /* the stepper's time to come back */
    unsigned long     began;            /* the counter when the bring-up began */
    struct rtl_rx_ctx rx_ctx;

    /* The sweep: the channel tuned, 0 before and WIFI_CHANNELS + 1 after. */
    unsigned          channel;
    unsigned long     dwell_from;
    uint8_t           heard[WIFI_HEARD_MAX][IEEE80211_ADDR];
    unsigned          nheard;
    unsigned long     frames, mgmt, beacons, crc_errors, walk_errors;

    /* **The station's, once the sweep is over** (`wifiring.h`). */
    bool              ready;            /* the radio is the station's */
    uint8_t           task_kind;        /* WIFI_DOWN_* a stepped task is for */
    long              tx_cap;           /* what is sent: its own page */
    uint8_t          *tx;
    uint64_t          tx_bus;
    uint16_t          seq;              /* every frame's sequence number */
    bool              joined;           /* data frames carry */
    uint64_t          last_sent;        /* counter ticks at the last frame sent */
    uint8_t           bssid[6];
    uint16_t          aid;
    bool              pairwise, group;  /* keys in the chip */
    uint8_t           pairwise_index, group_index;
    bool              pending_pairwise; /* the key a KEY task is putting in */
    uint8_t           pending_index;
    uint64_t          pending_rsc;
    uint64_t          tx_pn;            /* CCMP: the last packet number sent */
    uint64_t          rx_pn[2][17];     /* and received: pairwise, group;
                                         * by TID, 16 for non-QoS frames */
    unsigned long     sent, send_failed, up_frames, to_stack, undecrypted,
                      replays, unprotected;
};

static struct wifi_usb wifi;

static bool wifi_attached(void)
{
    return wifi.ready;
}

/*
 * **The station's side** (`wifiring.h`, `docs/wifi.md` W7): `wifid` attaches
 * its ring through `radio_endpoint` once, pulses it when there is something
 * in `down`, and is pulsed on `/Devices/wifi` when the radio comes or goes
 * or there is something in `up`. The ring belongs to the station and
 * outlives a dongle: unplugged and plugged in again, the same ring carries
 * on with a new generation.
 *
 * **Data frames are the stack's**, on `FRAMES_EP`, the USB wire the stack
 * already holds: with no Ethernet adapter in a socket, the radio is the
 * adapter there (`eth_answer`), its link up only while joined. So the
 * stack's three wires stay three, and a cable on the card still wins.
 */
static long radio_endpoint = -1;        /* the station attaches through this */
static long station_endpoint = -1;      /* /Devices/wifi, pulsed */
static struct wifi_ring *station;       /* its ring, once attached */
static long station_cap = -1;
static uint32_t station_pid;
static uint32_t radio_generation;       /* one more for each radio offered */
static bool station_more;               /* news for it since the last pulse */

#define WIFI_FRAME_MAX       2304u      /* the largest MSDU 802.11 carries */
#define WIFI_DATA_RATE       RTL_RATE_24M   /* no rate adaptation yet */
#define WIFI_SENDS_A_PASS    8u         /* frames from `down`, then the watch */
#define WIFI_KEEPALIVE_MS    30000u     /* a null frame after this long quiet */

/* Frames built here, never on the stack. */
static uint8_t wifi_frame[WIFI_FRAME_MAX];
static uint8_t wifi_air[WIFI_FRAME_MAX + RTL_CCMP_HDR];
static uint8_t wifi_ether[ETH_RING_SLOT];

static bool is_wifi(const struct controller *c, const uint32_t *event)
{
    unsigned slot = TRB_SLOT_OF(event[3]);

    return TRB_TYPE_OF(event[3]) == TRB_TRANSFER && wifi.on
        && wifi.receiving && wifi.c == c && slot == wifi.slot
        && TRB_ENDPOINT_OF(event[3]) == wifi.in_dci;
}

/* "port 3: rtl8xxxu: " - the start of every line about the chip. */
static void wifi_about(struct say_line *line)
{
    about(line, wifi.c);
    say_text(line, " port ");
    say_dec(line, wifi.port);
    say_text(line, ": rtl8xxxu: ");
}

static void wifi_mac(struct say_line *line, const uint8_t *mac)
{
    unsigned i;

    for (i = 0; i < 6u; i++) {
        if (i != 0) {
            say_text(line, ":");
        }
        say_hex(line, mac[i], 2);
    }
}

/*
 * Whether the dongle is still in its port. A transfer to a chip that was
 * unplugged fails only when its whole timeout has passed, and a tune makes
 * dozens, so the first that fails reads the port. Once it is empty every
 * transfer fails at once, until the port's change is taken and the chip
 * forgotten (`wifi_gone`).
 */
static bool wifi_present(struct wifi_usb *w)
{
    if (!w->lost
        && (mmio_read32(w->c->op + OP_PORTSC(w->port)) & PORTSC_CCS) == 0) {
        w->lost = true;
        say(console, "xhci: the Wi-Fi chip left its port; nothing more is sent to it");
    }

    return !w->lost;
}

/* The bus `rtl8xxxu.c` drives the chip through (`struct rtl_bus`): a read
 * is a vendor IN request, its setup stage `rtl_reg_setup`'s, `control_in`'s
 * three stages with Linux's timeout for the chip. A refused one
 * halts endpoint 0 on the controller's side, which is made usable again
 * before the next, as the speaker's is. */
static int wifi_read(void *ctx, uint16_t addr, uint8_t *buf, unsigned length)
{
    struct wifi_usb *w = ctx;
    struct rtl_setup s;
    bool ok;

    if (w->lost || rtl_reg_setup(false, addr, length, &s) != RTL_OK) {
        return -1;
    }

    memset(w->dev.buffer, 0, length);
    (void)ring_push(&w->dev.ep0, (uint32_t)s.request_type
                                 | (uint32_t)s.request << 8
                                 | (uint32_t)s.value << 16,
                    s.index | ((uint32_t)s.length << 16), 8u,
                    TRB_TYPE(TRB_SETUP) | TRB_IDT | TRB_TRT_IN);
    (void)ring_push(&w->dev.ep0, (uint32_t)w->dev.buffer_bus,
                    (uint32_t)(w->dev.buffer_bus >> 32), length,
                    TRB_TYPE(TRB_DATA) | TRB_DIR_IN);
    ok = control_wait(w->c, &w->dev,
                      ring_push(&w->dev.ep0, 0, 0, 0,
                                TRB_TYPE(TRB_STATUS) | TRB_IOC),
                      WIFI_CONTROL_MS);
    w->last_io = kosmos_ticks();

    if (!ok) {
        w->refused++;
        if (wifi_present(w)) ep0_recover(w->c, &w->dev);
        return -1;
    }

    memcpy(buf, w->dev.buffer, length);
    return 0;
}

/* A write: a vendor OUT request, `control_out`'s three stages with Linux's
 * timeout for the chip. A firmware block is 196 bytes, so its data stage
 * is several packets of 64; one Data TRB carries them all (4.11.2.2). */
static int wifi_write(void *ctx, uint16_t addr, const uint8_t *buf,
                      unsigned length)
{
    struct wifi_usb *w = ctx;
    struct device *d = &w->dev;
    struct rtl_setup s;
    uint64_t status;
    bool ok;

    if (w->lost || rtl_reg_setup(true, addr, length, &s) != RTL_OK
        || length > PAGE) {
        return -1;
    }

    memcpy(d->buffer, buf, length);

    (void)ring_push(&d->ep0, (uint32_t)s.request_type
                             | (uint32_t)s.request << 8
                             | (uint32_t)s.value << 16,
                    s.index | ((uint32_t)s.length << 16), 8u,
                    TRB_TYPE(TRB_SETUP) | TRB_IDT | (2u << 16));
    (void)ring_push(&d->ep0, (uint32_t)d->buffer_bus,
                    (uint32_t)(d->buffer_bus >> 32), length,
                    TRB_TYPE(TRB_DATA));
    status = ring_push(&d->ep0, 0, 0, 0,
                       TRB_TYPE(TRB_STATUS) | TRB_DIR_IN | TRB_IOC);

    ok = control_wait(w->c, d, status, WIFI_CONTROL_MS);
    w->last_io = kosmos_ticks();

    if (!ok) {
        w->refused++;
        if (wifi_present(w)) ep0_recover(w->c, d);
        return -1;
    }

    return 0;
}

/* The time, in microseconds, the stepper measures its pauses with. */
static uint64_t wifi_now_us(void *ctx)
{
    (void)ctx;
    return (uint64_t)kosmos_ticks() * 1000000u / counter_hz;
}

/*
 * A pause in one of the chip's whole calls - join, keys, stop, none of
 * which this driver makes yet; the bring-up and the tunes are stepped and
 * never come here. Over already if the time has passed since the last
 * transfer; otherwise a `wait_serving`, which reads every other device
 * meanwhile and is a tick at the shortest. Never a spin.
 */
static void wifi_pause(void *ctx, unsigned us)
{
    struct wifi_usb *w = ctx;
    unsigned long need = (unsigned long)(((uint64_t)us * counter_hz
                                          + 999999u) / 1000000u);

    if (kosmos_ticks() - w->last_io >= need) {
        return;
    }

    (void)wait_serving(w->c, (us + 999u) / 1000u, NULL);
    w->last_io = kosmos_ticks();
}

/* One read out on the bulk IN, for whatever the chip hears next. */
static void wifi_ask(void)
{
    if (!wifi.on || !wifi.up || wifi.receiving) {
        return;
    }

    wifi.receiving = true;
    (void)ring_push(&wifi.in, (uint32_t)wifi.rx_bus,
                    (uint32_t)(wifi.rx_bus >> 32), WIFI_RX_BYTES,
                    TRB_TYPE(TRB_NORMAL) | TRB_ISP | TRB_IOC);
    mmio_write32(wifi.c->doorbells + 4u * wifi.slot, wifi.in_dci);
}

/* A beacon or a probe response heard during the sweep, said once a sweep
 * for each network: its name, address, channel and signal. */
static void wifi_heard(const uint8_t *frame, unsigned length, int rssi)
{
    struct ieee80211_bss bss;
    struct say_line line;
    char name[IEEE80211_SSID_MAX + 1];
    unsigned i;

    if (ieee80211_parse_beacon(frame, length, rssi, &bss) != IEEE80211_OK) {
        return;
    }

    wifi.beacons++;

    for (i = 0; i < wifi.nheard; i++) {
        if (memcmp(wifi.heard[i], bss.bssid, IEEE80211_ADDR) == 0) {
            return;
        }
    }

    if (wifi.nheard == WIFI_HEARD_MAX) {
        return;
    }

    memcpy(wifi.heard[wifi.nheard++], bss.bssid, IEEE80211_ADDR);

    for (i = 0; i < bss.ssid_length && i < IEEE80211_SSID_MAX; i++) {
        uint8_t ch = bss.ssid[i];

        name[i] = ch >= 0x20u && ch < 0x7Fu ? (char)ch : '?';
    }
    name[i] = '\0';

    wifi_about(&line);
    say_text(&line, "channel ");
    say_dec(&line, wifi.channel);
    say_text(&line, ": ");
    say_text(&line, bss.hidden || bss.ssid_length == 0 ? "(hidden)" : name);
    say_text(&line, " ");
    wifi_mac(&line, bss.bssid);
    if (bss.channel != 0 && bss.channel != wifi.channel) {
        say_text(&line, " (its channel ");
        say_dec(&line, bss.channel);
        say_text(&line, ")");
    }
    say_text(&line, " ");
    if (rssi < 0) {
        say_text(&line, "-");
        say_dec(&line, (unsigned long)-rssi);
    } else {
        say_dec(&line, (unsigned long)rssi);
    }
    say_text(&line, " dBm");
    say_send(console, &line);
}

/*----------------------------------------------- the station's, heard */

/* The radio's words in the station's ring: what it is, written before
 * READY is published; NONE needs no order, nothing is behind it. */
static void station_publish(void)
{
    unsigned i;

    if (station == NULL) {
        return;
    }

    if (!wifi.ready) {
        station->radio = WIFI_RADIO_NONE;
        station->channel = 0;
        return;
    }

    for (i = 0; i < 6u; i++) {
        station->address[i] = wifi.rtl.mac[i];
    }
    station->vendor = wifi.vendor;
    station->product = wifi.product;
    station->bands = WIFI_BAND_24;
    station->channel = wifi.rtl.channel;
    station->generation = radio_generation;
    wifi_ring_publish(&station->radio, WIFI_RADIO_READY);
}

static void station_pulse(uint32_t code)
{
    if (station_endpoint >= 0) {
        (void)kosmos_pulse(station_endpoint, code, radio_generation);
    }
}

/* One frame into the station's `up`, with the channel it was heard on;
 * none when it has no ring, and counted when it has no room. */
static void station_up(const uint8_t *frame, unsigned length, int rssi)
{
    struct wifi_slot *slot;
    uint32_t write, read;

    if (station == NULL) {
        return;
    }

    write = station->up_write;
    read = wifi_ring_acquire(&station->up_read);

    if (length == 0 || length > WIFI_RING_SLOT
        || wifi_ring_space(write, read) == 0) {
        station->up_dropped++;
        return;
    }

    memcpy(wifi_ring_up(station, write), frame, length);
    slot = &station->up_slot[write % WIFI_RING_SLOTS];
    slot->length = length;
    slot->kind = WIFI_UP_FRAME;
    slot->channel = (uint8_t)wifi.rtl.channel;
    slot->rssi = (int8_t)(rssi < -128 ? -128 : rssi > 0 ? 0 : rssi);
    wifi_ring_publish(&station->up_write, write + 1u);
    wifi.up_frames++;
    station_more = true;
}

/*
 * **A packet number newer than the last**, the replay check
 * `ieee80211_crypto_ccmp_decrypt` makes when the chip did the rest: one
 * counter for each TID and one for frames without QoS, for the pairwise
 * key on frames to this station and the group key on frames to a group.
 * A frame for a key that is not in the chip is not taken.
 */
static bool wifi_fresh(const uint8_t *frame, unsigned length, uint64_t pn)
{
    unsigned key = (frame[4] & 0x01u) ? 1u : 0u;
    unsigned tid = 16u;
    unsigned hdr = rtl_80211_hdrlen(frame, length);

    if (key == 0 ? !wifi.pairwise : !wifi.group) {
        return false;
    }

    /* QoS data: the TID is QoS Control's low four bits, the field's
     * first byte - two before the end of a header without HT Control. */
    if ((frame[0] & 0x80u) && hdr >= 26u) {
        tid = frame[(frame[1] & 0x80u) ? hdr - 6u : hdr - 2u] & 0x0Fu;
    }

    if (pn <= wifi.rx_pn[key][tid]) {
        return false;
    }

    wifi.rx_pn[key][tid] = pn;
    return true;
}

/* A data frame for the stack, as Ethernet, into its ring and a wake. */
static void wifi_to_stack(const uint8_t *frame, unsigned length)
{
    unsigned n = 0;
    uint32_t write, read;

    if (frames_ring == NULL || !frames_wifi
        || ieee80211_to_ethernet(wifi_ether, sizeof(wifi_ether), frame, length,
                                 &n) != IEEE80211_OK
        || n < 14u || n > ETH_RING_SLOT) {
        return;
    }

    write = frames_ring->in_write;
    read = eth_ring_acquire(&frames_ring->in_read);

    if (eth_ring_space(write, read) == 0) {
        return;
    }

    memcpy(eth_ring_in(frames_ring, write), wifi_ether, n);
    frames_ring->in_length[write % ETH_RING_SLOTS] = n;
    eth_ring_publish(&frames_ring->in_write, write + 1u);
    wifi.to_stack++;
    (void)kosmos_net_wake();
}

/* LLC and SNAP with EAPOL's ethertype, 888Eh (802.1X-2020 11.3). */
static const uint8_t LLC_EAPOL[8] = { 0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00,
                                      0x88, 0x8E };

/*
 * Says a join's frame - authentication, association, deauthentication,
 * disassociation or EAPOL - sent or heard before the link is up, with its
 * peer and, for a sent one, whether the bulk OUT took it.
 */
static void wifi_trace(const char *way, const uint8_t *frame, unsigned length,
                       int sent)
{
    static const char *const MGMT[16] = {
        "assoc request", "assoc response", NULL, NULL, NULL, NULL, NULL, NULL,
        NULL, NULL, "disassoc", "auth", "deauth", NULL, NULL, NULL,
    };
    struct say_line line;
    unsigned type, hdr;
    const char *what = NULL;

    if (wifi.joined || length < 24u) {
        return;
    }

    type = (frame[0] >> 2) & 3u;

    if (type == 0u) {
        what = MGMT[frame[0] >> 4];
    } else if (type == 2u && !(frame[1] & 0x40u)) {
        hdr = rtl_80211_hdrlen(frame, length);
        if (hdr != 0 && length >= hdr + sizeof(LLC_EAPOL)
            && memcmp(frame + hdr, LLC_EAPOL, sizeof(LLC_EAPOL)) == 0) {
            what = "EAPOL";
        }
    }

    if (what == NULL
        || (sent < 0 && memcmp(frame + 4, wifi.rtl.mac, 6) != 0)) {
        return;
    }

    wifi_about(&line);
    say_text(&line, way);
    say_text(&line, " ");
    say_text(&line, what);
    say_text(&line, sent < 0 ? " from " : " to ");
    wifi_mac(&line, sent < 0 ? frame + 10 : frame + 4);
    say_text(&line, ", ");
    say_dec(&line, length);
    say_text(&line, " bytes");
    if (type == 0u && (frame[0] >> 4) == 11u && length >= 30u) {
        say_text(&line, ", seq ");
        say_dec(&line, (unsigned)frame[26] | (unsigned)frame[27] << 8);
        say_text(&line, " status ");
        say_dec(&line, (unsigned)frame[28] | (unsigned)frame[29] << 8);
    }
    if (sent == 0) {
        say_text(&line, "; the bulk OUT failed");
    }
    say_send(console, &line);
}

/*
 * **A frame heard once the radio is the station's**, to whoever it is for:
 * management frames and EAPOL to the station, every other data frame to
 * the stack while joined. A frame the chip decrypted has its CCMP header
 * and MIC taken off and its packet number checked first, as mac80211 does
 * after `rtl8xxxu_parse_rxdesc16`; one it could not decrypt is dropped,
 * and so is a plain data frame other than EAPOL once there is a key - a
 * network that encrypts does not send in the clear.
 */
static void wifi_route(uint8_t *frame, unsigned length, const struct rtl_rx *rx)
{
    int rssi = rx->has_rssi ? rx->rssi : 0;
    bool plain = true;
    size_t start = 0, n = 0;
    uint64_t pn = 0;
    unsigned key = 0, hdr;

    if (length < 24u) {
        return;
    }

    switch ((frame[0] >> 2) & 3u) {
    case 0u:
        wifi_trace("heard", frame, length, -1);
        station_up(frame, length, rssi);
        return;
    case 2u:
        break;
    default:
        return;
    }

    if (frame[1] & 0x40u) {
        if (!rx->decrypted || rx->icv_error
            || rtl_ccmp_unwrap(frame, length, &start, &n, &pn, &key) != RTL_OK) {
            wifi.undecrypted++;
            return;
        }

        frame += start;
        length = (unsigned)n;

        if (!wifi_fresh(frame, length, pn)) {
            wifi.replays++;
            return;
        }

        plain = false;
    }

    hdr = rtl_80211_hdrlen(frame, length);

    if (hdr != 0 && length >= hdr + sizeof(LLC_EAPOL)
        && memcmp(frame + hdr, LLC_EAPOL, sizeof(LLC_EAPOL)) == 0) {
        wifi_trace("heard", frame, length, -1);
        station_up(frame, length, rssi);
        return;
    }

    if (plain && (wifi.pairwise || wifi.group)) {
        wifi.unprotected++;
        return;
    }

    if (wifi.joined) {
        if (station != NULL) {
            station->rate = rtl_rate_100kbps(rx->rate);
        }

        wifi_to_stack(frame, length);
    }
}

/*
 * **What the chip heard**, a bulk IN completion walked packet by packet
 * (`rtl_rx_next`), and the next read out. A frame with a bad CRC is
 * counted and dropped; reports from the chip's processor - TX reports and
 * C2H, which feed the 8188E's rate adaptation, not yet ported - are
 * dropped. A read that failed leaves the bulk IN alone until the dongle is
 * plugged in again, as a Bluetooth adapter's does.
 */
static void take_wifi(struct controller *c, const uint32_t *event)
{
    struct say_line line;
    struct rtl_rx_walk walk;
    struct rtl_rx rx;
    uint32_t code, left;
    unsigned got;
    int r;

    if (!is_wifi(c, event)) {
        return;
    }

    wifi.receiving = false;
    code = TRB_CODE_OF(event[2]);
    left = TRB_LEFT_OF(event[2]);

    if (code != CC_SUCCESS && code != CC_SHORT_PACKET) {
        wifi_about(&line);
        say_text(&line, "a read failed: ");
        say_text(&line, completion_name(code));
        say_text(&line, " (");
        say_dec(&line, code);
        say_text(&line, "); nothing is read from it until it is plugged in "
                        "again");
        say_send(console, &line);
        return;
    }

    got = left < WIFI_RX_BYTES ? WIFI_RX_BYTES - left : 0u;
    memset(&walk, 0, sizeof(walk));

    while ((r = rtl_rx_next(&wifi.rx_ctx, wifi.rx, got, &walk, &rx)) == 1) {
        const uint8_t *frame = wifi.rx + rx.payload_at;


        if (rx.kind != RTL_RX_FRAME || rx.report != 0) {
            continue;
        }

        wifi.frames++;

        if (rx.crc_error) {
            wifi.crc_errors++;
            continue;
        }

        /* The station's radio: every frame to whoever it is for. */
        if (wifi.ready) {
            wifi_route(wifi.rx + rx.payload_at, rx.length, &rx);
            continue;
        }

        /* A management frame: type 0 in Frame Control's bits 2-3. */
        if (rx.length >= 2u && (frame[0] & 0x0Cu) == 0u) {
            wifi.mgmt++;

            if (wifi.channel >= 1u && wifi.channel <= WIFI_CHANNELS) {
                wifi_heard(frame, rx.length, rx.has_rssi ? rx.rssi : 0);
            }
        }
    }

    if (r < 0) {
        wifi.walk_errors++;
    }

    wifi_ask();
}

static void wifi_bringup(struct say_line *line);

/*
 * **The dongle made ready**, in the order every adapter here is (4.3.5):
 * its bulk endpoints' contexts, Configure Endpoint, SET_CONFIGURATION; then
 * the chip's bring-up asked of the watch. False when it is not one, so the
 * other kinds are tried.
 */
static bool use_wifi(struct controller *c, struct device *d,
                     const uint8_t *config, unsigned total,
                     struct say_line *line)
{
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    struct rtl_chip_info info;
    struct usb_vendor_bulk eps;
    uint32_t done[4];
    uint32_t *icc, *slot;
    unsigned last, i;
    long region, mapped, bus;

    if (!rtl_chip_from_usb(c->vendor[d->slot], c->product[d->slot], &info)) {
        return false;
    }

    usb_decode_vendor_bulk(config, total, &eps);

    if (!eps.ok) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": rtl8xxxu: a Realtek ");
        say_text(line, info.name);
        say_text(line, " without a vendor interface (FF FF FF) in its first configuration");
        say_send(console, line);
        return false;
    }

    c->kind_of[d->slot] = USB_KIND_NETWORK;
    c->class_of[d->slot][0] = 0xFFu;
    c->class_of[d->slot][1] = 0xFFu;
    c->class_of[d->slot][2] = 0xFFu;

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": rtl8xxxu: a Realtek ");
    say_text(line, info.name);
    say_text(line, " Wi-Fi chip");

    if (wifi.on) {
        say_text(line, "; left alone, another is in use");
        say_send(console, line);
        return true;
    }

    if (eps.bulk_in == 0u || eps.outs == 0u) {
        say_text(line, "; without the bulk IN and OUT it needs; not driven");
        say_send(console, line);
        return true;
    }

    region = kosmos_mem_create_flags(1, MEM_CONTIGUOUS);
    mapped = region < 0 ? region : kosmos_mem_map(region);
    bus = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region < 0 || mapped < 0 || bus <= 0
        || (!c->ac64 && (uint64_t)bus + PAGE > 0x100000000ull)) {
        if (mapped >= 0 && region >= 0) {
            (void)kosmos_share_unmap((unsigned long)mapped, 1);
        }
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }
        say_text(line, "; no page for what it hears; not driven");
        say_send(console, line);
        return true;
    }

    memset(&wifi, 0, sizeof(wifi));
    wifi.c = c;
    wifi.dev = *d;
    d = &wifi.dev;                      /* the kept device, from here on */
    wifi.slot = d->slot;
    wifi.port = d->port;
    wifi.vendor = c->vendor[d->slot];
    wifi.product = c->product[d->slot];
    wifi.rx_cap = region;
    wifi.rx = (uint8_t *)(uintptr_t)mapped;
    wifi.rx_bus = (uint64_t)bus;
    wifi.in_dci = 2u * eps.bulk_in + 1u;
    /* rtl8xxxu sends on three bulk OUTs at most; any more stay unconfigured. */
    wifi.outs = eps.outs < WIFI_OUTS_MAX ? eps.outs : WIFI_OUTS_MAX;
    last = wifi.in_dci;

    ring_start(&wifi.in,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_WIFI_IN) * PAGE),
               c->bus + (page + DEVICE_PAGE_WIFI_IN) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);
    icc[0] = 0;
    icc[1] = 1u | (1u << wifi.in_dci);

    bt_endpoint(c, d, wifi.in_dci, EP_TYPE_BULK_IN, eps.bulk_in_packet, 0,
                &wifi.in);

    for (i = 0; i < wifi.outs; i++) {
        uintptr_t at = page + DEVICE_PAGE_WIFI_OUT + i;

        wifi.out_dci[i] = 2u * eps.bulk_out[i];
        ring_start(&wifi.out[i], (uint32_t *)(c->mem + at * PAGE),
                   c->bus + at * PAGE);
        bt_endpoint(c, d, wifi.out_dci[i], EP_TYPE_BULK_OUT,
                    eps.bulk_out_packet[i], 0, &wifi.out[i]);
        icc[1] |= 1u << wifi.out_dci[i];
        if (wifi.out_dci[i] > last) {
            last = wifi.out_dci[i];
        }
    }

    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (last << 27);

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_send(console, line);
        say_failure(c, d->port, "Configure Endpoint",
                    "; the Wi-Fi chip is not driven", line);
        (void)kosmos_share_unmap((unsigned long)mapped, 1);
        (void)kosmos_cap_drop(region);
        memset(&wifi, 0, sizeof(wifi));
        return true;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, eps.configuration, 0)) {
        say_send(console, line);
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; the Wi-Fi chip is not driven", line);
        (void)kosmos_share_unmap((unsigned long)mapped, 1);
        (void)kosmos_cap_drop(region);
        memset(&wifi, 0, sizeof(wifi));
        return true;
    }

    wifi.on = true;
    c->driven_of[d->slot] = true;

    say_text(line, ", ");
    say_hex(line, wifi.vendor, 4);
    say_text(line, ":");
    say_hex(line, wifi.product, 4);
    say_text(line, ": interface ");
    say_dec(line, eps.interface);
    say_text(line, ", bulk IN ");
    say_dec(line, eps.bulk_in);
    say_text(line, " and ");
    say_dec(line, eps.outs);
    say_text(line, eps.outs == 1u ? " bulk OUT" : " bulk OUTs");
    say_text(line, "; brought up in steps");
    say_send(console, line);
    wifi_bringup(line);
    return true;
}

/* The journal's region, mapped for a stepper and given back after. */
static bool wifi_journal(void)
{
    long region, mapped;

    if (wifi.journal != NULL) {
        return true;
    }

    region = kosmos_mem_create(WIFI_JOURNAL_PAGES);
    mapped = region < 0 ? region : kosmos_mem_map(region);

    if (region < 0 || mapped < 0) {
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }
        return false;
    }

    wifi.journal_cap = region;
    wifi.journal = (struct rtl_journal *)(uintptr_t)mapped;
    return true;
}

/* Unmapped before the capability goes, as `stick_release_buffer` does. */
static void wifi_journal_free(void)
{
    if (wifi.journal != NULL) {
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)wifi.journal,
                                 WIFI_JOURNAL_PAGES);
        (void)kosmos_cap_drop(wifi.journal_cap);
        wifi.journal = NULL;
    }
}

#define WIFI_JOURNAL_ENTRIES \
    ((unsigned)(WIFI_JOURNAL_PAGES * PAGE / sizeof(struct rtl_journal)))

/*
 * **The bring-up begun** (`rtl_stepper_begin`: the probe, then the start
 * with linux-firmware's file from the image). Nothing is sent here; the
 * watch's next pass takes the first step.
 */
static void wifi_bringup(struct say_line *line)
{
    struct rtl_bus bus = { &wifi, wifi_read, wifi_write, wifi_pause,
                           wifi_now_us };
    const uint8_t *fw = NULL;
    size_t fw_bytes = 0;
    struct rtl_chip_info info;

    if (rtl_chip_from_usb(wifi.vendor, wifi.product, &info)
        && info.firmware != NULL) {
        fw = firmware_find(info.firmware, &fw_bytes);
    }

    if (fw == NULL || !wifi_journal()) {
        wifi_about(line);
        say_text(line, fw == NULL ? "no firmware file for it in the image"
                                  : "no room for its journal");
        say_text(line, "; not driven");
        say_send(console, line);
        return;
    }

    wifi.began = kosmos_ticks();
    wifi.wake_us = 0;
    rtl_stepper_begin(&wifi.stepper, &wifi.rtl, &bus, wifi.vendor,
                      wifi.product, wifi.outs, fw, fw_bytes, wifi.journal,
                      WIFI_JOURNAL_ENTRIES, wifi_now_us(NULL));
    wifi.stepping = true;
}

/* The bring-up ended: one line either way, and the first read out. */
static void wifi_brought_up(int r, struct say_line *line)
{
    const struct rtl_stepper *st = &wifi.stepper;
    unsigned long ms = (unsigned long)((uint64_t)(kosmos_ticks() - wifi.began)
                                       * 1000u / counter_hz);

    wifi_about(line);

    if (r != RTL_OK) {
        say_text(line, "stopped at ");
        say_text(line, rtl_stage_name(wifi.rtl.stage));
        say_text(line, " (");
        if (r < 0) {
            say_text(line, "-");
            say_dec(line, (unsigned long)-r);
        } else {
            say_dec(line, (unsigned long)r);
        }
        say_text(line, r == RTL_ERR_REPLAY ? ", the journal disagreed"
                       : r == RTL_ERR_TOO_BIG ? ", the journal is full"
                       : wifi.rtl.io_failed ? ", a transfer failed" : "");
        say_text(line, ") after ");
        say_dec(line, ms);
        say_text(line, " ms, ");
        say_dec(line, wifi.refused);
        say_text(line, " transfers refused; not driven");
        say_send(console, line);
        return;
    }

    wifi.up = true;
    rtl_dev_rx_ctx(&wifi.rtl, &wifi.rx_ctx);

    say_text(line, wifi.rtl.info.name);
    say_text(line, " up, MAC ");
    wifi_mac(line, wifi.rtl.mac);
    say_text(line, ", firmware ");
    say_dec(line, wifi.rtl.fw.version);
    say_text(line, ".");
    say_dec(line, wifi.rtl.fw.subversion);
    say_text(line, ", cut ");
    say_dec(line, wifi.rtl.chip_cut);
    say_text(line, ", in ");
    say_dec(line, ms);
    say_text(line, " ms: ");
    say_dec(line, st->steps);
    say_text(line, " steps, ");
    say_dec(line, st->done);
    say_text(line, " entries, at most ");
    say_dec(line, st->most_sent);
    say_text(line, " transfers a step");
    say_send(console, line);

    wifi_ask();
}

/*
 * How long the watch may wait before the chip wants it - the stepper's
 * wake, or the end of the sweep's dwell - in milliseconds, no more than
 * `otherwise` and at least one.
 */
static unsigned long wifi_wait_ms(unsigned long otherwise)
{
    unsigned long ms;

    /* Requests in the station's ring are taken on the next pass. */
    if (station != NULL && !wifi.stepping
        && station->down_write != station->down_read) {
        return 1u;
    }

    if (!wifi.on) {
        return otherwise;
    }

    if (wifi.stepping) {
        uint64_t now = wifi_now_us(NULL);

        ms = wifi.wake_us > now
             ? (unsigned long)((wifi.wake_us - now + 999u) / 1000u) : 1u;
    } else if (wifi.up && wifi.channel == 0u) {
        ms = 1u;
    } else if (wifi.up && wifi.channel <= WIFI_CHANNELS) {
        unsigned long passed = kosmos_ticks() - wifi.dwell_from;
        unsigned long dwell = counter_for(WIFI_DWELL_MS);

        ms = passed >= dwell ? 1u
           : (unsigned long)((uint64_t)(dwell - passed) * 1000u / counter_hz)
             + 1u;
    } else {
        return otherwise;
    }

    if (ms == 0) {
        ms = 1u;
    }
    return ms < otherwise ? ms : otherwise;
}

/*------------------------------------------------- the station's, asked */

/* The page frames go out of: the transmit descriptor and the frame after
 * it, one transfer at a time. Its own region, as the read's is. */
static bool wifi_tx_page(void)
{
    long region, mapped, bus;

    if (wifi.tx != NULL) {
        return true;
    }

    region = kosmos_mem_create_flags(1, MEM_CONTIGUOUS);
    mapped = region < 0 ? region : kosmos_mem_map(region);
    bus = mapped < 0 ? mapped : kosmos_mem_phys(region);

    if (region < 0 || mapped < 0 || bus <= 0
        || (!wifi.c->ac64 && (uint64_t)bus + PAGE > 0x100000000ull)) {
        if (mapped >= 0 && region >= 0) {
            (void)kosmos_share_unmap((unsigned long)mapped, 1);
        }
        if (region >= 0) {
            (void)kosmos_cap_drop(region);
        }
        return false;
    }

    wifi.tx_cap = region;
    wifi.tx = (uint8_t *)(uintptr_t)mapped;
    wifi.tx_bus = (uint64_t)bus;
    return true;
}

/* The stack's wire says whether the radio carries anything (`ethring.h`). */
static void wifi_link(void)
{
    if (frames_ring != NULL && frames_wifi) {
        frames_ring->link = wifi.ready && wifi.joined ? ETH_LINK_UP
                                                      : ETH_LINK_DOWN;
    }
}

/*
 * **One 802.11 frame onto the air**, as `rtl8xxxu_tx` sends what mac80211
 * hands it: a sequence number of its own (`ieee80211_tx_h_sequence`, one
 * counter, since nothing here sends QoS data), and - a data frame once the
 * pairwise key is in the chip - the CCMP header mac80211 writes for a key
 * with IEEE80211_KEY_FLAG_GENERATE_IV, the next packet number in it and
 * TXDESC_SEC_AES in the descriptor, so the chip encrypts and adds the MIC.
 * Then the descriptor (`rtl_dev_frame_out`) and one bulk OUT down the
 * endpoint its queue goes to. A transfer is bounded by the bus, as an
 * Ethernet frame's is (`ether_send`); a frame that will not go is counted
 * and the station's timeouts do the rest.
 */
static bool wifi_send(uint8_t *frame, unsigned length)
{
    struct rtl_tx_opts opts;
    const uint8_t *air = frame;
    size_t bytes = 0;
    unsigned ep = 0, moved = 0;
    int r;

    if (!wifi.ready || wifi.lost || wifi.tx == NULL || length < 24u
        || length > WIFI_FRAME_MAX) {
        wifi.send_failed++;
        return false;
    }

    frame[22] = (uint8_t)((wifi.seq << 4) & 0xF0u);
    frame[23] = (uint8_t)(wifi.seq >> 4);
    wifi.seq = (uint16_t)((wifi.seq + 1u) & 0x0FFFu);

    memset(&opts, 0, sizeof(opts));
    opts.ac_queue = RTL_QUEUE_BE;
    /* Before the join, the handshake goes at the lowest rate, as mac80211
     * sends EAPOL; 24 Mbit/s is lost on a weak signal. */
    opts.rate = wifi.rtl.joined ? WIFI_DATA_RATE : RTL_RATE_1M;
    opts.driver_rate = !wifi.rtl.joined;
    opts.security = RTL_SEC_NONE;

    if (((frame[0] >> 2) & 3u) == 2u && !(frame[0] & 0x40u) && wifi.pairwise) {
        if (wifi.tx_pn >= RTL_PN_MAX) {
            wifi.send_failed++;         /* a key worn out: rekeyed first */
            return false;
        }

        r = rtl_ccmp_wrap(wifi_air, sizeof(wifi_air), frame, length,
                          wifi.tx_pn + 1u, wifi.pairwise_index);

        if (r < 0) {
            wifi.send_failed++;
            return false;
        }

        wifi.tx_pn++;
        air = wifi_air;
        length = (unsigned)r;
        opts.security = RTL_SEC_AES;
    }

    r = rtl_dev_frame_out(&wifi.rtl, air, length, &opts, wifi.tx, PAGE,
                          &bytes, &ep);

    if (r != RTL_OK || ep >= wifi.outs
        || !bulk(wifi.c, wifi.slot, wifi.out_dci[ep], &wifi.out[ep],
                 wifi.tx_bus, (unsigned)bytes, &moved, ANSWER_MS)
        || moved != bytes) {
        wifi_trace("sent", frame, length, 0);
        (void)wifi_present(&wifi);
        wifi.send_failed++;
        return false;
    }

    wifi_trace("sent", frame, length, 1);
    wifi.sent++;
    wifi.last_sent = kosmos_ticks();
    return true;
}

/*
 * A null data frame to the access point when nothing has been sent for a
 * while. An access point sends away a station it thinks has gone, after
 * about five minutes quiet, and a machine whose cable carries is quiet.
 */
static void wifi_keepalive(void)
{
    uint8_t frame[24];

    if (!wifi.joined || kosmos_ticks() - wifi.last_sent < counter_for(WIFI_KEEPALIVE_MS)) {
        return;
    }

    memset(frame, 0, sizeof(frame));
    frame[0] = 0x48u;                   /* data, subtype null function */
    frame[1] = 0x01u;                   /* to the distribution system */
    memcpy(frame + 4, wifi.bssid, 6);
    memcpy(frame + 10, wifi.rtl.mac, 6);
    memcpy(frame + 16, wifi.bssid, 6);
    if (!wifi_send(frame, sizeof(frame))) {
        wifi.last_sent = kosmos_ticks();  /* tried; again after the same wait */
    }
}

/* A request finished: counted in the ring, and a failure said there and
 * in the log. The failure's words go before `failed` is published. */
static void station_finished(unsigned kind, int r, struct say_line *line)
{
    if (station == NULL) {
        return;
    }

    if (r != RTL_OK) {
        station->failed_kind = kind;
        station->failed_result = r;
        wifi_ring_publish(&station->failed, station->failed + 1u);

        wifi_about(line);
        say_text(line, kind == WIFI_DOWN_TUNE ? "a tune"
                       : kind == WIFI_DOWN_KEY ? "a key"
                       : kind == WIFI_DOWN_JOIN ? "a join"
                       : kind == WIFI_DOWN_LEAVE ? "a leave" : "a request");
        say_text(line, " the station asked for failed (");
        if (r < 0) {
            say_text(line, "-");
            say_dec(line, (unsigned long)-r);
        } else {
            say_dec(line, (unsigned long)r);
        }
        say_text(line, wifi.rtl.io_failed ? ", a transfer failed)" : ")");
        say_send(console, line);
    }

    wifi_ring_publish(&station->done, station->done + 1u);
    station_more = true;
}

/* A stepped task begun for the station; false when there is no journal. */
static bool station_task(unsigned kind)
{
    if (!wifi_journal()) {
        return false;
    }

    wifi.task_kind = (uint8_t)kind;
    wifi.wake_us = 0;
    wifi.stepping = true;
    return true;
}

/* What a task the station asked for came to, once its last step is taken. */
static void station_task_done(int r, struct say_line *line)
{
    unsigned t;

    switch (wifi.task_kind) {
    case WIFI_DOWN_TUNE:
        if (r == RTL_OK && station != NULL) {
            station->channel = wifi.rtl.channel;
        }
        break;

    case WIFI_DOWN_KEY:
        if (r != RTL_OK) {
            break;
        }

        wifi_about(line);

        if (wifi.pending_pairwise) {
            wifi.pairwise = true;
            wifi.pairwise_index = wifi.pending_index;
            wifi.tx_pn = 0;
            for (t = 0; t < 17u; t++) {
                wifi.rx_pn[0][t] = 0;
            }
            say_text(line, "a pairwise key in CAM slot ");
        } else {
            wifi.group = true;
            wifi.group_index = wifi.pending_index;
            for (t = 0; t < 17u; t++) {
                wifi.rx_pn[1][t] = wifi.pending_rsc;
            }
            say_text(line, "a group key in CAM slot ");
        }

        say_dec(line, (unsigned long)(wifi.stepper.slot < 0
                                      ? 0 : wifi.stepper.slot));
        say_text(line, ", key id ");
        say_dec(line, wifi.pending_index);
        say_text(line, "; CCMP in the chip");
        say_send(console, line);
        break;

    case WIFI_DOWN_JOIN:
        if (r != RTL_OK) {
            break;
        }

        wifi.joined = true;
        station->rate = 0;
        wifi_link();
        wifi_about(line);
        say_text(line, "joined ");
        wifi_mac(line, wifi.bssid);
        say_text(line, " in the chip, association ");
        say_dec(line, wifi.aid);
        say_text(line, frames_wifi ? "; the stack's wire is up"
                                   : "; the stack's wire is not the radio's");
        say_send(console, line);
        break;

    default:
        break;
    }

    station_finished(wifi.task_kind, r, line);
    wifi.task_kind = 0;
}

/*
 * **What the station asked for, in the order it asked** (`wifiring.h`):
 * frames sent, up to WIFI_SENDS_A_PASS a pass so the watch goes round; a
 * tune, a key, a join or a leave begun as a stepped task, and nothing
 * after it taken until that task has ended - which is what keeps message
 * 4 of the handshake ahead of the key it asks for. With no radio, every
 * request is taken and fails, so the station hears at once.
 */
static void serve_station(struct say_line *line)
{
    unsigned sends = 0;

    if (station == NULL) {
        return;
    }

    while (!wifi.stepping) {
        uint32_t read = station->down_read;
        uint32_t write = wifi_ring_acquire(&station->down_write);
        struct wifi_slot *slot;
        uint8_t *at;
        uint32_t length;
        unsigned kind;
        bool begun = false;
        int r = RTL_OK;

        if (write == read) {
            break;
        }

        slot = &station->down_slot[read % WIFI_RING_SLOTS];
        at = wifi_ring_down(station, read);
        length = slot->length;
        kind = slot->kind;

        if (kind == WIFI_DOWN_FRAME && sends == WIFI_SENDS_A_PASS) {
            break;                      /* the rest on the next pass */
        }

        if (!wifi.ready || length > WIFI_RING_SLOT) {
            r = !wifi.ready ? RTL_ERR_CHIP : RTL_ERR_MALFORMED;
        } else {
            switch (kind) {
            case WIFI_DOWN_FRAME:
                sends++;
                if (length > WIFI_FRAME_MAX) {
                    wifi.send_failed++;
                    break;
                }
                memcpy(wifi_frame, at, length);
                (void)wifi_send(wifi_frame, length);
                break;

            case WIFI_DOWN_TUNE: {
                struct wifi_tune tune;

                if (length < sizeof(tune)) {
                    r = RTL_ERR_MALFORMED;
                    break;
                }
                memcpy(&tune, at, sizeof(tune));

                if (tune.channel < 1u || tune.channel > WIFI_CHANNELS) {
                    r = RTL_ERR_MALFORMED;
                } else if (tune.channel != wifi.rtl.channel) {
                    if (!station_task(kind)) {
                        r = RTL_ERR_TOO_BIG;
                        break;
                    }
                    rtl_stepper_tune(&wifi.stepper, &wifi.rtl, tune.channel,
                                     wifi.journal, WIFI_JOURNAL_ENTRIES,
                                     wifi_now_us(NULL));
                    begun = true;
                } else {
                    station->channel = wifi.rtl.channel;
                }
                break;
            }

            case WIFI_DOWN_KEY: {
                struct wifi_key key;
                unsigned i;

                memset(&key, 0, sizeof(key));
                if (length >= sizeof(key)) {
                    memcpy(&key, at, sizeof(key));
                }
                /* The key is between the station and this driver: its
                 * slot is wiped as soon as it is read. */
                memset(at, 0, length < WIFI_RING_SLOT ? length : WIFI_RING_SLOT);

                if (length < sizeof(key) || key.cipher != RTL_CIPHER_CCMP
                    || key.length != 16u || key.index > 3u) {
                    r = RTL_ERR_MALFORMED;
                } else if (!station_task(kind)) {
                    r = RTL_ERR_TOO_BIG;
                } else {
                    wifi.pending_pairwise = key.pairwise != 0;
                    wifi.pending_index = key.index;
                    wifi.pending_rsc = 0;
                    for (i = 0; i < 6u; i++) {
                        wifi.pending_rsc |= (uint64_t)key.rsc[i] << (8u * i);
                    }
                    rtl_stepper_key(&wifi.stepper, &wifi.rtl,
                                    key.pairwise != 0, key.index, key.addr,
                                    RTL_CIPHER_CCMP, key.key, 16u,
                                    wifi.journal, WIFI_JOURNAL_ENTRIES,
                                    wifi_now_us(NULL));
                    begun = true;
                }
                memset(&key, 0, sizeof(key));
                break;
            }

            case WIFI_DOWN_JOIN: {
                struct wifi_join join;

                if (length < sizeof(join)) {
                    r = RTL_ERR_MALFORMED;
                    break;
                }
                memcpy(&join, at, sizeof(join));

                if (join.aid == 0 || join.aid > 2007u
                    || !station_task(kind)) {
                    r = join.aid == 0 || join.aid > 2007u ? RTL_ERR_MALFORMED
                                                          : RTL_ERR_TOO_BIG;
                    break;
                }
                memcpy(wifi.bssid, join.bssid, sizeof(wifi.bssid));
                wifi.aid = join.aid;
                rtl_stepper_join(&wifi.stepper, &wifi.rtl, join.bssid,
                                 join.aid, wifi.journal, WIFI_JOURNAL_ENTRIES,
                                 wifi_now_us(NULL));
                begun = true;
                break;
            }

            case WIFI_DOWN_LEAVE:
                /* Nothing carries from here, whatever the chip says. */
                wifi.joined = false;
                wifi.pairwise = false;
                wifi.group = false;
                wifi_link();

                if (!station_task(kind)) {
                    r = RTL_ERR_TOO_BIG;
                    break;
                }
                rtl_stepper_leave(&wifi.stepper, &wifi.rtl, wifi.journal,
                                  WIFI_JOURNAL_ENTRIES, wifi_now_us(NULL));
                begun = true;
                break;

            default:
                r = RTL_ERR_MALFORMED;
                break;
            }
        }

        wifi_ring_publish(&station->down_read, read + 1u);

        if (!begun) {
            if (kind == WIFI_DOWN_FRAME && r == RTL_OK) {
                wifi_ring_publish(&station->done, station->done + 1u);
            } else {
                station_finished(kind, r, line);
            }
        }
    }
}

/* News for the station since the last look, in one pulse. */
static void station_flush(void)
{
    if (station_more) {
        station_more = false;
        station_pulse(WIFI_PULSE_MORE);
    }
}

/*
 * **The radio handed to the station**, once the sweep is over: its page
 * for sending, a generation of its own, the ring's words written and the
 * station pulsed. A station that attaches later reads the same words.
 */
static void wifi_offer(struct say_line *line)
{
    wifi_about(line);

    if (!wifi_tx_page()) {
        say_text(line, "no page to send from; the station does not get it");
        say_send(console, line);
        return;
    }

    wifi.ready = true;
    radio_generation++;
    station_publish();
    station_pulse(WIFI_PULSE_RADIO);

    say_text(line, "the radio is the station's");
    say_text(line, station != NULL ? " (attached)" : " (none attached yet)");
    say_text(line, frames_ring == NULL ? "; the stack's USB wire is free"
                   : frames_wifi ? "; the stack's USB wire is the radio's"
                   : "; the stack's USB wire is an adapter's");
    say_send(console, line);
}

/*
 * **The watch's turn for the chip**: one step of the bring-up or of a
 * tune when its time has come, or the sweep moved on a channel when the
 * dwell on this one is over - never more than one step a pass.
 */
static void serve_wifi_chip(struct say_line *line);

/* The station after one that ended is asked for its ring, once: it attaches,
 * and is given the radio, when it hears this. */
static void station_look(void)
{
    static uint64_t looked_at;
    static uint32_t asked_for;          /* the ended one's process */
    uint64_t now = kosmos_ticks();

    if (station == NULL || station_pid == asked_for || now - looked_at < counter_for(1000)) {
        return;
    }

    looked_at = now;

    if (kosmos_process_ended(station_pid)) {
        asked_for = station_pid;
        station_pulse(WIFI_PULSE_DRIVER);
    }
}

static void serve_wifi(struct say_line *line)
{
    serve_station(line);
    serve_wifi_chip(line);
    serve_station(line);                /* what a task's end let through */
    wifi_keepalive();
    station_look();
    station_flush();
}

static void serve_wifi_chip(struct say_line *line)
{
    uint64_t wake = 0;
    unsigned next;
    int r;

    if (!wifi.on) {
        return;
    }

    if (wifi.stepping) {
        r = rtl_stepper_step(&wifi.stepper, wifi_now_us(NULL), &wake);

        if (r == RTL_MORE) {
            wifi.wake_us = wake;
            return;
        }

        wifi.stepping = false;
        wifi_journal_free();

        if (wifi.stepper.task == RTL_TASK_BRINGUP) {
            wifi_brought_up(r, line);
        } else if (wifi.ready) {
            station_task_done(r, line);
        } else if (r != RTL_OK) {
            wifi_about(line);
            say_text(line, "channel ");
            say_dec(line, wifi.channel);
            say_text(line, " would not tune; the sweep stops");
            say_send(console, line);
            wifi.channel = WIFI_CHANNELS + 1u;
        } else {
            wifi.dwell_from = kosmos_ticks();
        }
        return;
    }

    if (!wifi.up || wifi.ready || wifi.channel > WIFI_CHANNELS
        || (wifi.channel != 0u
            && kosmos_ticks() - wifi.dwell_from < counter_for(WIFI_DWELL_MS))) {
        return;
    }

    next = wifi.channel + 1u;

    if (next > WIFI_CHANNELS) {
        wifi.channel = next;
        wifi_about(line);
        say_text(line, "swept channels 1 to 13: ");
        say_dec(line, wifi.nheard);
        say_text(line, wifi.nheard == 1u ? " network, " : " networks, ");
        say_dec(line, wifi.frames);
        say_text(line, " frames (");
        say_dec(line, wifi.mgmt);
        say_text(line, " management, ");
        say_dec(line, wifi.beacons);
        say_text(line, " beacons read, ");
        say_dec(line, wifi.crc_errors);
        say_text(line, " CRC errors, ");
        say_dec(line, wifi.walk_errors);
        say_text(line, " reads that would not walk)");
        say_send(console, line);
        wifi_offer(line);
        return;
    }

    /* The tune to the next channel, stepped as the bring-up is; what is
     * heard meanwhile is said under the channel it is going to. */
    if (!wifi_journal()) {
        wifi.channel = WIFI_CHANNELS + 1u;
        return;
    }

    wifi.channel = next;
    wifi.wake_us = 0;
    rtl_stepper_tune(&wifi.stepper, &wifi.rtl, next, wifi.journal,
                     WIFI_JOURNAL_ENTRIES, wifi_now_us(NULL));
    wifi.stepping = true;
}

/*
 * A USB Ethernet adapter unplugged: its frames' page is given back, and the
 * stack's ring let go if it was this adapter's. The stack's next SEND finds
 * no adapter, and it attaches again to whatever is plugged in later.
 */
static void ethernet_gone(struct controller *c, unsigned slot)
{
    struct ether *e = &c->ether[slot];

    if (e->frames != 0) {
        (void)kosmos_share_unmap((unsigned long)e->frames, ETHER_PAGES);
        (void)kosmos_cap_drop(e->frames_cap);
    }

    memset(e, 0, sizeof(*e));

    if (frames_ring != NULL && !frames_wifi && frames_on == c && frames_slot == slot) {
        frames_ring->link = ETH_LINK_DOWN;
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)frames_ring,
                                 (ETH_RING_REGION + 4095u) / 4096u);
        (void)kosmos_cap_drop(frames_ring_cap);
        frames_ring = NULL;
        frames_ring_cap = -1;
        frames_on = NULL;
        frames_slot = 0;
    }
}

/* The dongle unplugged: a line, its page given back, and the chip forgotten
 * - it lost its power with its port, so there is nothing to stop. */
static void wifi_gone(struct controller *c, unsigned slot,
                      struct say_line *line)
{
    if (!wifi.on || wifi.c != c || wifi.slot != slot) {
        return;
    }

    wifi_about(line);
    say_text(line, "the Wi-Fi chip gone, after ");
    say_dec(line, wifi.frames);
    say_text(line, " frames and ");
    say_dec(line, wifi.nheard);
    say_text(line, wifi.nheard == 1u ? " network heard" : " networks heard");
    say_send(console, line);

    if (wifi.rx != NULL) {
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)wifi.rx, 1);
        (void)kosmos_cap_drop(wifi.rx_cap);
    }

    if (wifi.tx != NULL) {
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)wifi.tx, 1);
        (void)kosmos_cap_drop(wifi.tx_cap);
    }

    /* A task under way for the station ends with the chip. */
    if (wifi.stepping && wifi.ready && wifi.task_kind != 0) {
        station_finished(wifi.task_kind, RTL_ERR_CHIP, line);
    }

    wifi_journal_free();
    memset(&wifi, 0, sizeof(wifi));

    /* The station told, and the stack's wire let go: its next SEND finds
     * no ring, and it attaches to whatever adapter there is then. */
    station_publish();
    station_pulse(WIFI_PULSE_RADIO);
    station_flush();

    if (frames_wifi && frames_ring != NULL) {
        frames_ring->link = ETH_LINK_DOWN;
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)frames_ring,
                                 (ETH_RING_REGION + 4095u) / 4096u);
        (void)kosmos_cap_drop(frames_ring_cap);
        frames_ring = NULL;
        frames_ring_cap = -1;
    }
    frames_wifi = false;
}

/* Whether a configuration holds something `use_device` goes on to use. */
static bool usable(enum usb_config_kind kind)
{
    return kind == USB_CONFIG_BOOT_MOUSE || kind == USB_CONFIG_BULK_ONLY
        || kind == USB_CONFIG_XBOX360 || kind == USB_CONFIG_XBOXONE
        || kind == USB_CONFIG_BOOT_KEYBOARD;
}

/* How many of a device's configurations are asked for before it is said to
 * be none of these. Every device found so far has one or two. */
#define CONFIGS_TRIED       8u

/*
 * A device that has just said what it is, asked whether it is a mouse or a
 * stick this can use - and if it is, made ready to be used.
 *
 * **Every configuration it has, until one is of use.** The first is the one
 * nearly every device is used in, and the only one a mouse, a stick or a pad
 * has ever offered; so the others are asked for only when it is none of
 * those. The RTL8153 Ethernet adapter is why they are asked for at all: its
 * first configuration is Realtek's own interface, and the standard one,
 * CDC-ECM, is its second (`roadmap.md` 5m). A device that is nothing here in
 * any of them is said by its first interface's class, where it used to be
 * passed over in silence.
 *
 * **Its configuration**, asked for twice: nine bytes for the total length,
 * then all of it, walked by `usb_decode.c`. A HID boot mouse - subclass 1,
 * protocol 2 - with an interrupt IN endpoint is the one kind taken. Any other
 * HID device is said and left alone.
 *
 * **Then the controller before the device**, the order 4.3.5 gives: Configure
 * Endpoint with the endpoint's context first, because a SET_CONFIGURATION
 * after one that failed is undefined behaviour; then SET_CONFIGURATION.
 *
 * **Then its Report descriptor, and the protocol that follows from it.** A
 * boot mouse's boot report is fixed (HID 1.11 B.2), and this used to ask for
 * the boot protocol and read bytes 0, 1 and 2. QEMU's mouse obeys. The
 * ThinkPad's 04d9:fc38 took the request without an error and went on sending
 * its own reports, and the arrow went down when the mouse moved right. So the
 * descriptor is asked of the interface (7.1.1), and when it lays out relative
 * X and Y in a report that fits a packet the mouse is put in the report
 * protocol and read by what it said; when it does not, the boot protocol and
 * the boot report, as before. The host sets the protocol either way rather
 * than assume it (7.2.6). SET_IDLE is not sent: a boot mouse need not support
 * it (Appendix G), and a mouse's idle rate starts at infinity - a report only
 * when something changes - which is what is wanted (7.2.4).
 *
 * **A SuperSpeed mouse is said and not read**: its endpoint's largest payload
 * an interval comes from a companion descriptor this does not walk (4.14.2).
 *
 * **A stick** - mass storage, SCSI over Bulk-Only - goes to `use_stick`, and
 * mass storage it cannot speak to is said.
 */
/*
 * **A keyboard's own mouse** (`usb.md` 9f): a receiver that pairs a mouse
 * and a keyboard, or a cover whose touchpad starts as a mouse. Every HID
 * interface but the keyboard's and the media keys' has its Report
 * descriptor read and said; the first that lays out relative X and Y, or is
 * a boot mouse, is read as a mouse on the device's last two pages.
 */
static void use_pointer(struct controller *c, struct device *d,
                        const struct usb_hid_interface *hid, unsigned nhid,
                        unsigned keyboard, uintptr_t page,
                        struct say_line *line)
{
    struct mouse *p = &c->pointer[d->slot];
    unsigned media_dci = c->mouse[d->slot].media_dci;
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned i, dci, last, payload;
    const struct usb_hid_interface *h = NULL;
    bool boot = false;

    memset(p, 0, sizeof(*p));

    for (i = 0; i < nhid; i++) {
        const struct usb_hid_interface *t = &hid[i];

        if (t->interface == keyboard || 2u * t->endpoint + 1u == media_dci
            || t->endpoint == 0 || t->packet == 0 || t->packet > PAGE
            || t->report_length == 0 || t->report_length > PAGE
            || !control_in(c, d, GET_HID_DESCRIPTOR, DESC_REPORT,
                           t->interface, t->report_length)) {
            continue;
        }

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": interface ");
        say_dec(line, t->interface);
        say_text(line, ", subclass ");
        say_dec(line, t->subclass);
        say_text(line, ", protocol ");
        say_dec(line, t->protocol);
        say_send(console, line);
        say_descriptor(c, d->port, "its Report descriptor", d->buffer,
                       t->report_length, 1024u, line);

        usb_decode_mouse_report(d->buffer, t->report_length, &p->layout);

        if (p->layout.ok || (t->subclass == 1u && t->protocol == 2u)) {
            h = t;
            boot = !p->layout.ok;
            break;
        }
    }

    if (h == NULL) {
        memset(p, 0, sizeof(*p));
        return;
    }

    dci = 2u * h->endpoint + 1u;
    payload = h->packet * (h->extra + 1u);
    p->port = d->port;
    p->dci = dci;
    p->length = h->packet;
    p->report = (uint8_t *)(c->mem + (page + DEVICE_PAGE_POINT_REPORT) * PAGE);
    p->report_bus = c->bus + (page + DEVICE_PAGE_POINT_REPORT) * PAGE;
    ring_start(&p->ring,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_POINT_RING) * PAGE),
               c->bus + (page + DEVICE_PAGE_POINT_RING) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);
    ep = context(c, d->input, dci + 1u);

    icc[0] = 0;
    icc[1] = 1u | (1u << dci);
    last = (slot[0] >> 27) & 0x1Fu;

    if (dci > last) {
        slot[0] = (slot[0] & ~(0x1Fu << 27)) | (dci << 27);
    }

    memset(ep, 0, c->context);
    ep[0] = interval_for(d->speed, h->interval) << 16;
    ep[1] = ((uint32_t)h->packet << 16) | ((uint32_t)h->extra << 8)
          | (7u << 3) | (3u << 1);
    ep[2] = (uint32_t)p->ring.bus | 1u;
    ep[3] = (uint32_t)(p->ring.bus >> 32);
    ep[4] = (payload << 16) | p->length;

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        memset(p, 0, sizeof(*p));
        say_failure(c, d->port, "Configure Endpoint for its mouse",
                    "; it is not read", line);
        return;
    }

    if (!control_nodata(c, d, SET_PROTOCOL,
                        boot ? PROTOCOL_BOOT : PROTOCOL_REPORT, h->interface)) {
        ep0_recover(c, d);
    }

    p->reading = true;
    ask_for_pointer(c, d->slot);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": and a mouse, read from endpoint ");
    say_dec(line, h->endpoint);
    say_text(line, " of interface ");
    say_dec(line, h->interface);

    if (p->layout.ok) {
        say_text(line, ", report ID ");
        say_dec(line, p->layout.id);
        say_text(line, ", X from bit ");
        say_dec(line, p->layout.x_at);
        say_text(line, " in ");
        say_dec(line, p->layout.x_bits);
    } else {
        say_text(line, ", as a boot mouse");
    }

    say_send(console, line);
}

/*
 * **A keyboard's other interfaces, read and set aside** (`usb.md` 9g): the
 * Surface's Type Cover resets itself when an interface's reports are never
 * collected. Every HID interface with an interrupt IN endpoint that the
 * typing, the media keys and the mouse did not take is read, up to
 * `DRAINS_MAX`, into one page whose contents are not used.
 */
static void use_drains(struct controller *c, struct device *d,
                       const struct usb_hid_interface *hid, unsigned nhid,
                       unsigned keyboard, uintptr_t page,
                       struct say_line *line)
{
    unsigned taken[2] = { c->mouse[d->slot].media_dci, c->pointer[d->slot].dci };
    unsigned i, k = 0;

    c->drained[d->slot] = (uint8_t *)(c->mem + (page + DEVICE_PAGE_DRAINED) * PAGE);
    c->drained_bus[d->slot] = c->bus + (page + DEVICE_PAGE_DRAINED) * PAGE;

    for (i = 0; i < nhid && k < DRAINS_MAX; i++) {
        const struct usb_hid_interface *t = &hid[i];
        struct drain *dr = &c->drain[d->slot][k];
        unsigned dci = 2u * t->endpoint + 1u, last;
        uint32_t done[4];
        uint32_t *icc, *slot, *ep;

        if (t->interface == keyboard || t->endpoint == 0 || t->packet == 0
            || t->packet > PAGE || dci == taken[0] || dci == taken[1]) {
            continue;
        }

        memset(dr, 0, sizeof(*dr));
        ring_start(&dr->ring,
                   (uint32_t *)(c->mem + (page + DEVICE_PAGE_DRAIN + k) * PAGE),
                   c->bus + (page + DEVICE_PAGE_DRAIN + k) * PAGE);

        icc = context(c, d->input, 0);
        slot = context(c, d->input, 1);
        ep = context(c, d->input, dci + 1u);

        icc[0] = 0;
        icc[1] = 1u | (1u << dci);
        last = (slot[0] >> 27) & 0x1Fu;

        if (dci > last) {
            slot[0] = (slot[0] & ~(0x1Fu << 27)) | (dci << 27);
        }

        memset(ep, 0, c->context);
        ep[0] = interval_for(d->speed, t->interval) << 16;
        ep[1] = ((uint32_t)t->packet << 16) | ((uint32_t)t->extra << 8)
              | (7u << 3) | (3u << 1);
        ep[2] = (uint32_t)dr->ring.bus | 1u;
        ep[3] = (uint32_t)(dr->ring.bus >> 32);
        ep[4] = ((t->packet * (t->extra + 1u)) << 16) | t->packet;

        if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                     TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
            say_failure(c, d->port, "Configure Endpoint for an interface set "
                        "aside", "", line);
            continue;
        }

        dr->dci = dci;
        dr->length = t->packet;
        dr->interface = t->interface;
        ask_for_drain(c, d->slot, k);
        k++;

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": interface ");
        say_dec(line, t->interface);
        say_text(line, " read from endpoint ");
        say_dec(line, t->endpoint);
        say_text(line, ", its reports set aside");
        say_send(console, line);
    }
}

/*
 * **A keyboard's media keys** (`usb.md` 9d): its other HID interfaces, in
 * order, each Report descriptor asked for and read until one lays out the
 * Consumer page or Apple's Fn - then that interface's endpoint added to the
 * configured device with a second Configure Endpoint (4.6.6: the slot and the
 * new endpoint added, nothing dropped), its ring and its reports on the two
 * pages of the device's own a keyboard does not use. Every descriptor read
 * is said, so a keyboard whose keys are not found shows why.
 */
static void use_media(struct controller *c, struct device *d,
                      const struct usb_hid_interface *hid, unsigned nhid,
                      unsigned keyboard, uintptr_t page, struct say_line *line)
{
    struct mouse *m = &c->mouse[d->slot];
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned i, dci, last, payload;
    const struct usb_hid_interface *h = NULL;

    for (i = 0; i < nhid; i++) {
        if (hid[i].interface == keyboard || hid[i].report_length == 0
            || hid[i].report_length > PAGE || hid[i].packet > PAGE
            || !control_in(c, d, GET_HID_DESCRIPTOR, DESC_REPORT,
                           hid[i].interface, hid[i].report_length)) {
            continue;
        }

        say_descriptor(c, d->port, "its other interface's Report descriptor",
                       d->buffer, hid[i].report_length, 512u, line);
        usb_decode_media_report(d->buffer, hid[i].report_length,
                                &m->media_layout);

        if (m->media_layout.ok) {
            h = &hid[i];
            break;
        }
    }

    if (h == NULL) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, m->apple ? ": no media keys of its own; F7 to F12 are"
                                  " them, as on a Mac"
                                : ": no media keys this reads");
        say_send(console, line);
        return;
    }

    dci = 2u * h->endpoint + 1u;
    payload = h->packet * (h->extra + 1u);
    m->media_dci = dci;
    m->media_length = h->packet;
    m->media = (uint8_t *)(c->mem + (page + DEVICE_PAGE_PAD_SAY) * PAGE);
    m->media_bus = c->bus + (page + DEVICE_PAGE_PAD_SAY) * PAGE;
    ring_start(&m->media_ring,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_PAD_OUT) * PAGE),
               c->bus + (page + DEVICE_PAGE_PAD_OUT) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);
    ep = context(c, d->input, dci + 1u);

    icc[0] = 0;
    icc[1] = 1u | (1u << dci);
    last = (slot[0] >> 27) & 0x1Fu;

    if (dci > last) {
        slot[0] = (slot[0] & ~(0x1Fu << 27)) | (dci << 27);
    }

    memset(ep, 0, c->context);
    ep[0] = interval_for(d->speed, h->interval) << 16;
    ep[1] = ((uint32_t)h->packet << 16) | ((uint32_t)h->extra << 8)
          | (7u << 3) | (3u << 1);
    ep[2] = (uint32_t)m->media_ring.bus | 1u;
    ep[3] = (uint32_t)(m->media_ring.bus >> 32);
    ep[4] = (payload << 16) | m->media_length;

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        m->media_dci = 0;
        say_failure(c, d->port, "Configure Endpoint for the media keys",
                    "; they are not read", line);
        return;
    }

    /*
     * **SET_IDLE, an idle rate of zero, to the media keys' interface**
     * (HID 1.11 7.2.4: wValue's high byte the duration, zero for
     * indefinite, its low byte the report ID, zero for all of them; wIndex
     * the interface). Zero is what a report-on-change device starts at, and
     * saying it costs nothing; a receiver like Diego's Redragon K652's
     * (25a7:fa70) showed a layout and sent nothing on this interface,
     * and some keep an interface quiet until the host has spoken to it
     * (`usb.md` 9d). A device that does not take the request stalls it,
     * which is said and is not a reason to stop.
     */
    if (!control_nodata(c, d, SET_IDLE, 0, h->interface)) {
        ep0_recover(c, d);
        say_failure(c, d->port, "SET_IDLE for the media keys",
                    "; read anyway", line);
    }

    m->media_reading = true;
    ask_for_media(c, d->slot);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": its media keys, read from endpoint ");
    say_dec(line, h->endpoint);
    say_text(line, " of interface ");
    say_dec(line, h->interface);
    say_text(line, ": ");
    say_dec(line, m->media_layout.nkeys);
    say_text(line, " keys and ");
    say_dec(line, m->media_layout.narrays);
    say_text(line, m->media_layout.narrays == 1 ? " list" : " lists");
    if (m->media_layout.fn) {
        say_text(line, ", and Fn");
    }
    if (m->apple) {
        say_text(line, "; F7 to F12 are them unless Fn is held, as on a Mac");
    }
    say_send(console, line);

    /* Where each list is, so a report under another ID is seen as one. */
    for (i = 0; i < m->media_layout.narrays; i++) {
        const struct usb_media_array *a = &m->media_layout.arrays[i];

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": media list under ID ");
        say_dec(line, a->id);
        say_text(line, ", ");
        say_dec(line, a->count);
        say_text(line, " of ");
        say_dec(line, a->bits);
        say_text(line, " bits from bit ");
        say_dec(line, a->at);
        say_text(line, ", usages 0x");
        say_hex(line, a->usage_min, 3);
        say_text(line, " to 0x");
        say_hex(line, a->usage_max, 3);
        say_send(console, line);
    }
}

static void use_hub(struct controller *c, struct device *d,
                    struct say_line *line);

static void use_device(struct controller *c, struct device *d,
                       struct say_line *line)
{
    struct mouse *m = &c->mouse[d->slot];
    uintptr_t page = PAGE_DEVICES + (d->slot - 1u) * PAGES_A_DEVICE;
    struct usb_config found, first;
    struct usb_ecm ecm;
    uint32_t done[4];
    uint32_t *icc, *slot, *ep;
    unsigned total, dci, interval, payload, index, count;
    const char *why = "it gave no Report descriptor";

    memset(m, 0, sizeof(*m));
    memset(&first, 0, sizeof(first));

    if (c->class_of[d->slot][0] == 9u) {
        use_hub(c, d, line);
        return;
    }

    count = d->configurations == 0u ? 1u : d->configurations;
    count = count > CONFIGS_TRIED ? CONFIGS_TRIED : count;

    for (index = 0; index < count; index++) {
        if (!read_configuration(c, d, index, line, &total)) {
            return;
        }

        usb_decode_config(d->buffer, total, &found);

        if (index == 0) {
            first = found;
        }

        /* A Realtek Wi-Fi chip (`docs/wifi.md` W7): by its USB id, which
         * no other kind here answers to, and its FFh interface. Asked
         * first, as a chip may keep its driver disc's storage beside it. */
        if (use_wifi(c, d, d->buffer, total, line)) {
            return;
        }

        if (usable(found.kind)) {
            break;
        }

        usb_decode_ecm(d->buffer, total, &ecm);

        if (ecm.ok) {
            c->kind_of[d->slot] = USB_KIND_NETWORK;
            c->driven_of[d->slot] = true;
            use_ethernet(c, d, &ecm, line);
            return;
        }

        /* A camera (`usb.md` §11): static, because it is two kilobytes of
         * sizes and settings and the driver's stack is not the place. */
        {
            static struct uvc_camera camera;

            uvc_decode_config(d->buffer, total, &camera);

            if (camera.ok) {
                c->kind_of[d->slot] = USB_KIND_CAMERA;
                c->driven_of[d->slot] = true;
                use_camera(c, d, &camera, line);
                return;
            }
        }

        /* A Bluetooth adapter (`bluetooth.md` B1). */
        {
            struct usb_bluetooth bt;

            btusb_decode_config(d->buffer, total, c->vendor[d->slot], &bt);

            if (bt.ok) {
                c->kind_of[d->slot] = USB_KIND_BLUETOOTH;
                c->driven_of[d->slot] = true;
                use_bluetooth(c, d, &bt, line);
                return;
            }
        }

        /* A MIDI keyboard or controller (`usb.md` §12). */
        {
            static struct usb_midi midi;

            midi_decode_config(d->buffer, total, &midi);

            if (midi.ok) {
                c->kind_of[d->slot] = USB_KIND_MIDI;
                c->driven_of[d->slot] = true;
                use_midi(c, d, &midi, line);
                return;
            }
        }

        /* A speaker, headphones, a microphone (`usbaudio.md` U1). After
         * MIDI's, because a MIDI keyboard has an AudioControl interface too
         * - and no setting that carries sound, so this would refuse it. */
        {
            static struct uac_device audio;

            uac_decode_config(d->buffer, total, &audio);

            if (audio.ok) {
                c->kind_of[d->slot] = USB_KIND_AUDIO;
                c->driven_of[d->slot] = true;
                say_descriptor(c, d->port, "its configuration", d->buffer,
                               total, 512u, line);
                use_audio(c, d, &audio, line);
                return;
            }
        }
    }

    /* None of them: what is said is about the first, as it always was. */
    if (index == count) {
        found = first;
    }

    /* What it is, as this decided it, for `USB_OP_LIST`: driven where the
     * branches below read it, not where they say they do not. */
    if (found.first_class != 0) {
        c->class_of[d->slot][0] = found.first_class;
        c->class_of[d->slot][1] = found.first_subclass;
        c->class_of[d->slot][2] = found.first_protocol;
    }

    switch (found.kind) {
    case USB_CONFIG_BULK_ONLY:
        c->kind_of[d->slot] = USB_KIND_STICK;
        c->driven_of[d->slot] = true;
        break;
    case USB_CONFIG_BOOT_MOUSE:
        c->kind_of[d->slot] = USB_KIND_MOUSE;
        c->driven_of[d->slot] = d->speed < 4u;
        break;
    case USB_CONFIG_BOOT_KEYBOARD:
        c->kind_of[d->slot] = USB_KIND_KEYBOARD;
        c->driven_of[d->slot] = d->speed < 4u;
        break;
    case USB_CONFIG_XBOX360:
    case USB_CONFIG_XBOXONE:
        c->kind_of[d->slot] = USB_KIND_GAMEPAD;
        c->driven_of[d->slot] = d->speed < 4u;
        break;
    case USB_CONFIG_HID_OTHER:
        c->kind_of[d->slot] = USB_KIND_HID;
        break;
    case USB_CONFIG_STORAGE_OTHER:
        c->kind_of[d->slot] = USB_KIND_STORAGE;
        break;
    default:
        c->kind_of[d->slot] = USB_KIND_NONE;
        break;
    }

    if (found.kind == USB_CONFIG_NEITHER) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": class ");
        say_hex(line, found.first_class, 2);
        say_text(line, "/");
        say_hex(line, found.first_subclass, 2);
        say_text(line, "/");
        say_hex(line, found.first_protocol, 2);

        if (count > 1u) {
            say_text(line, " first, of ");
            say_dec(line, count);
            say_text(line, " configurations");
        }

        say_text(line, " - nothing here reads it");
        say_send(console, line);
        return;
    }

    if (found.kind == USB_CONFIG_BULK_ONLY) {
        use_stick(c, d, &found, line);
        return;
    }

    if ((found.kind != USB_CONFIG_BOOT_MOUSE
         && found.kind != USB_CONFIG_BOOT_KEYBOARD
         && found.kind != USB_CONFIG_XBOX360
         && found.kind != USB_CONFIG_XBOXONE) || d->speed >= 4u) {
        about(line, c);
        say_text(line, " port ");
        say_where(line, d);

        if (found.kind == USB_CONFIG_MALFORMED) {
            say_text(line, ": a configuration descriptor that does not add "
                           "up; not read");
        } else if (found.kind == USB_CONFIG_STORAGE_OTHER) {
            say_text(line, ": mass storage this does not speak to (subclass ");
            say_dec(line, found.storage_subclass);
            say_text(line, ", protocol ");
            say_dec(line, found.storage_protocol);
            say_text(line, "), or no bulk IN and OUT in it; not read");
        } else if (found.kind == USB_CONFIG_HID_OTHER) {
            say_text(line, ": a HID device, not a boot mouse (subclass ");
            say_dec(line, found.hid_subclass);
            say_text(line, ", protocol ");
            say_dec(line, found.hid_protocol);
            say_text(line, "); not read");
        } else if (found.kind == USB_CONFIG_XBOX360
                   || found.kind == USB_CONFIG_XBOXONE) {
            say_text(line, ": a SuperSpeed Xbox controller, which this "
                           "does not read yet");
        } else {
            say_text(line, ": a SuperSpeed boot mouse, which this does not "
                           "read yet");
        }

        say_send(console, line);
        return;
    }

    dci = 2u * found.endpoint + 1u;                 /* 4.5.1: an IN endpoint */
    interval = interval_for(d->speed, found.interval);
    payload = found.packet * (found.extra + 1u);    /* 4.14.2, for USB 2 */

    m->port = d->port;
    m->dci = dci;
    m->length = found.packet;
    m->report = (uint8_t *)(c->mem + (page + DEVICE_PAGE_REPORT) * PAGE);
    m->report_bus = c->bus + (page + DEVICE_PAGE_REPORT) * PAGE;
    ring_start(&m->ring,
               (uint32_t *)(c->mem + (page + DEVICE_PAGE_RING) * PAGE),
               c->bus + (page + DEVICE_PAGE_RING) * PAGE);

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);
    ep = context(c, d->input, dci + 1u);

    /*
     * The slot and this endpoint added, nothing dropped, and endpoint 0 left
     * out, as Configure Endpoint wants (4.6.6, 6.2.5.1). The slot's Context
     * Entries raised to this endpoint, now the last one (6.2.2.2). And the
     * endpoint the way 4.8.2.4 describes an interrupt one: three errors
     * allowed, IN, its packet and its extra transactions, its interval, its
     * ring with the cycle bit at 1, and its largest payload an interval
     * (Tables 6-8 and 6-9). Its average TRB length is its one request's,
     * since every request it will have is that one (4.14.1.1).
     */
    icc[0] = 0;
    icc[1] = 1u | (1u << dci);
    slot[0] = (slot[0] & ~(0x1Fu << 27)) | (dci << 27);

    memset(ep, 0, c->context);
    ep[0] = interval << 16;
    ep[1] = ((uint32_t)found.packet << 16) | ((uint32_t)found.extra << 8)
          | (7u << 3) | (3u << 1);
    ep[2] = (uint32_t)m->ring.bus | 1u;
    ep[3] = (uint32_t)(m->ring.bus >> 32);
    ep[4] = (payload << 16) | m->length;

    /*
     * **An Xbox One pad's OUT as well**, in the same Configure Endpoint: its
     * context index is twice its number (4.5.1), its type 3, Interrupt OUT
     * (Table 6-9), and the slot's Context Entries the larger of the two. Its
     * ring and the page its messages are written from are two more of the
     * device's pages.
     */
    if (found.kind == USB_CONFIG_XBOXONE) {
        unsigned out_dci = 2u * found.out_endpoint;
        uint32_t *out_ep = context(c, d->input, out_dci + 1u);

        m->out_dci = out_dci;
        m->say = (uint8_t *)(c->mem + (page + DEVICE_PAGE_PAD_SAY) * PAGE);
        m->say_bus = c->bus + (page + DEVICE_PAGE_PAD_SAY) * PAGE;
        ring_start(&m->out_ring,
                   (uint32_t *)(c->mem + (page + DEVICE_PAGE_PAD_OUT) * PAGE),
                   c->bus + (page + DEVICE_PAGE_PAD_OUT) * PAGE);

        icc[1] |= 1u << out_dci;

        if (out_dci > dci) {
            slot[0] = (slot[0] & ~(0x1Fu << 27)) | (out_dci << 27);
        }

        memset(out_ep, 0, c->context);
        out_ep[0] = interval_for(d->speed, found.out_interval) << 16;
        out_ep[1] = ((uint32_t)found.out_packet << 16) | (3u << 3)
                  | (3u << 1);
        out_ep[2] = (uint32_t)m->out_ring.bus | 1u;
        out_ep[3] = (uint32_t)(m->out_ring.bus >> 32);
        out_ep[4] = ((uint32_t)found.out_packet << 16) | 16u;
    }

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_CONFIGURE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Configure Endpoint",
                    "; it is not read", line);
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, found.configuration, 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION",
                    "; it is not read", line);
        return;
    }

    /*
     * **An Xbox 360 controller needs nothing more**: no Report descriptor to
     * read and no protocol to set - it is not HID - and it sends its reports
     * once it is configured. The OUT endpoint beside the IN is for its lights
     * and its rumble, and neither is asked for.
     */
    /*
     * **An Xbox One or Series pad says nothing until spoken to**: reading
     * starts, then the start-up is sent (`pad_start`) - power on, the light,
     * authenticated - and it is sent again if the pad announces itself
     * after, which some pads wait for (`pad_report`).
     */
    if (found.kind == USB_CONFIG_XBOXONE) {
        m->pad = true;
        m->xone = true;
        m->vendor = c->vendor[d->slot];
        m->product = c->product[d->slot];
        m->reading = true;
        ask_for_report(c, d->slot);
        pad_start(c, d->slot);

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": an Xbox One or Series controller, read from "
                       "endpoint ");
        say_dec(line, found.endpoint);
        say_text(line, " and started on endpoint ");
        say_dec(line, found.out_endpoint);
        say_text(line, "; its buttons are keys");
        say_send(console, line);
        return;
    }

    if (found.kind == USB_CONFIG_XBOX360) {
        m->pad = true;
        m->reading = true;
        ask_for_report(c, d->slot);

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": an Xbox 360 controller, read from endpoint ");
        say_dec(line, found.endpoint);
        say_text(line, ", up to ");
        say_dec(line, found.packet);
        say_text(line, " bytes; its buttons are keys");
        say_send(console, line);
        return;
    }

    /*
     * **A boot keyboard** - `roadmap.md` 5zd-b. Diego's ThinkCentre M700 has
     * no PS/2 port, so this is the machine's only keyboard.
     *
     * Nothing to read and nothing to work out: the boot protocol's report is
     * eight bytes with a fixed layout (HID 1.11 B.1), which is what the
     * firmware types on and what every keyboard offers. A Report descriptor
     * would say more - media keys, a keypad's own usages - and reading it is
     * the same step a mouse takes and is not this one.
     */
    if (found.kind == USB_CONFIG_BOOT_KEYBOARD) {
        struct usb_hid_interface hid[4];
        unsigned nhid = usb_decode_hid_interfaces(d->buffer, total, hid, 4);

        if (!control_nodata(c, d, SET_PROTOCOL, PROTOCOL_BOOT,
                            found.interface)) {
            say_failure(c, d->port, "SET_PROTOCOL for the boot protocol",
                        "; the keyboard is not read", line);
            return;
        }

        m->keyboard = true;
        m->reading = true;
        ask_for_report(c, d->slot);

        about(line, c);
        say_text(line, " port ");
        say_where(line, d);
        say_text(line, ": a keyboard, read from endpoint ");
        say_dec(line, found.endpoint);
        say_text(line, ", up to ");
        say_dec(line, found.packet);
        say_text(line, " bytes every ");
        say_dec(line, found.interval);
        say_text(line, " ms; its keys are the machine's");
        say_send(console, line);

        m->apple = c->vendor[d->slot] == 0x05ACu;
        use_media(c, d, hid, nhid, found.interface, page, line);
        use_pointer(c, d, hid, nhid, found.interface, page, line);
        use_drains(c, d, hid, nhid, found.interface, page, line);
        return;
    }

    if (found.report_length > 0) {
        why = "its Report descriptor could not be read";
    }

    if (found.report_length > 0 && found.report_length <= PAGE
        && control_in(c, d, GET_HID_DESCRIPTOR, DESC_REPORT, found.interface,
                      found.report_length)) {
        say_descriptor(c, d->port, "its Report descriptor", d->buffer,
                       found.report_length, 128u, line);
        usb_decode_mouse_report(d->buffer, found.report_length, &m->layout);
        why = "its Report descriptor lays out no relative X and Y";

        /* One report to a request: a longer one would arrive as several,
         * which nothing here puts back together. */
        if (m->layout.ok
            && (m->layout.id != 0 ? 1u : 0u) + (m->layout.bits + 7u) / 8u
               > found.packet) {
            m->layout.ok = false;
            why = "its reports are longer than its packet";
        }
    }

    if (!control_nodata(c, d, SET_PROTOCOL,
                        m->layout.ok ? PROTOCOL_REPORT : PROTOCOL_BOOT,
                        found.interface)) {
        say_failure(c, d->port,
                    m->layout.ok ? "SET_PROTOCOL for the report protocol"
                                 : "SET_PROTOCOL for the boot protocol",
                    "; the mouse is not read", line);
        return;
    }

    m->reading = true;
    ask_for_report(c, d->slot);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, ": a mouse, read from endpoint ");
    say_dec(line, found.endpoint);
    say_text(line, ", up to ");
    say_dec(line, found.packet);
    say_text(line, " bytes every ");

    if (interval >= 3u) {
        say_dec(line, (125ul << interval) / 1000ul);
        say_text(line, " ms");
    } else {
        say_dec(line, 125ul << interval);
        say_text(line, " us");
    }

    say_send(console, line);

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);

    if (m->layout.ok) {
        say_text(line, ": its reports, by its descriptor: ");
        say_dec(line, m->layout.buttons);
        say_text(line, " buttons from bit ");
        say_dec(line, m->layout.buttons_at);
        say_text(line, ", X from bit ");
        say_dec(line, m->layout.x_at);
        say_text(line, " in ");
        say_dec(line, m->layout.x_bits);
        say_text(line, ", Y from bit ");
        say_dec(line, m->layout.y_at);
        say_text(line, " in ");
        say_dec(line, m->layout.y_bits);

        if (m->layout.id != 0) {
            say_text(line, ", after report ID ");
            say_dec(line, m->layout.id);
        } else {
            say_text(line, ", no report ID");
        }
    } else {
        say_text(line, ": read as a boot mouse, because ");
        say_text(line, why);
    }

    say_send(console, line);
}

/*
 * Stopped, and reset, before this process ends: Run/Stop and the interrupt
 * enable cleared, Halted awaited, then HCRST - which also forgets the context
 * array and the rings. The pages those pointed at go back to the kernel when
 * this process exits, and a controller still running would write into them.
 */
static void stop(const struct controller *c, struct say_line *line)
{
    mmio_write32(c->rt + RT_IMAN, IMAN_IP);
    (void)reset(c, line);
}

/*
 * Port Power, and whichever change bits are set, written back as ones. The
 * change bits are write-1-to-clear and nothing else in the word is written as a
 * one: PED would disable the port and PR reset it (Table 5-27). **Until every
 * change bit of a port is clear it raises no further change events** (4.19.2).
 * This driver reads the ports on every pass as well, so one that forgot would
 * see the same change again 50 ms later: with the write taken out, both
 * devices were unplugged and named again on every pass from boot. Written only
 * to a running controller, as 5.4.8 asks.
 */
static void clear_changes(const struct controller *c, unsigned port,
                          uint32_t sc)
{
    if ((sc & PORTSC_CHANGES) != 0) {
        mmio_write32(c->op + OP_PORTSC(port),
                     PORTSC_PP | (sc & PORTSC_CHANGES));
    }
}

/*
 * Whether a device just plugged in stayed plugged in for USB 2.0's debounce
 * interval (7.1.7.3, `ATTACH_MS`), which starts again when the connection
 * drops in the meantime. Each drop's change is cleared here, so the watch does
 * not see it again, and a connection still bouncing after `ATTACH_TRIES`
 * intervals is said and left for its next change.
 */
static bool settled(struct controller *c, unsigned port,
                    struct say_line *line)
{
    unsigned tries;

    for (tries = 0; tries < ATTACH_TRIES; tries++) {
        uint32_t sc;

        (void)wait_serving(c, ATTACH_MS, NULL);
        sc = mmio_read32(c->op + OP_PORTSC(port));

        if ((sc & PORTSC_CSC) == 0) {
            return (sc & PORTSC_CCS) != 0;
        }

        clear_changes(c, port, sc);

        if ((sc & PORTSC_CCS) == 0) {
            about(line, c);
            say_text(line, " port ");
            say_dec(line, port);
            say_text(line, ": plugged in and pulled out again");
            say_send(console, line);
            return false;
        }
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, port);
    say_text(line, ": a connection that would not settle, left for its next "
                   "change");
    say_send(console, line);
    return false;
}

/*
 * **A device arriving or leaving, said where a person sees it**
 * (`roadmap.md`, *Notifications*; Diego: "new device connected or
 * disconnected in usb"): a post to `/Notifications`, titled with what the
 * device calls itself - "DataTraveler 3.0 connected" - or "A USB device"
 * when it says nothing, and its vendor and product under it. Only once the
 * driver is watching, so the keyboard and the mouse a machine starts with
 * do not announce themselves at every boot.
 *
 * A call, as a line to the console is: the notification server answers at
 * once and asks nobody anything, so it is not a wait the driver can be
 * caught in.
 */
static long notify_endpoint = -1;
static bool announcing;

static void append(char *dst, size_t max, const char *s)
{
    size_t at = strlen(dst);

    while (*s != '\0' && at + 1 < max) {
        dst[at++] = *s++;
    }

    dst[at] = '\0';
}

static void append_hex(char *dst, size_t max, unsigned v, unsigned digits)
{
    char text[9];
    unsigned i;

    if (digits > 8) {
        digits = 8;
    }

    for (i = 0; i < digits; i++) {
        text[i] = "0123456789abcdef"[(v >> (4 * (digits - 1 - i))) & 0xF];
    }

    text[digits] = '\0';
    append(dst, max, text);
}

static void announce(struct controller *c, unsigned slot, bool arrived)
{
    struct message out, back;
    struct notify_request *req = (struct notify_request *)(void *)out.data;

    if (!announcing || notify_endpoint < 0 || slot == 0 || slot == PORT_FAILED
        || !c->described[slot]) {
        return;
    }

    memset(&out, 0, sizeof(out));
    out.length = (uint32_t)sizeof(*req);
    req->op = NOTIFY_OP_POST;

    append(req->title, sizeof(req->title),
           c->name[slot][0] != '\0' ? c->name[slot] : "A USB device");
    append(req->title, sizeof(req->title),
           arrived ? " connected" : " disconnected");

    append(req->body, sizeof(req->body), "USB, ");
    append_hex(req->body, sizeof(req->body), c->vendor[slot], 4);
    append(req->body, sizeof(req->body), ":");
    append_hex(req->body, sizeof(req->body), c->product[slot], 4);
    append(req->body, sizeof(req->body),
           arrived ? "." : ", taken out.");

    (void)kosmos_call(notify_endpoint, &out, &back);
}

/*
 * A device on a port: its debounce if it was just plugged in, its reset if it
 * is USB 2, the port's line, a slot and an address, what it says it is - and,
 * if it is a mouse, the mouse. The port keeps its slot, or the fact that a
 * device is there and was not named, so an unplug later can say which.
 *
 * **Debounced only when just plugged in** (7.1.7.3): contacts bounce as a
 * plug goes in, and a reset sent during that resets a device that is not
 * properly there yet. One found at boot has been in its socket since before
 * the firmware ran.
 */
static void attach(struct controller *c, unsigned port, bool running,
                   bool plugged, struct say_line *line)
{
    uint32_t sc;
    struct device d;
    bool reset_done = false;

    if (plugged && running && !settled(c, port, line)) {
        return;
    }

    sc = mmio_read32(c->op + OP_PORTSC(port));
    c->port_slot[port] = PORT_FAILED;

    /*
     * **A speed only where the field holds one.** Table 5-27: the speed "is
     * invalid on a USB2 protocol port until after the port is reset", because
     * a USB 2 device says how fast it is during that reset. The ThinkPad
     * showed what printing it anyway looks like: four USB 2 ports, every one
     * of them "Full-speed", which nothing had yet asked.
     */
    if (running && c->usb[port] == 2) {
        reset_done = reset_port(c, port);
        sc = mmio_read32(c->op + OP_PORTSC(port));
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, port);

    if (c->usb[port] >= 3 || reset_done) {
        say_text(line, ", USB ");
        say_dec(line, c->usb[port]);
        say_text(line, ": a ");
        say_text(line, speed_name(PORTSC_SPEED(sc)));
        say_text(line, " device (speed ID ");
        say_dec(line, PORTSC_SPEED(sc));
        say_text(line, reset_done ? "), after its reset" : ")");
    } else if (c->usb[port] == 2) {
        say_text(line, running ? ", USB 2: a device whose port would not "
                                 "reset"
                               : ", USB 2: a device, its speed unknown until "
                                 "the port is reset");
    } else {
        say_text(line, ": a device, on a port no protocol capability "
                       "describes");
    }

    say_send(console, line);

    if (!running || (c->usb[port] == 2 && !reset_done) || c->usb[port] < 2) {
        return;
    }

    memset(&d, 0, sizeof(d));
    d.port = port;
    d.speed = PORTSC_SPEED(sc);

    if (!address_device(c, &d, line)) {
        about(line, c);
        say_text(line, " port ");
        say_dec(line, port);
        say_text(line, ": no slot and address for the device");
        say_send(console, line);
        return;
    }

    c->port_slot[port] = (unsigned char)d.slot;
    c->described[d.slot] = false;

    if (!describe(c, &d, line)) {
        about(line, c);
        say_text(line, " port ");
        say_dec(line, port);
        say_text(line, ": the device did not say what it is");
        say_send(console, line);
        return;
    }

    announce(c, d.slot, true);
    use_device(c, &d, line);
}

/*
 * The line saying a device left: where it was, what it said it was, and for
 * a mouse how many reports it sent.
 */
static void say_gone(struct controller *c, unsigned port, unsigned hub_port,
                     unsigned slot, struct say_line *line)
{
    struct mouse *m = (slot != 0 && slot != PORT_FAILED) ? &c->mouse[slot]
                                                          : NULL;

    about(line, c);
    say_text(line, " port ");
    say_dec(line, port);

    if (hub_port != 0) {
        say_text(line, ", hub port ");
        say_dec(line, hub_port);
    }

    say_text(line, ": unplugged");

    if (m != NULL && c->described[slot]) {
        say_text(line, ", ");
        say_hex(line, c->vendor[slot], 4);
        say_text(line, ":");
        say_hex(line, c->product[slot], 4);

        if (c->name[slot][0] != '\0') {
            say_text(line, " \"");
            say_text(line, c->name[slot]);
            say_text(line, "\"");
        }
    }

    if (m != NULL && m->dci != 0) {
        say_text(line, ", after ");
        say_dec(line, m->reports);
        say_text(line, m->reports == 1 ? " report" : " reports");
        say_text(line, ", ");
        say_dec(line, m->looked);
        say_text(line, " found by looking");
    }

    say_send(console, line);
}

static void hub_drop(struct controller *c, struct hub *h, unsigned port,
                     struct say_line *line);

/*
 * A device that left, forgotten: what it was reading stopped, a hub's own
 * devices first, and its slot given back. A controller hands out only slots
 * that are not enabled, so a slot kept is one fewer for every device after
 * it - QEMU forgets which port the slot was for, addresses the next device
 * on that port in another, and runs out.
 */
static void forget(struct controller *c, unsigned slot, struct say_line *line)
{
    struct mouse *m;

    if (slot == 0 || slot == PORT_FAILED) {
        return;
    }

    announce(c, slot, false);
    m = &c->mouse[slot];

    /*
     * **A mouse stops being read before its slot goes**, so a report the
     * controller finishes as the slot is disabled is not answered with a
     * request on a ring whose endpoint is gone - and a button it was holding
     * is let go, or the pointer would go on holding it until something else
     * pressed and released that button.
     */
    {
        bool held = m->buttons != 0;

        if (m->pad) {
            pad_keys(c, m, 0);          /* a pad unplugged mid-press */
            pad_unpublish(m);
        }

        /* A keyboard unplugged with a key down lets go of it, media keys
         * and all - `keyboard_release`'s reason, which until now only a
         * failed report reached. */
        if (m->keyboard) {
            keyboard_release(m);
        }

        memset(m, 0, sizeof(*m));

        if (held) {
            to_pointer(0, 0, 0);
        }
    }

    memset(&c->hub[slot], 0, sizeof(c->hub[slot]));

    if (c->pointer[slot].buttons != 0) {
        c->pointer[slot].buttons = 0;
        to_pointer(0, 0, 0);
    }

    memset(&c->pointer[slot], 0, sizeof(c->pointer[slot]));
    memset(c->drain[slot], 0, sizeof(c->drain[slot]));

    camera_gone(c, slot);
    speaker_gone(c, slot);
    midi_gone(c, slot, line);
    bluetooth_gone(c, slot, line);
    wifi_gone(c, slot, line);
    disable_slot(c, slot);
    ethernet_gone(c, slot);
    stick_release_buffer(&c->stick[slot]);
    memset(&c->stick[slot], 0, sizeof(c->stick[slot]));
    c->described[slot] = false;
    c->kind_of[slot] = USB_KIND_NONE;
    c->driven_of[slot] = false;
}

/* The devices behind a hub that left, said and forgotten before it is. */
static void hub_children_gone(struct controller *c, unsigned slot,
                              struct say_line *line)
{
    struct hub *h = slot != 0 && slot != PORT_FAILED ? &c->hub[slot] : NULL;

    for (unsigned p = 1; h != NULL && h->used && p <= h->ports; p++) {
        hub_drop(c, h, p, line);
    }
}

/* A device gone from a root port. */
static void detach(struct controller *c, unsigned port, struct say_line *line)
{
    unsigned slot = c->port_slot[port];

    hub_children_gone(c, slot, line);
    say_gone(c, port, 0, slot, line);
    forget(c, slot, line);
    c->port_slot[port] = 0;
}

/* ------------------------------------------------------------------ a hub */

/*
 * A hub's class requests (USB 2.0 11.24.2): its descriptor, type 29h, asked
 * of the device as a class request; a port's status and its features, to
 * the port as the "other" recipient, the port in wIndex. Feature selectors
 * from Table 11-17; status and change bits from 11.24.2.7.
 */
#define GET_HUB_DESCRIPTOR  (0xA0u | (6u << 8))
#define GET_PORT_STATUS     (0xA3u | (0u << 8))
#define SET_PORT_FEATURE    (0x23u | (3u << 8))
#define CLEAR_PORT_FEATURE  (0x23u | (1u << 8))
#define DESC_HUB            0x2900u
#define DESC_SS_HUB         0x2A00u
#define SET_HUB_DEPTH       (0x20u | (12u << 8))
#define PORT_RESET          4u
#define PORT_POWER          8u
#define C_PORT_CONNECTION   16u
#define HUB_CONNECTED       0x0001u
#define HUB_ENABLED         0x0002u
#define HUB_LOW_SPEED       0x0200u
#define HUB_HIGH_SPEED      0x0400u
#define HUB_C_RESET         0x0010u
#define HUB_POLL_MS         250u

/* A port's status and change bits, or false when the hub did not answer. */
static bool hub_status(struct controller *c, struct hub *h, unsigned port,
                       uint16_t *status, uint16_t *change)
{
    if (!control_in(c, &h->dev, GET_PORT_STATUS, 0, (uint16_t)port, 4u)) {
        ep0_recover(c, &h->dev);
        return false;
    }

    *status = (uint16_t)(h->dev.buffer[0] | h->dev.buffer[1] << 8);
    *change = (uint16_t)(h->dev.buffer[2] | h->dev.buffer[3] << 8);
    return true;
}

/*
 * A hub port reset (11.24.2.13), its change awaited and cleared, and the
 * speed the device then has, as an xHCI speed ID: 2 low, 1 full, 3 high.
 * False when the port did not come back enabled.
 */
static bool hub_reset(struct controller *c, struct hub *h, unsigned port,
                      unsigned *speed)
{
    unsigned long start = kosmos_ticks();
    uint16_t status = 0, change = 0;

    if (!control_nodata(c, &h->dev, SET_PORT_FEATURE, PORT_RESET, port)) {
        ep0_recover(c, &h->dev);
        return false;
    }

    do {
        (void)wait_serving(c, 10u, NULL);

        if (kosmos_ticks() - start >= counter_for(ANSWER_MS)) {
            return false;
        }
    } while (!hub_status(c, h, port, &status, &change)
             || (change & HUB_C_RESET) == 0);

    (void)control_nodata(c, &h->dev, CLEAR_PORT_FEATURE, PORT_RESET + 16u, port);

    if ((status & HUB_ENABLED) == 0) {
        return false;
    }

    *speed = h->superspeed ? 4u
           : (status & HUB_LOW_SPEED) != 0 ? 2u
           : (status & HUB_HIGH_SPEED) != 0 ? 3u : 1u;
    (void)wait_serving(c, RESET_RECOVERY_MS, NULL);
    return true;
}

/*
 * A device on a hub port: debounced, the port reset, then addressed with its
 * route string and, behind a high-speed hub at low or full speed, the
 * hub's transaction translator - or its hub's, behind a full-speed hub -
 * and named and used as any device is.
 */
static void hub_attach(struct controller *c, struct hub *h, unsigned port,
                       struct say_line *line)
{
    struct device d;
    uint16_t status, change;
    const struct device *hd = &h->dev;

    h->child[port] = PORT_FAILED;

    (void)wait_serving(c, ATTACH_MS, NULL);

    if (!hub_status(c, h, port, &status, &change)
        || (status & HUB_CONNECTED) == 0) {
        h->child[port] = 0;
        return;
    }

    memset(&d, 0, sizeof(d));
    d.port = hd->port;
    d.tier = hd->tier + 1u;
    d.route = hd->route | (port << (4u * hd->tier));
    d.hub_slot = hd->slot;
    d.hub_port = port;

    if (d.tier > 5u || !hub_reset(c, h, port, &d.speed)) {
        about(line, c);
        say_text(line, " port ");
        say_dec(line, hd->port);
        say_text(line, ", hub port ");
        say_dec(line, port);
        say_text(line, d.tier > 5u ? ": more than five hubs deep; not read"
                                   : ": a device whose hub port would not reset");
        say_send(console, line);
        return;
    }

    if (d.speed <= 2u && hd->speed == 3u) {
        d.tt_slot = hd->slot;
        d.tt_port = port;
    } else if (d.speed <= 2u) {
        d.tt_slot = hd->tt_slot;
        d.tt_port = hd->tt_port;
    }

    about(line, c);
    say_text(line, " port ");
    say_dec(line, hd->port);
    say_text(line, ", hub port ");
    say_dec(line, port);
    say_text(line, ": a ");
    say_text(line, speed_name(d.speed));
    say_text(line, " device, route ");
    say_hex(line, d.route, 5);
    say_send(console, line);

    if (!address_device(c, &d, line)) {
        return;
    }

    h->child[port] = (unsigned char)d.slot;
    c->described[d.slot] = false;

    if (!describe(c, &d, line)) {
        return;
    }

    announce(c, d.slot, true);
    use_device(c, &d, line);
}

/* A device gone from a hub port, said and forgotten. */
static void hub_drop(struct controller *c, struct hub *h, unsigned port,
                     struct say_line *line)
{
    unsigned slot = h->child[port];

    if (slot == 0) {
        return;
    }

    h->child[port] = 0;
    hub_children_gone(c, slot, line);
    say_gone(c, h->dev.port, port, slot, line);
    forget(c, slot, line);
}

/*
 * Every port of a hub looked at: a connection change cleared, a device that
 * left forgotten, and one that arrived attached. Run when the hub is first
 * configured and every `HUB_POLL_MS` from the watch after.
 */
static void hub_look(struct controller *c, unsigned slot, struct say_line *line)
{
    struct hub *h = &c->hub[slot];

    h->next_look = kosmos_ticks() + counter_for(HUB_POLL_MS);

    for (unsigned port = 1; port <= h->ports && c->hub[slot].used; port++) {
        uint16_t status, change;
        bool here;

        if (!hub_status(c, h, port, &status, &change)) {
            continue;
        }

        here = (status & HUB_CONNECTED) != 0;

        if ((change & 1u) != 0) {
            (void)control_nodata(c, &h->dev, CLEAR_PORT_FEATURE,
                                 C_PORT_CONNECTION, port);
        }

        if (h->child[port] != 0 && (!here || (change & 1u) != 0)) {
            hub_drop(c, h, port, line);
        }

        if (here && h->child[port] == 0) {
            hub_attach(c, h, port, line);
        }
    }
}

/*
 * A hub (`usb.md` §13): its descriptor read, the controller told it is a hub
 * and how many ports it has (6.2.2, by Evaluate Context, as Linux does on a
 * controller past 0.95), its configuration set, its ports powered, and each
 * looked at. A SuperSpeed hub's descriptor is type 2Ah, and it is told how
 * deep it is by SET_HUB_DEPTH (USB 3.2 10.15.2.1, 10.16.2.9); every device
 * on it is SuperSpeed and needs no transaction translator.
 */
static void use_hub(struct controller *c, struct device *d,
                    struct say_line *line)
{
    struct hub *h = &c->hub[d->slot];
    bool super = d->speed >= 4u;
    uint32_t done[4];
    uint32_t *icc, *slot;
    unsigned total, ports, think;

    c->kind_of[d->slot] = USB_KIND_HUB;

    if (!read_configuration(c, d, 0, line, &total)) {
        return;
    }

    if (!control_nodata(c, d, SET_CONFIGURATION, d->buffer[5], 0)) {
        say_failure(c, d->port, "SET_CONFIGURATION for the hub", "", line);
        return;
    }

    if (!control_in(c, d, GET_HUB_DESCRIPTOR, super ? DESC_SS_HUB : DESC_HUB,
                    0, super ? 12u : 9u)
        || d->buffer[1] != (super ? 0x2Au : 0x29u)) {
        say_failure(c, d->port, "GET_DESCRIPTOR for the hub", "", line);
        return;
    }

    ports = d->buffer[2];
    ports = ports > HUB_PORTS_MAX ? HUB_PORTS_MAX : ports;
    think = super ? 0u : (d->buffer[3] >> 5) & 0x3u;

    memset(h, 0, sizeof(*h));
    h->dev = *d;
    h->ports = ports;
    h->power_ms = 2u * d->buffer[5];
    h->superspeed = super;

    if (super && !control_nodata(c, d, SET_HUB_DEPTH, (uint16_t)d->tier, 0)) {
        say_failure(c, d->port, "SET_HUB_DEPTH", "", line);
        return;
    }

    icc = context(c, d->input, 0);
    slot = context(c, d->input, 1);

    icc[0] = 0;
    icc[1] = 1u;                            /* A0: the slot alone */
    slot[0] |= 1u << 26;                    /* Hub */
    slot[1] = (slot[1] & 0x00FFFFFFu) | (ports << 24);
    slot[2] = (slot[2] & ~(0x3u << 16)) | (think << 16);

    if (!command(c, (uint32_t)d->input_bus, (uint32_t)(d->input_bus >> 32),
                 TRB_TYPE(TRB_EVALUATE) | TRB_SLOT(d->slot), done)) {
        say_failure(c, d->port, "Evaluate Context for the hub", "", line);
        return;
    }

    for (unsigned port = 1; port <= ports; port++) {
        (void)control_nodata(c, d, SET_PORT_FEATURE, PORT_POWER, port);
    }

    (void)wait_serving(c, h->power_ms + ATTACH_MS, NULL);

    h->dev = *d;
    h->used = true;
    c->driven_of[d->slot] = true;

    about(line, c);
    say_text(line, " port ");
    say_where(line, d);
    say_text(line, super ? ": a SuperSpeed hub with " : ": a hub with ");
    say_dec(line, ports);
    say_text(line, ports == 1 ? " port" : " ports");
    say_send(console, line);

    hub_look(c, d->slot, line);
}

/* One controller, start to finish. Answers how many ports have a device. */
static unsigned bring_up(struct controller *c, unsigned index,
                         const struct dev_info *dev, struct say_line *line)
{
    uint32_t word, hcs1;
    unsigned port, plugged = 0;
    long mapped;
    bool running;

    memset(c, 0, sizeof(*c));
    c->where = dev->where;
    c->size = (unsigned long)dev->size;
    c->irq = -1;
    c->frame_ids = dev->id == XHCI_QEMU_ID;

    mapped = kosmos_dev_map((unsigned long)dev->base,
                            (c->size + 4095u) / 4096u);

    if (mapped < 0) {
        about(line, c);
        say_text(line, " could not be mapped");
        say_send(console, line);
        return 0;
    }

    c->base = (uintptr_t)mapped;
    word = mmio_read32(c->base + CAP_LENGTH_VERSION);
    hcs1 = mmio_read32(c->base + CAP_HCSPARAMS1);
    c->op = c->base + (word & 0xFFu);
    c->ports = HCS1_PORTS(hcs1);

    about(line, c);
    say_text(line, ", version ");
    say_dec(line, (word >> 24) & 0xFFu);
    say_text(line, ".");
    say_dec(line, (word >> 20) & 0xFu);
    say_text(line, ", ");
    say_dec(line, c->ports);
    say_text(line, " ports, ");
    say_dec(line, HCS1_SLOTS(hcs1));
    say_text(line, " slots");
    say_send(console, line);

    if ((word & 0xFFu) + OP_PORTSC(c->ports) + 4u > c->size) {
        about(line, c);
        say_text(line, "'s ports lie outside its window");
        say_send(console, line);
        return 0;
    }

    walk_capabilities(c, line);

    if (!reset(c, line)) {
        return 0;
    }

    (void)kosmos_dev_reach(DEV_XHCI, index);

    /*
     * A moment for the ports. A port reports a device while the controller
     * is halted (4.19.2), but a USB 3 link that the reset retrained needs
     * time to come back, and reading at once would miss it.
     */
    kosmos_sleep(ticks_for(SETTLE_MS));

    running = start(c, dev, line) && no_op(c, line);

    for (port = 1; port <= c->ports; port++) {
        uint32_t sc = mmio_read32(c->op + OP_PORTSC(port));

        /*
         * Cleared before anything is done about the port, so that a change
         * after this instant is one the watch sees rather than one the boot
         * scan already had.
         */
        if (running) {
            clear_changes(c, port, sc);
        }

        if ((sc & PORTSC_CCS) == 0) {
            continue;
        }

        plugged++;
        attach(c, port, running, false, line);
    }

    /*
     * **A running controller is kept running**, and watched. One that did not
     * start is stopped: its rings' pages go back to the kernel with this
     * process, and a controller still running would write into them.
     */
    if (running) {
        c->running = true;
    } else if (c->bus != 0) {
        stop(c, line);
    }

    return plugged;
}

/*
 * One controller looked at: its interrupt acknowledged, its event ring
 * emptied - a mouse's report read as it is taken, anything else passed over -
 * and its ports read. **The ports say what happened, not the events**: 4.19.2
 * promises no agreement between a read of PORTSC and the events already
 * written, so a port's event is only a reason to look sooner.
 *
 * EINT is cleared before IP, the order 5.4.2 gives, and both before the ring
 * is emptied, so an event written after the emptying raises the interrupt
 * again rather than waiting for the next look.
 *
 * A connect change on a port with a device already recorded is that device
 * leaving, even if another has arrived by the time the port is read; so it is
 * detached first and whatever the port now holds attached after - and while
 * either waits, every controller's mice go on being read (`wait_serving`).
 */
static void service(struct controller *c, struct say_line *line)
{
    uint32_t trb[4];
    unsigned port;

    acknowledge(c);

    /*
     * **Every kind of unasked-for event, not only a mouse's report.**
     *
     * This drained into `take_report` alone, so an Ethernet adapter's frames
     * and its link notifications were read only when something else happened
     * to be inside `wait_serving` - which during a plug is often and once the
     * machine is idle is never. Exactly one frame ever reached the stack:
     * the one that arrived while the adapter was still being configured.
     *
     * The three are the three things that arrive because the *device* had
     * something to say. Each returns at once if the event is not its own.
     */
    while (take_event(c, trb)) {
        take_report(c, trb);
        take_note(c, trb);
        take_frame(c, trb);
        take_sent(c, trb);
        take_video(c, trb);
        take_midi(c, trb);
        take_bt(c, trb);
        take_audio(c, trb);
        take_wifi(c, trb);
    }

    camera_bells(c);
    speaker_bells(c);

    for (unsigned slot = 1; slot <= DEVICES_MAX; slot++) {
        if (c->hub[slot].used && kosmos_ticks() >= c->hub[slot].next_look) {
            hub_look(c, slot, line);
        }
    }

    for (port = 1; port <= c->ports; port++) {
        uint32_t sc = mmio_read32(c->op + OP_PORTSC(port));

        if ((sc & PORTSC_CHANGES) == 0) {
            continue;
        }

        clear_changes(c, port, sc);

        if ((sc & PORTSC_CSC) == 0) {
            continue;
        }

        if (c->port_slot[port] != 0) {
            detach(c, port, line);
        }

        if ((sc & PORTSC_CCS) != 0) {
            attach(c, port, true, true, line);
        }
    }
}

/*
 * **A client of the block protocol** (`blockproto.h`, USB step 5d): a region
 * handed over with `BLOCK_OP_OPEN`, mapped here once, and named by a handle
 * whose low byte is its place and whose other bits a generation - so a handle
 * kept past its close, or guessed, names nothing rather than another client's
 * region. `OPENS_MAX` at once; a client that ends without closing keeps its
 * slot, and the region's address here, for the life of this process.
 */
#define OPENS_MAX           8u

struct opened {
    bool          used;
    uint32_t      generation;
    long          cap;
    uintptr_t     at;
    unsigned long pages;
};

static struct opened opens[OPENS_MAX];
static long blocks_endpoint = -1;
static long writes_endpoint = -1;       /* the disk server's, and nobody else's */


/*
 * **The stick given the number `unit`**, while it is ready (`units_named`).
 *
 * Until 5e a unit was the `unit`th stick ready, counting controllers and then
 * slots, which is a position and not a name: a stick plugged into an earlier
 * controller moved every stick after it up one, and the disk server's writes
 * went to the stick just plugged in (`usb.md` §7, `testing.md` §18.60).
 */
static bool find_unit(uint32_t unit, struct controller **c_out,
                      struct stick **s_out)
{
    struct stick *s;
    unsigned i, slot;

    for (i = 0; i < controllers_found; i++) {
        for (slot = 1; slot <= DEVICES_MAX; slot++) {
            s = &controllers[i].stick[slot];

            if (s->ready && s->unit == unit) {
                *c_out = &controllers[i];
                *s_out = s;
                return true;
            }
        }
    }

    return false;
}

/* Whether any of `count` blocks from `lba` is in a partition guarded by a disk
 * server other than the one with `handle`. No handle is 0. */
static bool guarded(const struct stick *s, uint64_t lba, uint64_t count, uint32_t handle)
{
    for (unsigned i = 0; i < s->guards; i++) {
        if (s->guard[i].handle != handle
            && lba < s->guard[i].lba + s->guard[i].count
            && lba + count > s->guard[i].lba) {
            return true;
        }
    }

    return false;
}

static struct opened *opened_by(uint32_t handle)
{
    uint32_t place = handle & 0xFFu;
    struct opened *o;

    if (place == 0u || place > OPENS_MAX) {
        return NULL;
    }

    o = &opens[place - 1u];
    return (o->used && o->generation == handle >> 8) ? o : NULL;
}

/* A region at least one read long, kept and mapped; its handle answered. */
static void block_open(long cap, struct block_reply *rep)
{
    long pages = cap < 0 ? -1 : kosmos_mem_size(cap);
    long at;
    unsigned i;

    if (pages < (long)(BLOCK_TRANSFER_MOST / PAGE)) {
        rep->error = BLOCK_ERR_NO_REGION;
        return;
    }

    for (i = 0; i < OPENS_MAX && opens[i].used; i++) {
    }

    if (i == OPENS_MAX) {
        rep->error = BLOCK_ERR_FULL;
        return;
    }

    at = kosmos_mem_map(cap);

    if (at < 0) {
        rep->error = BLOCK_ERR_NO_REGION;
        return;
    }

    opens[i].used = true;
    opens[i].generation = (opens[i].generation + 1u) & 0xFFFFFFu;
    opens[i].cap = cap;
    opens[i].at = (uintptr_t)at;
    opens[i].pages = (unsigned long)pages;
    rep->handle = (i + 1u) | (opens[i].generation << 8);
}

static void block_close(uint32_t handle, struct block_reply *rep)
{
    struct opened *o = opened_by(handle);

    if (o == NULL) {
        rep->error = BLOCK_ERR_NO_REGION;
        return;
    }

    (void)kosmos_share_unmap(o->at, o->pages);
    (void)kosmos_cap_drop(o->cap);
    o->used = false;
}

/*
 * **A read**: held to the unit, the handle, one read's size and the stick's
 * last block before the stick is asked anything - so a block past the end is
 * refused here, by name, rather than failed by the stick. Then READ (10)
 * through the stick's transfer buffer, with Reset Recovery if it goes wrong
 * (`transact`), and the blocks copied into the client's region.
 */
/*
 * **What a read and a write are both held to**, before the stick is asked
 * anything: a unit that is ready, a handle that names an open region, a count
 * from one to what one transfer can move, and a last block no further than the
 * stick's. One function, so the two cannot come to disagree. False, with the
 * reply's error set, when any is not so.
 */
static bool block_range(const struct block_request *req,
                        struct block_reply *rep, struct opened **o,
                        struct controller **c, struct stick **s)
{
    *o = opened_by(req->handle);

    if (!find_unit(req->unit, c, s)) {
        rep->error = BLOCK_ERR_NO_UNIT;
        return false;
    }

    rep->block_size = (*s)->block_size;
    rep->blocks = (*s)->blocks;

    if (*o == NULL) {
        rep->error = BLOCK_ERR_NO_REGION;
        return false;
    }

    if (req->count == 0u
        || req->count > BLOCK_TRANSFER_MOST / (*s)->block_size) {
        rep->error = BLOCK_ERR_TOO_MANY;
        return false;
    }

    if (req->lba >= (*s)->blocks || req->count > (*s)->blocks - req->lba) {
        rep->error = BLOCK_ERR_PAST_END;
        return false;
    }

    return true;
}

static void block_read(const struct block_request *req, struct say_line *line,
                       struct block_reply *rep)
{
    struct opened *o;
    struct controller *c;
    struct stick *s;
    uint8_t cdb[16];
    enum bot_status status;
    unsigned got, bytes;
    const char *failed;

    if (!block_range(req, rep, &o, &c, &s)) {
        return;
    }

    bytes = req->count * s->block_size;

    failed = transact(c, &s->dev, s, "READ (10)", cdb,
                      scsi_read_10(cdb, (uint32_t)req->lba,
                                   (uint16_t)req->count),
                      false, NULL, bytes, &got, &status, line);

    if (failed != NULL) {
        say_failure(c, s->dev.port, failed, "", line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    if (status != BOT_PASSED) {
        say_why_failed(c, &s->dev, s, "READ (10)", line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    if (got != bytes) {
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    memcpy((void *)o->at, (void *)s->transfer, bytes);
    rep->count = req->count;
}

/*
 * **A write** (USB step 5e): held to what a read is held to, then the client's
 * blocks copied out of its region into the stick's transfer buffer and sent
 * with WRITE (10). The copy runs the other way from a read's, and for the
 * same reason: a client's pages are never the controller's to touch. Reset
 * Recovery and a second try come with `transact`, and the buffer still holds
 * the same bytes when the command goes again.
 */
static void block_write(const struct block_request *req, struct say_line *line,
                        struct block_reply *rep)
{
    struct opened *o;
    struct controller *c;
    struct stick *s;
    uint8_t cdb[16];
    enum bot_status status;
    unsigned got, bytes;
    const char *failed;

    if (!block_range(req, rep, &o, &c, &s)) {
        return;
    }

    bytes = req->count * s->block_size;
    memcpy((void *)s->transfer, (void *)o->at, bytes);

    failed = transact(c, &s->dev, s, "WRITE (10)", cdb,
                      scsi_write_10(cdb, (uint32_t)req->lba,
                                    (uint16_t)req->count),
                      true, NULL, bytes, &got, &status, line);

    if (failed != NULL) {
        say_failure(c, s->dev.port, failed, "", line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    if (status != BOT_PASSED) {
        say_why_failed(c, &s->dev, s, "WRITE (10)", line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    rep->count = req->count;
}

/*
 * **A flush** (USB step 5e): SYNCHRONIZE CACHE (10) on every block the unit
 * holds, and no data either way - only the stick's word that what it has
 * acknowledged, it has kept. The disk server asks after each write to its
 * journal's header block, which is the instant the journal's promise is
 * about (`usb.md` §7). A stick that fails it says why, and the disk server is
 * told rather than left to believe it.
 *
 * **And a stick that does not do it is told once.** The ThinkPad's Kingston
 * answers every SYNCHRONIZE CACHE (10) with ILLEGAL REQUEST, 20h/00h - no such
 * command - and was asked twice a commit, each time with a REQUEST SENSE after
 * it and a line on the screen. The command block never changes, so neither
 * does the answer: once `scsi_not_supported` says so, the stick is sent no
 * other, and a flush is answered BLOCK_ERR_NO_FLUSH without a transfer.
 */
static void block_flush(const struct block_request *req, struct say_line *line,
                        struct block_reply *rep)
{
    struct controller *c;
    struct stick *s;
    struct scsi_sense sense;
    uint8_t cdb[16];
    enum bot_status status;
    unsigned got;
    const char *failed;
    bool known;

    if (!find_unit(req->unit, &c, &s)) {
        rep->error = BLOCK_ERR_NO_UNIT;
        return;
    }

    rep->block_size = s->block_size;
    rep->blocks = s->blocks;

    if (s->no_flush) {
        rep->error = BLOCK_ERR_NO_FLUSH;
        return;
    }

    failed = transact(c, &s->dev, s, "SYNCHRONIZE CACHE (10)", cdb,
                      scsi_synchronize_cache_10(cdb), false, NULL, 0u, &got,
                      &status, line);

    if (failed != NULL) {
        say_failure(c, s->dev.port, failed, "", line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    if (status != BOT_PASSED) {
        known = why_failed(c, &s->dev, s, &sense, line);

        if (known && scsi_not_supported(&sense)) {
            s->no_flush = true;
            about(line, c);
            say_text(line, " port ");
            say_dec(line, s->dev.port);
            say_text(line, ": the stick does not do SYNCHRONIZE CACHE (10), "
                           "so it is not asked again: ");
            say_sense(line, &sense);
            say_send(console, line);
            rep->error = BLOCK_ERR_NO_FLUSH;
            return;
        }

        say_failed(c, &s->dev, "SYNCHRONIZE CACHE (10)", known, &sense, line);
        rep->error = BLOCK_ERR_DEVICE;
        return;
    }

    /*
     * Said once a stick. What a flush buys is invisible until the power goes,
     * so this line is the only sign one was ever sent and kept - on the
     * ThinkPad, whether its stick takes the command at all.
     */
    if (!s->flushed) {
        s->flushed = true;
        about(line, c);
        say_text(line, " port ");
        say_dec(line, s->dev.port);
        say_text(line, ": the stick wrote out its cache when asked, by "
                       "SYNCHRONIZE CACHE (10)");
        say_send(console, line);
    }
}

/*
 * One request, answered: exactly a `struct block_request` long, or refused as
 * `audio.c` refuses one. A capability that arrives with anything but an open
 * is given back rather than kept. `may_write` is which endpoint it came in on,
 * and a write or a flush from `/Devices/blocks` is refused as read only.
 */
static void block_answer(const struct message *in, uint64_t sender, long cap,
                         bool may_write, struct say_line *line)
{
    struct message out;
    struct block_reply *rep = (struct block_reply *)(void *)out.data;
    const struct block_request *req =
        (const struct block_request *)(const void *)in->data;
    struct controller *c;
    struct stick *s;

    memset(&out, 0, sizeof(out));
    out.tag = in->tag;
    out.length = (uint32_t)sizeof(*rep);

    if (in->length != sizeof(*req)) {
        rep->error = BLOCK_ERR_BAD_OP;
    } else {
        switch (req->op) {
        case BLOCK_OP_INFO:
            rep->count = units_named;   /* every unit is below it, there or not */
            if (find_unit(req->unit, &c, &s)) {
                rep->block_size = s->block_size;
                rep->blocks = s->blocks;
                memcpy(rep->vendor, s->vendor, sizeof(rep->vendor));
                memcpy(rep->product, s->product, sizeof(rep->product));
            } else {
                rep->error = BLOCK_ERR_NO_UNIT;
            }
            break;
        case BLOCK_OP_OPEN:
            block_open(cap, rep);
            if (rep->error == BLOCK_OK) {
                cap = -1;               /* kept, in `opens` */
            }
            break;
        case BLOCK_OP_READ:
            /* A disk server's blocks, to anybody but a disk server: refused. */
            if (!may_write && find_unit(req->unit, &c, &s)
                && guarded(s, req->lba, req->count, 0u)) {
                rep->error = BLOCK_ERR_GUARDED;
            } else {
                block_read(req, line, rep);
            }
            break;
        case BLOCK_OP_GUARD:
            if (!may_write) {
                rep->error = BLOCK_ERR_READ_ONLY;
            } else if (!find_unit(req->unit, &c, &s)) {
                rep->error = BLOCK_ERR_NO_UNIT;
            } else {
                unsigned i = 0;

                while (i < s->guards && (s->guard[i].lba != req->lba
                                         || s->guard[i].count != req->count)) {
                    i++;
                }

                if (i == DRIVES_PARTS_MAX) {
                    rep->error = BLOCK_ERR_BAD_OP;
                    break;
                }

                /* A disk server started again takes its partition back. */
                s->guard[i].lba = req->lba;
                s->guard[i].count = req->count;
                s->guard[i].handle = req->handle;

                if (i == s->guards) {
                    s->guards++;
                }

                say_begin(line);
                say_text(line, "xhci: unit ");
                say_dec(line, req->unit);
                say_text(line, "'s blocks ");
                say_dec(line, (unsigned long)req->lba);
                say_text(line, " on, ");
                say_dec(line, (unsigned long)req->count);
                say_text(line, " of them, kept from /Devices/blocks: a disk server's");
                say_send(console, line);
            }
            break;
        case BLOCK_OP_WRITE:
            if (may_write && find_unit(req->unit, &c, &s)
                && guarded(s, req->lba, req->count, req->handle)) {
                rep->error = BLOCK_ERR_GUARDED;
            } else if (may_write) {
                block_write(req, line, rep);
            } else {
                rep->error = BLOCK_ERR_READ_ONLY;
            }
            break;
        case BLOCK_OP_FLUSH:
            if (may_write) {
                block_flush(req, line, rep);
            } else {
                rep->error = BLOCK_ERR_READ_ONLY;
            }
            break;
        case BLOCK_OP_CLOSE:
            block_close(req->handle, rep);
            break;
        default:
            rep->error = BLOCK_ERR_BAD_OP;
            break;
        }
    }

    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }

    (void)kosmos_reply(sender, &out);
}

/* Every request waiting on one endpoint, answered without blocking. */
static void drain(long endpoint, bool may_write, struct say_line *line)
{
    struct message msg;
    uint64_t sender = 0;

    while (endpoint >= 0
           && kosmos_receive(endpoint, &msg, &sender, 1, 0) == 0) {
        long cap = msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1;

        block_answer(&msg, sender, cap, may_write, line);
    }
}

/*
 * **Both block endpoints, after every wake**: the write endpoint's requests,
 * which may write, then `/Devices/blocks`', which may not. Both are on the watch's
 * wait, so a caller on either wakes it at once.
 */
static void serve_blocks(struct say_line *line)
{
    serving_blocks = true;
    drain(writes_endpoint, true, line);
    drain(blocks_endpoint, false, line);
    serving_blocks = false;
}

/*
 * **A driver with nothing to drive still answers.** The block endpoint is
 * init's, and it is in the capability list every program is started with; a
 * destroyed one makes the kernel refuse each of those spawns, so a machine
 * with no USB controller could start no program at all - which is what
 * `run_headless.py` found the first time this ended by destroying it. So with
 * no controller to watch, this stays, as the audio and network servers stay
 * on a machine with no card, and answers every request: no stick at that
 * unit. Only a receive the kernel refuses - an endpoint that is not one -
 * ends it.
 *
 * **`/Devices/blocks` alone**, because with no interrupt line a wait can be on one
 * endpoint and no more. Nothing is lost by it: no stick can be ready here, and
 * the disk server finds its partition through `/Devices/blocks` before it ever
 * calls the write endpoint (`usb.md` §7).
 */
static void serve_camera(struct say_line *line);
static unsigned long camera_wait_ms(unsigned long otherwise);
static long camera_endpoint_now(void);
static void serve_midi(struct say_line *line);
static void serve_usb(void);
static long midi_endpoint_now(void);
static void serve_radio(struct say_line *line);

static void serve_without_controllers(int code)
{
    struct say_line line;
    struct message msg;
    uint64_t sender = 0;
    /* And the device list's (`/Devices/usb`): asked on a machine with no
     * controller as on any other, and a call to an endpoint not on this
     * wait waits for ever - `lsusb` did, and This Machine with it. */
    const long ends[7] = { blocks_endpoint, frames_endpoint,
                           camera_endpoint_now(), midi_endpoint_now(),
                           usb_endpoint, hci_endpoint, radio_endpoint };

    say_begin(&line);

    if (blocks_endpoint < 0 && frames_endpoint < 0 && ends[2] < 0
        && ends[3] < 0 && usb_endpoint < 0 && hci_endpoint < 0
        && radio_endpoint < 0) {
        kosmos_exit(code);
    }

    for (;;) {
        /*
         * **Both endpoints, and no interrupt lines**, which the kernel's
         * wait takes since 22 September. The network stack asks this process
         * whether there is an adapter even on a machine with no USB
         * controller at all, and its call would wait for ever on a receive
         * that only watched `/Devices/blocks` - so the stack would never
         * start. Polling the two instead would be wakes a second on a
         * machine where nothing is happening.
         */
        /* Forever, unless a stream wants looking at: the test pattern's
         * frames, and a lease, come round on the clock (`/Devices/camera`). */
        long woke = kosmos_irq_wait_any(NULL, 0, ticks_for(camera_wait_ms(0)),
                                        ends, 7u);

        if (woke < 0 && woke != SYS_NO_INTERRUPT) {
            kosmos_exit(code);
        }

        while (blocks_endpoint >= 0
               && kosmos_receive(blocks_endpoint, &msg, &sender, 1, 0) == 0) {
            block_answer(&msg, sender,
                         msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1,
                         false, &line);
        }

        serve_frames(&line);
        serve_camera(&line);
        serve_midi(&line);
        serve_usb();
        serve_hci();
        serve_radio(&line);             /* the station hears: no radio */
    }
}

/*-------------------------------------------------------- the stack's frames */

/*
 * **The adapter the stack is holding**, or none - `usb.md` 7d.
 *
 * Found by walking the controllers rather than kept as a pointer, because an
 * adapter unplugged leaves its `struct ether` behind with nothing driving it:
 * `receiving` is what says it is still there.
 */
static struct ether *attached_adapter(struct controller **c_out,
                                      unsigned *slot_out)
{
    unsigned i, slot;

    for (i = 0; i < controllers_found; i++) {
        for (slot = 1; slot <= DEVICES_MAX; slot++) {
            struct ether *e = &controllers[i].ether[slot];

            if (e->frames != 0 && e->have_mac) {
                if (c_out != NULL) {
                    *c_out = &controllers[i];
                }

                if (slot_out != NULL) {
                    *slot_out = slot;
                }

                return e;
            }
        }
    }

    return NULL;
}

static void eth_about(struct eth_reply *rep, const struct ether *e)
{
    rep->present = 1;
    rep->kind = ETH_KIND_USB;
    rep->mtu = e->max_segment;
    memcpy(rep->mac, e->mac, sizeof(rep->mac));
}

/*
 * **Everything in the ring's `out`, onto the wire.**
 *
 * The stack writes as many frames as it has and calls once, so this drains
 * rather than sending one: the number of messages is the number of times the
 * stack went idle rather than the number of frames.
 *
 * A frame that will not go out is counted and stepped over. There is nothing
 * else to do with it - the stack has moved on, and a driver that stopped
 * draining would hold every frame behind the one the wire refused.
 */
static void eth_drain_out(struct controller *c, unsigned slot,
                          struct ether *e, unsigned packet)
{
    uint32_t read = frames_ring->out_read;
    uint32_t write = eth_ring_acquire(&frames_ring->out_write);

    /* As many as there are buffers for; `take_sent` goes on with the rest. */
    while (eth_ring_ready(write, read) > 0
           && e->out_sent - e->out_done < ETHER_OUTS && !e->out_recover) {
        uint32_t length = frames_ring->out_length[read % ETH_RING_SLOTS];

        if (length >= 14u && length <= ETH_RING_SLOT) {
            (void)ether_send(c, slot, eth_ring_out(frames_ring, read),
                             length, packet);
        }

        read++;
        eth_ring_publish(&frames_ring->out_read, read);
    }
}

/*
 * **The radio as the stack's adapter** (`docs/wifi.md` W7): what the stack
 * put in `out`, each Ethernet frame made a data frame to the access point
 * (`ieee80211_from_ethernet`) and sent - only while joined; before, a
 * frame has nowhere to go and is stepped over as a refused one is.
 */
static void wifi_drain_out(void)
{
    uint32_t read = frames_ring->out_read;
    uint32_t write = eth_ring_acquire(&frames_ring->out_write);

    while (eth_ring_ready(write, read) > 0) {
        uint32_t length = frames_ring->out_length[read % ETH_RING_SLOTS];

        if (wifi.ready && wifi.joined && length >= 14u
            && length <= ETH_RING_SLOT) {
            unsigned n = ieee80211_from_ethernet(wifi_frame, sizeof(wifi_frame),
                                                 eth_ring_out(frames_ring, read),
                                                 length, wifi.bssid, 0);

            if (n != 0) {
                (void)wifi_send(wifi_frame, n);
            }

            /* A send waits on the bus, and the dongle may be pulled out
             * meanwhile - which lets the stack's ring go (`wifi_gone`). */
            if (frames_ring == NULL || !frames_wifi) {
                return;
            }
        }

        read++;
        eth_ring_publish(&frames_ring->out_read, read);
    }
}

static void wifi_eth_about(struct eth_reply *rep)
{
    rep->present = 1;
    rep->mtu = 1514u;                   /* Ethernet's, as an ECM adapter says */
    rep->kind = ETH_KIND_RADIO;         /* not a cable: Ethernet's switch leaves it */
    memcpy(rep->mac, wifi.rtl.mac, sizeof(rep->mac));
}

/*
 * The stack's request when the radio is its adapter on this wire: an
 * attach takes the ring - letting go of one held before, the radio's own
 * from a stack that started again or an adapter's that was unplugged - and
 * a send drains it. The link is the radio's joined or not.
 */
static void wifi_eth_answer(const struct eth_request *req,
                            struct eth_reply *rep, long cap,
                            struct say_line *line)
{
    long at;

    switch (req->op) {
    case ETH_OP_ATTACH:
        at = cap < 0 ? -1 : kosmos_mem_map(cap);

        if (at < 0 || !eth_ring_valid((struct eth_ring *)(uintptr_t)at)) {
            if (at >= 0) {
                (void)kosmos_share_unmap((unsigned long)at,
                                         (ETH_RING_REGION + 4095u) / 4096u);
            }
            rep->error = ETH_ERR_NO_RING;
            break;
        }

        if (frames_ring != NULL) {
            (void)kosmos_share_unmap((unsigned long)(uintptr_t)frames_ring,
                                     (ETH_RING_REGION + 4095u) / 4096u);
            if (frames_ring_cap >= 0) {
                (void)kosmos_cap_drop(frames_ring_cap);
            }
        }

        frames_ring = (struct eth_ring *)(uintptr_t)at;
        frames_ring_cap = cap;
        frames_on = NULL;               /* no adapter's frames go in it */
        frames_slot = 0;
        frames_wifi = true;
        wifi_link();
        wifi_eth_about(rep);

        wifi_about(line);
        say_text(line, "the network stack has the radio as its USB wire, ");
        say_text(line, wifi.joined ? "joined" : "not joined yet");
        say_send(console, line);
        break;

    case ETH_OP_SEND:
        if (frames_ring == NULL || !frames_wifi) {
            rep->error = ETH_ERR_NO_RING;
            break;
        }
        wifi_drain_out();
        wifi_eth_about(rep);
        break;

    default:
        rep->error = ETH_ERR_BAD_OP;
        break;
    }
}

/*
 * One request from the network stack, answered - `ethproto.h`.
 *
 * **Attach takes the region and keeps it**, mapped here for as long as this
 * process runs, exactly as the audio server keeps a stream's ring. A second
 * attach while one is held is refused rather than taken: two stacks on one
 * wire is not a thing this system has, and silently swapping the ring under
 * the first would be worse than saying no.
 */
static void eth_answer(const struct message *msg, uint64_t sender, long cap,
                       struct say_line *line)
{
    struct eth_request req;
    struct eth_reply rep;
    struct message out;
    struct controller *c = NULL;
    struct ether *e;
    unsigned slot = 0;

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    } else {
        rep.error = ETH_ERR_BAD_OP;
    }

    e = attached_adapter(&c, &slot);

    /* The radio, once it is the station's, is the adapter on this wire
     * when no Ethernet adapter is - and stays it until it is unplugged. */
    if (rep.error == ETH_OK && wifi.ready && (frames_wifi || e == NULL)) {
        wifi_eth_answer(&req, &rep, cap, line);
    } else if (rep.error == ETH_OK && e == NULL) {
        rep.error = ETH_ERR_NO_ADAPTER;
    } else if (rep.error == ETH_OK) {
        switch (req.op) {
        case ETH_OP_ATTACH: {
            long at;

            if (frames_ring != NULL) {
                rep.error = ETH_ERR_TAKEN;
                break;
            }

            at = cap < 0 ? -1 : kosmos_mem_map(cap);

            if (at < 0 || !eth_ring_valid((struct eth_ring *)(uintptr_t)at)) {
                rep.error = ETH_ERR_NO_RING;
                break;
            }

            frames_ring = (struct eth_ring *)(uintptr_t)at;
            frames_ring_cap = cap;
            frames_on = c;
            frames_slot = slot;
            ecm_link_said(c, slot);
            eth_about(&rep, e);

            about(line, c);
            say_text(line, " port ");
            say_dec(line, e->port);
            say_text(line, ": the network stack has it; frames go through a "
                           "ring of ");
            say_dec(line, ETH_RING_SLOTS);
            say_text(line, " each way");
            say_send(console, line);
            break;
        }

        case ETH_OP_SEND:
            if (frames_ring == NULL) {
                rep.error = ETH_ERR_NO_RING;
                break;
            }

            eth_drain_out(frames_on, frames_slot,
                          &frames_on->ether[frames_slot],
                          frames_on->ether[frames_slot].out_packet);
            eth_about(&rep, e);
            break;

        default:
            rep.error = ETH_ERR_BAD_OP;
            break;
        }
    }

    /* A ring not taken is not kept: the stack asks every second for a
     * wire it does not hold, and each ask brings the capability. */
    if (cap >= 0 && cap != frames_ring_cap) {
        (void)kosmos_cap_drop(cap);
    }

    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

/* Whatever the stack has asked for since the last look, answered. */
static void serve_frames(struct say_line *line)
{
    struct message msg;
    uint64_t sender = 0;

    while (frames_endpoint >= 0
           && kosmos_receive(frames_endpoint, &msg, &sender, 1, 0) == 0) {
        eth_answer(&msg, sender,
                   msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1,
                   line);
    }
}

/*------------------------------------------------------- the radio's door */

/*
 * **The station's attach** (`wifiring.h`): its region mapped and kept, the
 * radio's words written into it, and the answer saying what the radio is.
 * One station; a second is refused while the first's process lives, and
 * given the radio when it has ended, as the Bluetooth transport is. A pulse
 * - the station's kick - has nobody to answer: the watch takes `down` on
 * every pass, and the kick only woke it.
 */
static void radio_answer(const struct message *msg, uint64_t sender, long cap,
                         struct say_line *line)
{
    struct wifi_radio_request req;
    struct wifi_radio_reply rep;
    struct message out;

    if (msg->tag == KOSMOS_PULSE_TAG) {
        return;
    }

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    }

    switch (msg->length >= sizeof(req) ? req.op : 0u) {
    case WIFI_RADIO_OP_ATTACH: {
        long at;

        if (station != NULL) {
            if (!kosmos_process_ended(station_pid)) {
                rep.error = WIFI_RADIO_ERR_TAKEN;
                break;
            }

            (void)kosmos_share_unmap((unsigned long)(uintptr_t)station,
                                     WIFI_RING_PAGES);
            if (station_cap >= 0) {
                (void)kosmos_cap_drop(station_cap);
            }
            station = NULL;
            station_cap = -1;

            /* What the station before it set up is not this one's. */
            wifi.joined = false;
            wifi.pairwise = false;
            wifi.group = false;
            wifi_link();
        }

        at = cap < 0 ? -1 : kosmos_mem_map(cap);

        if (at < 0 || !wifi_ring_valid((struct wifi_ring *)(uintptr_t)at)) {
            if (at >= 0) {
                (void)kosmos_share_unmap((unsigned long)at, WIFI_RING_PAGES);
            }
            rep.error = WIFI_RADIO_ERR_NO_RING;
            break;
        }

        station = (struct wifi_ring *)(uintptr_t)at;
        station_cap = cap;

        {
            struct sender_info who;

            station_pid = kosmos_sender(&who) == 0 ? who.id : 0;
        }

        station_publish();
        rep.radio = station->radio;
        rep.generation = radio_generation;

        say_begin(line);
        say_text(line, "xhci: the Wi-Fi station attached; ");
        say_text(line, wifi.ready ? "the radio is its" : "no radio yet");
        say_send(console, line);
        break;
    }

    default:
        rep.error = WIFI_RADIO_ERR_BAD_OP;
        break;
    }

    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

static void serve_radio(struct say_line *line)
{
    struct message msg;
    uint64_t sender = 0;

    while (radio_endpoint >= 0
           && kosmos_receive(radio_endpoint, &msg, &sender, 1, 0) == 0) {
        long cap = msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1;

        radio_answer(&msg, sender, cap, line);

        if (cap >= 0 && cap != station_cap) {
            (void)kosmos_cap_drop(cap);         /* a share not taken */
        }
    }
}

/*--------------------------------------------------------- `/Devices/camera` */

/*
 * **The one stream, and whose it is** (`cameraproto.h`, `usb.md` §11 8d).
 *
 * One at a time for the whole driver: a camera streams to one window, and a
 * second window is told the camera is in use. The program made the region
 * and handed it over with OPEN; the driver writes whole frames into its
 * slots and publishes the newest.
 *
 * **Two sources behind one protocol.** A USB camera (`struct camera`), and -
 * with `opt/kosmos/camera=pattern` - a test pattern this driver draws itself:
 * eight colour bars and a square that moves, at thirty frames a second. QEMU
 * has no camera and a real one needs root on the Mac, so the pattern is what
 * lets `/Devices/camera`, the kit and the Camera app be held by the gate on both
 * boards; a real camera arrives at the same slots through the same calls.
 */
static long camera_endpoint = -1;
static bool pattern_offered;

/*
 * **And a camera that sends nothing**, with `pattern+silent`: the pattern's
 * name and sizes, and never a frame - the C920 under QEMU before its
 * intervals went by Frame ID, which is what found that the lease ran on
 * frames *taken* and closed a stream whose program was looking for frames
 * that never came. The display harness offers it; `run-kosmos.sh` does not.
 */
static bool silent_offered;

static struct {
    bool          open;
    bool          pattern;
    bool          silent;               /* the pattern that never sends */
    struct camera *k;                   /* the USB camera, when not the pattern */
    long          cap;
    uintptr_t     at;
    unsigned long pages;
    volatile struct camera_ring *ring;
    unsigned      writing;              /* the slot being filled */
    uint32_t      sequence;
    uint32_t      looked_seen;          /* the program's lease */
    unsigned long looked_at;
    unsigned long next_at;              /* the pattern's next frame, counter */
    unsigned long every;                /* and the counter between two */
    unsigned      phase;
    uint32_t      handle;               /* what OPEN answered, CLOSE quotes */
} stream;

static uint32_t stream_handles;         /* never 0, never the same twice */

/* The sizes the pattern offers, all YUY2 at thirty a second. */
static const uint16_t PATTERN_SIZES[][2] = {
    { 320, 240 }, { 640, 480 }, { 1280, 720 },
};
#define PATTERN_SIZE_COUNT  (sizeof(PATTERN_SIZES) / sizeof(PATTERN_SIZES[0]))

/* How many cameras there are: the USB ones, then the pattern. */
static unsigned cameras_listed(struct camera **out, unsigned most)
{
    unsigned i, n = 0;

    for (i = 0; i < CAMERAS_MAX && n < most; i++) {
        if (cameras[i].used) {
            out[n++] = &cameras[i];
        }
    }

    return n;
}

/*
 * A USB camera's sizes as LIST gives them: its frames in the order it
 * described them, the formats this can say anything about. `index` counts
 * those only; the answer is its place in `info.frames`, or -1.
 */
static int camera_size_frame(const struct camera *k, unsigned index)
{
    unsigned i, n = 0;

    for (i = 0; i < k->info.nframes && i < UVC_FRAMES_MAX; i++) {
        unsigned pixels = k->info.frames[i].pixels;

        if (pixels != UVC_PIXELS_YUY2 && pixels != UVC_PIXELS_MJPEG) {
            continue;
        }

        if (n++ == index) {
            return (int)i;
        }
    }

    return -1;
}

static uint32_t frame_slot_bytes(const struct uvc_frame *f)
{
    return f->pixels == UVC_PIXELS_YUY2
           ? (uint32_t)f->width * f->height * 2u : f->max_bytes;
}

static void camera_list(uint32_t which, struct camera_reply *rep)
{
    struct camera *list[CAMERAS_MAX];
    unsigned usb = cameras_listed(list, CAMERAS_MAX), i, n = 0;

    rep->cameras = usb + (pattern_offered ? 1u : 0u)
                 + (silent_offered ? 1u : 0u);

    if (which < usb) {
        const struct camera *k = list[which];

        memcpy(rep->name, k->c->name[k->slot],
               NAME_MAX_CHARS < CAMERA_NAME_MAX - 1u
               ? NAME_MAX_CHARS : CAMERA_NAME_MAX - 1u);

        if (rep->name[0] == '\0') {
            memcpy(rep->name, "USB camera", 11);
        }

        rep->source = CAMERA_SOURCE_USB;

        for (i = 0; n < CAMERA_SIZES_MAX; i++) {
            int f = camera_size_frame(k, i);
            const struct uvc_frame *fr;

            if (f < 0) {
                break;
            }

            fr = &k->info.frames[f];
            rep->size[n].width = fr->width;
            rep->size[n].height = fr->height;
            rep->size[n].pixels = fr->pixels;
            rep->size[n].fps = (uint8_t)(fr->interval != 0
                                         ? 10000000u / fr->interval : 0u);
            rep->size[n].slot_bytes = frame_slot_bytes(fr);
            n++;
        }
    } else if ((which == usb && pattern_offered)
               || (which == usb + 1u && silent_offered)) {
        if (which == usb) {
            memcpy(rep->name, "Test pattern", 13);
        } else {
            memcpy(rep->name, "Silent pattern", 15);
        }

        rep->source = CAMERA_SOURCE_PATTERN;

        for (i = 0; i < PATTERN_SIZE_COUNT; i++) {
            rep->size[n].width = PATTERN_SIZES[i][0];
            rep->size[n].height = PATTERN_SIZES[i][1];
            rep->size[n].pixels = CAMERA_PIXELS_YUY2;
            rep->size[n].fps = 30;
            rep->size[n].slot_bytes = (uint32_t)PATTERN_SIZES[i][0]
                                      * PATTERN_SIZES[i][1] * 2u;
            n++;
        }
    } else {
        rep->error = CAMERA_ERR_NONE;
        return;
    }

    rep->sizes = n;
}

static uint8_t *stream_slot(unsigned slot)
{
    return (uint8_t *)(stream.at + CAMERA_RING_DATA
                       + (uintptr_t)slot * stream.ring->slot_bytes);
}

/*
 * The frame in `writing` is whole: publish it, and move to a slot that is
 * neither the newest nor the one the program says it is reading - of three,
 * there is always one (`cameraproto.h`).
 */
static void stream_publish(uint32_t length)
{
    volatile struct camera_ring *r = stream.ring;
    unsigned next, i, reading;

    r->length[stream.writing] = length;
    CAMERA_FENCE();
    r->latest = stream.writing;
    CAMERA_FENCE();
    r->sequence = ++stream.sequence;
    CAMERA_FENCE();

    reading = r->reading;
    next = stream.writing;

    for (i = 1; i <= CAMERA_SLOTS; i++) {
        unsigned s = (stream.writing + i) % CAMERA_SLOTS;

        if (s != stream.writing && s != reading) {
            next = s;
            break;
        }
    }

    stream.writing = next;
}

/* A USB camera's whole frame, from `camera_frame`: into the program's region
 * when it is the camera the program opened. */
static void stream_frame(struct camera *k, uint32_t length)
{
    if (!stream.open || stream.pattern || stream.k != k) {
        return;
    }

    stream_publish(length);
    k->as.frame = stream_slot(stream.writing);
}

/* The region given back, and the program told, however the stream ended. */
static void stream_end(void)
{
    if (!stream.open) {
        return;
    }

    stream.ring->stopped = 1;
    CAMERA_FENCE();
    (void)kosmos_share_unmap((unsigned long)stream.at, stream.pages);
    (void)kosmos_cap_drop(stream.cap);
    memset(&stream, 0, sizeof(stream));
}

/* The camera a program was watching was pulled out. */
static void stream_lost(struct camera *k)
{
    if (stream.open && !stream.pattern && stream.k == k) {
        stream_end();
    }
}

static void stream_close(struct say_line *line)
{
    if (stream.open && !stream.pattern && stream.k != NULL) {
        camera_stop(stream.k, line);
    }

    stream_end();
}

/*
 * **The test pattern's frame**: eight bars, 100% colours as YUY2 - white,
 * yellow, cyan, green, magenta, red, blue, black - over the top three
 * quarters, and below them a white square on black that moves a step each
 * frame. The bars say the colours arrive right and which way round the
 * picture is; the square says the frames keep coming.
 */
static void pattern_draw(uint8_t *to, unsigned width, unsigned height,
                         unsigned phase)
{
    static const uint8_t BARS[8][3] = {
        { 235, 128, 128 }, { 210,  16, 146 }, { 170, 166,  16 },
        { 145,  54,  34 }, { 106, 202, 222 }, {  81,  90, 240 },
        {  41, 240, 110 }, {  16, 128, 128 },
    };
    unsigned x, y, split = height * 3u / 4u;
    unsigned side = height / 8u;
    unsigned span = width > side ? width - side : 1u;
    unsigned at = (phase * 4u) % span;

    for (y = 0; y < height; y++) {
        uint8_t *row = to + (unsigned long)y * width * 2u;

        for (x = 0; x + 1u < width; x += 2u) {
            uint8_t yy, u, v;

            if (y < split) {
                const uint8_t *bar = BARS[(x * 8u) / width];

                yy = bar[0];
                u = bar[1];
                v = bar[2];
            } else {
                bool in = x >= at && x < at + side
                          && y >= split + (height - split - side) / 2u
                          && y < split + (height - split - side) / 2u + side;

                yy = in ? 235 : 16;
                u = 128;
                v = 128;
            }

            row[x * 2u] = yy;
            row[x * 2u + 1u] = u;
            row[x * 2u + 2u] = yy;
            row[x * 2u + 3u] = v;
        }
    }
}

/*
 * **Every look the driver takes**: the pattern's next frame when it is due,
 * and the lease - a program that has not looked for a frame for
 * `CAMERA_LEASE_SECONDS` has gone, and its stream is closed. Looked, not
 * taken: a camera that sends nothing leaves nothing to take.
 */
static void stream_tick(struct say_line *line)
{
    unsigned long now = kosmos_ticks();
    uint32_t looked;

    if (!stream.open) {
        return;
    }

    looked = stream.ring->looked;

    if (looked != stream.looked_seen) {
        stream.looked_seen = looked;
        stream.looked_at = now;
    } else if (now - stream.looked_at
               > counter_hz * (unsigned long)CAMERA_LEASE_SECONDS) {
        say_begin(line);
        say_text(line, "xhci: camera: nobody has looked at it for ");
        say_dec(line, CAMERA_LEASE_SECONDS);
        say_text(line, " s; the stream is closed");
        say_send(console, line);
        stream_close(line);
        return;
    }

    if (stream.pattern && !stream.silent
        && (long)(now - stream.next_at) >= 0) {
        unsigned width = stream.ring->width, height = stream.ring->height;

        pattern_draw(stream_slot(stream.writing), width, height,
                     stream.phase++);
        stream_publish(width * height * 2u);
        stream.next_at += stream.every;

        /* Behind by more than a frame - the driver was busy: catch up by
         * skipping, not by drawing a burst. */
        if ((long)(now - stream.next_at) > (long)stream.every) {
            stream.next_at = now + stream.every;
        }
    }
}

static void camera_open(const struct camera_request *req, long cap,
                        struct camera_reply *rep, struct say_line *line)
{
    struct camera *list[CAMERAS_MAX];
    unsigned usb = cameras_listed(list, CAMERAS_MAX);
    bool silent = silent_offered && req->camera == usb + 1u;
    bool pattern = (pattern_offered && req->camera == usb) || silent;
    uint32_t width, height, pixels, slot_bytes, interval;
    long pages, at;
    int f = -1;

    if (stream.open) {
        rep->error = CAMERA_ERR_IN_USE;
        return;
    }

    if (req->camera >= usb && !pattern) {
        rep->error = CAMERA_ERR_NONE;
        return;
    }

    if (pattern) {
        if (req->size >= PATTERN_SIZE_COUNT) {
            rep->error = CAMERA_ERR_SIZE;
            return;
        }

        width = PATTERN_SIZES[req->size][0];
        height = PATTERN_SIZES[req->size][1];
        pixels = CAMERA_PIXELS_YUY2;
        slot_bytes = width * height * 2u;
        interval = 333333u;
    } else {
        const struct uvc_frame *fr;

        f = camera_size_frame(list[req->camera], req->size);

        if (f < 0) {
            rep->error = CAMERA_ERR_SIZE;
            return;
        }

        fr = &list[req->camera]->info.frames[f];
        width = fr->width;
        height = fr->height;
        pixels = fr->pixels;
        slot_bytes = frame_slot_bytes(fr);
        interval = fr->interval;
    }

    pages = cap < 0 ? -1 : kosmos_mem_size(cap);

    if (pages < 0 || (unsigned long)pages * PAGE
                     < CAMERA_RING_DATA + CAMERA_SLOTS * (unsigned long)slot_bytes) {
        rep->error = CAMERA_ERR_REGION;
        return;
    }

    at = kosmos_mem_map(cap);

    if (at < 0) {
        rep->error = CAMERA_ERR_REGION;
        return;
    }

    memset(&stream, 0, sizeof(stream));
    stream.open = true;
    stream.handle = ++stream_handles != 0 ? stream_handles : ++stream_handles;
    rep->handle = stream.handle;
    stream.pattern = pattern;
    stream.silent = silent;
    stream.cap = cap;
    stream.at = (uintptr_t)at;
    stream.pages = (unsigned long)pages;
    stream.ring = (volatile struct camera_ring *)(uintptr_t)at;
    stream.looked_at = kosmos_ticks();
    stream.every = counter_hz / 30u;
    stream.next_at = stream.looked_at;

    stream.ring->width = width;
    stream.ring->height = height;
    stream.ring->pixels = pixels;
    stream.ring->slots = CAMERA_SLOTS;
    stream.ring->slot_bytes = slot_bytes;
    stream.ring->interval = interval;
    stream.ring->latest = 0;
    stream.ring->sequence = 0;
    stream.ring->stopped = 0;
    stream.ring->reading = CAMERA_NOT_READING;
    stream.ring->taken = 0;
    CAMERA_FENCE();
    stream.ring->magic = CAMERA_RING_MAGIC;

    if (!pattern) {
        stream.k = list[req->camera];

        if (!camera_start(stream.k, f, stream_slot(0), slot_bytes, line)) {
            memset(&stream, 0, sizeof(stream));
            (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
            rep->error = CAMERA_ERR_STREAM;
            return;
        }
    }

    say_begin(line);
    say_text(line, "xhci: camera: ");
    say_text(line, silent ? "the silent pattern"
                   : pattern ? "the test pattern" : "a camera");
    say_text(line, " opened at ");
    say_dec(line, width);
    say_text(line, "x");
    say_dec(line, height);
    say_send(console, line);
}

static void camera_answer(const struct message *in, uint64_t sender, long cap,
                          struct say_line *line)
{
    struct message out;
    struct camera_reply *rep = (struct camera_reply *)(void *)out.data;
    const struct camera_request *req =
        (const struct camera_request *)(const void *)in->data;

    memset(&out, 0, sizeof(out));
    out.tag = in->tag;
    out.length = (uint32_t)sizeof(*rep);

    if (in->length != sizeof(*req)) {
        rep->error = CAMERA_ERR_REQUEST;
    } else {
        switch (req->op) {
        case CAMERA_OP_LIST:
            camera_list(req->camera, rep);
            break;
        case CAMERA_OP_OPEN:
            camera_open(req, cap, rep, line);
            if (rep->error == CAMERA_OK) {
                cap = -1;               /* kept, in `stream` */
            }
            break;
        case CAMERA_OP_CLOSE:
            /* Only the stream it opened: one that ended already and was
             * opened again by somebody else is not this caller's. */
            if (stream.open && req->handle == stream.handle) {
                stream_close(line);
            }
            break;
        default:
            rep->error = CAMERA_ERR_REQUEST;
            break;
        }
    }

    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }

    (void)kosmos_reply(sender, &out);
}

static void serve_camera(struct say_line *line)
{
    struct message msg;
    uint64_t sender = 0;

    while (camera_endpoint >= 0
           && kosmos_receive(camera_endpoint, &msg, &sender, 1, 0) == 0) {
        camera_answer(&msg, sender,
                      msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1,
                      line);
    }

    stream_tick(line);
}

/* Whether the pattern is on offer: `opt/kosmos/camera=pattern`. */
static void camera_options(void)
{
    char option[16] = { 0 };

    long n = kosmos_boot_option("opt/kosmos/camera", option, sizeof(option));

    silent_offered = n == 14 && memcmp(option, "pattern+silent", 14) == 0;
    pattern_offered = silent_offered
                      || (n == 7 && memcmp(option, "pattern", 7) == 0);
}

/* How long a wait may be while a stream wants looking at: a pattern frame
 * is due every 33 ms, and a lease is counted in seconds. */
static unsigned long camera_wait_ms(unsigned long otherwise)
{
    return stream.open ? 10u : otherwise;
}

/*------------------------------------------------------------ /Devices/midi */

/*
 * **MIDI to programs** (`midiproto.h`, `usb.md` §12): every device's events
 * written into the ring of each program listening to it, a SEND out to a
 * device's port, and the list of what there is.
 *
 * `MIDI_LISTENERS` programs at once, each with a page of its own. A program
 * that ends without CLOSE keeps its place until it has fallen a whole ring
 * behind - its `read` still while events went on arriving - and then the
 * next program that opens is given it. One that never heard an event keeps
 * it; there are sixteen.
 */
#define MIDI_LISTENERS      16u

struct midi_listener {
    bool          used;
    uint32_t      generation;
    uint32_t      device;               /* an id, or MIDI_EVERY */
    uint32_t      owner;                /* the process listening */
    long          cap;
    uintptr_t     at;
    unsigned long pages;
    struct midi_ring *ring;
};

static long midi_endpoint = -1;
static struct midi_listener listeners[MIDI_LISTENERS];

/*
 * **The virtual keyboard**, with `opt/kosmos/midi=virtual`: one port each
 * way, and what is sent to it on cable 0 comes back as its own events - so
 * a test can play it and a program hear it with no USB in the machine.
 */
static bool midi_virtual;
static uint32_t midi_virtual_id;
static unsigned long midi_virtual_events;

static void midi_options(void)
{
    char option[16] = { 0 };
    long n = kosmos_boot_option("opt/kosmos/midi", option, sizeof(option));

    midi_virtual = n == 7 && memcmp(option, "virtual", 7) == 0;

    if (midi_virtual) {
        midi_virtual_id = ++midi_ids;
    }
}

static long midi_endpoint_now(void)
{
    return midi_endpoint;
}

/*
 * **One event to everyone listening for it**: into the slot after the last,
 * and `write` published after it, release, so a program that reads `write`
 * with acquire - `sys.region_load32` - sees the slot whole.
 */
static void midi_deliver(uint32_t id, const struct midi_event *e,
                         uint64_t counter)
{
    unsigned i;

    for (i = 0; i < MIDI_LISTENERS; i++) {
        struct midi_listener *l = &listeners[i];
        struct midi_ring_event *slot;
        uint32_t w;

        if (!l->used || (l->device != MIDI_EVERY && l->device != id)) {
            continue;
        }

        w = l->ring->write;
        slot = &l->ring->events[w % MIDI_RING_SLOTS];
        slot->counter = counter;
        slot->device = (uint16_t)id;
        slot->cable = e->cable;
        slot->length = e->length;
        slot->flags = e->sysex ? MIDI_EVENT_SYSEX : 0u;
        memcpy(slot->bytes, e->bytes, 3);
        __atomic_store_n(&l->ring->write, w + 1u, __ATOMIC_RELEASE);
    }
}

/* Every USB MIDI device there is, then the virtual keyboard: their places. */
struct midi_place {
    struct controller *c;               /* NULL: the virtual keyboard */
    unsigned slot;
};

static unsigned midi_listed(struct midi_place *out, unsigned most)
{
    unsigned n = 0, i, s;

    for (i = 0; i < controllers_found; i++) {
        for (s = 1; s <= DEVICES_MAX && n < most; s++) {
            if (controllers[i].midi[s].on) {
                out[n].c = &controllers[i];
                out[n++].slot = s;
            }
        }
    }

    if (midi_virtual && n < most) {
        out[n].c = NULL;
        out[n++].slot = 0;
    }

    return n;
}

static bool midi_by_id(uint32_t id, struct midi_place *out)
{
    struct midi_place all[NAMED_MAX * DEVICES_MAX + 1];
    unsigned n = midi_listed(all, NAMED_MAX * DEVICES_MAX + 1), i;

    for (i = 0; i < n; i++) {
        uint32_t its = all[i].c != NULL ? all[i].c->midi[all[i].slot].id
                                        : midi_virtual_id;

        if (its == id) {
            *out = all[i];
            return true;
        }
    }

    return false;
}

static void copy_name(char *to, const char *from)
{
    size_t n = strlen(from);

    if (n > MIDI_NAME_BYTES - 1u) {
        n = MIDI_NAME_BYTES - 1u;
    }

    memcpy(to, from, n);
    to[n] = '\0';
}

/*
 * How many programs listen to device `id`, itself or every device - which
 * counts one that ended without CLOSE until its place is taken, and is what
 * lets a test wait until a program is listening rather than for a time.
 */
static uint8_t midi_listening(uint32_t id)
{
    unsigned i, n = 0;

    for (i = 0; i < MIDI_LISTENERS; i++) {
        if (listeners[i].used
            && (listeners[i].device == MIDI_EVERY || listeners[i].device == id)) {
            n++;
        }
    }

    return (uint8_t)n;
}

static void midi_list(uint32_t index, struct midi_reply *rep)
{
    struct midi_place all[NAMED_MAX * DEVICES_MAX + 1];
    unsigned n = midi_listed(all, NAMED_MAX * DEVICES_MAX + 1), i;

    rep->devices = n;

    if (index >= n) {
        rep->error = MIDI_ERR_NONE;
        return;
    }

    if (all[index].c == NULL) {
        rep->id = midi_virtual_id;
        rep->listening = midi_listening(midi_virtual_id);
        rep->source = MIDI_SOURCE_VIRTUAL;
        rep->ins = 1;
        rep->outs = 1;
        copy_name(rep->name, "Virtual keyboard");
        copy_name(rep->in_names[0], "Keys");
        copy_name(rep->out_names[0], "Keys");
        return;
    }

    {
        const struct controller *c = all[index].c;
        const struct usbmidi *m = &c->midi[all[index].slot];

        rep->id = m->id;
        rep->listening = midi_listening(m->id);
        rep->source = MIDI_SOURCE_USB;
        rep->ins = (uint8_t)m->nin;
        rep->outs = (uint8_t)m->nout;
        copy_name(rep->name, c->name[all[index].slot][0] != '\0'
                             ? c->name[all[index].slot] : "USB MIDI");

        for (i = 0; i < m->nin && i < MIDI_PORTS_NAMED; i++) {
            copy_name(rep->in_names[i], m->in_names[i]);
        }

        for (i = 0; i < m->nout && i < MIDI_PORTS_NAMED; i++) {
            copy_name(rep->out_names[i], m->out_names[i]);
        }
    }
}

static void midi_let_go(struct midi_listener *l)
{
    (void)kosmos_share_unmap((unsigned long)l->at, l->pages);
    (void)kosmos_cap_drop(l->cap);
    l->used = false;
}

/* Lets go of the listeners whose program has ended. */
static void midi_tidy(void)
{
    unsigned i;

    for (i = 0; i < MIDI_LISTENERS; i++) {
        if (listeners[i].used && kosmos_process_ended(listeners[i].owner)) {
            midi_let_go(&listeners[i]);
        }
    }
}

static void midi_open(const struct midi_request *req, long cap,
                      struct midi_reply *rep, struct say_line *line)
{
    struct midi_place place;
    struct midi_listener *l = NULL;
    struct sender_info who;
    long pages, at;
    unsigned i;

    if (req->device != MIDI_EVERY && !midi_by_id(req->device, &place)) {
        rep->error = MIDI_ERR_NONE;
        return;
    }

    pages = cap < 0 ? -1 : kosmos_mem_size(cap);

    if (pages < 1 || (unsigned long)pages * PAGE < sizeof(struct midi_ring)) {
        rep->error = MIDI_ERR_REGION;
        return;
    }

    if (kosmos_sender(&who) != 0) {
        who.id = 0;
    }

    for (i = 0; i < MIDI_LISTENERS && l == NULL; i++) {
        if (!listeners[i].used) {
            l = &listeners[i];
        }
    }

    /* None free: one a whole ring behind has stopped listening. */
    for (i = 0; i < MIDI_LISTENERS && l == NULL; i++) {
        struct midi_listener *o = &listeners[i];
        uint32_t read = __atomic_load_n(&o->ring->read, __ATOMIC_ACQUIRE);

        if (o->ring->write - read >= MIDI_RING_SLOTS) {
            midi_let_go(o);
            l = o;
        }
    }

    if (l == NULL) {
        rep->error = MIDI_ERR_FULL;
        return;
    }

    at = kosmos_mem_map(cap);

    if (at < 0) {
        rep->error = MIDI_ERR_REGION;
        return;
    }

    l->generation = (l->generation + 1u) & 0x00FFFFFFu;
    l->used = true;
    l->device = req->device;
    l->owner = who.id;
    l->cap = cap;
    l->at = (uintptr_t)at;
    l->pages = (unsigned long)pages;
    l->ring = (struct midi_ring *)(uintptr_t)at;
    l->ring->read = 0;
    l->ring->slots = MIDI_RING_SLOTS;
    __atomic_store_n(&l->ring->write, 0u, __ATOMIC_RELEASE);

    rep->handle = (l->generation << 8) | (uint32_t)(l - listeners);

    say_begin(line);
    say_text(line, "xhci: midi: listening to ");

    if (req->device == MIDI_EVERY) {
        say_text(line, "every device");
    } else {
        say_text(line, "device ");
        say_dec(line, req->device);
    }

    say_send(console, line);
}

static void midi_close(uint32_t handle)
{
    unsigned i = handle & 0xFFu;
    struct midi_listener *l;

    if (i >= MIDI_LISTENERS) {
        return;
    }

    l = &listeners[i];

    if (!l->used || l->generation != (handle >> 8)) {
        return;
    }

    midi_let_go(l);
}

/*
 * **Whole messages out.** The bytes are cut into messages - a status byte
 * and what its kind says follows, or System Exclusive to its F7 - and each
 * into packets for the cable; anything that is not whole is refused before
 * anything is sent.
 */
static void midi_send(const struct midi_request *req, struct midi_reply *rep)
{
    uint8_t packets[MIDI_SEND_BYTES][4];
    struct midi_place place;
    unsigned at = 0, n = 0, i;

    if (!midi_by_id(req->device, &place)) {
        rep->error = MIDI_ERR_NONE;
        return;
    }

    if (req->length == 0 || req->length > MIDI_SEND_BYTES) {
        rep->error = MIDI_ERR_MESSAGE;
        return;
    }

    if (place.c == NULL ? req->cable != 0
                        : req->cable >= place.c->midi[place.slot].nout) {
        rep->error = MIDI_ERR_CABLE;
        return;
    }

    while (at < req->length) {
        unsigned len = midi_message_length(req->bytes[at]);
        unsigned wrote;

        if (req->bytes[at] == 0xF0) {
            len = 0;

            while (at + len < req->length && req->bytes[at + len] != 0xF7) {
                len++;
            }

            len++;                      /* and the F7, if there was one */
        }

        if (len == 0 || at + len > req->length) {
            rep->error = MIDI_ERR_MESSAGE;
            return;
        }

        wrote = midi_encode(req->cable, req->bytes + at, len, packets + n,
                            MIDI_SEND_BYTES - n);

        if (wrote == 0) {
            rep->error = MIDI_ERR_MESSAGE;
            return;
        }

        n += wrote;
        at += len;
    }

    if (place.c == NULL) {
        /* The virtual keyboard: back as its own events, now. */
        uint64_t now = kosmos_ticks();

        for (i = 0; i < n; i++) {
            struct midi_event e;

            if (midi_decode_packet(packets[i], &e)) {
                midi_virtual_events++;
                midi_deliver(midi_virtual_id, &e, now);
            }
        }

        return;
    }

    if (!midi_usb_send(place.c, place.slot, (const uint8_t (*)[4])packets, n)) {
        rep->error = MIDI_ERR_SEND;
    }
}

static void midi_answer(const struct message *in, uint64_t sender, long cap,
                        struct say_line *line)
{
    struct message out;
    struct midi_reply *rep = (struct midi_reply *)(void *)out.data;
    const struct midi_request *req =
        (const struct midi_request *)(const void *)in->data;

    memset(&out, 0, sizeof(out));
    out.tag = in->tag;
    out.length = (uint32_t)sizeof(*rep);

    if (in->length != sizeof(*req)) {
        rep->error = MIDI_ERR_REQUEST;
    } else {
        switch (req->op) {
        case MIDI_OP_LIST:
            midi_tidy();
            midi_list(req->index, rep);
            break;
        case MIDI_OP_OPEN:
            midi_tidy();
            midi_open(req, cap, rep, line);
            if (rep->error == MIDI_OK) {
                cap = -1;               /* kept, in its listener */
            }
            break;
        case MIDI_OP_CLOSE:
            midi_close(req->handle);
            break;
        case MIDI_OP_SEND:
            midi_send(req, rep);
            break;
        default:
            rep->error = MIDI_ERR_REQUEST;
            break;
        }
    }

    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }

    (void)kosmos_reply(sender, &out);
}

/*-------------------------------------------------------- the device list */

/*
 * **Every device on every port** (`docs/machine.md` M1; `usbproto.h`): the
 * ports of each controller in order, each with what was plugged into it,
 * what the driver made of it and whether it reads it - a port whose device
 * never answered its name too, as a device with nothing known. A page of
 * `USB_LIST_MAX` from `first`, and how many there are in all. Its endpoint
 * is with the others, above, where the waits that watch it are.
 */

/* One device in a list reply, when its place is past `first` and there is room. */
static void usb_list_one(const struct controller *c, unsigned ci,
                         unsigned port, unsigned slot, uint32_t first,
                         unsigned *index, struct usb_reply *rep)
{
    struct usb_device_info *u;

    if ((*index)++ < first || rep->count >= USB_LIST_MAX) {
        return;
    }

    u = &rep->devices[rep->count++];
    memset(u, 0, sizeof(*u));
    u->controller = (uint8_t)ci;
    u->port = (uint8_t)port;
    u->pci = c->where;

    if (slot != PORT_FAILED && c->described[slot]) {
        u->speed = c->speed_of[slot];
        u->kind = c->kind_of[slot];
        u->driven = c->driven_of[slot] ? 1u : 0u;
        u->class_code = c->class_of[slot][0];
        u->subclass = c->class_of[slot][1];
        u->protocol = c->class_of[slot][2];
        u->vendor = c->vendor[slot];
        u->product = c->product[slot];
        memcpy(u->name, c->name[slot],
               sizeof(u->name) - 1 < sizeof(c->name[slot])
               ? sizeof(u->name) - 1 : sizeof(c->name[slot]));
        u->name[sizeof(u->name) - 1] = '\0';
    }
}

/* Every device on every controller: the root ports', then each hub's, under
 * the root port the hub is on. */
static void usb_list(uint32_t first, struct usb_reply *rep)
{
    unsigned ci, port, slot, index = 0;

    for (ci = 0; ci < controllers_found; ci++) {
        const struct controller *c = &controllers[ci];

        for (port = 1; port <= c->ports && port <= PORTS_MAX; port++) {
            if (c->port_slot[port] != 0) {
                usb_list_one(c, ci, port, c->port_slot[port], first, &index,
                             rep);
            }
        }

        for (slot = 1; slot <= DEVICES_MAX; slot++) {
            const struct hub *h = &c->hub[slot];

            for (port = 1; h->used && port <= h->ports; port++) {
                if (h->child[port] != 0) {
                    usb_list_one(c, ci, h->dev.port, h->child[port], first,
                                 &index, rep);
                }
            }
        }
    }

    rep->total = index;
}

static void serve_usb(void)
{
    static struct message msg, out;
    uint64_t sender = 0;

    while (usb_endpoint >= 0 && kosmos_receive(usb_endpoint, &msg, &sender, 1, 0) == 0) {
        struct usb_reply *rep = (struct usb_reply *)(void *)out.data;
        const struct usb_request *req = (const struct usb_request *)(const void *)msg.data;

        memset(&out, 0, sizeof(out));
        out.tag = msg.tag;
        out.length = (uint32_t)sizeof(*rep);

        if (msg.length != sizeof(*req) || req->op != USB_OP_LIST) {
            rep->error = USB_ERR_BAD_OP;
        } else {
            usb_list(req->first, rep);
        }

        if (msg.cap_plus_one > 0) {
            (void)kosmos_cap_drop((long)msg.cap_plus_one - 1);
        }

        (void)kosmos_reply(sender, &out);
    }
}

static void serve_midi(struct say_line *line)
{
    struct message msg;
    uint64_t sender = 0;

    while (midi_endpoint >= 0
           && kosmos_receive(midi_endpoint, &msg, &sender, 1, 0) == 0) {
        midi_answer(&msg, sender,
                    msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1,
                    line);
    }
}

/*
 * Until the machine stops: **every running controller's interrupt waited on
 * at once**, and every controller looked at after any of them.
 *
 * It waited on each in turn, `WATCH_MS` apiece, which a plug or an unplug can
 * afford and a mouse cannot: a mouse on the second controller would have its
 * reports sit behind the first controller's wait and reach the pointer in
 * bursts, ten a second. `SYS_IRQ_WAIT_ANY` is the kernel's wait on all of
 * them. A controller whose interrupt could not be claimed is not among them,
 * and is looked at when the wait's deadline comes round - polled, as its
 * line said at the start.
 *
 * **And whether each look was the controller's own interrupt**, kept in
 * `woken` for the pass: a mouse's report taken on any other look - a
 * deadline, or the other controller's interrupt - is counted as found by
 * looking, and the line when the mouse leaves says how many. A mouse whose
 * reports stop coming by interrupt still moves, only badly, and that count
 * is what a photograph can read it from.
 */
/*
 * **The reports to be asked for again**, after `take_report` marked them:
 * the endpoint Stopped if it still runs or Reset if it halted, as
 * `reset_pipe` does it, then its dequeue pointer set past what failed -
 * with the cycle bit the next request will carry - and the request sent.
 * No CLEAR_FEATURE: a Transaction Error is the bus's, and the device's
 * endpoint never halted. Outside any event's handling, since each command
 * waits on the ring the events come from.
 */
static void recover_reports(struct controller *c, struct say_line *line)
{
    unsigned slot;

    for (slot = 1; slot <= DEVICES_MAX; slot++) {
        struct mouse *m = &c->mouse[slot];
        struct device d;
        uint32_t done[4], target;
        uint64_t next;
        unsigned state;

        if (!m->recover) {
            continue;
        }

        m->recover = false;
        memset(&d, 0, sizeof(d));
        d.slot = slot;
        d.output = (uint32_t *)(c->mem + (PAGE_DEVICES + (slot - 1u) * PAGES_A_DEVICE
                                          + 1u) * PAGE);
        target = TRB_ENDPOINT(m->dci) | TRB_SLOT(slot);
        state = ep_state(c, &d, m->dci);

        if (state == EP_STATE_RUNNING) {
            (void)command(c, 0, 0, TRB_TYPE(TRB_STOP_ENDPOINT) | target, done);
            state = ep_state(c, &d, m->dci);
        }

        if (state == EP_STATE_HALTED) {
            (void)command(c, 0, 0, TRB_TYPE(TRB_RESET_ENDPOINT) | target, done);
            state = ep_state(c, &d, m->dci);
        }

        next = m->ring.bus + (uint64_t)m->ring.enqueue * 16u;

        if ((state != EP_STATE_STOPPED && state != EP_STATE_ERROR)
            || !command(c, (uint32_t)next | (m->ring.cycle == TRB_C ? 1u : 0u),
                        (uint32_t)(next >> 32), TRB_TYPE(TRB_SET_DEQUEUE) | target,
                        done)) {
            about(line, c);
            say_text(line, " port ");
            say_dec(line, m->port);
            say_text(line, ": its endpoint would not start again; not read until it is "
                           "plugged in again");
            say_send(console, line);
            continue;
        }

        m->reading = true;
        m->recovered = true;
        ask_for_report(c, slot);
    }
}

static void watch(struct controller *list, unsigned count,
                  struct say_line *line)
{
    static bool wait_refused;
    long lines[IRQ_WAIT_ANY_MAX];
    unsigned owner[IRQ_WAIT_ANY_MAX] = { 0 };
    unsigned waited = 0, i;

    for (i = 0; i < count; i++) {
        if (list[i].running && list[i].irq >= 0
            && waited < IRQ_WAIT_ANY_MAX) {
            owner[waited] = i;
            lines[waited++] = list[i].irq;
        }
    }

    for (;;) {
        long woke = SYS_NO_INTERRUPT;

        /* And this driver's endpoints on the same wait: the disk server's
         * write endpoint (USB step 5c), `/Devices/blocks`, and the network
         * stack's frames (7d). An endpoint not on the wait waits out
         * WATCH_MS - 17 a second, on the ThinkPad and under QEMU alike -
         * which is what watching one cost and is why the kernel now watches
         * three. A caller answers IRQ_WAIT_CALLER + its place, a line with
         * an interrupt first; all three are served after every wake. */
        /* And the radio's door (`wifiring.h`), the eighth: the most a
         * thread may watch (IRQ_WAIT_ENDPOINTS_MAX). The radio's data
         * rides `frames_endpoint`, so nothing more is wanted. */
        const long ends[8] = { writes_endpoint, blocks_endpoint,
                               frames_endpoint, camera_endpoint,
                               midi_endpoint, usb_endpoint, hci_endpoint,
                               radio_endpoint };

        if (waited > 0) {
            woke = kosmos_irq_wait_any(lines, waited,
                                       ticks_for(wifi_wait_ms(
                                           camera_wait_ms(WATCH_MS))),
                                       ends, 8u);
        }

        /* Nothing to wait on, or a wait refused: slept instead, never spun.
         * **And a refusal said, once**: the driver goes on working by
         * napping, so a wait the kernel will not take - more endpoints than
         * a thread may watch, which is what `/Devices/midi`, the fifth,
         * would have been under the old limit of four - looks like nothing
         * but a slower machine unless it is written down. */
        if (waited > 0 && woke < 0 && woke != SYS_NO_INTERRUPT && !wait_refused) {
            wait_refused = true;
            say_begin(line);
            say_text(line, "xhci: the kernel refused the wait on its lines and "
                           "endpoints (");
            say_dec(line, (unsigned long)(-woke));
            say_text(line, "); every device is looked at by napping instead");
            say_send(console, line);
        }

        if (waited == 0 || (woke < 0 && woke != SYS_NO_INTERRUPT)) {
            kosmos_sleep(ticks_for(WATCH_MS));
        }

        for (i = 0; i < count; i++) {
            if (list[i].running) {
                list[i].woken = woke >= 0 && (unsigned long)woke < waited
                                && owner[woke] == i;
                service(&list[i], line);
                recover_reports(&list[i], line);
                recover_bt_acl(&list[i], line);
                recover_frames(&list[i], line);
            }
        }

        serve_blocks(line);
        serve_frames(line);
        serve_camera(line);
        serve_midi(line);
        serve_usb();
        serve_hci();
        serve_speakers(line);
        serve_radio(line);
        serve_wifi(line);
    }
}

static long camera_endpoint_now(void)
{
    return camera_endpoint;
}

void xhci_server(long console_cap, long blocks_cap, long writes_cap,
                 long frames_cap, long camera_cap, long midi_cap,
                 long notify_cap, long usb_cap, long hci_cap,
                 long bluetooth_cap, long pads_cap, long audio_cap,
                 long audio_ring_cap, long wifi_radio_cap,
                 long wifi_station_cap)
{
    struct sysinfo info = { 0 };
    struct dev_info dev;
    struct say_line line;
    unsigned index, i, plugged = 0, named = 0;
    bool watching = false;
    long asked = 0;

    console = console_cap;
    notify_endpoint = notify_cap;
    blocks_endpoint = blocks_cap;
    writes_endpoint = writes_cap;
    frames_endpoint = frames_cap;
    camera_endpoint = camera_cap;
    camera_options();
    midi_endpoint = midi_cap;
    midi_options();
    usb_endpoint = usb_cap;
    hci_endpoint = hci_cap;
    bluetooth_endpoint = bluetooth_cap;
    hci_options();
    pads_map(pads_cap);
    usb_ring_map(audio_cap, audio_ring_cap);
    radio_endpoint = wifi_radio_cap;
    station_endpoint = wifi_station_cap;

    if (kosmos_sysinfo(&info) == 0) {
        tick_hz = info.tick_hz != 0 ? info.tick_hz : tick_hz;
        counter_hz = info.counter_hz != 0 ? (unsigned long)info.counter_hz
                                          : counter_hz;
    }

    for (index = 0; index < NAMED_MAX
         && (asked = kosmos_dev_find(DEV_XHCI, index, &dev)) == 0; index++) {
        controllers_found = index + 1u;
        plugged += bring_up(&controllers[index], index, &dev, &line);
        named += controllers[index].named;
        watching = watching || controllers[index].running;
    }

    if (index < NAMED_MAX && asked != SYS_ERR_NO_DEVICE) {
        say_begin(&line);
        say_text(&line, "xhci: the board would not say where the "
                        "controllers are");
        say_send(console, &line);
        serve_without_controllers(1);
    }

    if (index == 0) {
        serve_without_controllers(0);   /* no USB controller: not an error */
    }

    /*
     * **The addresses as well as the count.** The ThinkPad's photograph
     * said "2 controllers" beside the lines of only one: the other's were
     * printed before the shell's banner and had scrolled away. A closing
     * line that names them is one photograph instead of two.
     */
    say_begin(&line);
    say_text(&line, "xhci: ");
    say_dec(&line, index);
    say_text(&line, index == 1 ? " controller (" : " controllers (");

    for (i = 0; i < index; i++) {
        if (i > 0) {
            say_text(&line, ", ");
        }

        address(&line, controllers[i].where);
    }

    say_text(&line, "), ");
    say_dec(&line, plugged);
    say_text(&line, plugged == 1 ? " port with something plugged in, "
                                 : " ports with something plugged in, ");
    say_dec(&line, named);
    say_text(&line, named == 1 ? " device named" : " devices named");
    say_send(console, &line);

    if (!watching) {
        serve_without_controllers(0);
    }

    say_begin(&line);
    say_text(&line, "xhci: watching for devices plugged in and out");
    say_send(console, &line);

    /* From here a device arriving or leaving is news (`announce`); what was
     * plugged in when the machine started is not. */
    announcing = true;

    {
        char fault[8];

        if (kosmos_boot_option("opt/kosmos/mousefault", fault, sizeof(fault)) == 4
            && memcmp(fault, "once", 4) == 0) {
            mouse_fault = true;
            say_begin(&line);
            say_text(&line, "xhci: a mouse's first good report is taken for a "
                            "Transaction Error, as opt/kosmos/mousefault asks");
            say_send(console, &line);
        }
    }

    watch(controllers, index, &line);
}
