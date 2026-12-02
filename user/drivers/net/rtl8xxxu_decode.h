/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_RTL8XXXU_DECODE_H
#define KOSMOS_DRIVERS_NET_RTL8XXXU_DECODE_H

/*
 * What a Realtek USB Wi-Fi chip of the `rtl8xxxu` family says, and how it
 * is spoken to, for the driver Wi-Fi's W7 brings up (`docs/wifi.md`): which
 * chip a USB identifier names, its firmware file's header, the descriptor
 * in front of every frame sent, and the descriptor in front of every frame
 * or report received, several to a transfer.
 *
 * Two chips, because they are Diego's two dongles: the RTL8192FU, and the
 * RTL8188EUS in a TP-Link TL-WN725N. Others of the family are a row in the
 * table and a case in each function, when somebody has one.
 *
 * Its own file, with no hardware and no system calls in it, for the reason
 * `tg3_decode.c` and `usb_decode.c` have one: a receive descriptor is bytes
 * the chip wrote, a firmware file is bytes off a disk, and reading either
 * wrongly is a fault that looks like a radio problem. QEMU has no model of
 * these chips, so `tools/test_rtl8xxxu.c` holds all of this on the Mac
 * first, against bytes worked out by hand from Linux.
 *
 * **Where every number comes from.** Linux's `drivers/net/wireless/realtek/
 * rtl8xxxu/` - `core.c`, `8192f.c`, `8188e.c`, `rtl8xxxu.h` and `regs.h` -
 * at master 2f77c666 (September 2026), cited by file and function or macro
 * name. Realtek publishes no datasheet for either chip, so Linux is the
 * description there is; where this file departs from it, the comment says
 * so. The firmware headers are linux-firmware's `rtlwifi/` files as they
 * are on 2 December 2026.
 *
 * **Byte order.** Every descriptor is little-endian 32-bit words, read and
 * written here a byte at a time (`bytes.h`), so neither host's order
 * matters - Linux converts each word with `le32_to_cpu` and then reads C
 * bitfields laid out for a little-endian host, and the bit numbers below
 * are those bitfields' positions in the converted word.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* What every function here answers with: 0, or one of these. */
#define RTL_OK              0
#define RTL_ERR_SHORT      -1   /* fewer bytes than the thing needs */
#define RTL_ERR_CHIP       -2   /* not a chip this file knows */
#define RTL_ERR_SIGNATURE  -3   /* a firmware file for another chip */
#define RTL_ERR_TOO_BIG    -4   /* more than the field or the chip can hold */
#define RTL_ERR_FRAME      -5   /* a frame this driver does not send */
#define RTL_ERR_MALFORMED  -6   /* a length or offset that cannot be right */

/*----------------------------------------------------------------- the chip */

enum rtl_chip {
    RTL_CHIP_NONE = 0,          /* "not one of ours" */
    RTL_CHIP_8188E,             /* RTL8188EU, RTL8188EUS, RTL8188ETV */
    RTL_CHIP_8192F,             /* RTL8192FU */
};

/*
 * What a chip needs, from its `rtl8xxxu_fileops` (`rtl8188eu_fops` in
 * `8188e.c`, `rtl8192fu_fops` in `8192f.c`) and the macros those name.
 */
struct rtl_chip_info {
    enum rtl_chip chip;
    const char *name;           /* "8188EU", as `identify_chip` names it */
    const char *firmware;       /* linux-firmware's path, as `load_firmware` asks */
    uint16_t fw_signature;      /* the header's signature & 0xFFF0 */
    unsigned tx_desc_bytes;     /* sizeof txdesc32 (32) or txdesc40 (40) */
    unsigned rx_desc_bytes;     /* sizeof rxdesc16 or rxdesc24: both 24 */
    unsigned rx_align;          /* where the next packet of a transfer starts */
    unsigned page_bytes;        /* pbp_tx / pbp_rx: PBP_PAGE_SIZE_128 or _256 */
    unsigned tx_pages;          /* total_page_num */
    unsigned pages_hi, pages_lo, pages_norm;  /* page_num_hi, _lo, _norm */
    unsigned fw_block_bytes;    /* writeN_block_size: a firmware write's size */
    unsigned rf_paths;          /* rx_paths in `identify_chip`: 1 or 2 */
};

/*
 * The chip a USB vendor:product names, from `dev_table` in `core.c` - every
 * row whose `driver_info` is `rtl8188eu_fops` or `rtl8192fu_fops`. False,
 * with `out` set to RTL_CHIP_NONE's zeroes, for anything else. Every one of
 * those rows also asks for a vendor-specific interface (FFh/FFh/FFh); that
 * is the configuration's to check, `usb_decode.c`'s business, not this.
 */
bool rtl_chip_from_usb(uint16_t vendor, uint16_t product, struct rtl_chip_info *out);

/* The same, by chip; false for RTL_CHIP_NONE. */
bool rtl_chip_info(enum rtl_chip chip, struct rtl_chip_info *out);

/*------------------------------------------------------------ the firmware */

/* `struct rtl8xxxu_firmware_header`: 32 bytes, then the code. */
#define RTL_FW_HEADER_BYTES 32u
/* RTL_FW_PAGE_SIZE: the code goes to the chip 4 KB at a time... */
#define RTL_FW_PAGE_BYTES   4096u
/* ...and the page number is the low three bits of REG_MCU_FW_DL + 2
 * (`rtl8xxxu_download_firmware`: `val8 & 0xF8 | i`), so eight at most. */
#define RTL_FW_PAGES_MAX    8u

struct rtl_firmware {
    uint16_t signature;         /* whole, 0x88E1 or 0x92F1 as shipped */
    uint8_t  category, function;
    uint16_t version;           /* major_version */
    uint8_t  subversion;        /* minor_version */
    uint8_t  month, day, hour, minute;
    uint16_t ramcode_bytes;     /* ramcodesize, as the header says it */
    size_t   code_at;           /* RTL_FW_HEADER_BYTES: where the code starts */
    size_t   code_bytes;        /* the file less its header (`fw_size`) */
    unsigned pages;             /* how many RTL_FW_PAGE_BYTES pieces, the last short */
};

/*
 * Reads a firmware file's header (`rtl8xxxu_load_firmware`). Refuses a file
 * no longer than its header, one whose signature is not `chip`'s, and one
 * whose code needs more pages than the page field can number.
 *
 * Two departures from Linux, both stricter: Linux accepts any signature of
 * the family for any chip (a switch over nine of them), where this wants
 * the chip's own; and Linux does not check the page count, which on a file
 * past 32 KB would write a page number into REG_MCU_FW_DL's bit 3.
 */
int rtl_parse_firmware(enum rtl_chip chip, const uint8_t *file, size_t bytes,
                       struct rtl_firmware *out);

/*---------------------------------------------------------- sending a frame */

/* TXDESC_QUEUE_*: which queue a frame waits in, word 1 bits 8-12. */
#define RTL_QUEUE_BE        0x00u
#define RTL_QUEUE_BK        0x02u
#define RTL_QUEUE_VI        0x05u
#define RTL_QUEUE_VO        0x07u
#define RTL_QUEUE_BEACON    0x10u
#define RTL_QUEUE_HIGH      0x11u
#define RTL_QUEUE_MGNT      0x12u

/* DESC_RATE_*: the rate field's numbering. */
#define RTL_RATE_1M         0x00u
#define RTL_RATE_6M         0x04u
#define RTL_RATE_24M        0x08u
#define RTL_RATE_54M        0x0Bu
#define RTL_RATE_MCS0       0x0Cu

enum rtl_security {
    RTL_SEC_NONE = 0,
    RTL_SEC_RC4,                /* TXDESC_SEC_RC4: WEP and TKIP in the chip */
    RTL_SEC_AES,                /* TXDESC_SEC_AES: CCMP in the chip */
};

/*
 * What `rtl8xxxu_tx` learns from mac80211 besides the frame itself. The
 * frame's type, its first address and its sequence number come from the
 * frame, as Linux reads them from `hdr`.
 */
struct rtl_tx_opts {
    uint8_t ac_queue;           /* RTL_QUEUE_BE/BK/VI/VO, for data frames */
    uint8_t macid;              /* 8192F: the station's slot; 0 for the AP */
    uint8_t rate;               /* 8188E data: `ra->decision_rate` */
    uint8_t pt_stage;           /* 8188E data: `ra->pt_stage`, 0 to 7 */
    bool    short_preamble;
    bool    hw_seq;             /* 8192F: IEEE80211_TX_CTL_ASSIGN_SEQ */
    enum rtl_security security;
};

/*
 * Writes the transmit descriptor for one 802.11 frame of `frame_bytes`
 * bytes (no FCS; the chip adds it) into `out`, which has room for `cap`
 * bytes, and returns how many it wrote - 40 on an 8192F, 32 on an 8188E -
 * or an error. The frame follows the descriptor in the same bulk transfer.
 *
 * It is `rtl8xxxu_tx` with the chip's `fill_txdesc` (`_v2` for the 8192F,
 * `_v3` for the 8188E) and `rtl8xxxu_calc_tx_desc_csum`, less what this
 * driver does not do yet: aggregation (A-MPDU), RTS and CTS protection,
 * short GI and 40 MHz, each of which Linux turns on only for an HT station.
 *
 * `frame` needs its first 24 bytes, the header, whatever `frame_bytes`
 * says; a management frame or a data frame. Control frames are refused:
 * the chip makes its own.
 */
int rtl_build_tx_desc(enum rtl_chip chip, const uint8_t *frame, size_t frame_bytes,
                      const struct rtl_tx_opts *opts, uint8_t *out, size_t cap);

/* The checksum (`rtl8xxxu_calc_tx_desc_csum`): the 16-bit little-endian
 * words of the first 32 bytes XORed, with the field itself counted as 0. */
uint16_t rtl_tx_desc_csum(const uint8_t desc[32]);

/*-------------------------------------------------------- receiving a frame */

enum rtl_rx_kind {
    RTL_RX_FRAME = 0,           /* an 802.11 frame */
    RTL_RX_C2H,                 /* a report from the chip's processor */
};

/*
 * What the chip measured, for the RSSI: not in any descriptor, so the
 * driver reads it once and says it here. `chip_cut` is REG_SYS_CFG's
 * chip version (`identify_chip`); an 8188E from cut I on (8) has the other
 * LNA table. `cck_new_agc` is bit 17 of baseband register 0xA9C
 * (`rtl8xxxu_init_device`); an 8192F without it reports CCK power as an
 * LNA and VGA index pair.
 */
struct rtl_rx_ctx {
    enum rtl_chip chip;
    uint8_t chip_cut;
    bool    cck_new_agc;
};

struct rtl_rx {
    enum rtl_rx_kind kind;
    uint8_t  report;            /* rpt_sel: 1 to 3 on an 8188E, 1 on an 8192F */
    uint16_t length;            /* pktlen: the frame's bytes, without FCS */
    uint16_t drvinfo_bytes;     /* drvinfo_sz * 8: the PHY status */
    uint8_t  shift;             /* bytes between the PHY status and the frame */
    bool     crc_error;         /* crc32 */
    bool     icv_error;         /* icverr */
    bool     decrypted;         /* !swdec and security != 0: the chip did it */
    uint8_t  rate;              /* rxmcs, in DESC_RATE_* numbering */
    bool     ht;                /* an MCS rate */
    bool     bw40;
    uint32_t tsf_low;           /* tsfl: the chip's clock at the frame */
    bool     has_rssi;          /* phy_stats was set and readable */
    int      rssi;              /* dBm, as mac80211's `signal` */
    size_t   payload_at;        /* where the frame or report starts in the buffer */
    size_t   next_at;           /* where the next packet of the transfer would */
};

/*
 * Reads one receive descriptor at the start of `buf`, which has `bytes`
 * bytes, and what it describes: `rtl8xxxu_parse_rxdesc16` (8188E) or
 * `_rxdesc24` (8192F) for one packet, and the chip's `parse_phystats` for
 * the RSSI. Nothing past `bytes` is read: a descriptor, PHY status or
 * frame that runs past the end is RTL_ERR_SHORT, never half a frame.
 */
int rtl_parse_rx(const struct rtl_rx_ctx *ctx, const uint8_t *buf, size_t bytes,
                 struct rtl_rx *out);

/*
 * Where a walk over one bulk-in transfer has got to. Zeroed to begin.
 */
struct rtl_rx_walk {
    size_t   at;                /* where the next descriptor starts */
    unsigned left;              /* 8188E: packets the first descriptor promised */
    bool     started;
    bool     done;
};

/*
 * Walks the packets of one bulk-in transfer: each call reads the packet at
 * `walk->at` into `out` and moves on. Returns 1 for a packet, 0 when the
 * transfer is done, or an error - after which the rest of the transfer is
 * not to be trusted and is dropped, as Linux drops it.
 *
 * The next packet starts at the descriptor, PHY status, shift and frame
 * rounded up to `rx_align`: 8 on the 8192F, as `rtl8xxxu_parse_rxdesc24`
 * rounds, and 128 on the 8188E, as `rtl8xxxu_parse_rxdesc16` does - which
 * also stops at the packet count the first descriptor gives (`pkt_cnt`; 0
 * reads as 1). Either stops when fewer bytes are left than a descriptor.
 * Both chips' `init_aggregation` turn receive aggregation off in Linux, so
 * a transfer holds one packet there; the walk is Linux's all the same.
 */
int rtl_rx_next(const struct rtl_rx_ctx *ctx, const uint8_t *buf, size_t bytes,
                struct rtl_rx_walk *walk, struct rtl_rx *out);

#endif
