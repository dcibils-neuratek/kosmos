/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_HCI_DECODE_H
#define KOSMOS_DRIVERS_BLUETOOTH_HCI_DECODE_H

/*
 * **HCI, the language a host speaks to a Bluetooth controller**
 * (`bluetooth.md` B1): commands built, events put back together from the
 * pieces a transport hands over, and what the first four commands answer -
 * who made the controller, which Bluetooth it speaks, its address, and what
 * it can do.
 *
 * The section numbers are the Bluetooth Core specification's, Volume 4
 * Part E: 5.4 for the packets, 7 for the commands and events. Names of
 * versions and makers are the Assigned Numbers document's.
 *
 * It knows nothing of USB or of a UART, because the controller does not:
 * `xhci.c` uses it for B1 and the host stack takes it at B2. No hardware
 * and no system calls in it, so `tools/test_btdecode.c` holds it on the
 * Mac.
 */

#include <stdbool.h>
#include <stdint.h>

/* Opcodes: OGF in 15:10, OCF in 9:0 (5.4.1). */
#define HCI_RESET                   0x0C03u   /* 7.3.2 */
#define HCI_READ_LOCAL_VERSION      0x1001u   /* 7.4.1 */
#define HCI_READ_LOCAL_FEATURES     0x1003u   /* 7.4.3 */
#define HCI_READ_BUFFER_SIZE        0x1005u   /* 7.4.5 */
#define HCI_READ_BD_ADDR            0x1009u   /* 7.4.6 */

/* Intel's own (OGF 3Fh), from Linux's `btintel.c`: what the chip is and
 * whether it is running its bootloader or its firmware. */
#define HCI_INTEL_READ_VERSION      0xFC05u

/* Events (7.7). */
#define HCI_EVENT_COMMAND_COMPLETE  0x0Eu     /* 7.7.14 */
#define HCI_EVENT_COMMAND_STATUS    0x0Fu     /* 7.7.15 */

/* An event is a code, a length, and up to 255 bytes of parameters (5.4.4). */
#define HCI_EVENT_MAX               257u

/* Feature bits (Volume 2 Part C 3.3), numbered as the specification does. */
#define HCI_FEATURE_BREDR_NOT_SUPPORTED  37u
#define HCI_FEATURE_LE                   38u
#define HCI_FEATURE_SSP                  51u

/*
 * A command packet, 5.4.1: the opcode, the parameters' length, and the
 * parameters, into `out`. The bytes written, or 0 when `room` is too small
 * or there are more than 255 parameter bytes.
 */
unsigned hci_command(uint8_t *out, unsigned room, uint16_t opcode,
                     const uint8_t *params, unsigned length);

/*
 * **An event put back together.** A transport may cut one event across
 * several of its packets - USB's interrupt endpoint is 16 bytes and an
 * event up to 257 - and may carry the end of one and the start of the next
 * in the same packet, so the header's length is what decides, as Linux's
 * `btusb.c` reassembles. Start with `have` at 0.
 */
struct hci_assembler {
    uint8_t  bytes[HCI_EVENT_MAX];
    unsigned have;
};

/*
 * Takes bytes from `in[0 .. length)` until one event is whole, and says how
 * many it took in `*used`. True when `a->bytes` holds a whole event, which
 * is then `a->have` bytes long and is let go of by the next call; false
 * when it took every byte and wants more. Call again with what is left
 * while `*used` is less than `length`.
 */
bool hci_assemble(struct hci_assembler *a, const uint8_t *in, unsigned length,
                  unsigned *used);

/* An event's code and parameters, pointing into the bytes given. */
struct hci_event {
    uint8_t        code;
    uint8_t        length;
    const uint8_t *params;
};

/* False if `bytes` is shorter than its header says. */
bool hci_decode_event(const uint8_t *bytes, unsigned length,
                      struct hci_event *out);

/*
 * **A command's answer**: Command Complete (7.7.14) or Command Status
 * (7.7.15), which are the same answer in two shapes. `ret` points at the
 * return parameters after the status, which for Command Status there are
 * none of.
 */
struct hci_answer {
    bool           complete;    /* Command Complete; false: Command Status */
    uint8_t        commands;    /* Num_HCI_Command_Packets: how many may be sent */
    uint16_t       opcode;      /* what it answers; 0 for a "you may send" only */
    uint8_t        status;      /* 0 is success (Volume 1 Part F) */
    const uint8_t *ret;
    unsigned       ret_length;
};

/* False for any other event, or one too short to be either. */
bool hci_decode_answer(const struct hci_event *e, struct hci_answer *out);

/* Read Local Version Information's return parameters (7.4.1). */
struct hci_version {
    uint8_t  hci_version;       /* the Bluetooth this controller speaks */
    uint16_t hci_subversion;
    uint8_t  lmp_version;       /* and its link manager */
    uint16_t manufacturer;      /* a company identifier */
    uint16_t lmp_subversion;
};

/* Each false when the answer is not a successful one to its command, or is
 * shorter than that command's return parameters. */
bool hci_decode_version(const struct hci_answer *a, struct hci_version *out);
bool hci_decode_address(const struct hci_answer *a, uint8_t address[6]);
bool hci_decode_features(const struct hci_answer *a, uint8_t features[8]);

/* Read Buffer Size's return parameters (7.4.5): how long an ACL packet the
 * controller takes, and how many it holds before the host must wait for
 * Number Of Completed Packets. */
struct hci_buffers {
    uint16_t acl_length;
    uint8_t  sco_length;
    uint16_t acl_packets;
    uint16_t sco_packets;
};

bool hci_decode_buffers(const struct hci_answer *a, struct hci_buffers *out);

/*
 * Intel Read Version's answer in its older, fixed form (Linux's `struct
 * intel_version`): nine bytes after the status. Newer chips answer in
 * type-length-value form instead, which this refuses - the stack logs the
 * raw bytes either way.
 */
#define HCI_INTEL_BOOTLOADER   0x06u     /* fw_variant: waiting for firmware */
#define HCI_INTEL_OPERATIONAL  0x23u     /* fw_variant: firmware running */

struct hci_intel_version {
    uint8_t hw_platform;
    uint8_t hw_variant;
    uint8_t hw_revision;
    uint8_t fw_variant;
    uint8_t fw_revision;
    uint8_t fw_build_num;
    uint8_t fw_build_ww;
    uint8_t fw_build_yy;
    uint8_t fw_patch_num;
};

/* True only for exactly the fixed form: nine bytes after the status. */
bool hci_decode_intel_version(const struct hci_answer *a,
                              struct hci_intel_version *out);

/* One bit of the features, numbered as `HCI_FEATURE_` above. */
bool hci_feature(const uint8_t features[8], unsigned bit);

/* "5.0", or 0 for a number the table does not have. */
const char *hci_version_name(uint8_t version);

/* "Realtek", or 0 for a company the table does not have. */
const char *hci_manufacturer_name(uint16_t company);

/*
 * The address as a person reads it, "00:1A:7D:DA:71:13", most significant
 * byte first: on the wire it is least significant first (5.2). `out` holds
 * 18 bytes.
 */
void hci_format_address(const uint8_t address[6], char out[18]);


/*
 * **ACL data** (5.4.2, `bluetooth.md` B5): what L2CAP travels in. Four
 * bytes of header - the connection's handle in 12 bits, the packet
 * boundary flag in 2 and the broadcast flag in 2, then the data's length -
 * and that many bytes. A transport hands over one packet at a time, and an
 * L2CAP frame longer than the controller's buffer comes in several: the
 * first marked as a start, the rest as continuing.
 */
#define HCI_ACL_HEADER          4u

/* The packet boundary flag (5.4.2). A host sends a start as 00b on
 * BR/EDR; a controller sends one as 10b. 11b is AMP's, which nothing here
 * speaks. */
#define HCI_ACL_START_NO_FLUSH  0u
#define HCI_ACL_CONTINUE        1u
#define HCI_ACL_START           2u

/* Handles are 12 bits; 0xEFF is the last a controller may give (7.1.5). */
#define HCI_ACL_HANDLE_MAX      0x0EFFu

/*
 * The longest L2CAP frame put back together, its four-byte header
 * included. Every channel here says an MTU of 672, the default, and the
 * signalling channel's is the same, so 1024 holds anything a device may
 * send and a little more; a frame that says it is longer is refused.
 */
#define HCI_ACL_FRAME_MAX       1024u

struct hci_acl {
    uint16_t       handle;
    uint8_t        boundary;    /* HCI_ACL_START, _CONTINUE, _START_NO_FLUSH */
    uint8_t        broadcast;
    uint16_t       length;
    const uint8_t *data;
};

/* False unless `bytes` is exactly a header and the length it says. */
bool hci_decode_acl(const uint8_t *bytes, unsigned length, struct hci_acl *out);

/* A packet built into `out`: the header and `length` bytes of `data`. The
 * bytes written, or 0 when `room` is too small, the handle is not one, or
 * `length` does not fit sixteen bits. */
unsigned hci_acl_build(uint8_t *out, unsigned room, uint16_t handle,
                       uint8_t boundary, const uint8_t *data, unsigned length);

/*
 * **One connection's L2CAP frames put back together** from its ACL
 * packets. A start begins a frame, and the L2CAP header's length - once
 * four bytes have come - says when it is whole; continuing packets add to
 * it.
 *
 * What is refused, and counted: a frame that says it is longer than
 * `HCI_ACL_FRAME_MAX`, a continuation with no start before it, one that
 * goes past the length the frame said, and AMP's flag. A start that
 * arrives while a frame is unfinished drops the unfinished one - the
 * controller flushed it - and begins again. Start with it zeroed.
 */
struct hci_acl_assembler {
    uint8_t  bytes[HCI_ACL_FRAME_MAX];
    unsigned have;
    bool     open;              /* a frame begun and not yet whole */
    unsigned refused;           /* packets refused, all told */
    unsigned flushed;           /* frames left unfinished by a new start */
};

enum {
    HCI_ACL_MORE    = 0,        /* taken; the frame is not whole yet */
    HCI_ACL_WHOLE   = 1,        /* `bytes[0 .. have)` is one L2CAP frame */
    HCI_ACL_REFUSED = 2,        /* not taken; see above */
};

/* One packet's data into the frame. After HCI_ACL_WHOLE the frame is read
 * from `a->bytes`, and the next start lets it go. */
int hci_acl_assemble(struct hci_acl_assembler *a, const struct hci_acl *p);

/*
 * **ACL packets off a USB bulk IN** (Core Volume 4 Part B 2.1, `bluetooth.md`
 * B5 step 5). A bulk read ends short or full, and a packet the adapter sends
 * may be cut across reads or share one with the next; the header's length
 * decides, as Linux's `btusb_recv_bulk` reassembles. One level below the
 * frame assembler above: this hands over whole ACL *packets*, header
 * included, for the ring.
 *
 * A header that says more than `HCI_USB_ACL_MAX` cannot be a packet any
 * controller here was told it may send, and the stream has lost its place:
 * that read's bytes are thrown away and counted, and the next read starts
 * a packet again, as `btusb` drops an URB it cannot parse.
 */
#define HCI_USB_ACL_MAX         (HCI_ACL_HEADER + 1021u)

struct hci_usb_acl {
    uint8_t  bytes[HCI_USB_ACL_MAX];
    unsigned have;
    unsigned lost;              /* reads thrown away, all told */
};

enum {
    HCI_USB_ACL_MORE  = 0,      /* every byte taken; wants more */
    HCI_USB_ACL_WHOLE = 1,      /* `bytes[0 .. have)` is one packet */
    HCI_USB_ACL_LOST  = 2,      /* the rest of this read thrown away */
};

/* Takes bytes from `in[0 .. length)` until a packet is whole, saying how
 * many in `*used`; after HCI_USB_ACL_WHOLE call again with what is left.
 * The next call after a whole packet lets it go. */
int hci_usb_acl_take(struct hci_usb_acl *a, const uint8_t *in, unsigned length,
                     unsigned *used);

/* Forget a packet half put together: a new read begins after a lost one. */
void hci_usb_acl_reset(struct hci_usb_acl *a);

#endif
