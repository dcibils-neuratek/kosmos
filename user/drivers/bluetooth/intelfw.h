/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **An Intel adapter's firmware** (`bluetooth.md` B3): the AX201 and the
 * rest of Intel's "legacy bootloader" family - hardware variants 0x0b,
 * 0x0c and 0x11 to 0x14 - start in a bootloader that answers only Intel's
 * own commands, and are a controller only once their `ibt-` file from
 * linux-firmware has been sent and booted. This is that conversation, as
 * Linux 6.12's `btintel_bootloader_setup` holds it (`btintel.c`):
 *
 *   1. **Intel Read Version** (0xfc05): what the chip is, and whether it is
 *      in its bootloader (fw_variant 0x06) or already running (0x23).
 *   2. **Intel Read Boot Params** (0xfc0d), in the bootloader: its device
 *      revision, and `limited_cce`, which must be 0 - every fragment
 *      answered - for this way of loading to work.
 *   3. **The file**, `intel/ibt-<variant>-<hw revision>-<fw revision>.sfi`,
 *      found by name or by one of linux-firmware's links; its boot address
 *      read from the Intel Write Boot Params command inside it (0xfc0e).
 *   4. **Intel Secure Send** (0xfc09), each at most 252 bytes after a
 *      fragment type: the CSS header's 128 bytes (type 0), the public
 *      key's 256 (3), the signature's 256 (2), then the rest of the file
 *      in runs of whole commands four-byte aligned (1). Each is answered.
 *   5. **The bootloader says it took it**: vendor event 0xff, sub-event
 *      0x06, result 0, within five seconds.
 *   6. **Intel Reset** (0xfc01) with that boot address, which no Command
 *      Complete answers; then vendor event 0xff, sub-event 0x02, bootup,
 *      within one second.
 *   7. **The DDC file**, its entries each one Intel Write DDC (0xfc8b),
 *      and the version read again.
 *
 * While the chip is in its bootloader its transport changes (`btusb.c`'s
 * `btusb_send_frame_intel` and `btusb_recv_bulk_intel`): Secure Send goes
 * on the bulk OUT and events may come on the bulk IN. `bootloader` in an
 * out says when to tell the transport so.
 *
 * Pure: no ring, no clock of its own, no files. The caller hands it the
 * answers, the events and the time, and a way to look a firmware file up,
 * and sends what it says - which is what lets `test_btdecode` walk it
 * against `btsim`'s Intel chip on the Mac.
 */

#ifndef KOSMOS_INTELFW_H
#define KOSMOS_INTELFW_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hci_decode.h"

#define INTEL_READ_BOOT_PARAMS  0xFC0Du
#define INTEL_SECURE_SEND       0xFC09u
#define INTEL_RESET             0xFC01u
#define INTEL_WRITE_BOOT_PARAMS 0xFC0Eu
#define INTEL_WRITE_DDC         0xFC8Bu

#define INTEL_VENDOR_EVENT      0xFFu
#define INTEL_EVENT_BOOTUP      0x02u
#define INTEL_EVENT_LOADED      0x06u   /* the secure send's result */

#define INTELFW_LOAD_MS         5000u   /* btintel_download_wait's */
#define INTELFW_BOOT_MS         1000u   /* btintel_boot_wait's */

#define INTELFW_FRAGMENT        252u    /* bytes after the type, at most */
#define INTELFW_CSS_HEADER      128u
#define INTELFW_PKEY            256u
#define INTELFW_SIGNATURE       256u
#define INTELFW_RSA_HEADER      644u    /* RSA_HEADER_LEN: where data begins */

/* A firmware file by linux-firmware's path, or NULL. */
typedef const uint8_t *(*intelfw_find)(const char *path, size_t *length);

enum intelfw_state {
    INTELFW_IDLE = 0,
    INTELFW_VERSION,        /* Intel Read Version out */
    INTELFW_BOOT_PARAMS,    /* Intel Read Boot Params out */
    INTELFW_SENDING,        /* Secure Send fragments, one out at a time */
    INTELFW_LOADING,        /* waiting for the bootloader's result */
    INTELFW_BOOTING,        /* Intel Reset sent, waiting for bootup */
    INTELFW_DDC,            /* Intel Write DDC, one out at a time */
    INTELFW_VERSION_AGAIN,  /* Intel Read Version, the firmware running */
    INTELFW_DONE,           /* a controller: the ordinary setup may begin */
    INTELFW_FAILED,
};

/* What a call says to do: at most one command, a change of transport, a
 * line for the log. */
struct intelfw_out {
    bool     command;
    uint16_t opcode;
    uint8_t  length;
    uint8_t  params[INTELFW_FRAGMENT + 1u];
    bool     no_answer;     /* sent, and nothing will answer it */
    int      bootloader;    /* -1 unchanged; 1 into its bootloader; 0 out */
    char     say[160];      /* "" or a line, without the "bluetooth: " */
};

struct intelfw {
    enum intelfw_state state;
    intelfw_find       find;
    struct hci_intel_version version;
    uint16_t           dev_revid;
    char               name[48];        /* the .sfi asked for */
    const uint8_t     *file;
    size_t             size;
    const uint8_t     *ddc;
    size_t             ddc_size;
    size_t             ddc_at;
    uint32_t           boot_address;

    /* Sending: which part of the file, and how far into it. */
    unsigned           part;            /* 0 header, 1 key, 2 sign, 3 data */
    size_t             at;              /* the next byte of the file sent */
    size_t             run_end;         /* the end of the data run being sent */

    unsigned long      since_ms;        /* when loading began */
    unsigned long      wait_ms;         /* when the present wait began */
    unsigned long      fragments;       /* Secure Sends answered */
    char               why[96];         /* why it failed, for the log */
};

/* Begins: the first command, Intel Read Version. */
void intelfw_start(struct intelfw *f, intelfw_find find,
                   struct intelfw_out *out);

/* A command answered (Command Complete or Status). False when it was not
 * one of this setup's. */
bool intelfw_answered(struct intelfw *f, const struct hci_answer *a,
                      unsigned long now_ms, struct intelfw_out *out);

/* An event that is not an answer; true when it was Intel's and taken. */
bool intelfw_event(struct intelfw *f, const struct hci_event *e,
                   unsigned long now_ms, struct intelfw_out *out);

/* The time: a wait that has run out fails the setup. */
void intelfw_tick(struct intelfw *f, unsigned long now_ms,
                  struct intelfw_out *out);

void intelfw_out_clear(struct intelfw_out *out);

/* Whether this hardware variant loads firmware this way. */
bool intelfw_variant_known(uint8_t hw_variant);

/*
 * The firmware file's name for a version, "intel/ibt-19-0-4.sfi", and the
 * one linux-firmware links it to when it is a link (`WHENCE`): false when
 * neither is carried. `suffix` is "sfi" or "ddc".
 */
bool intelfw_file_name(const struct hci_intel_version *v, const char *suffix,
                       char *out, size_t room);

/* The boot address and version a file carries in its Write Boot Params;
 * false when it carries none. */
bool intelfw_boot_params(const uint8_t *file, size_t size, uint32_t *address,
                         uint8_t *build_num, uint8_t *build_ww,
                         uint8_t *build_yy);

#endif /* KOSMOS_INTELFW_H */
