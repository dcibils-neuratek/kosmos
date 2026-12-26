/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_RTL8XXXU_DECODE_H
#define KOSMOS_DRIVERS_NET_RTL8XXXU_DECODE_H

/*
 * What a Realtek USB Wi-Fi chip of the `rtl8xxxu` family says, and how it
 * is spoken to, for the driver Wi-Fi's W7 brings up (`docs/wifi.md`): which
 * chip a USB identifier names, its firmware file's header, the descriptor
 * in front of every frame sent, and the descriptor in front of every frame
 * or report received, several to a transfer - and, for the bring-up in
 * `rtl8xxxu.c`, the arithmetic and data under it: the register requests,
 * the firmware cut into writes, the efuse's log made a map, the radio's
 * register words, the transmit power, the page table, the queues, the
 * key slots and the init tables.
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
    uint16_t fw_start;          /* REG_FW_START_ADDRESS, or _8192F's */
    uint16_t trxff_boundary;    /* trxff_boundary: REG_TRXFF_BNDY + 2 */
    unsigned last_llt_entry;    /* last_llt_entry; 0: the chip builds its own
                                 * (`rtl8xxxu_auto_llt_table`) */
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

/* A DESC_RATE_* below MCS0 in units of 100 kb/s. Returns 0 for the rest,
 * which a network never uses towards a station that joined without HT. */
unsigned rtl_rate_100kbps(uint8_t rate);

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
    bool    driver_rate;        /* 8192F data: send at `rate`, not the firmware's */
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

/*------------------------------------------------- CCMP, as this family wants it */

/*
 * **The chip encrypts and decrypts CCMP; the CCMP header is the driver's.**
 * `rtl8xxxu_set_key` sets IEEE80211_KEY_FLAG_GENERATE_IV on every key it
 * takes, so mac80211's `ccmp_encrypt_skb` (`net/mac80211/wpa.c`) puts the
 * eight-byte CCMP header after the 802.11 header in software, with the
 * next packet number, and leaves no room for the MIC: the chip, told
 * TXDESC_SEC_AES, encrypts the body and appends the MIC itself.
 * `ieee80211_tx_set_protected` sets the Protected bit.
 *
 * Coming in, a frame the chip decrypted (`rtl_rx.decrypted`) still has the
 * CCMP header after its 802.11 header and the eight-byte MIC at its end -
 * RCR_APPEND_MIC is set at start (`rtl8xxxu_init_device`), and Linux tells
 * mac80211 only RX_FLAG_DECRYPTED, so `ieee80211_crypto_ccmp_decrypt`
 * reads the packet number from the header and takes both off.
 */
#define RTL_CCMP_HDR        8u
#define RTL_CCMP_MIC        8u
#define RTL_PN_MAX          0xFFFFFFFFFFFFull   /* 48 bits */

/* An 802.11 data or management frame's header length, from its frame
 * control (`ieee80211_hdrlen`): 24, the fourth address when both DS bits
 * are set, QoS Control on a QoS data frame, HT Control when Order is set
 * on one. 0 for a control frame or one shorter than its header. */
unsigned rtl_80211_hdrlen(const uint8_t *frame, size_t bytes);

/*
 * The frame put into `out` with a CCMP header after its 802.11 header -
 * packet number `pn` (1 for the first; 0 and past 48 bits refused), key
 * id `key_index`, the ExtIV bit - and the Protected bit set: what goes
 * after a descriptor that says TXDESC_SEC_AES. Returns the bytes written,
 * `bytes` + 8, or an error.
 */
int rtl_ccmp_wrap(uint8_t *out, size_t room, const uint8_t *frame, size_t bytes,
                  uint64_t pn, unsigned key_index);

/*
 * A frame the chip decrypted, in place: its packet number and key id read
 * from the CCMP header, the 802.11 header moved up over it, the MIC off
 * its end and the Protected bit cleared. The frame then starts at
 * `frame + *start` and is `*out_bytes` long. RTL_ERR_FRAME for a frame
 * without the Protected bit or the ExtIV bit, RTL_ERR_SHORT for one too
 * short to hold a header, a CCMP header and a MIC.
 */
int rtl_ccmp_unwrap(uint8_t *frame, size_t bytes, size_t *start, size_t *out_bytes,
                    uint64_t *pn, unsigned *key_index);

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

/*------------------------------------------------- registers, over USB */

/*
 * Every register of the chip - the MAC's, the baseband's, the USB block's
 * at 0xFE00 - is read and written by a vendor control request on endpoint
 * 0 (`rtl8xxxu_read8` ... `rtl8xxxu_write32`, `rtl8xxxu_writeN`): request
 * 05h, the register's address in wValue, wIndex 0, the bytes little-endian
 * in the data stage. The radio's own registers are a level further down,
 * reached through baseband registers (`rtl_lssi_word`).
 */
#define RTL_USB_REQ         0x05u   /* REALTEK_USB_CMD_REQ */
#define RTL_USB_READ        0xC0u   /* device to host, vendor, device */
#define RTL_USB_WRITE       0x40u   /* host to device, vendor, device */
#define RTL_REG_MAX         254u    /* the longest one request carries here:
                                     * the largest writeN_block_size */

struct rtl_setup {
    uint8_t  request_type;
    uint8_t  request;
    uint16_t value;             /* the register */
    uint16_t index;             /* REALTEK_USB_CMD_IDX: 0 */
    uint16_t length;
};

/* The setup stage of a read or a write of `length` bytes at `addr`:
 * RTL_ERR_TOO_BIG past RTL_REG_MAX, RTL_ERR_SHORT for none. */
int rtl_reg_setup(bool write, uint16_t addr, unsigned length, struct rtl_setup *out);

/*------------------------------------------------ the firmware, sent */

/*
 * One control write of the download (`rtl8xxxu_download_firmware` and the
 * `rtl8xxxu_writeN` it calls): page `page` of the code is selected in the
 * low three bits of REG_MCU_FW_DL + 2 when `new_page` says so, then
 * `bytes` from `from` in the file go to `addr`, in the chip's
 * `fw_block_bytes` at most. A page is 4 KB at the chip's `fw_start`; the
 * last page is what is left.
 */
struct rtl_fw_block {
    unsigned page;
    bool     new_page;          /* the first write of its page */
    uint16_t addr;
    size_t   from;              /* an offset into the whole file */
    unsigned bytes;
};

/* The `n`th write, from 0; false past the last. */
bool rtl_fw_block(const struct rtl_chip_info *info, const struct rtl_firmware *fw,
                  unsigned n, struct rtl_fw_block *out);

/*----------------------------------------------------------- the efuse */

/*
 * The chip's one-time-programmable memory, which holds its MAC address,
 * its transmit power for each channel group and its crystal's trim. It is
 * read a byte at a time through REG_EFUSE_CTRL (`rtl8xxxu_read_efuse8`),
 * and what is read is not the map but a log of writes to it: a header
 * saying which 8-byte section and which of its four words follow, then
 * those words (`rtl8xxxu_read_efuse`). This turns that log into the map,
 * fed one byte at a time, so the driver reads only as far as the log goes.
 */
#define RTL_EFUSE_MAP_BYTES  512u   /* EFUSE_MAP_LEN */
#define RTL_EFUSE_PHYS_BYTES 512u   /* EFUSE_REAL_CONTENT_LEN_8723A: where a
                                     * header is no longer looked for */

struct rtl_efuse_walk {
    uint8_t  map[RTL_EFUSE_MAP_BYTES];   /* 0xFF where nothing was written */
    unsigned at;                /* the physical address to read next */
    unsigned state;
    unsigned offset;            /* the section, in 8-byte units */
    unsigned word;              /* 0 to 3, within the section */
    unsigned map_at;            /* where the next byte goes */
    uint8_t  mask;              /* a set bit is a word not present */
};

/* Ready to be fed from physical address 0. */
void rtl_efuse_begin(struct rtl_efuse_walk *w);

/* The byte read at `w->at`: 1 to be fed the next, 0 when the map is
 * whole, RTL_ERR_MALFORMED for a section past the map's end (Linux's
 * "efuse corrupt!"). */
int rtl_efuse_feed(struct rtl_efuse_walk *w, uint8_t byte);

/* What the 8188E's map says (`struct rtl8188eu_efuse`, `rtl8188eu_parse_efuse`). */
struct rtl_efuse_8188e {
    uint8_t mac[6];             /* mac_addr, 0xD7 */
    uint8_t cck_base[6];        /* tx_power_index_A.cck_base, 0x10 */
    uint8_t ht40_base[5];       /* tx_power_index_A.ht40_base, 0x16 */
    uint8_t channel_plan;       /* 0xB8 */
    uint8_t crystal_cap;        /* xtal_k & 0x3F, 0xB9 */
    uint8_t thermal_meter;      /* 0xBA */
};

/* RTL_ERR_SIGNATURE unless rtl_id is 0x8129. */
int rtl_efuse_parse_8188e(const uint8_t map[RTL_EFUSE_MAP_BYTES],
                          struct rtl_efuse_8188e *out);

/* What the 8192F's map says (`struct rtl8192fu_efuse`,
 * `rtl8192fu_parse_efuse`), per path where it has two. */
struct rtl_efuse_8192f {
    uint8_t mac[6];             /* mac_addr, 0x107 */
    uint8_t cck_base[2][6];
    uint8_t ht40_base[2][5];
    int8_t  ofdm_diff[2];       /* added to ht40_base for OFDM */
    int8_t  ht20_diff[2];       /* added to ht40_base for HT20 */
    uint8_t crystal_cap;        /* xtal_k & 0x3F, 0xB9 */
    uint8_t rfe_type;           /* rfe_option & 0x1F, 0xCA */
};

/* RTL_ERR_SIGNATURE unless rtl_id is 0x8129. */
int rtl_efuse_parse_8192f(const uint8_t map[RTL_EFUSE_MAP_BYTES],
                          struct rtl_efuse_8192f *out);

/*--------------------------------------------------- the radio's registers */

/*
 * The RF chip's 20-bit registers are written by one baseband write, the
 * register in bits 20-27 and the value in 0-19, to REG_FPGA0_XA_LSSI_PARM
 * (`rtl8xxxu_write_rfreg`), and read back through REG_FPGA0_XA_HSSI_PARM2
 * (`rtl8xxxu_read_rfreg`).
 */
uint32_t rtl_lssi_word(uint8_t reg, uint32_t value);

/* The two the radio is tuned by (`rtl8188eu_config_channel` at 20 MHz):
 * RF6052_REG_MODE_AG with its channel field replaced, then with its
 * bandwidth bits set to 20 MHz. */
uint32_t rtl_rf_channel(uint32_t mode_ag, unsigned channel);
uint32_t rtl_rf_bw20(uint32_t mode_ag);

/* The 2.4 GHz channels these chips tune to: 1 to 14. */
bool rtl_channel_valid(unsigned channel);

/* A table entry that is a pause rather than a register
 * (`rtl8xxxu_init_rf_regs`: 0xFE 50 ms ... 0xF9 1 us), in microseconds;
 * 0 for a register. */
unsigned rtl_rf_delay_us(uint8_t reg);

/*------------------------------------------------------- transmit power */

/* What `rtl8188f_set_tx_power`, which the 8188E uses, writes for a channel:
 * one power index for CCK, one for OFDM and one for HT, each the base the
 * efuse gives the channel's group. The 8188E's efuse carries no OFDM or
 * HT20 difference that Linux reads, so those two are the HT40 base. */
struct rtl_tx_power {
    uint8_t cck, ofdm, mcs;
};

int rtl_tx_power_8188e(const struct rtl_efuse_8188e *e, unsigned channel,
                       struct rtl_tx_power *out);

/* The same for one of the 8192F's two paths (`rtl8192f_set_tx_power`),
 * with each path's OFDM and HT20 difference added. */
int rtl_tx_power_8192f(const struct rtl_efuse_8192f *e, unsigned channel,
                       unsigned path, struct rtl_tx_power *out);

/*----------------------------------------------- the transmit page table */

/*
 * The chip's transmit buffer is a linked list of pages, written once at
 * start by REG_LLT_INIT (`rtl8xxxu_init_llt_table`): each of the
 * `tx_pages` points at the next, the last at 0xFF; the pages after it are
 * a ring of their own for receiving, the last pointing back at the first.
 */
unsigned rtl_llt_count(const struct rtl_chip_info *info);
bool rtl_llt_entry(const struct rtl_chip_info *info, unsigned n,
                   uint8_t *address, uint8_t *data);
uint32_t rtl_llt_word(uint8_t address, uint8_t data);   /* LLT_OP_WRITE | ... */

/*------------------------------------------------------------- queues */

/*
 * Which bulk OUT endpoint each queue's frames go down, and how the chip's
 * pages are shared between them, from how many OUT endpoints the
 * interface has: `rtl8xxxu_config_endpoints_no_sie`,
 * `rtl8xxxu_init_queue_reserved_page` and `rtl8xxxu_init_queue_priority`.
 */
struct rtl_queue_plan {
    unsigned tx_eps;            /* ep_tx_count: 1 to 3 */
    bool     high, normal, low; /* ep_tx_high_queue, _normal_, _low_ */
    uint32_t rqpn_npq;          /* REG_RQPN_NPQ */
    uint32_t rqpn;              /* REG_RQPN, RQPN_LOAD with it */
    uint32_t trxdma;            /* ORed into REG_TRXDMA_CTRL's low 3 bits */
    bool     trxdma_wide;       /* the 8192F's: written 32 bits wide */
    uint8_t  ep_vo, ep_vi, ep_be, ep_bk, ep_mgnt, ep_high;  /* out_ep[] index */
};

int rtl_queue_plan(const struct rtl_chip_info *info, unsigned out_eps,
                   struct rtl_queue_plan *out);

/* The index of the OUT endpoint a frame in `queue` (RTL_QUEUE_*) goes down. */
unsigned rtl_queue_endpoint(const struct rtl_queue_plan *p, unsigned queue);

/*----------------------------------------------------- keys in the chip */

/* The low nibble of the 00-0F-AC cipher suite, which is the CAM's cipher
 * field (`rtl8xxxu_cam_write`: "a bit of a hack"). */
#define RTL_CIPHER_WEP40    1u
#define RTL_CIPHER_TKIP     2u
#define RTL_CIPHER_CCMP     4u
#define RTL_CIPHER_WEP104   5u

#define RTL_CAM_SLOTS       32u     /* max_sec_cam_num */

/* One key, as the six REG_CAM_WRITE and REG_CAM_CMD pairs that put it in
 * slot `slot`, in Linux's order (the word with the valid bit last). */
struct rtl_cam_write {
    uint32_t data;              /* REG_CAM_WRITE */
    uint32_t cmd;               /* REG_CAM_CMD */
};

int rtl_cam_entry(unsigned slot, unsigned cipher, unsigned key_index, bool pairwise,
                  const uint8_t mac[6], const uint8_t key[16],
                  struct rtl_cam_write out[6]);

/*------------------------------------------------- the init tables */

struct rtl_reg8  { uint16_t reg; uint8_t  val; };
struct rtl_reg32 { uint16_t reg; uint32_t val; };
struct rtl_rfreg { uint8_t  reg; uint32_t val; };

/*
 * What a chip's MAC, baseband and radios are set to before anything else,
 * as Linux carries them in `8188e.c` and `8192f.c`, without their end
 * markers. `radio_b` is the second path's, on the 8192F only. False for a
 * chip with no tables here.
 */
struct rtl_tables {
    const struct rtl_reg8  *mac;     size_t mac_count;
    const struct rtl_reg32 *phy;     size_t phy_count;
    const struct rtl_reg32 *agc;     size_t agc_count;
    const struct rtl_rfreg *radio;   size_t radio_count;
    const struct rtl_rfreg *radio_b; size_t radio_b_count;
};

bool rtl_init_tables(enum rtl_chip chip, struct rtl_tables *out);

#endif
