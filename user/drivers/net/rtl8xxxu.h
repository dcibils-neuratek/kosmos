/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_RTL8XXXU_H
#define KOSMOS_DRIVERS_NET_RTL8XXXU_H

/*
 * **A Realtek USB Wi-Fi chip brought up and driven** (`docs/wifi.md` W7):
 * the order of register writes that takes an RTL8188EU from just plugged in
 * to a radio that hears and sends on a channel, and what the station
 * (`station.c`) asks of a radio after that - tune, send, join, keys.
 *
 * **Who calls it.** A USB device belongs to the process that owns its
 * controller, `xhci.c`, and every class driver Kosmos has - storage, the
 * CDC-ECM adapter, cameras, sound, Bluetooth - runs inside that process
 * on its endpoints. There is no door through which another process drives
 * a USB device, so this is not a process of its own: it is the chip's
 * half, called by `xhci.c` through `struct rtl_bus`, which is the only
 * thing it knows of USB - a vendor control transfer each way on endpoint
 * 0, and a pause. The bulk endpoints stay `xhci.c`'s; what goes down them
 * is `rtl_dev_frame_out`'s and what comes up is `rtl_rx_next`'s.
 *
 * That is also what lets the whole bring-up run on the Mac:
 * `tools/test_rtl8xxxu.c` hands it a bus over a model of the chip's
 * registers and holds every step to Linux - the firmware landing in the
 * chip byte for byte, the page table, the tables, the radio's registers,
 * the efuse's MAC address.
 *
 * **Where it comes from.** Linux's `rtl8xxxu` - `rtl8xxxu_probe`,
 * `rtl8xxxu_init_device`, `rtl8xxxu_start`, `rtl8xxxu_add_interface`,
 * `rtl8xxxu_config`, `rtl8xxxu_configure_filter`, `rtl8xxxu_set_key` and
 * `rtl8xxxu_bss_info_changed`, with the 8188E's `fileops` - followed
 * register for register, each function below naming the one it is. What
 * is left out is said where it would be: the IQ calibration, the
 * 8188E's software rate adaptation, aggregation, 40 MHz, power saving.
 *
 * **Only the 8188E for now.** The 8192F's identification, tables and
 * power sequence are other functions in Linux; the probe refuses it
 * with RTL_ERR_CHIP until they are here.
 *
 * **Nothing here blocks on its own.** Every wait is either a poll of a
 * register, bounded as Linux bounds it, or a pause. The bring-up and a
 * tune are run in steps (`struct rtl_stepper`, below): a step sends at
 * most RTL_STEP_TRANSFERS register transfers, and a pause the chip asks
 * for ends the step with the time to come back - so the caller's loop is
 * never held by the chip (CLAUDE.md, *Nothing waits on hardware*). The
 * longest pauses are the radio table's four of 50 ms and the 100 ms LC
 * calibration. Joining, leaving and a key are stepped the same way
 * (`rtl_stepper_join`, `_leave`, `_key`): a join is some twenty transfers
 * and a key fifteen with six pauses, a step's worth or two each, which a
 * whole call would have held the caller's loop for. `rtl_dev_stop` is
 * still a whole call, pausing through `pause_us`; nothing calls it yet.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "rtl8xxxu_decode.h"

/*
 * The chip's registers, as the caller reaches them: a vendor control
 * transfer (`rtl_reg_setup` says its setup stage) of `length` bytes,
 * RTL_REG_MAX at most, little-endian. Each answers 0, or anything less
 * for a transfer that failed - after which the bring-up stops and says
 * which stage it was in.
 */
struct rtl_bus {
    void *ctx;
    int  (*read)(void *ctx, uint16_t addr, uint8_t *buf, unsigned length);
    int  (*write)(void *ctx, uint16_t addr, const uint8_t *buf, unsigned length);
    /* A pause in a whole call (`rtl_dev_join` and the rest); never
     * called by a stepper, which turns its pauses into wake times. */
    void (*pause_us)(void *ctx, unsigned us);
    /* The time now, in microseconds, on any clock that only goes forward:
     * what a stepper measures its pauses and its step's length with.
     * NULL: the time each step is handed, which only makes pauses longer. */
    uint64_t (*now_us)(void *ctx);
};

/* Where a bring-up stopped, for the driver's line in the log. */
enum rtl_stage {
    RTL_STAGE_NONE = 0,
    RTL_STAGE_IDENTIFY,         /* REG_SYS_CFG: a test chip, or cut I */
    RTL_STAGE_EFUSE,            /* the log would not read, or is not the 8188E's */
    RTL_STAGE_POWER,            /* power never came ready (0x04 bit 17) */
    RTL_STAGE_QUEUES,
    RTL_STAGE_FIRMWARE,         /* the file, or a page that would not write */
    RTL_STAGE_FIRMWARE_CSUM,    /* the chip never reported the checksum */
    RTL_STAGE_FIRMWARE_START,   /* the firmware never said it was running */
    RTL_STAGE_MAC,
    RTL_STAGE_BASEBAND,
    RTL_STAGE_RADIO,
    RTL_STAGE_LLT,              /* a page table entry never took */
    RTL_STAGE_SETUP,            /* the rest of `rtl8xxxu_init_device` */
    RTL_STAGE_START,            /* `rtl8xxxu_start` and the interface */
    RTL_STAGE_RUNNING,          /* a call after the bring-up */
};

/* The stage's name, "efuse", "firmware checksum" ... */
const char *rtl_stage_name(enum rtl_stage stage);

struct rtl_dev {
    struct rtl_bus bus;
    struct rtl_chip_info info;
    struct rtl_queue_plan queues;
    struct rtl_efuse_8188e efuse;
    struct rtl_efuse_8192f efuse_f;    /* the 8192F's, in place of `efuse` */
    uint8_t  kfree[3];          /* the 8192F's TX gain trim per channel group */
    bool     has_kfree;         /* the efuse holds one */
    struct rtl_firmware fw;
    uint8_t  mac[6];            /* the efuse's: the station's address */
    uint8_t  chip_cut;          /* REG_SYS_CFG's chip version */
    bool     vendor_umc;        /* "UMC" rather than "TSMC" */
    bool     mac_was_powered;   /* `macpower`: the MAC ran before this */
    bool     cck_new_agc;       /* 0xA9C bit 17, for the receive RSSI */
    uint8_t  crystal_cap;       /* what the crystal is trimmed to now */
    uint32_t rcr;               /* REG_RCR as last written (`priv->regrcr`) */
    unsigned channel;           /* 0 until tuned */
    bool     joined;
    unsigned next_mbox;         /* the next H2C mailbox, 0 to 3 */
    uint32_t cam_used;          /* a bit a CAM slot */
    bool     io_failed;         /* a transfer failed: nothing after it runs */
    enum rtl_stage stage;       /* where it is, or where it stopped */
    unsigned long paused_us;    /* every pause asked for, for the log */
};

/* What the chip's receive descriptors are read with (`rtl_parse_rx`). */
void rtl_dev_rx_ctx(const struct rtl_dev *d, struct rtl_rx_ctx *out);

/*
 * **The bring-up and a tune, in steps.**
 *
 * The bring-up is some six thousand register transfers - the efuse read a
 * byte at a time, the firmware, four tables, the page table - with pauses
 * among them, and Linux writes it as one function that sleeps where the
 * chip needs time. Here it is still written that way, in Linux's order
 * (`probe` and `start` in `rtl8xxxu.c`), and run by a stepper that makes
 * it resumable without changing a line of that order:
 *
 *   - every transfer and pause the bring-up makes is an entry in a
 *     journal, a read's with the value the chip answered;
 *   - a step runs the bring-up again from its first line, answering every
 *     transfer already in the journal from it - nothing goes to the chip -
 *     until it reaches the first that is not; from there it sends for
 *     real, at most RTL_STEP_TRANSFERS of them and for at most
 *     RTL_STEP_US once it has sent one, journalling each;
 *   - a pause whose time has not come ends the step with that time, and
 *     the next step that arrives after it goes on past the pause. A pause
 *     is counted from the end of the transfer before it, so the
 *     microsecond pauses after a register write are nearly always over by
 *     the time they are reached, as a control transfer takes longer than
 *     they do.
 *
 * The code between transfers depends only on what the chip answered, so a
 * run that is answered the same takes the same path; each entry also
 * holds the transfer's register and length, and a run that asks for a
 * different one stops with RTL_ERR_REPLAY rather than going on wrong. What
 * it costs is the bring-up's arithmetic done again each step - a few
 * thousand table lookups, microseconds - against a state machine's worth
 * of Linux rewritten by hand, where an order changed by mistake would
 * look like a radio problem.
 *
 * The journal is the caller's: `rtl_stepper_begin` is handed one of `cap`
 * entries, and a bring-up that would need more stops with RTL_ERR_TOO_BIG.
 * The model in `tools/test_rtl8xxxu.c` says how many a bring-up takes.
 */
#define RTL_MORE            1       /* a step's answer: come back at the wake */
#define RTL_ERR_REPLAY     -8       /* a step asked for another transfer */
#define RTL_STEP_TRANSFERS  16u     /* at most, sent in one step */
#define RTL_STEP_US         4000u   /* and no more sent once this has passed */

struct rtl_journal {
    uint32_t tag;                   /* what it was: kind, length, register */
    uint32_t value;                 /* a read's answer, a pause's length */
};

enum rtl_task {
    RTL_TASK_BRINGUP = 1,           /* probe, then start if there is firmware */
    RTL_TASK_TUNE,                  /* `rtl_dev_tune` */
    RTL_TASK_JOIN,                  /* `rtl_dev_join` */
    RTL_TASK_LEAVE,                 /* `rtl_dev_leave` */
    RTL_TASK_KEY,                   /* `rtl_dev_set_key` */
};

struct rtl_stepper {
    struct rtl_dev    *dev;
    struct rtl_dev     before;      /* `dev` as it was when it began */
    struct rtl_bus     bus;         /* the real one */
    enum rtl_task      task;
    uint16_t           vendor, product;
    unsigned           out_eps;
    const uint8_t     *fw;          /* NULL: probe only */
    size_t             fw_bytes;
    unsigned           channel;
    uint8_t            addr[6];     /* JOIN: the BSSID; KEY: the address */
    uint16_t           aid;         /* JOIN */
    bool               pairwise;    /* KEY, and the rest of its arguments */
    unsigned           key_index;
    unsigned           cipher;
    unsigned           key_bytes;
    uint8_t            key[16];     /* wiped when the task ends */
    int                slot;        /* KEY: the CAM slot it took, or -1 */
    struct rtl_journal *journal;
    unsigned           cap;
    unsigned           done;        /* entries in the journal */
    unsigned           at;          /* entries met in this run */
    unsigned           sent;        /* transfers sent in this step */
    uint64_t           now;         /* the time the step was handed */
    uint64_t           step_began;
    uint64_t           mark;        /* when the last entry ended */
    uint64_t           pause_end;   /* the pause being waited out */
    bool               pausing;
    uint64_t           wake;        /* when to come back */
    bool               suspended;   /* this run stops sending */
    bool               diverged;
    bool               full;
    int                result;      /* RTL_MORE until it has ended */

    /* What it cost, for the log and the test. */
    unsigned           steps;
    unsigned           most_sent;   /* in any one step */
    unsigned long      replayed;    /* entries answered from the journal */
    uint64_t           waited_us;   /* time pauses were waited out */
};

/*
 * A bring-up begun: `rtl8xxxu_probe` - the chip named by its USB id,
 * identified (`rtl8188eu_identify_chip`), its endpoints counted
 * (`rtl8xxxu_parse_usb`'s bulk OUTs, as `out_eps`), its efuse read for the
 * MAC address and the transmit power - and then, with `fw` (linux-firmware's
 * `info.firmware`), `rtl8xxxu_init_device`, `rtl8xxxu_start`,
 * `rtl8xxxu_add_interface` for a station and the filter open for a scan.
 * With `fw` NULL it stops after the probe, and `rtl_stepper_firmware` goes
 * on from there. Nothing is sent until the first step.
 */
void rtl_stepper_begin(struct rtl_stepper *s, struct rtl_dev *d,
                       const struct rtl_bus *bus, uint16_t vendor,
                       uint16_t product, unsigned out_eps,
                       const uint8_t *fw, size_t fw_bytes,
                       struct rtl_journal *journal, unsigned cap,
                       uint64_t now_us);

/* A probe that ended RTL_OK, taken on to the start with the firmware. */
void rtl_stepper_firmware(struct rtl_stepper *s, const uint8_t *fw,
                          size_t fw_bytes);

/* A tune begun on a radio that is up: `rtl_dev_tune`, in steps. */
void rtl_stepper_tune(struct rtl_stepper *s, struct rtl_dev *d,
                      unsigned channel, struct rtl_journal *journal,
                      unsigned cap, uint64_t now_us);

/* Joining, leaving and a key, in steps: `rtl_dev_join`, `rtl_dev_leave`
 * and `rtl_dev_set_key` on a radio that is up. A key's slot is
 * `s->slot` once the task has ended RTL_OK; its bytes are copied in here
 * and wiped from the stepper when it ends, however it ends. */
void rtl_stepper_join(struct rtl_stepper *s, struct rtl_dev *d,
                      const uint8_t bssid[6], uint16_t aid,
                      struct rtl_journal *journal, unsigned cap, uint64_t now_us);
void rtl_stepper_leave(struct rtl_stepper *s, struct rtl_dev *d,
                       struct rtl_journal *journal, unsigned cap, uint64_t now_us);
void rtl_stepper_key(struct rtl_stepper *s, struct rtl_dev *d, bool pairwise,
                     unsigned key_index, const uint8_t addr[6], unsigned cipher,
                     const uint8_t *key, unsigned key_bytes,
                     struct rtl_journal *journal, unsigned cap, uint64_t now_us);

/*
 * One step at `now_us`: RTL_MORE with `*wake_us` the time to come back -
 * at once, for a step that ran out of transfers, or a pause's end - or
 * RTL_OK, or an error with `dev->stage` where it stopped. A step before
 * the wake sends nothing. After the end, the answer it ended with.
 */
int rtl_stepper_step(struct rtl_stepper *s, uint64_t now_us, uint64_t *wake_us);

/* `rtl8xxxu_config` for a 20 MHz channel: its transmit power, then the
 * radio tuned (`rtl8188f_set_tx_power`, `rtl8188eu_config_channel`), as
 * one whole call that pauses through `pause_us`. */
int rtl_dev_tune(struct rtl_dev *d, unsigned channel);

/*
 * Joined to an access point, as mac80211 tells a driver once associated
 * (`rtl8xxxu_bss_info_changed`: BSSID, then ASSOC): the BSSID set, beacons
 * from it awaited, the firmware told (`rtl8xxxu_gen2_report_connect`), and
 * the filter narrowed to the BSS (`rtl8xxxu_configure_filter` without
 * FIF_BCN_PRBRESP_PROMISC). `aid` is the association's id.
 */
int rtl_dev_join(struct rtl_dev *d, const uint8_t bssid[6], uint16_t aid);

/* Left it: the firmware told, the filter opened again, every key gone. */
int rtl_dev_leave(struct rtl_dev *d);

/*
 * A key into the chip (`rtl8xxxu_set_key`, SET_KEY): pairwise for the
 * access point `addr`, or a group key with `addr` the BSSID. `cipher` is
 * RTL_CIPHER_*, `key` 16 bytes of it (WEP's shorter key padded with
 * zeroes). Returns the slot it took, or an error.
 */
int rtl_dev_set_key(struct rtl_dev *d, bool pairwise, unsigned key_index,
                    const uint8_t addr[6], unsigned cipher,
                    const uint8_t *key, unsigned key_bytes);

/* Every key out of the chip (`rtl8xxxu_set_key`, DISABLE_KEY, each slot). */
int rtl_dev_clear_keys(struct rtl_dev *d);

/*
 * One 802.11 frame ready for a bulk OUT: the transmit descriptor and the
 * frame after it in `out`, which has `cap` bytes; the length in
 * `*bytes`, and the index of the OUT endpoint it goes down (of those
 * the probe counted) in `*endpoint`. A frame the chip should
 * encrypt says so in `opts->security`.
 */
int rtl_dev_frame_out(const struct rtl_dev *d, const uint8_t *frame, size_t frame_bytes,
                      const struct rtl_tx_opts *opts, uint8_t *out, size_t cap,
                      size_t *bytes, unsigned *endpoint);

/* `rtl8xxxu_stop` and `rtl8188eu_power_off`: the radio and the MAC off,
 * the firmware reset, so the next bring-up starts from cold. */
void rtl_dev_stop(struct rtl_dev *d);

#endif
