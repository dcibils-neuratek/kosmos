/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Realtek's rtl8xxxu chips in bytes: the USB table, the firmware header,
 * the transmit descriptor and the receive one. `rtl8xxxu_decode.h` says
 * what and why; the names in the comments are Linux's, in the files that
 * header lists.
 */

#include <string.h>

#include "rtl8xxxu_decode.h"

#include "../../include/bytes.h"

/*----------------------------------------------------------------- the chip */

#define VENDOR_REALTEK  0x0BDAu     /* USB_VENDOR_ID_REALTEK, `core.c` */

static const struct rtl_chip_info CHIP_8188E = {
    .chip = RTL_CHIP_8188E,
    .name = "8188EU",
    .firmware = "rtlwifi/rtl8188eufw.bin",  /* rtl8188eu_load_firmware */
    .fw_signature = 0x88E0u,
    .tx_desc_bytes = 32,                    /* struct rtl8xxxu_txdesc32 */
    .rx_desc_bytes = 24,                    /* struct rtl8xxxu_rxdesc16: six words */
    .rx_align = 128,                        /* rtl8xxxu_parse_rxdesc16's roundup */
    .page_bytes = 128,                      /* PBP_PAGE_SIZE_128 */
    .tx_pages = 0xA9,                       /* TX_TOTAL_PAGE_NUM_8188E */
    .pages_hi = 0x29, .pages_lo = 0x1C, .pages_norm = 0x1C,
    .fw_block_bytes = 196,
    .rf_paths = 1,
    .fw_start = 0x1000,                     /* REG_FW_START_ADDRESS */
    .trxff_boundary = 0x25FF,               /* "9K for 8188e normal chip" */
    .last_llt_entry = 175,
};

static const struct rtl_chip_info CHIP_8192F = {
    .chip = RTL_CHIP_8192F,
    .name = "8192FU",
    .firmware = "rtlwifi/rtl8192fufw.bin",  /* rtl8192fu_load_firmware */
    .fw_signature = 0x92F0u,
    .tx_desc_bytes = 40,                    /* struct rtl8xxxu_txdesc40 */
    .rx_desc_bytes = 24,                    /* struct rtl8xxxu_rxdesc24: six words too */
    .rx_align = 8,                          /* rtl8xxxu_parse_rxdesc24's roundup */
    .page_bytes = 256,                      /* PBP_PAGE_SIZE_256 */
    .tx_pages = 0xF7,                       /* TX_TOTAL_PAGE_NUM_8192F */
    .pages_hi = 0x08, .pages_lo = 0x08, .pages_norm = 0x08,
    .fw_block_bytes = 254,
    .rf_paths = 2,
    .fw_start = 0x4000,                     /* REG_FW_START_ADDRESS_8192F */
    .trxff_boundary = 0x3F3F,
    .last_llt_entry = 0,                    /* rtl8xxxu_auto_llt_table */
};

/* `dev_table`'s rows for the two chips, in its order, with its comments. */
static const struct {
    uint16_t vendor, product;
    enum rtl_chip chip;
} USB_IDS[] = {
    { VENDOR_REALTEK, 0x8179, RTL_CHIP_8188E },  /* Realtek's own; the TL-WN725N v2 and v3 */
    { VENDOR_REALTEK, 0x0179, RTL_CHIP_8188E },  /* rtl8188etv */
    { 0x0DF6, 0x0076, RTL_CHIP_8188E },          /* Sitecom rtl8188eus */
    { 0x2001, 0x3311, RTL_CHIP_8188E },          /* D-Link USB-GO-N150 */
    { 0x2001, 0x330F, RTL_CHIP_8188E },          /* D-Link DWA-125 REV D1 */
    { 0x2001, 0x3310, RTL_CHIP_8188E },          /* D-Link DWA-123 REV D1 */
    { 0x2001, 0x331B, RTL_CHIP_8188E },          /* D-Link DWA-121 rev B1 */
    { 0x07B8, 0x8179, RTL_CHIP_8188E },          /* Abocom */
    { 0x056E, 0x4008, RTL_CHIP_8188E },          /* Elecom WDC-150SU2M */
    { 0x2357, 0x010C, RTL_CHIP_8188E },          /* TP-Link TL-WN722N v2 */
    { 0x2357, 0x0111, RTL_CHIP_8188E },          /* TP-Link TL-WN727N v5.21 */
    { 0x2C4E, 0x0102, RTL_CHIP_8188E },          /* MERCUSYS MW150US v2 */
    { 0x0B05, 0x18F0, RTL_CHIP_8188E },          /* ASUS USB-N10 Nano B1 */
    { 0x7392, 0xB811, RTL_CHIP_8188E },          /* Edimax EW-7811Un V2 */
    { VENDOR_REALTEK, 0xFFEF, RTL_CHIP_8188E },  /* Rosewill USB-N150 Nano */
    { VENDOR_REALTEK, 0xF192, RTL_CHIP_8192F },  /* Realtek's own RTL8192FU */
    { 0x0B05, 0x18F1, RTL_CHIP_8192F },          /* Asus USB-N13 rev C1 */
    { 0x7392, 0xB722, RTL_CHIP_8192F },          /* EDIMAX EW-7722UTn V3 */
    { VENDOR_REALTEK, 0x318B, RTL_CHIP_8192F },
    { 0x2357, 0x0135, RTL_CHIP_8192F },          /* TP-Link TL-WN823N V2 */
    { 0x2001, 0x3328, RTL_CHIP_8192F },          /* D-Link AN3U rev. A1 */
};

bool rtl_chip_info(enum rtl_chip chip, struct rtl_chip_info *out)
{
    switch (chip) {
    case RTL_CHIP_8188E: *out = CHIP_8188E; return true;
    case RTL_CHIP_8192F: *out = CHIP_8192F; return true;
    default:
        memset(out, 0, sizeof(*out));
        return false;
    }
}

bool rtl_chip_from_usb(uint16_t vendor, uint16_t product, struct rtl_chip_info *out)
{
    for (size_t i = 0; i < sizeof(USB_IDS) / sizeof(USB_IDS[0]); i++)
        if (USB_IDS[i].vendor == vendor && USB_IDS[i].product == product)
            return rtl_chip_info(USB_IDS[i].chip, out);
    return rtl_chip_info(RTL_CHIP_NONE, out);
}

/*------------------------------------------------------------ the firmware */

/*
 * `struct rtl8xxxu_firmware_header`, by offset: signature 0, category 2,
 * function 3, major_version 4, minor_version 6, reserved1 7, month 8,
 * date 9, hour 10, minute 11, ramcodesize 12, then reserved words to 32.
 */
int rtl_parse_firmware(enum rtl_chip chip, const uint8_t *file, size_t bytes,
                       struct rtl_firmware *out)
{
    struct rtl_chip_info info;

    memset(out, 0, sizeof(*out));
    if (!rtl_chip_info(chip, &info))
        return RTL_ERR_CHIP;
    /* Linux's `fw_size` is the file less the header, unchecked; a file of
     * a header and nothing else has no code to send, so it is short too. */
    if (bytes <= RTL_FW_HEADER_BYTES)
        return RTL_ERR_SHORT;

    out->signature = get_le16(file);
    out->category = file[2];
    out->function = file[3];
    out->version = get_le16(file + 4);
    out->subversion = file[6];
    out->month = file[8];
    out->day = file[9];
    out->hour = file[10];
    out->minute = file[11];
    out->ramcode_bytes = get_le16(file + 12);
    out->code_at = RTL_FW_HEADER_BYTES;
    out->code_bytes = bytes - RTL_FW_HEADER_BYTES;
    out->pages = (unsigned)((out->code_bytes + RTL_FW_PAGE_BYTES - 1) / RTL_FW_PAGE_BYTES);

    /* `signature & 0xfff0`: the low nibble is the cut the firmware was
     * built for, and Linux ignores it. */
    if ((out->signature & 0xFFF0u) != info.fw_signature)
        return RTL_ERR_SIGNATURE;
    if (out->pages > RTL_FW_PAGES_MAX)
        return RTL_ERR_TOO_BIG;
    return RTL_OK;
}

/*---------------------------------------------------------- sending a frame */

/*
 * The descriptor's bits, from `rtl8xxxu.h`. Byte 3 is `txdw0`, the top
 * byte of the first word; the rest are whole words at 4, 8, ... 36, with
 * the checksum and `txdw7` sharing the word at 28.
 */
#define TXDESC_BROADMULTICAST       0x01u   /* txdw0 */
#define TXDESC_LAST_SEGMENT         0x04u
#define TXDESC_FIRST_SEGMENT        0x08u
#define TXDESC_OWN                  0x80u

#define TXDESC_QUEUE_SHIFT          8       /* word 1 */
#define TXDESC_SEC_RC4              0x00400000u
#define TXDESC_SEC_AES              0x00C00000u

#define TXDESC40_AGG_BREAK          (1u << 16)  /* word 2, both chips */
#define TXDESC_ANTENNA_SELECT_A     (1u << 24)
#define TXDESC_ANTENNA_SELECT_B     (1u << 25)

#define TXDESC40_USE_DRIVER_RATE    (1u << 8)   /* word 3 */
#define TXDESC32_SEQ_SHIFT          16

#define TXDESC32_QOS                (1u << 6)   /* word 4 */
#define TXDESC32_USE_DRIVER_RATE    (1u << 8)
#define TXDESC32_PT_STAGE_SHIFT     15          /* GENMASK(17, 15) */
#define TXDESC32_SHORT_PREAMBLE     (1u << 24)
#define TXDESC40_DATA_RATE_FB_SHIFT 8
#define TXDESC40_RETRY_LIMIT_ENABLE (1u << 17)
#define TXDESC40_RETRY_LIMIT_SHIFT  18

#define TXDESC40_SHORT_PREAMBLE     (1u << 4)   /* word 5 */
#define TXDESC32_RETRY_LIMIT_ENABLE (1u << 17)
#define TXDESC32_RETRY_LIMIT_SHIFT  18

#define TXDESC_ANTENNA_SELECT_C     (1u << 29)  /* word 7, as a whole word */

#define TXDESC40_HW_SEQ_ENABLE      (1u << 15)  /* word 8 */
#define TXDESC40_SEQ_SHIFT          12          /* word 9 */

/* A management frame's retries, the same on both: `6 << RETRY_LIMIT_SHIFT`. */
#define MGMT_RETRIES                6u

static void or_le32(uint8_t *p, uint32_t v)
{
    put_le32(p, get_le32(p) | v);
}

uint16_t rtl_tx_desc_csum(const uint8_t desc[32])
{
    uint16_t sum = 0;

    for (unsigned i = 0; i < 32; i += 2)
        if (i != 28)
            sum ^= get_le16(desc + i);
    return sum;
}

int rtl_build_tx_desc(enum rtl_chip chip, const uint8_t *frame, size_t frame_bytes,
                      const struct rtl_tx_opts *opts, uint8_t *out, size_t cap)
{
    struct rtl_chip_info info;

    if (!rtl_chip_info(chip, &info))
        return RTL_ERR_CHIP;
    if (cap < info.tx_desc_bytes)
        return RTL_ERR_SHORT;
    if (frame_bytes < 24)
        return RTL_ERR_SHORT;
    /* `rtl8xxxu_tx`: "Trying to send over-sized skb" - pkt_size is 16 bits
     * and the descriptor goes in the same transfer. */
    if (frame_bytes > 65535u - info.tx_desc_bytes)
        return RTL_ERR_TOO_BIG;

    /* The frame control field (IEEE 802.11-2020 9.2.4.1): type in bits
     * 2-3 of the first byte, subtype in 4-7, To DS in bit 0 of the second. */
    unsigned type = (frame[0] >> 2) & 3u;
    unsigned subtype = frame[0] >> 4;
    bool mgmt = type == 0;
    bool data = type == 2;
    bool qos = data && (subtype & 8u);           /* ieee80211_is_data_qos */
    if (!mgmt && !data)
        return RTL_ERR_FRAME;

    /* `ieee80211_get_DA`: the third address when To DS, else the first. */
    const uint8_t *da = (frame[1] & 0x01u) ? frame + 16 : frame + 4;
    bool bmc = da[0] & 0x01u;                    /* multicast, broadcast too */
    uint16_t seq = (uint16_t)(get_le16(frame + 22) >> 4);  /* IEEE80211_SEQ_TO_SN */

    /* `rtl8xxxu_queue_select`. */
    uint32_t queue;
    if (mgmt && subtype == 8)
        queue = RTL_QUEUE_BEACON;
    else if (mgmt)
        queue = RTL_QUEUE_MGNT;
    else
        queue = opts->ac_queue;

    memset(out, 0, info.tx_desc_bytes);
    put_le16(out, (uint16_t)frame_bytes);        /* pkt_size */
    out[2] = (uint8_t)info.tx_desc_bytes;        /* pkt_offset */
    /* "These bits mean different things to the RTL8192F." */
    if (chip != RTL_CHIP_8192F)
        out[3] = TXDESC_OWN | TXDESC_FIRST_SEGMENT | TXDESC_LAST_SEGMENT;
    if (bmc)
        out[3] |= TXDESC_BROADMULTICAST;

    put_le32(out + 4, queue << TXDESC_QUEUE_SHIFT);
    if (opts->security == RTL_SEC_RC4)
        or_le32(out + 4, TXDESC_SEC_RC4);
    else if (opts->security == RTL_SEC_AES)
        or_le32(out + 4, TXDESC_SEC_AES);

    /* Aggregation is never on here, so every frame breaks it, both chips. */
    or_le32(out + 8, TXDESC40_AGG_BREAK);

    if (chip == RTL_CHIP_8192F) {
        /* rtl8xxxu_fill_txdesc_v2. `rate` is 0 there for every frame: a
         * data frame leaves it to the firmware's rate adaptation, with
         * fallback up to 0x1F, and a management frame goes at 1 Mb/s. */
        or_le32(out + 4, opts->macid);           /* TXDESC40_MACID_SHIFT 0 */
        if (data)
            put_le32(out + 16, 0x1Fu << TXDESC40_DATA_RATE_FB_SHIFT);
        put_le32(out + 36, (uint32_t)seq << TXDESC40_SEQ_SHIFT);
        /* Before the join the firmware has no rates for the access point,
         * so the handshake's frames go at a rate the driver chose. */
        if (data && opts->driver_rate) {
            put_le32(out + 16, opts->rate);
            or_le32(out + 12, TXDESC40_USE_DRIVER_RATE);
            or_le32(out + 16, MGMT_RETRIES << TXDESC40_RETRY_LIMIT_SHIFT);
            or_le32(out + 16, TXDESC40_RETRY_LIMIT_ENABLE);
        }
        if (mgmt) {
            put_le32(out + 16, RTL_RATE_1M);
            or_le32(out + 12, TXDESC40_USE_DRIVER_RATE);
            or_le32(out + 16, MGMT_RETRIES << TXDESC40_RETRY_LIMIT_SHIFT);
            or_le32(out + 16, TXDESC40_RETRY_LIMIT_ENABLE);
        }
        if (opts->hw_seq)
            or_le32(out + 32, TXDESC40_HW_SEQ_ENABLE);
        if (opts->short_preamble)
            or_le32(out + 20, TXDESC40_SHORT_PREAMBLE);
    } else {
        /* rtl8xxxu_fill_txdesc_v3: the 8188E has its rate adaptation in
         * the driver (`rtl8188e_ra_info`), so a data frame carries the
         * rate it decided, with the data and RTS fallback limit. */
        if (data) {
            put_le32(out + 20, opts->rate);
            or_le32(out + 16, TXDESC32_USE_DRIVER_RATE);
            or_le32(out + 16, ((uint32_t)opts->pt_stage & 7u) << TXDESC32_PT_STAGE_SHIFT);
            or_le32(out + 20, 0x0001FF00u);
        }
        put_le32(out + 12, (uint32_t)seq << TXDESC32_SEQ_SHIFT);
        if (mgmt) {
            put_le32(out + 20, RTL_RATE_1M);
            or_le32(out + 16, TXDESC32_USE_DRIVER_RATE);
            or_le32(out + 20, MGMT_RETRIES << TXDESC32_RETRY_LIMIT_SHIFT);
            or_le32(out + 20, TXDESC32_RETRY_LIMIT_ENABLE);
        }
        if (qos)
            or_le32(out + 16, TXDESC32_QOS);
        if (opts->short_preamble)
            or_le32(out + 16, TXDESC32_SHORT_PREAMBLE);
        or_le32(out + 8, TXDESC_ANTENNA_SELECT_A | TXDESC_ANTENNA_SELECT_B);
        /* `txdw7 |= cpu_to_le16(TXDESC_ANTENNA_SELECT_C >> 16)`: txdw7 is
         * the top half of the word at 28. */
        put_le16(out + 30, (uint16_t)(get_le16(out + 30) | (TXDESC_ANTENNA_SELECT_C >> 16)));
    }

    /* `rtl8xxxu_calc_tx_desc_csum`, over the first 32 bytes on both; and
     * "avoid zero checksum make tx hang": the 8192F wants it inverted. */
    uint16_t sum = rtl_tx_desc_csum(out);
    if (chip == RTL_CHIP_8192F)
        sum = (uint16_t)~sum;
    put_le16(out + 28, sum);
    return (int)info.tx_desc_bytes;
}

/*------------------------------------------------- CCMP, as this family wants it */

unsigned rtl_80211_hdrlen(const uint8_t *frame, size_t bytes)
{
    unsigned type, subtype, n = 24;

    if (bytes < 24)
        return 0;
    type = (frame[0] >> 2) & 3u;
    subtype = frame[0] >> 4;
    if (type == 1 || type == 3)
        return 0;
    if (type == 2) {
        if ((frame[1] & 0x03u) == 0x03u)        /* To DS and From DS: addr4 */
            n += 6;
        if (subtype & 8u) {                     /* ieee80211_is_data_qos */
            n += 2;
            if (frame[1] & 0x80u)               /* Order: HT Control */
                n += 4;
        }
    } else if (frame[1] & 0x80u) {
        n += 4;                                 /* a management frame's +HTC */
    }
    return bytes < n ? 0 : n;
}

int rtl_ccmp_wrap(uint8_t *out, size_t room, const uint8_t *frame, size_t bytes,
                  uint64_t pn, unsigned key_index)
{
    unsigned hdr = rtl_80211_hdrlen(frame, bytes);
    uint8_t *iv;

    if (hdr == 0)
        return RTL_ERR_SHORT;
    if (pn == 0 || pn > RTL_PN_MAX || key_index > 3)
        return RTL_ERR_MALFORMED;
    if (room < bytes + RTL_CCMP_HDR)
        return RTL_ERR_TOO_BIG;

    memcpy(out, frame, hdr);
    out[1] |= 0x40u;                            /* Protected */
    /* ccmp_pn2hdr: PN0 PN1, a reserved byte, the key id with ExtIV, then
     * PN2 to PN5 - the least significant first (802.11-2020 12.5.3.2). */
    iv = out + hdr;
    iv[0] = (uint8_t)pn;
    iv[1] = (uint8_t)(pn >> 8);
    iv[2] = 0;
    iv[3] = (uint8_t)(0x20u | key_index << 6);
    iv[4] = (uint8_t)(pn >> 16);
    iv[5] = (uint8_t)(pn >> 24);
    iv[6] = (uint8_t)(pn >> 32);
    iv[7] = (uint8_t)(pn >> 40);
    memcpy(out + hdr + RTL_CCMP_HDR, frame + hdr, bytes - hdr);
    return (int)(bytes + RTL_CCMP_HDR);
}

int rtl_ccmp_unwrap(uint8_t *frame, size_t bytes, size_t *start, size_t *out_bytes,
                    uint64_t *pn, unsigned *key_index)
{
    unsigned hdr = rtl_80211_hdrlen(frame, bytes);
    const uint8_t *iv;

    *start = 0;
    *out_bytes = 0;
    if (hdr == 0 || bytes < hdr + RTL_CCMP_HDR + RTL_CCMP_MIC)
        return RTL_ERR_SHORT;
    if (!(frame[1] & 0x40u))
        return RTL_ERR_FRAME;
    iv = frame + hdr;
    if (!(iv[3] & 0x20u))                       /* ExtIV: CCMP always sets it */
        return RTL_ERR_FRAME;

    /* ccmp_hdr2pn */
    *pn = (uint64_t)iv[0] | (uint64_t)iv[1] << 8 | (uint64_t)iv[4] << 16
          | (uint64_t)iv[5] << 24 | (uint64_t)iv[6] << 32 | (uint64_t)iv[7] << 40;
    *key_index = iv[3] >> 6;

    frame[1] &= (uint8_t)~0x40u;
    memmove(frame + RTL_CCMP_HDR, frame, hdr);
    *start = RTL_CCMP_HDR;
    *out_bytes = bytes - RTL_CCMP_HDR - RTL_CCMP_MIC;
    return RTL_OK;
}

/*-------------------------------------------------------- receiving a frame */

/*
 * Word 0, the same on both descriptors (`rtl8xxxu_rxdesc16` and `_24`):
 * pktlen 0-13, crc32 14, icverr 15, drvinfo_sz 16-19, security 20-22,
 * qos 23, shift 24-25, phy_stats 26, swdec 27.
 */
#define RX_PKTLEN(w)    ((w) & 0x3FFFu)
#define RX_CRC32        (1u << 14)
#define RX_ICVERR       (1u << 15)
#define RX_DRVINFO(w)   (((w) >> 16) & 0xFu)
#define RX_SECURITY(w)  (((w) >> 20) & 0x7u)
#define RX_SHIFT(w)     (((w) >> 24) & 0x3u)
#define RX_PHY_STATS    (1u << 26)
#define RX_SWDEC        (1u << 27)

/*
 * The 8188E's PHY status, `struct rtl8723au_phy_stats`: byte 4 is
 * `cck_sig_qual_ofdm_pwdb_all`, byte 5 `cck_agc_rpt_ofdm_cfosho_a`.
 * `rtl8723au_rx_parse_phystats` and `rtl8188e_cck_rssi`.
 */
static bool rssi_8188e(const struct rtl_rx_ctx *ctx, const uint8_t *phy, size_t phy_bytes,
                       uint8_t rate, int *rssi)
{
    /* "only use lna 0/1/2/3/7" (SMIC, cut I on), "only use lna 3/7" (TSMC) */
    static const int8_t LNA_GAIN_0[8] = { 17, -1, -13, -29, -32, -35, -38, -41 };
    static const int8_t LNA_GAIN_1[8] = { 29, 20, 12, 3, -6, -15, -24, -33 };

    if (phy_bytes < 6)
        return false;
    if (rate < RTL_RATE_6M) {
        uint8_t agc = phy[5];
        unsigned lna = (agc >> 5) & 7u;          /* CCK_AGC_RPT_LNA_IDX_MASK */
        unsigned vga = agc & 0x1Fu;              /* CCK_AGC_RPT_VGA_IDX_MASK */
        int gain = ctx->chip_cut >= 8 ? LNA_GAIN_0[lna] : LNA_GAIN_1[lna];
        /* Linux keeps this in an s8; the smallest it can be is
         * -41 - 62 = -103, so nothing is lost by not wrapping. */
        *rssi = gain - 2 * (int)vga;
    } else {
        *rssi = (phy[4] >> 1) - 110;
    }
    return true;
}

/*
 * The 8192F's, `jaguar2_rx_parse_phystats`: byte 0 says which of three
 * layouts follows. Page 0 is CCK (`struct jaguar2_phy_stats_type0`: pwdb
 * at 1, vga in bits 0-4 of byte 13, lna_l in 5-7, lna_h in bit 7 of
 * byte 14); pages 1 and 2 are OFDM, with a pwdb per path from byte 1.
 */
static bool rssi_8192f(const struct rtl_rx_ctx *ctx, const uint8_t *phy, size_t phy_bytes,
                       int *rssi)
{
    if (phy_bytes < 1)
        return false;
    switch (phy[0]) {
    case 0:
        if (ctx->cck_new_agc) {
            if (phy_bytes < 2)
                return false;
            *rssi = phy[1] - 110;
            return true;
        }
        if (phy_bytes < 15)
            return false;
        /* rtl8192f_cck_rssi */
        {
            unsigned vga = phy[13] & 0x1Fu;
            unsigned lna = (unsigned)((phy[14] >> 7) << 3) | (phy[13] >> 5);
            switch (lna) {
            case 7: *rssi = -44 - 2 * (int)vga; break;
            case 5: *rssi = -28 - 2 * (int)vga; break;
            case 3: *rssi = -10 - 2 * (int)vga; break;
            case 0: *rssi = 14 - 2 * (int)vga; break;
            default: *rssi = 0; break;
            }
        }
        return true;
    case 1:
    case 2: {
        /* jaguar2_rx_parse_phystats_type1 and _type2: the strongest of
         * the chip's receive paths. */
        unsigned paths = 2;                      /* rtl8192fu_identify_chip's rx_paths */
        if (phy_bytes < 1 + paths)
            return false;
        uint8_t best = 0;
        for (unsigned i = 0; i < paths; i++)
            if (phy[1 + i] > best)
                best = phy[1 + i];
        *rssi = best - 110;
        return true;
    }
    default:
        /* Linux returns without setting a signal. */
        return false;
    }
}

int rtl_parse_rx(const struct rtl_rx_ctx *ctx, const uint8_t *buf, size_t bytes,
                 struct rtl_rx *out)
{
    struct rtl_chip_info info;

    memset(out, 0, sizeof(*out));
    if (!rtl_chip_info(ctx->chip, &info))
        return RTL_ERR_CHIP;
    if (bytes < info.rx_desc_bytes)
        return RTL_ERR_SHORT;

    uint32_t w0 = get_le32(buf);
    uint32_t w2 = get_le32(buf + 8);
    uint32_t w3 = get_le32(buf + 12);
    uint32_t w4 = get_le32(buf + 16);

    out->length = (uint16_t)RX_PKTLEN(w0);
    out->drvinfo_bytes = (uint16_t)(RX_DRVINFO(w0) * 8u);
    out->shift = (uint8_t)RX_SHIFT(w0);
    out->crc_error = (w0 & RX_CRC32) != 0;
    out->icv_error = (w0 & RX_ICVERR) != 0;
    out->decrypted = !(w0 & RX_SWDEC) && RX_SECURITY(w0) != 0;
    out->tsf_low = get_le32(buf + 20);

    if (ctx->chip == RTL_CHIP_8188E) {
        /* rxdesc16: rxmcs 0-5, rxht 6, bw 9 and rpt_sel 14-15 of word 3. */
        out->rate = (uint8_t)(w3 & 0x3Fu);
        out->ht = (w3 >> 6) & 1u;
        out->bw40 = (w3 >> 9) & 1u;
        out->report = (uint8_t)((w3 >> 14) & 3u);
    } else {
        /* rxdesc24: rxmcs 0-6 of word 3, bw 4-5 of word 4, rpt_sel bit 28
         * of word 2; HT is a rate from MCS0 up. */
        out->rate = (uint8_t)(w3 & 0x7Fu);
        out->ht = out->rate >= RTL_RATE_MCS0;
        out->bw40 = ((w4 >> 4) & 3u) != 0;
        out->report = (uint8_t)((w2 >> 28) & 1u);
    }
    out->kind = out->report ? RTL_RX_C2H : RTL_RX_FRAME;

    size_t phy_at = info.rx_desc_bytes;
    size_t frame_at = phy_at + out->drvinfo_bytes + out->shift;
    /* `pkt_offset`: the packet's end, rounded to where the next begins. */
    size_t end = frame_at + out->length;
    out->next_at = (end + info.rx_align - 1) / info.rx_align * info.rx_align;

    /* An 8188E's report starts straight after the descriptor
     * (`rtl8xxxu_parse_rxdesc16` pulls only that before queueing it for
     * `rtl8188e_c2hcmd_callback`); everything else after the shift. */
    if (out->kind == RTL_RX_C2H && ctx->chip == RTL_CHIP_8188E)
        out->payload_at = phy_at;
    else
        out->payload_at = frame_at;

    /* For a frame this covers the PHY status and the shift as well, which
     * are before it; an 8188E's report is read from the descriptor on. */
    if (out->payload_at + out->length > bytes)
        return RTL_ERR_SHORT;

    if (out->kind == RTL_RX_FRAME && (w0 & RX_PHY_STATS)) {
        const uint8_t *phy = buf + phy_at;
        size_t phy_bytes = out->drvinfo_bytes;
        if (ctx->chip == RTL_CHIP_8188E)
            out->has_rssi = rssi_8188e(ctx, phy, phy_bytes, out->rate, &out->rssi);
        else
            out->has_rssi = rssi_8192f(ctx, phy, phy_bytes, &out->rssi);
    }
    return RTL_OK;
}

unsigned rtl_rate_100kbps(uint8_t rate)
{
    static const uint16_t speed[RTL_RATE_MCS0] = {
        10, 20, 55, 110, 60, 90, 120, 180, 240, 360, 480, 540,
    };

    return rate < RTL_RATE_MCS0 ? speed[rate] : 0u;
}

int rtl_rx_next(const struct rtl_rx_ctx *ctx, const uint8_t *buf, size_t bytes,
                struct rtl_rx_walk *walk, struct rtl_rx *out)
{
    struct rtl_chip_info info;

    memset(out, 0, sizeof(*out));
    if (!rtl_chip_info(ctx->chip, &info))
        return RTL_ERR_CHIP;
    if (walk->done)
        return 0;
    /* A transfer shorter than one descriptor is RX_TYPE_ERROR; what is
     * left after a packet and shorter than one is the end. */
    if (walk->at > bytes || bytes - walk->at < info.rx_desc_bytes) {
        walk->done = true;
        return walk->started ? 0 : RTL_ERR_SHORT;
    }

    int err = rtl_parse_rx(ctx, buf + walk->at, bytes - walk->at, out);
    if (err) {
        walk->done = true;
        return err;
    }
    out->payload_at += walk->at;
    out->next_at += walk->at;

    if (ctx->chip == RTL_CHIP_8188E) {
        /* "Only read pkt_cnt from the header if we're parsing the first
         * packet": bits 16-23 of word 2. */
        if (!walk->started) {
            walk->left = (get_le32(buf + walk->at + 8) >> 16) & 0xFFu;
            if (walk->left == 0)
                walk->left = 1;
        }
        if (--walk->left == 0)
            walk->done = true;
    }
    walk->started = true;
    walk->at = out->next_at;
    return 1;
}

/*------------------------------------------------- registers, over USB */

int rtl_reg_setup(bool write, uint16_t addr, unsigned length, struct rtl_setup *out)
{
    memset(out, 0, sizeof(*out));
    if (length == 0)
        return RTL_ERR_SHORT;
    if (length > RTL_REG_MAX)
        return RTL_ERR_TOO_BIG;
    out->request_type = write ? RTL_USB_WRITE : RTL_USB_READ;
    out->request = RTL_USB_REQ;
    out->value = addr;
    out->index = 0;
    out->length = (uint16_t)length;
    return RTL_OK;
}

/*------------------------------------------------ the firmware, sent */

/*
 * Linux sends `fw_size / RTL_FW_PAGE_SIZE` whole pages and then the
 * remainder as a page of its own, each through `rtl8xxxu_writeN`, which
 * cuts it into `writeN_block_size` pieces and a shorter last one. Counted
 * out here rather than looped, so the driver and the test walk the same
 * list.
 */
bool rtl_fw_block(const struct rtl_chip_info *info, const struct rtl_firmware *fw,
                  unsigned n, struct rtl_fw_block *out)
{
    memset(out, 0, sizeof(*out));
    if (info->fw_block_bytes == 0)
        return false;

    for (unsigned page = 0; page < fw->pages; page++) {
        size_t at = (size_t)page * RTL_FW_PAGE_BYTES;
        size_t page_bytes = fw->code_bytes - at;
        if (page_bytes > RTL_FW_PAGE_BYTES)
            page_bytes = RTL_FW_PAGE_BYTES;
        unsigned blocks = (unsigned)((page_bytes + info->fw_block_bytes - 1)
                                     / info->fw_block_bytes);
        if (n < blocks) {
            size_t within = (size_t)n * info->fw_block_bytes;
            out->page = page;
            out->new_page = n == 0;
            out->addr = (uint16_t)(info->fw_start + within);
            out->from = fw->code_at + at + within;
            out->bytes = (unsigned)(page_bytes - within < info->fw_block_bytes
                                    ? page_bytes - within : info->fw_block_bytes);
            return true;
        }
        n -= blocks;
    }
    return false;
}

/*----------------------------------------------------------- the efuse */

enum { EF_HEADER = 0, EF_EXT, EF_LOW, EF_HIGH, EF_DONE };

void rtl_efuse_begin(struct rtl_efuse_walk *w)
{
    memset(w, 0, sizeof(*w));
    memset(w->map, 0xFF, sizeof(w->map));    /* "Default value is 0xff" */
    w->state = EF_HEADER;
}

/* Past the words the mask leaves out; to the next header after the last. */
static int efuse_next_word(struct rtl_efuse_walk *w)
{
    while (w->word < 4 && (w->mask & (1u << w->word))) {
        w->map_at += 2;
        w->word++;
    }
    if (w->word < 4) {
        w->state = EF_LOW;
        return 1;
    }
    /* `while (efuse_addr < EFUSE_REAL_CONTENT_LEN_8723A)` */
    if (w->at >= RTL_EFUSE_PHYS_BYTES) {
        w->state = EF_DONE;
        return 0;
    }
    w->state = EF_HEADER;
    return 1;
}

static int efuse_section(struct rtl_efuse_walk *w, unsigned offset, uint8_t mask)
{
    w->offset = offset;
    w->mask = mask;
    w->word = 0;
    w->map_at = offset * 8;
    return efuse_next_word(w);
}

int rtl_efuse_feed(struct rtl_efuse_walk *w, uint8_t byte)
{
    w->at++;
    switch (w->state) {
    case EF_HEADER:
        if (byte == 0xFF) {                       /* the log's end */
            w->state = EF_DONE;
            return 0;
        }
        if ((byte & 0x1Fu) == 0x0Fu) {            /* an extended header */
            w->offset = (byte & 0xE0u) >> 5;
            w->state = EF_EXT;
            return 1;
        }
        return efuse_section(w, (byte >> 4) & 0x0Fu, byte & 0x0Fu);
    case EF_EXT:
        if ((byte & 0x0Fu) == 0x0Fu) {            /* "All words disabled" */
            if (w->at >= RTL_EFUSE_PHYS_BYTES) {
                w->state = EF_DONE;
                return 0;
            }
            w->state = EF_HEADER;
            return 1;
        }
        return efuse_section(w, w->offset | ((byte & 0xF0u) >> 1), byte & 0x0Fu);
    case EF_LOW:
        /* Linux reads the byte and then refuses it, so the walk has taken
         * it either way: `map_addr >= EFUSE_MAP_LEN - 1`. */
        if (w->map_at >= RTL_EFUSE_MAP_BYTES - 1) {
            w->state = EF_DONE;
            return RTL_ERR_MALFORMED;
        }
        w->map[w->map_at++] = byte;
        w->state = EF_HIGH;
        return 1;
    case EF_HIGH:
        w->map[w->map_at++] = byte;
        w->word++;
        return efuse_next_word(w);
    default:
        return 0;
    }
}

int rtl_efuse_parse_8188e(const uint8_t map[RTL_EFUSE_MAP_BYTES],
                          struct rtl_efuse_8188e *out)
{
    memset(out, 0, sizeof(*out));
    if (get_le16(map) != 0x8129u)
        return RTL_ERR_SIGNATURE;
    memcpy(out->mac, map + 0xD7, 6);
    memcpy(out->cck_base, map + 0x10, 6);
    memcpy(out->ht40_base, map + 0x16, 5);
    out->channel_plan = map[0xB8];
    out->crystal_cap = map[0xB9] & 0x3Fu;
    out->thermal_meter = map[0xBA];
    return RTL_OK;
}

/* A signed four-bit field, as Linux's bitfields read it. */
static int8_t nibble(uint8_t byte, bool high)
{
    int v = high ? byte >> 4 : byte & 0x0F;
    return (int8_t)(v >= 8 ? v - 16 : v);
}

/*
 * `rtl8192fu_parse_efuse`. Each path's `rtl8192eu_efuse_tx_power` holds
 * cck_base at 0, ht40_base at 6, ht20_ofdm_1s_diff at 11 and pwr_diff[0]
 * at 12; path A's starts at 0x10 and path B's at 0x3A.
 */
int rtl_efuse_parse_8192f(const uint8_t map[RTL_EFUSE_MAP_BYTES],
                          struct rtl_efuse_8192f *out)
{
    static const unsigned at[2] = { 0x10, 0x3A };

    memset(out, 0, sizeof(*out));
    if (get_le16(map) != 0x8129u)
        return RTL_ERR_SIGNATURE;
    memcpy(out->mac, map + 0x107, 6);
    for (unsigned p = 0; p < 2; p++) {
        memcpy(out->cck_base[p], map + at[p], 6);
        memcpy(out->ht40_base[p], map + at[p] + 6, 5);
    }
    /* ht20_tx_power_diff[0].a, from path A's ht20_ofdm_1s_diff.b, and
     * path B's ofdm and ht20 diffs from its pwr_diff[0], as Linux indexes
     * them for RF_B. */
    out->ht20_diff[0] = nibble(map[at[0] + 11], true);
    out->ofdm_diff[0] = 0;
    out->ht20_diff[1] = nibble(map[at[1] + 12], false);
    out->ofdm_diff[1] = nibble(map[at[1] + 13], false);
    out->crystal_cap = map[0xB9] & 0x3Fu;
    out->rfe_type = map[0xCA] & 0x1Fu;
    return RTL_OK;
}

/*--------------------------------------------------- the radio's registers */

#define LSSI_ADDR_SHIFT     20              /* FPGA0_LSSI_PARM_ADDR_SHIFT */
#define LSSI_DATA_MASK      0x000FFFFFu     /* FPGA0_LSSI_PARM_DATA_MASK */
#define MODE_AG_CHANNEL     0x3FFu          /* MODE_AG_CHANNEL_MASK */
#define MODE_AG_BW          0xC00u          /* MODE_AG_BW_MASK: bits 10, 11 */
#define MODE_AG_BW20        0xC00u          /* MODE_AG_BW_20MHZ_8723B */

uint32_t rtl_lssi_word(uint8_t reg, uint32_t value)
{
    return ((uint32_t)reg << LSSI_ADDR_SHIFT) | (value & LSSI_DATA_MASK);
}

uint32_t rtl_rf_channel(uint32_t mode_ag, unsigned channel)
{
    /* u32p_replace_bits(&val32, channel, MODE_AG_CHANNEL_MASK) */
    return (mode_ag & ~MODE_AG_CHANNEL) | (channel & MODE_AG_CHANNEL);
}

uint32_t rtl_rf_bw20(uint32_t mode_ag)
{
    return (mode_ag & ~MODE_AG_BW) | MODE_AG_BW20;
}

bool rtl_channel_valid(unsigned channel)
{
    return channel >= 1 && channel <= 14;
}

unsigned rtl_rf_delay_us(uint8_t reg)
{
    switch (reg) {
    case 0xFE: return 50000;    /* msleep(50) */
    case 0xFD: return 5000;     /* mdelay(5) */
    case 0xFC: return 1000;
    case 0xFB: return 50;
    case 0xFA: return 5;
    case 0xF9: return 1;
    default:   return 0;
    }
}

/*------------------------------------------------------- transmit power */

/* rtl8188f_channel_to_group: the efuse's power group for a channel. */
static void channel_group(unsigned channel, unsigned *group, unsigned *cck_group)
{
    if (channel < 3)
        *group = 0;
    else if (channel < 6)
        *group = 1;
    else if (channel < 9)
        *group = 2;
    else if (channel < 12)
        *group = 3;
    else
        *group = 4;
    *cck_group = channel == 14 ? 5 : *group;
}

int rtl_tx_power_8188e(const struct rtl_efuse_8188e *e, unsigned channel,
                       struct rtl_tx_power *out)
{
    unsigned group, cck_group;

    memset(out, 0, sizeof(*out));
    if (!rtl_channel_valid(channel))
        return RTL_ERR_MALFORMED;
    channel_group(channel, &group, &cck_group);
    out->cck = e->cck_base[cck_group];
    out->ofdm = e->ht40_base[group];     /* + ofdm_tx_power_diff[0].a, 0 */
    out->mcs = e->ht40_base[group];      /* + ht20_tx_power_diff[0].a, 0 */
    return RTL_OK;
}

/* `rtl8192f_set_tx_power` at 20 MHz, for path 0 (A) or 1 (B). */
int rtl_tx_power_8192f(const struct rtl_efuse_8192f *e, unsigned channel,
                       unsigned path, struct rtl_tx_power *out)
{
    unsigned group, cck_group;

    memset(out, 0, sizeof(*out));
    if (!rtl_channel_valid(channel) || path > 1)
        return RTL_ERR_MALFORMED;
    channel_group(channel, &group, &cck_group);
    out->cck = e->cck_base[path][cck_group];
    out->ofdm = (uint8_t)(e->ht40_base[path][group] + e->ofdm_diff[path]);
    out->mcs = (uint8_t)(e->ht40_base[path][group] + e->ht20_diff[path]);
    return RTL_OK;
}

/*----------------------------------------------- the transmit page table */

#define LLT_OP_WRITE        (1u << 30)

unsigned rtl_llt_count(const struct rtl_chip_info *info)
{
    if (info->last_llt_entry == 0 || info->last_llt_entry <= info->tx_pages)
        return 0;
    /* pages 0 .. tx_pages, then tx_pages + 1 .. last_llt_entry */
    return info->last_llt_entry + 1;
}

bool rtl_llt_entry(const struct rtl_chip_info *info, unsigned n,
                   uint8_t *address, uint8_t *data)
{
    unsigned last_tx = info->tx_pages, last = info->last_llt_entry;

    if (n >= rtl_llt_count(info))
        return false;
    *address = (uint8_t)n;
    if (n < last_tx)
        *data = (uint8_t)(n + 1);
    else if (n == last_tx)
        *data = 0xFF;
    else if (n < last)
        *data = (uint8_t)(n + 1);
    else
        *data = (uint8_t)(last_tx + 1);  /* "points to the start entry of ring buffer" */
    return true;
}

uint32_t rtl_llt_word(uint8_t address, uint8_t data)
{
    return LLT_OP_WRITE | (uint32_t)address << 8 | data;
}

/*------------------------------------------------------------- queues */

#define TRXDMA_QUEUE_LOW    1u
#define TRXDMA_QUEUE_NORMAL 2u
#define TRXDMA_QUEUE_HIGH   3u

int rtl_queue_plan(const struct rtl_chip_info *info, unsigned out_eps,
                   struct rtl_queue_plan *out)
{
    unsigned hiq, mgq, bkq, beq, viq, voq;
    unsigned hip, mgp, bkp, bep, vip, vop;
    unsigned hq = 0, lq = 0, nq = 0;

    memset(out, 0, sizeof(*out));
    if (info->chip == RTL_CHIP_NONE)
        return RTL_ERR_CHIP;

    /* rtl8xxxu_config_endpoints_no_sie */
    switch (out_eps) {
    case 6: case 5: case 4: case 3:
        out->low = true;
        out->tx_eps++;
        /* fall through */
    case 2:
        out->normal = true;
        out->tx_eps++;
        /* fall through */
    case 1:
        out->high = true;
        out->tx_eps++;
        break;
    default:
        return RTL_ERR_MALFORMED;           /* "Unsupported USB TX end-points" */
    }

    /* rtl8xxxu_init_queue_reserved_page */
    if (out->high)
        hq = info->pages_hi;
    if (out->low)
        lq = info->pages_lo;
    if (out->normal)
        nq = info->pages_norm;
    out->rqpn_npq = nq;                      /* << RQPN_NPQ_SHIFT 0, eq 0 */
    out->rqpn = (1u << 31) | hq | lq << 8
                | (info->tx_pages - hq - lq - nq - 1) << 16;

    /* rtl8xxxu_init_queue_priority. With config_endpoints_no_sie, one
     * endpoint is always the high queue and two always high and normal. */
    switch (out->tx_eps) {
    case 1:
        hiq = mgq = bkq = beq = viq = voq = TRXDMA_QUEUE_HIGH;
        hip = mgp = bkp = bep = vip = vop = 0;
        break;
    case 2:
        hiq = mgq = viq = voq = TRXDMA_QUEUE_HIGH;
        bkq = beq = TRXDMA_QUEUE_NORMAL;
        hip = mgp = vip = vop = 0;
        bkp = bep = 1;
        break;
    default:
        beq = bkq = TRXDMA_QUEUE_LOW;
        viq = TRXDMA_QUEUE_NORMAL;
        voq = mgq = hiq = TRXDMA_QUEUE_HIGH;
        hip = hiq ^ 3;
        mgp = mgq ^ 3;
        bkp = bkq ^ 3;
        bep = beq ^ 3;
        vip = viq ^ 3;
        vop = viq ^ 3;                       /* sic: Linux's, viq not voq */
        break;
    }

    if (info->chip == RTL_CHIP_8192F) {
        out->trxdma_wide = true;
        out->trxdma = voq << 4 | viq << 7 | beq << 10 | bkq << 13
                      | mgq << 16 | hiq << 19;   /* TRXDMA_CTRL_*_SHIFT_8192F */
    } else {
        out->trxdma = voq << 4 | viq << 6 | beq << 8 | bkq << 10
                      | mgq << 12 | hiq << 14;   /* TRXDMA_CTRL_*_SHIFT */
    }
    out->ep_vo = (uint8_t)vop;
    out->ep_vi = (uint8_t)vip;
    out->ep_be = (uint8_t)bep;
    out->ep_bk = (uint8_t)bkp;
    out->ep_mgnt = (uint8_t)mgp;
    out->ep_high = (uint8_t)hip;
    return RTL_OK;
}

unsigned rtl_queue_endpoint(const struct rtl_queue_plan *p, unsigned queue)
{
    switch (queue) {
    case RTL_QUEUE_VO:     return p->ep_vo;
    case RTL_QUEUE_VI:     return p->ep_vi;
    case RTL_QUEUE_BE:     return p->ep_be;
    case RTL_QUEUE_BK:     return p->ep_bk;
    case RTL_QUEUE_MGNT:   return p->ep_mgnt;
    case RTL_QUEUE_HIGH:   return p->ep_high;
    default:               return 0;         /* the beacon and command queues */
    }
}

/*----------------------------------------------------- keys in the chip */

#define CAM_CMD_POLLING     (1u << 31)
#define CAM_CMD_WRITE       (1u << 16)
#define CAM_CMD_KEY_SHIFT   3
#define CAM_WRITE_VALID     (1u << 15)

int rtl_cam_entry(unsigned slot, unsigned cipher, unsigned key_index, bool pairwise,
                  const uint8_t mac[6], const uint8_t key[16],
                  struct rtl_cam_write out[6])
{
    uint32_t addr, ctrl;

    memset(out, 0, 6 * sizeof(*out));
    if (slot >= RTL_CAM_SLOTS || key_index > 3)
        return RTL_ERR_TOO_BIG;
    if (cipher != RTL_CIPHER_WEP40 && cipher != RTL_CIPHER_TKIP
        && cipher != RTL_CIPHER_CCMP && cipher != RTL_CIPHER_WEP104)
        return RTL_ERR_FRAME;

    addr = slot << CAM_CMD_KEY_SHIFT;
    ctrl = (cipher & 0x0Fu) << 2 | key_index | CAM_WRITE_VALID;
    if (!pairwise)
        ctrl |= 1u << 6;

    for (int j = 5, n = 0; j >= 0; j--, n++) {
        uint32_t v;
        if (j == 0)
            v = ctrl | (uint32_t)mac[0] << 16 | (uint32_t)mac[1] << 24;
        else if (j == 1)
            v = get_le32(mac + 2);
        else
            v = get_le32(key + (j - 2) * 4);
        out[n].data = v;
        out[n].cmd = CAM_CMD_POLLING | CAM_CMD_WRITE | (addr + (uint32_t)j);
    }
    return RTL_OK;
}

/*------------------------------------------------- the init tables */

/*
 * Linux's 8188E tables, entry for entry and in their order (`8188e.c`),
 * which came from Realtek's vendor driver; the order matters where a
 * register is written more than once, as 0xC78 is 128 times to fill the
 * AGC table behind it. The radio table's 0xFE entries are pauses
 * (`rtl_rf_delay_us`). 0x52 is 0x7E49D for USB: "Set to 0x0007e4dd for
 * SDIO".
 */
static const struct rtl_reg8 MAC_8188E[] = {
    { 0x026, 0x41 }, { 0x027, 0x35 }, { 0x040, 0x00 }, { 0x421, 0x0F },
    { 0x428, 0x0A }, { 0x429, 0x10 }, { 0x430, 0x00 }, { 0x431, 0x01 },
    { 0x432, 0x02 }, { 0x433, 0x04 }, { 0x434, 0x05 }, { 0x435, 0x06 },
    { 0x436, 0x07 }, { 0x437, 0x08 }, { 0x438, 0x00 }, { 0x439, 0x00 },
    { 0x43A, 0x01 }, { 0x43B, 0x02 }, { 0x43C, 0x04 }, { 0x43D, 0x05 },
    { 0x43E, 0x06 }, { 0x43F, 0x07 }, { 0x440, 0x5D }, { 0x441, 0x01 },
    { 0x442, 0x00 }, { 0x444, 0x15 }, { 0x445, 0xF0 }, { 0x446, 0x0F },
    { 0x447, 0x00 }, { 0x458, 0x41 }, { 0x459, 0xA8 }, { 0x45A, 0x72 },
    { 0x45B, 0xB9 }, { 0x460, 0x66 }, { 0x461, 0x66 }, { 0x480, 0x08 },
    { 0x4C8, 0xFF }, { 0x4C9, 0x08 }, { 0x4CC, 0xFF }, { 0x4CD, 0xFF },
    { 0x4CE, 0x01 }, { 0x4D3, 0x01 }, { 0x500, 0x26 }, { 0x501, 0xA2 },
    { 0x502, 0x2F }, { 0x503, 0x00 }, { 0x504, 0x28 }, { 0x505, 0xA3 },
    { 0x506, 0x5E }, { 0x507, 0x00 }, { 0x508, 0x2B }, { 0x509, 0xA4 },
    { 0x50A, 0x5E }, { 0x50B, 0x00 }, { 0x50C, 0x4F }, { 0x50D, 0xA4 },
    { 0x50E, 0x00 }, { 0x50F, 0x00 }, { 0x512, 0x1C }, { 0x514, 0x0A },
    { 0x516, 0x0A }, { 0x525, 0x4F }, { 0x550, 0x10 }, { 0x551, 0x10 },
    { 0x559, 0x02 }, { 0x55D, 0xFF }, { 0x605, 0x30 }, { 0x608, 0x0E },
    { 0x609, 0x2A }, { 0x620, 0xFF }, { 0x621, 0xFF }, { 0x622, 0xFF },
    { 0x623, 0xFF }, { 0x624, 0xFF }, { 0x625, 0xFF }, { 0x626, 0xFF },
    { 0x627, 0xFF }, { 0x63C, 0x08 }, { 0x63D, 0x08 }, { 0x63E, 0x0C },
    { 0x63F, 0x0C }, { 0x640, 0x40 }, { 0x652, 0x20 }, { 0x66E, 0x05 },
    { 0x700, 0x21 }, { 0x701, 0x43 }, { 0x702, 0x65 }, { 0x703, 0x87 },
    { 0x708, 0x21 }, { 0x709, 0x43 }, { 0x70A, 0x65 }, { 0x70B, 0x87 },
};

static const struct rtl_reg32 PHY_8188E[] = {
    { 0x800, 0x80040000 }, { 0x804, 0x00000003 },
    { 0x808, 0x0000FC00 }, { 0x80C, 0x0000000A },
    { 0x810, 0x10001331 }, { 0x814, 0x020C3D10 },
    { 0x818, 0x02200385 }, { 0x81C, 0x00000000 },
    { 0x820, 0x01000100 }, { 0x824, 0x00390204 },
    { 0x828, 0x00000000 }, { 0x82C, 0x00000000 },
    { 0x830, 0x00000000 }, { 0x834, 0x00000000 },
    { 0x838, 0x00000000 }, { 0x83C, 0x00000000 },
    { 0x840, 0x00010000 }, { 0x844, 0x00000000 },
    { 0x848, 0x00000000 }, { 0x84C, 0x00000000 },
    { 0x850, 0x00000000 }, { 0x854, 0x00000000 },
    { 0x858, 0x569A11A9 }, { 0x85C, 0x01000014 },
    { 0x860, 0x66F60110 }, { 0x864, 0x061F0649 },
    { 0x868, 0x00000000 }, { 0x86C, 0x27272700 },
    { 0x870, 0x07000760 }, { 0x874, 0x25004000 },
    { 0x878, 0x00000808 }, { 0x87C, 0x00000000 },
    { 0x880, 0xB0000C1C }, { 0x884, 0x00000001 },
    { 0x888, 0x00000000 }, { 0x88C, 0xCCC000C0 },
    { 0x890, 0x00000800 }, { 0x894, 0xFFFFFFFE },
    { 0x898, 0x40302010 }, { 0x89C, 0x00706050 },
    { 0x900, 0x00000000 }, { 0x904, 0x00000023 },
    { 0x908, 0x00000000 }, { 0x90C, 0x81121111 },
    { 0x910, 0x00000002 }, { 0x914, 0x00000201 },
    { 0xA00, 0x00D047C8 }, { 0xA04, 0x80FF800C },
    { 0xA08, 0x8C838300 }, { 0xA0C, 0x2E7F120F },
    { 0xA10, 0x9500BB7E }, { 0xA14, 0x1114D028 },
    { 0xA18, 0x00881117 }, { 0xA1C, 0x89140F00 },
    { 0xA20, 0x1A1B0000 }, { 0xA24, 0x090E1317 },
    { 0xA28, 0x00000204 }, { 0xA2C, 0x00D30000 },
    { 0xA70, 0x101FBF00 }, { 0xA74, 0x00000007 },
    { 0xA78, 0x00000900 }, { 0xA7C, 0x225B0606 },
    { 0xA80, 0x218075B1 }, { 0xB2C, 0x80000000 },
    { 0xC00, 0x48071D40 }, { 0xC04, 0x03A05611 },
    { 0xC08, 0x000000E4 }, { 0xC0C, 0x6C6C6C6C },
    { 0xC10, 0x08800000 }, { 0xC14, 0x40000100 },
    { 0xC18, 0x08800000 }, { 0xC1C, 0x40000100 },
    { 0xC20, 0x00000000 }, { 0xC24, 0x00000000 },
    { 0xC28, 0x00000000 }, { 0xC2C, 0x00000000 },
    { 0xC30, 0x69E9AC47 }, { 0xC34, 0x469652AF },
    { 0xC38, 0x49795994 }, { 0xC3C, 0x0A97971C },
    { 0xC40, 0x1F7C403F }, { 0xC44, 0x000100B7 },
    { 0xC48, 0xEC020107 }, { 0xC4C, 0x007F037F },
    { 0xC50, 0x69553420 }, { 0xC54, 0x43BC0094 },
    { 0xC58, 0x00013169 }, { 0xC5C, 0x00250492 },
    { 0xC60, 0x00000000 }, { 0xC64, 0x7112848B },
    { 0xC68, 0x47C00BFF }, { 0xC6C, 0x00000036 },
    { 0xC70, 0x2C7F000D }, { 0xC74, 0x020610DB },
    { 0xC78, 0x0000001F }, { 0xC7C, 0x00B91612 },
    { 0xC80, 0x390000E4 }, { 0xC84, 0x21F60000 },
    { 0xC88, 0x40000100 }, { 0xC8C, 0x20200000 },
    { 0xC90, 0x00091521 }, { 0xC94, 0x00000000 },
    { 0xC98, 0x00121820 }, { 0xC9C, 0x00007F7F },
    { 0xCA0, 0x00000000 }, { 0xCA4, 0x000300A0 },
    { 0xCA8, 0x00000000 }, { 0xCAC, 0x00000000 },
    { 0xCB0, 0x00000000 }, { 0xCB4, 0x00000000 },
    { 0xCB8, 0x00000000 }, { 0xCBC, 0x28000000 },
    { 0xCC0, 0x00000000 }, { 0xCC4, 0x00000000 },
    { 0xCC8, 0x00000000 }, { 0xCCC, 0x00000000 },
    { 0xCD0, 0x00000000 }, { 0xCD4, 0x00000000 },
    { 0xCD8, 0x64B22427 }, { 0xCDC, 0x00766932 },
    { 0xCE0, 0x00222222 }, { 0xCE4, 0x00000000 },
    { 0xCE8, 0x37644302 }, { 0xCEC, 0x2F97D40C },
    { 0xD00, 0x00000740 }, { 0xD04, 0x00020401 },
    { 0xD08, 0x0000907F }, { 0xD0C, 0x20010201 },
    { 0xD10, 0xA0633333 }, { 0xD14, 0x3333BC43 },
    { 0xD18, 0x7A8F5B6F }, { 0xD2C, 0xCC979975 },
    { 0xD30, 0x00000000 }, { 0xD34, 0x80608000 },
    { 0xD38, 0x00000000 }, { 0xD3C, 0x00127353 },
    { 0xD40, 0x00000000 }, { 0xD44, 0x00000000 },
    { 0xD48, 0x00000000 }, { 0xD4C, 0x00000000 },
    { 0xD50, 0x6437140A }, { 0xD54, 0x00000000 },
    { 0xD58, 0x00000282 }, { 0xD5C, 0x30032064 },
    { 0xD60, 0x4653DE68 }, { 0xD64, 0x04518A3C },
    { 0xD68, 0x00002101 }, { 0xD6C, 0x2A201C16 },
    { 0xD70, 0x1812362E }, { 0xD74, 0x322C2220 },
    { 0xD78, 0x000E3C24 }, { 0xE00, 0x2D2D2D2D },
    { 0xE04, 0x2D2D2D2D }, { 0xE08, 0x0390272D },
    { 0xE10, 0x2D2D2D2D }, { 0xE14, 0x2D2D2D2D },
    { 0xE18, 0x2D2D2D2D }, { 0xE1C, 0x2D2D2D2D },
    { 0xE28, 0x00000000 }, { 0xE30, 0x1000DC1F },
    { 0xE34, 0x10008C1F }, { 0xE38, 0x02140102 },
    { 0xE3C, 0x681604C2 }, { 0xE40, 0x01007C00 },
    { 0xE44, 0x01004800 }, { 0xE48, 0xFB000000 },
    { 0xE4C, 0x000028D1 }, { 0xE50, 0x1000DC1F },
    { 0xE54, 0x10008C1F }, { 0xE58, 0x02140102 },
    { 0xE5C, 0x28160D05 }, { 0xE60, 0x00000048 },
    { 0xE68, 0x001B25A4 }, { 0xE6C, 0x00C00014 },
    { 0xE70, 0x00C00014 }, { 0xE74, 0x01000014 },
    { 0xE78, 0x01000014 }, { 0xE7C, 0x01000014 },
    { 0xE80, 0x01000014 }, { 0xE84, 0x00C00014 },
    { 0xE88, 0x01000014 }, { 0xE8C, 0x00C00014 },
    { 0xED0, 0x00C00014 }, { 0xED4, 0x00C00014 },
    { 0xED8, 0x00C00014 }, { 0xEDC, 0x00000014 },
    { 0xEE0, 0x00000014 }, { 0xEE8, 0x21555448 },
    { 0xEEC, 0x01C00014 }, { 0xF14, 0x00000003 },
    { 0xF4C, 0x00000000 }, { 0xF00, 0x00000300 },
};

static const struct rtl_reg32 AGC_8188E[] = {
    { 0xC78, 0xFB000001 }, { 0xC78, 0xFB010001 },
    { 0xC78, 0xFB020001 }, { 0xC78, 0xFB030001 },
    { 0xC78, 0xFB040001 }, { 0xC78, 0xFB050001 },
    { 0xC78, 0xFA060001 }, { 0xC78, 0xF9070001 },
    { 0xC78, 0xF8080001 }, { 0xC78, 0xF7090001 },
    { 0xC78, 0xF60A0001 }, { 0xC78, 0xF50B0001 },
    { 0xC78, 0xF40C0001 }, { 0xC78, 0xF30D0001 },
    { 0xC78, 0xF20E0001 }, { 0xC78, 0xF10F0001 },
    { 0xC78, 0xF0100001 }, { 0xC78, 0xEF110001 },
    { 0xC78, 0xEE120001 }, { 0xC78, 0xED130001 },
    { 0xC78, 0xEC140001 }, { 0xC78, 0xEB150001 },
    { 0xC78, 0xEA160001 }, { 0xC78, 0xE9170001 },
    { 0xC78, 0xE8180001 }, { 0xC78, 0xE7190001 },
    { 0xC78, 0xE61A0001 }, { 0xC78, 0xE51B0001 },
    { 0xC78, 0xE41C0001 }, { 0xC78, 0xE31D0001 },
    { 0xC78, 0xE21E0001 }, { 0xC78, 0xE11F0001 },
    { 0xC78, 0x8A200001 }, { 0xC78, 0x89210001 },
    { 0xC78, 0x88220001 }, { 0xC78, 0x87230001 },
    { 0xC78, 0x86240001 }, { 0xC78, 0x85250001 },
    { 0xC78, 0x84260001 }, { 0xC78, 0x83270001 },
    { 0xC78, 0x82280001 }, { 0xC78, 0x6B290001 },
    { 0xC78, 0x6A2A0001 }, { 0xC78, 0x692B0001 },
    { 0xC78, 0x682C0001 }, { 0xC78, 0x672D0001 },
    { 0xC78, 0x662E0001 }, { 0xC78, 0x652F0001 },
    { 0xC78, 0x64300001 }, { 0xC78, 0x63310001 },
    { 0xC78, 0x62320001 }, { 0xC78, 0x61330001 },
    { 0xC78, 0x46340001 }, { 0xC78, 0x45350001 },
    { 0xC78, 0x44360001 }, { 0xC78, 0x43370001 },
    { 0xC78, 0x42380001 }, { 0xC78, 0x41390001 },
    { 0xC78, 0x403A0001 }, { 0xC78, 0x403B0001 },
    { 0xC78, 0x403C0001 }, { 0xC78, 0x403D0001 },
    { 0xC78, 0x403E0001 }, { 0xC78, 0x403F0001 },
    { 0xC78, 0xFB400001 }, { 0xC78, 0xFB410001 },
    { 0xC78, 0xFB420001 }, { 0xC78, 0xFB430001 },
    { 0xC78, 0xFB440001 }, { 0xC78, 0xFB450001 },
    { 0xC78, 0xFB460001 }, { 0xC78, 0xFB470001 },
    { 0xC78, 0xFB480001 }, { 0xC78, 0xFA490001 },
    { 0xC78, 0xF94A0001 }, { 0xC78, 0xF84B0001 },
    { 0xC78, 0xF74C0001 }, { 0xC78, 0xF64D0001 },
    { 0xC78, 0xF54E0001 }, { 0xC78, 0xF44F0001 },
    { 0xC78, 0xF3500001 }, { 0xC78, 0xF2510001 },
    { 0xC78, 0xF1520001 }, { 0xC78, 0xF0530001 },
    { 0xC78, 0xEF540001 }, { 0xC78, 0xEE550001 },
    { 0xC78, 0xED560001 }, { 0xC78, 0xEC570001 },
    { 0xC78, 0xEB580001 }, { 0xC78, 0xEA590001 },
    { 0xC78, 0xE95A0001 }, { 0xC78, 0xE85B0001 },
    { 0xC78, 0xE75C0001 }, { 0xC78, 0xE65D0001 },
    { 0xC78, 0xE55E0001 }, { 0xC78, 0xE45F0001 },
    { 0xC78, 0xE3600001 }, { 0xC78, 0xE2610001 },
    { 0xC78, 0xC3620001 }, { 0xC78, 0xC2630001 },
    { 0xC78, 0xC1640001 }, { 0xC78, 0x8B650001 },
    { 0xC78, 0x8A660001 }, { 0xC78, 0x89670001 },
    { 0xC78, 0x88680001 }, { 0xC78, 0x87690001 },
    { 0xC78, 0x866A0001 }, { 0xC78, 0x856B0001 },
    { 0xC78, 0x846C0001 }, { 0xC78, 0x676D0001 },
    { 0xC78, 0x666E0001 }, { 0xC78, 0x656F0001 },
    { 0xC78, 0x64700001 }, { 0xC78, 0x63710001 },
    { 0xC78, 0x62720001 }, { 0xC78, 0x61730001 },
    { 0xC78, 0x60740001 }, { 0xC78, 0x46750001 },
    { 0xC78, 0x45760001 }, { 0xC78, 0x44770001 },
    { 0xC78, 0x43780001 }, { 0xC78, 0x42790001 },
    { 0xC78, 0x417A0001 }, { 0xC78, 0x407B0001 },
    { 0xC78, 0x407C0001 }, { 0xC78, 0x407D0001 },
    { 0xC78, 0x407E0001 }, { 0xC78, 0x407F0001 },
    { 0xC50, 0x69553422 }, { 0xC50, 0x69553420 },
};

static const struct rtl_rfreg RADIO_A_8188E[] = {
    { 0x00, 0x30000 }, { 0x08, 0x84000 },
    { 0x18, 0x00407 }, { 0x19, 0x00012 },
    { 0x1E, 0x80009 }, { 0x1F, 0x00880 },
    { 0x2F, 0x1A060 }, { 0x3F, 0x00000 },
    { 0x42, 0x060C0 }, { 0x57, 0xD0000 },
    { 0x58, 0xBE180 }, { 0x67, 0x01552 },
    { 0x83, 0x00000 }, { 0xB0, 0xFF8FC },
    { 0xB1, 0x54400 }, { 0xB2, 0xCCC19 },
    { 0xB4, 0x43003 }, { 0xB6, 0x4953E },
    { 0xB7, 0x1C718 }, { 0xB8, 0x060FF },
    { 0xB9, 0x80001 }, { 0xBA, 0x40000 },
    { 0xBB, 0x00400 }, { 0xBF, 0xC0000 },
    { 0xC2, 0x02400 }, { 0xC3, 0x00009 },
    { 0xC4, 0x40C91 }, { 0xC5, 0x99999 },
    { 0xC6, 0x000A3 }, { 0xC7, 0x88820 },
    { 0xC8, 0x76C06 }, { 0xC9, 0x00000 },
    { 0xCA, 0x80000 }, { 0xDF, 0x00180 },
    { 0xEF, 0x001A0 }, { 0x51, 0x6B27D },
    { 0x52, 0x7E49D }, { 0x53, 0x00073 },
    { 0x56, 0x51FF3 }, { 0x35, 0x00086 },
    { 0x35, 0x00186 }, { 0x35, 0x00286 },
    { 0x36, 0x01C25 }, { 0x36, 0x09C25 },
    { 0x36, 0x11C25 }, { 0x36, 0x19C25 },
    { 0xB6, 0x48538 }, { 0x18, 0x00C07 },
    { 0x5A, 0x4BD00 }, { 0x19, 0x739D0 },
    { 0x34, 0x0ADF3 }, { 0x34, 0x09DF0 },
    { 0x34, 0x08DED }, { 0x34, 0x07DEA },
    { 0x34, 0x06DE7 }, { 0x34, 0x054EE },
    { 0x34, 0x044EB }, { 0x34, 0x034E8 },
    { 0x34, 0x0246B }, { 0x34, 0x01468 },
    { 0x34, 0x0006D }, { 0x00, 0x30159 },
    { 0x84, 0x68200 }, { 0x86, 0x000CE },
    { 0x87, 0x48A00 }, { 0x8E, 0x65540 },
    { 0x8F, 0x88000 }, { 0xEF, 0x020A0 },
    { 0x3B, 0xF02B0 }, { 0x3B, 0xEF7B0 },
    { 0x3B, 0xD4FB0 }, { 0x3B, 0xCF060 },
    { 0x3B, 0xB0090 }, { 0x3B, 0xA0080 },
    { 0x3B, 0x90080 }, { 0x3B, 0x8F780 },
    { 0x3B, 0x722B0 }, { 0x3B, 0x6F7B0 },
    { 0x3B, 0x54FB0 }, { 0x3B, 0x4F060 },
    { 0x3B, 0x30090 }, { 0x3B, 0x20080 },
    { 0x3B, 0x10080 }, { 0x3B, 0x0F780 },
    { 0xEF, 0x000A0 }, { 0x00, 0x10159 },
    { 0x18, 0x0F407 }, { 0xFE, 0x00000 },
    { 0xFE, 0x00000 }, { 0x1F, 0x80003 },
    { 0xFE, 0x00000 }, { 0xFE, 0x00000 },
    { 0x1E, 0x00001 }, { 0x1F, 0x80000 },
    { 0x00, 0x33E60 },
};

/*
 * Linux's 8192F tables (`8192f.c`), entry for entry and in their order,
 * converted from its source by a script so no value is retyped. Path A's
 * radio table, then path B's.
 */
static const struct rtl_reg8 MAC_8192F[] = {
    { 0x420, 0x00 }, { 0x422, 0x78 }, { 0x428, 0x0A }, { 0x429, 0x10 },
    { 0x430, 0x00 }, { 0x431, 0x00 }, { 0x432, 0x00 }, { 0x433, 0x01 },
    { 0x434, 0x04 }, { 0x435, 0x05 }, { 0x436, 0x07 }, { 0x437, 0x08 },
    { 0x43C, 0x04 }, { 0x43D, 0x05 }, { 0x43E, 0x07 }, { 0x43F, 0x08 },
    { 0x440, 0x5D }, { 0x441, 0x01 }, { 0x442, 0x00 }, { 0x444, 0x10 },
    { 0x445, 0xF0 }, { 0x446, 0x0E }, { 0x447, 0x1F }, { 0x448, 0x00 },
    { 0x449, 0x00 }, { 0x44A, 0x00 }, { 0x44B, 0x00 }, { 0x44C, 0x10 },
    { 0x44D, 0xF0 }, { 0x44E, 0x0E }, { 0x44F, 0x00 }, { 0x450, 0x00 },
    { 0x451, 0x00 }, { 0x452, 0x00 }, { 0x453, 0x00 }, { 0x480, 0x20 },
    { 0x49C, 0x30 }, { 0x49D, 0xF0 }, { 0x49E, 0x03 }, { 0x49F, 0x3E },
    { 0x4A0, 0x00 }, { 0x4A1, 0x00 }, { 0x4A2, 0x00 }, { 0x4A3, 0x00 },
    { 0x4A4, 0x15 }, { 0x4A5, 0xF0 }, { 0x4A6, 0x01 }, { 0x4A7, 0x0E },
    { 0x4A8, 0xE0 }, { 0x4A9, 0x00 }, { 0x4AA, 0x00 }, { 0x4AB, 0x00 },
    { 0x2448, 0x06 }, { 0x244A, 0x06 }, { 0x244C, 0x06 }, { 0x244E, 0x06 },
    { 0x4C7, 0x80 }, { 0x4C8, 0xFF }, { 0x4C9, 0x08 }, { 0x4CA, 0x3C },
    { 0x4CB, 0x3C }, { 0x4CC, 0xFF }, { 0x4CD, 0xFF }, { 0x4CE, 0x01 },
    { 0x500, 0x26 }, { 0x501, 0xA2 }, { 0x502, 0x2F }, { 0x503, 0x00 },
    { 0x504, 0x28 }, { 0x505, 0xA3 }, { 0x506, 0x5E }, { 0x507, 0x00 },
    { 0x508, 0x2B }, { 0x509, 0xA4 }, { 0x50A, 0x5E }, { 0x50B, 0x00 },
    { 0x50C, 0x4F }, { 0x50D, 0xA4 }, { 0x50E, 0x00 }, { 0x50F, 0x00 },
    { 0x512, 0x1C }, { 0x514, 0x0A }, { 0x516, 0x0A }, { 0x521, 0x2F },
    { 0x525, 0x0F }, { 0x550, 0x10 }, { 0x551, 0x10 }, { 0x559, 0x02 },
    { 0x55C, 0x50 }, { 0x55D, 0xFF }, { 0x605, 0x30 }, { 0x608, 0x0E },
    { 0x609, 0x2A }, { 0x60C, 0x18 }, { 0x620, 0xFF }, { 0x621, 0xFF },
    { 0x622, 0xFF }, { 0x623, 0xFF }, { 0x624, 0xFF }, { 0x625, 0xFF },
    { 0x626, 0xFF }, { 0x627, 0xFF }, { 0x638, 0x50 }, { 0x63C, 0x0A },
    { 0x63D, 0x0A }, { 0x63E, 0x0E }, { 0x63F, 0x0E }, { 0x640, 0x40 },
    { 0x642, 0x40 }, { 0x643, 0x00 }, { 0x652, 0xC8 }, { 0x66E, 0x05 },
    { 0x6A0, 0xFF }, { 0x6A1, 0xFF }, { 0x6A2, 0xFF }, { 0x6A3, 0xFF },
    { 0x6A4, 0xFF }, { 0x6A5, 0xFF }, { 0x6DE, 0x84 }, { 0x700, 0x21 },
    { 0x701, 0x43 }, { 0x702, 0x65 }, { 0x703, 0x87 }, { 0x708, 0x21 },
    { 0x709, 0x43 }, { 0x70A, 0x65 }, { 0x70B, 0x87 }, { 0x718, 0x40 },
    { 0x7C0, 0x38 }, { 0x7C2, 0x0F }, { 0x7C3, 0xC0 }, { 0x073, 0x04 },
    { 0x7C4, 0x77 }, { 0x024, 0xC7 }, { 0x7EC, 0xFF }, { 0x7ED, 0xFF },
    { 0x7EE, 0xFF }, { 0x7EF, 0xFF },
};

static const struct rtl_reg32 PHY_8192F[] = {
    { 0x800, 0x80006C00 }, { 0x804, 0x00004001 },
    { 0x808, 0x0000FC00 }, { 0x80C, 0x00000000 },
    { 0x810, 0x20200322 }, { 0x814, 0x020C3910 },
    { 0x818, 0x00000385 }, { 0x81C, 0x07000000 },
    { 0x820, 0x01000100 }, { 0x824, 0x00390204 },
    { 0x828, 0x01000100 }, { 0x82C, 0x00390204 },
    { 0x830, 0x25252525 }, { 0x834, 0x25252525 },
    { 0x838, 0x25252525 }, { 0x83C, 0x25252525 },
    { 0x840, 0x00010000 }, { 0x844, 0x00010000 },
    { 0x848, 0x25252525 }, { 0x84C, 0x25252525 },
    { 0x850, 0x00031FE0 }, { 0x854, 0x00000000 },
    { 0x858, 0x569A569A }, { 0x85C, 0x00400040 },
    { 0x860, 0x66F60000 }, { 0x864, 0x061F0000 },
    { 0x868, 0x25252525 }, { 0x86C, 0x25252525 },
    { 0x870, 0x00000300 }, { 0x874, 0x04003400 },
    { 0x878, 0x08080808 }, { 0x87C, 0x004F0201 },
    { 0x880, 0xD8001402 }, { 0x884, 0xC0000120 },
    { 0x888, 0x00000000 }, { 0x88C, 0xCC0000C0 },
    { 0x890, 0x00000000 }, { 0x894, 0xFFFFFFFE },
    { 0x898, 0x40302010 }, { 0x89C, 0x00706050 },
    { 0x900, 0x00000000 }, { 0x904, 0x00000023 },
    { 0x908, 0x00000F00 }, { 0x90C, 0x81121313 },
    { 0x910, 0x024C0000 }, { 0x914, 0x00000000 },
    { 0x918, 0x00000000 }, { 0x91C, 0x00000000 },
    { 0x920, 0x00000000 }, { 0x924, 0x00000000 },
    { 0x928, 0x00000000 }, { 0x92C, 0x00000000 },
    { 0x930, 0x88000000 }, { 0x934, 0x00000245 },
    { 0x938, 0x00024588 }, { 0x93C, 0x00000000 },
    { 0x940, 0x000007FF }, { 0x944, 0x3F3F0000 },
    { 0x948, 0x000001A3 }, { 0x94C, 0x20200008 },
    { 0x950, 0x00338A98 }, { 0x954, 0x00000000 },
    { 0x958, 0xCBCAD87A }, { 0x95C, 0x06EB5735 },
    { 0x960, 0x00000000 }, { 0x964, 0x00000000 },
    { 0x968, 0x00000000 }, { 0x96C, 0x00000003 },
    { 0x970, 0x00000000 }, { 0x974, 0x00000000 },
    { 0x978, 0x00000000 }, { 0x97C, 0x10030000 },
    { 0x980, 0x00000000 }, { 0x984, 0x02800280 },
    { 0x988, 0x020A5704 }, { 0x98C, 0x1461C826 },
    { 0x990, 0x0001469E }, { 0x994, 0x008858D1 },
    { 0x998, 0x400086C9 }, { 0x99C, 0x44444242 },
    { 0x9A0, 0x00000000 }, { 0x9A4, 0x00000000 },
    { 0x9A8, 0x00000000 }, { 0x9AC, 0xC0000000 },
    { 0xA00, 0x00D047C8 }, { 0xA04, 0xC1FF0008 },
    { 0xA08, 0x88838300 }, { 0xA0C, 0x2E20100F },
    { 0xA10, 0x9500BB78 }, { 0xA14, 0x11144028 },
    { 0xA18, 0x00881117 }, { 0xA1C, 0x89140F00 },
    { 0xA20, 0xE82C0001 }, { 0xA24, 0x64B80C1C },
    { 0xA28, 0x00158810 }, { 0xA2C, 0x10BB8000 },
    { 0xA70, 0x00008000 }, { 0xA74, 0x80800100 },
    { 0xA78, 0x000089F0 }, { 0xA7C, 0x225B0606 },
    { 0xA80, 0x20803210 }, { 0xA84, 0x00200200 },
    { 0xA88, 0x00000000 }, { 0xA8C, 0x00000000 },
    { 0xA90, 0x00000000 }, { 0xA94, 0x00000000 },
    { 0xA98, 0x00000000 }, { 0xA9C, 0x00460000 },
    { 0xAA0, 0x00000000 }, { 0xAA4, 0x00020014 },
    { 0xAA8, 0xBA0A0008 }, { 0xAAC, 0x01235667 },
    { 0xAB0, 0x00000000 }, { 0xAB4, 0x00201402 },
    { 0xAB8, 0x0000001C }, { 0xABC, 0x0000F7FF },
    { 0xAC0, 0xD4C0A742 }, { 0xAC4, 0x00000000 },
    { 0xAC8, 0x00000F08 }, { 0xACC, 0x00000F07 },
    { 0xAD0, 0xA1052A10 }, { 0xAD4, 0x0D9D8452 },
    { 0xAD8, 0x9E024024 }, { 0xADC, 0x0023C001 },
    { 0xAE0, 0x00000391 }, { 0xB2C, 0x00000000 },
    { 0xC00, 0x00000080 }, { 0xC04, 0x6F005433 },
    { 0xC08, 0x000004E4 }, { 0xC0C, 0x6C6C6C6C },
    { 0xC10, 0x22000000 }, { 0xC14, 0x40000100 },
    { 0xC18, 0x22000000 }, { 0xC1C, 0x40000100 },
    { 0xC20, 0x00000000 }, { 0xC24, 0x40000100 },
    { 0xC28, 0x00000000 }, { 0xC2C, 0x40000100 },
    { 0xC30, 0x0401E809 }, { 0xC34, 0x30000020 },
    { 0xC38, 0x23808080 }, { 0xC3C, 0x00002F44 },
    { 0xC40, 0x1CF8403F }, { 0xC44, 0x000100C7 },
    { 0xC48, 0xEC060106 }, { 0xC4C, 0x007F037F },
    { 0xC50, 0x00E48020 }, { 0xC54, 0x04008017 },
    { 0xC58, 0x00000020 }, { 0xC5C, 0x00708492 },
    { 0xC60, 0x09280200 }, { 0xC64, 0x5014838B },
    { 0xC68, 0x47C006C7 }, { 0xC6C, 0x00000035 },
    { 0xC70, 0x00001007 }, { 0xC74, 0x02815269 },
    { 0xC78, 0x0FE07F1F }, { 0xC7C, 0x00B91612 },
    { 0xC80, 0x40000100 }, { 0xC84, 0x32000000 },
    { 0xC88, 0x40000100 }, { 0xC8C, 0xA0240000 },
    { 0xC90, 0x400E161E }, { 0xC94, 0x00000F00 },
    { 0xC98, 0x400E161E }, { 0xC9C, 0x0000BDC8 },
    { 0xCA0, 0x00000000 }, { 0xCA4, 0x098300A0 },
    { 0xCA8, 0x00006B00 }, { 0xCAC, 0x87F45B1A },
    { 0xCB0, 0x0000002D }, { 0xCB4, 0x00000000 },
    { 0xCB8, 0x00000000 }, { 0xCBC, 0x28100200 },
    { 0xCC0, 0x0010A3D0 }, { 0xCC4, 0x00000F7D },
    { 0xCC8, 0x00000000 }, { 0xCCC, 0x00000000 },
    { 0xCD0, 0x593659AD }, { 0xCD4, 0xB7545121 },
    { 0xCD8, 0x64B22427 }, { 0xCDC, 0x00766932 },
    { 0xCE0, 0x40201000 }, { 0xCE4, 0x00000000 },
    { 0xCE8, 0x40E04407 }, { 0xCEC, 0x2E572000 },
    { 0xD00, 0x000D8780 }, { 0xD04, 0x40020403 },
    { 0xD08, 0x0002907F }, { 0xD0C, 0x20010201 },
    { 0xD10, 0x06288888 }, { 0xD14, 0x8888367B },
    { 0xD18, 0x7D806DB3 }, { 0xD1C, 0x0000007F },
    { 0xD20, 0x567600B8 }, { 0xD24, 0x0000018B },
    { 0xD28, 0xD513FF7D }, { 0xD2C, 0xCC979975 },
    { 0xD30, 0x04928000 }, { 0xD34, 0x40608000 },
    { 0xD38, 0x88DDA000 }, { 0xD3C, 0x00026EE2 },
    { 0xD50, 0x67270001 }, { 0xD54, 0x20500000 },
    { 0xD58, 0x16161616 }, { 0xD5C, 0x71F20064 },
    { 0xD60, 0x4653DA60 }, { 0xD64, 0x3E718A3C },
    { 0xD68, 0x00000183 }, { 0xD7C, 0x00000000 },
    { 0xD80, 0x50000000 }, { 0xD84, 0x31310400 },
    { 0xD88, 0xF5B50000 }, { 0xD8C, 0x00000000 },
    { 0xD90, 0x00000000 }, { 0xD94, 0x44BBBB44 },
    { 0xD98, 0x44BB44FF }, { 0xD9C, 0x06033688 },
    { 0xE00, 0x25252525 }, { 0xE04, 0x25252525 },
    { 0xE08, 0x25252525 }, { 0xE10, 0x25252525 },
    { 0xE14, 0x25252525 }, { 0xE18, 0x25252525 },
    { 0xE1C, 0x25252525 }, { 0xE20, 0x00000000 },
    { 0xE24, 0x00200000 }, { 0xE28, 0x00000000 },
    { 0xE2C, 0x00000000 }, { 0xE30, 0x01007C00 },
    { 0xE34, 0x01004800 }, { 0xE38, 0x10008C0F },
    { 0xE3C, 0x3C008C0F }, { 0xE40, 0x01007C00 },
    { 0xE44, 0x00000000 }, { 0xE48, 0x00000000 },
    { 0xE4C, 0x00000000 }, { 0xE50, 0x01007C00 },
    { 0xE54, 0x01004800 }, { 0xE58, 0x10008C0F },
    { 0xE5C, 0x3C008C0F }, { 0xE60, 0x02100000 },
    { 0xE64, 0xBBBBBBBB }, { 0xE68, 0x40404040 },
    { 0xE6C, 0x80408040 }, { 0xE70, 0x80408040 },
    { 0xE74, 0x40404040 }, { 0xE78, 0x00400040 },
    { 0xE7C, 0x40404040 }, { 0xE80, 0x00FF0000 },
    { 0xE84, 0x80408040 }, { 0xE88, 0x40404040 },
    { 0xE8C, 0x80408040 }, { 0xED0, 0x80408040 },
    { 0xED4, 0x80408040 }, { 0xED8, 0x80408040 },
    { 0xEDC, 0xC040C040 }, { 0xEE0, 0xC040C040 },
    { 0xEE4, 0x00400040 }, { 0xEE8, 0xD8001402 },
    { 0xEEC, 0xC0000120 }, { 0xEF0, 0x02000B09 },
    { 0xEF4, 0x00000001 }, { 0xEF8, 0x00000000 },
    { 0xF00, 0x00000300 }, { 0xF04, 0x00000002 },
    { 0xF08, 0x00007D0C }, { 0xF0C, 0x0000A907 },
    { 0xF10, 0x00005807 }, { 0xF14, 0x00000003 },
    { 0xF18, 0x07D003E8 }, { 0xF1C, 0x8000001F },
    { 0xF20, 0x00000000 }, { 0xF24, 0x00000000 },
    { 0xF28, 0x00000000 }, { 0xF2C, 0x00000000 },
    { 0xF30, 0x00000000 }, { 0xF34, 0x00000000 },
    { 0xF38, 0x00030055 }, { 0xF3C, 0x0000003A },
    { 0xF40, 0x00000002 }, { 0xF44, 0x00000000 },
    { 0xF48, 0x00000000 }, { 0xF4C, 0x0B000000 },
    { 0xF50, 0x00000000 },
};

static const struct rtl_reg32 AGC_8192F[] = {
    { 0xC78, 0x0FA0001F }, { 0xC78, 0x0FA0011F },
    { 0xC78, 0x0FA0021F }, { 0xC78, 0x0FA0031F },
    { 0xC78, 0x0FA0041F }, { 0xC78, 0x0FA0051F },
    { 0xC78, 0x0F90061F }, { 0xC78, 0x0F80071F },
    { 0xC78, 0x0F70081F }, { 0xC78, 0x0F60091F },
    { 0xC78, 0x0F500A1F }, { 0xC78, 0x0F400B1F },
    { 0xC78, 0x0F300C1F }, { 0xC78, 0x0F200D1F },
    { 0xC78, 0x0F100E1F }, { 0xC78, 0x0F000F1F },
    { 0xC78, 0x0EF0101F }, { 0xC78, 0x0EE0111F },
    { 0xC78, 0x0ED0121F }, { 0xC78, 0x0EC0131F },
    { 0xC78, 0x0EB0141F }, { 0xC78, 0x0EA0151F },
    { 0xC78, 0x0E90161F }, { 0xC78, 0x0E80171F },
    { 0xC78, 0x0E70181F }, { 0xC78, 0x0E60191F },
    { 0xC78, 0x0E501A1F }, { 0xC78, 0x0E401B1F },
    { 0xC78, 0x0E301C1F }, { 0xC78, 0x0C701D1F },
    { 0xC78, 0x0C601E1F }, { 0xC78, 0x0C501F1F },
    { 0xC78, 0x0C40201F }, { 0xC78, 0x0C30211F },
    { 0xC78, 0x0A60221F }, { 0xC78, 0x0A50231F },
    { 0xC78, 0x0A40241F }, { 0xC78, 0x0A30251F },
    { 0xC78, 0x0860261F }, { 0xC78, 0x0850271F },
    { 0xC78, 0x0840281F }, { 0xC78, 0x0830291F },
    { 0xC78, 0x06702A1F }, { 0xC78, 0x06602B1F },
    { 0xC78, 0x06502C1F }, { 0xC78, 0x06402D1F },
    { 0xC78, 0x06302E1F }, { 0xC78, 0x04602F1F },
    { 0xC78, 0x0450301F }, { 0xC78, 0x0440311F },
    { 0xC78, 0x0430321F }, { 0xC78, 0x0260331F },
    { 0xC78, 0x0250341F }, { 0xC78, 0x0240351F },
    { 0xC78, 0x0230361F }, { 0xC78, 0x0050371F },
    { 0xC78, 0x0040381F }, { 0xC78, 0x0030391F },
    { 0xC78, 0x00203A1F }, { 0xC78, 0x00103B1F },
    { 0xC78, 0x00003C1F }, { 0xC78, 0x00003D1F },
    { 0xC78, 0x00003E1F }, { 0xC78, 0x00003F1F },
    { 0xC78, 0x0FA0401F }, { 0xC78, 0x0FA0411F },
    { 0xC78, 0x0FA0421F }, { 0xC78, 0x0FA0431F },
    { 0xC78, 0x0F90441F }, { 0xC78, 0x0F80451F },
    { 0xC78, 0x0F70461F }, { 0xC78, 0x0F60471F },
    { 0xC78, 0x0F50481F }, { 0xC78, 0x0F40491F },
    { 0xC78, 0x0F304A1F }, { 0xC78, 0x0F204B1F },
    { 0xC78, 0x0F104C1F }, { 0xC78, 0x0F004D1F },
    { 0xC78, 0x0EF04E1F }, { 0xC78, 0x0EE04F1F },
    { 0xC78, 0x0ED0501F }, { 0xC78, 0x0EC0511F },
    { 0xC78, 0x0EB0521F }, { 0xC78, 0x0EA0531F },
    { 0xC78, 0x0E90541F }, { 0xC78, 0x0E80551F },
    { 0xC78, 0x0E70561F }, { 0xC78, 0x0E60571F },
    { 0xC78, 0x0E50581F }, { 0xC78, 0x0E40591F },
    { 0xC78, 0x0E305A1F }, { 0xC78, 0x0E205B1F },
    { 0xC78, 0x0E105C1F }, { 0xC78, 0x0C505D1F },
    { 0xC78, 0x0C405E1F }, { 0xC78, 0x0C305F1F },
    { 0xC78, 0x0C20601F }, { 0xC78, 0x0C10611F },
    { 0xC78, 0x0A40621F }, { 0xC78, 0x0A30631F },
    { 0xC78, 0x0A20641F }, { 0xC78, 0x0A10651F },
    { 0xC78, 0x0840661F }, { 0xC78, 0x0830671F },
    { 0xC78, 0x0820681F }, { 0xC78, 0x0810691F },
    { 0xC78, 0x06506A1F }, { 0xC78, 0x06406B1F },
    { 0xC78, 0x06306C1F }, { 0xC78, 0x06206D1F },
    { 0xC78, 0x06106E1F }, { 0xC78, 0x04406F1F },
    { 0xC78, 0x0430701F }, { 0xC78, 0x0420711F },
    { 0xC78, 0x0410721F }, { 0xC78, 0x0240731F },
    { 0xC78, 0x0230741F }, { 0xC78, 0x0220751F },
    { 0xC78, 0x0210761F }, { 0xC78, 0x0030771F },
    { 0xC78, 0x0020781F }, { 0xC78, 0x0010791F },
    { 0xC78, 0x00007A1F }, { 0xC78, 0x00007B1F },
    { 0xC78, 0x00007C1F }, { 0xC78, 0x00007D1F },
    { 0xC78, 0x00007E1F }, { 0xC78, 0x00007F1F },
    { 0xC78, 0x0FA0801F }, { 0xC78, 0x0FA0811F },
    { 0xC78, 0x0FA0821F }, { 0xC78, 0x0FA0831F },
    { 0xC78, 0x0FA0841F }, { 0xC78, 0x0FA0851F },
    { 0xC78, 0x0F90861F }, { 0xC78, 0x0F80871F },
    { 0xC78, 0x0F70881F }, { 0xC78, 0x0F60891F },
    { 0xC78, 0x0F508A1F }, { 0xC78, 0x0F408B1F },
    { 0xC78, 0x0F308C1F }, { 0xC78, 0x0F208D1F },
    { 0xC78, 0x0F108E1F }, { 0xC78, 0x0B908F1F },
    { 0xC78, 0x0B80901F }, { 0xC78, 0x0B70911F },
    { 0xC78, 0x0B60921F }, { 0xC78, 0x0B50931F },
    { 0xC78, 0x0B40941F }, { 0xC78, 0x0B30951F },
    { 0xC78, 0x0B20961F }, { 0xC78, 0x0B10971F },
    { 0xC78, 0x0B00981F }, { 0xC78, 0x0AF0991F },
    { 0xC78, 0x0AE09A1F }, { 0xC78, 0x0AD09B1F },
    { 0xC78, 0x0AC09C1F }, { 0xC78, 0x0AB09D1F },
    { 0xC78, 0x0AA09E1F }, { 0xC78, 0x0A909F1F },
    { 0xC78, 0x0A80A01F }, { 0xC78, 0x0A70A11F },
    { 0xC78, 0x0A60A21F }, { 0xC78, 0x0A50A31F },
    { 0xC78, 0x0A40A41F }, { 0xC78, 0x0A30A51F },
    { 0xC78, 0x0A20A61F }, { 0xC78, 0x0A10A71F },
    { 0xC78, 0x0A00A81F }, { 0xC78, 0x0830A91F },
    { 0xC78, 0x0820AA1F }, { 0xC78, 0x0810AB1F },
    { 0xC78, 0x0800AC1F }, { 0xC78, 0x0640AD1F },
    { 0xC78, 0x0630AE1F }, { 0xC78, 0x0620AF1F },
    { 0xC78, 0x0610B01F }, { 0xC78, 0x0600B11F },
    { 0xC78, 0x0430B21F }, { 0xC78, 0x0420B31F },
    { 0xC78, 0x0410B41F }, { 0xC78, 0x0400B51F },
    { 0xC78, 0x0230B61F }, { 0xC78, 0x0220B71F },
    { 0xC78, 0x0210B81F }, { 0xC78, 0x0200B91F },
    { 0xC78, 0x0000BA1F }, { 0xC78, 0x0000BB1F },
    { 0xC78, 0x0000BC1F }, { 0xC78, 0x0000BD1F },
    { 0xC78, 0x0000BE1F }, { 0xC78, 0x0000BF1F },
    { 0xC50, 0x00E48024 }, { 0xC50, 0x00E48020 },
};

static const struct rtl_rfreg RADIO_A_8192F[] = {
    { 0x00, 0x30000 }, { 0x18, 0x0FC07 },
    { 0x81, 0x0FC00 }, { 0x82, 0x003C0 },
    { 0x84, 0x00005 }, { 0x86, 0xA33A5 },
    { 0x87, 0x00000 }, { 0x88, 0x58010 },
    { 0x8E, 0x64540 }, { 0x8F, 0x282D8 },
    { 0x51, 0x02C06 }, { 0x52, 0x7A007 },
    { 0x53, 0x10061 }, { 0x54, 0x60018 },
    { 0x55, 0x82020 }, { 0x56, 0x08CC6 },
    { 0x57, 0x2CC00 }, { 0x58, 0x00000 },
    { 0x5A, 0x50000 }, { 0x5B, 0x00006 },
    { 0x5C, 0x00015 }, { 0x65, 0x20000 },
    { 0x6E, 0x38319 }, { 0xF5, 0x43180 },
    { 0xEF, 0x00002 }, { 0x33, 0x00301 },
    { 0x33, 0x1032A }, { 0x33, 0x2032A },
    { 0xEF, 0x00000 }, { 0xDF, 0x00002 },
    { 0x35, 0x00000 }, { 0xF0, 0x08008 },
    { 0xEF, 0x00800 }, { 0x33, 0x0040E },
    { 0x33, 0x04845 }, { 0x33, 0x08848 },
    { 0x33, 0x0C84B }, { 0x33, 0x1088A },
    { 0x33, 0x14C50 }, { 0x33, 0x18C8E },
    { 0x33, 0x1CCCD }, { 0x33, 0x20CD0 },
    { 0x33, 0x24CD3 }, { 0x33, 0x28CD6 },
    { 0x33, 0x4002B }, { 0x33, 0x4402E },
    { 0x33, 0x48846 }, { 0x33, 0x4C849 },
    { 0x33, 0x50888 }, { 0x33, 0x54CC6 },
    { 0x33, 0x58CC9 }, { 0x33, 0x5CCCC },
    { 0x33, 0x60CCF }, { 0x33, 0x64CD2 },
    { 0x33, 0x68CD5 }, { 0xEF, 0x00000 },
    { 0xEF, 0x00400 }, { 0x33, 0x01C23 },
    { 0x33, 0x05C23 }, { 0x33, 0x09D23 },
    { 0x33, 0x0DD23 }, { 0x33, 0x11FA3 },
    { 0x33, 0x15FA3 }, { 0x33, 0x19FAB },
    { 0x33, 0x1DFAB }, { 0xEF, 0x00000 },
    { 0xEF, 0x00200 }, { 0x33, 0x00030 },
    { 0x33, 0x04030 }, { 0x33, 0x08030 },
    { 0x33, 0x0C030 }, { 0x33, 0x10030 },
    { 0x33, 0x14030 }, { 0x33, 0x18030 },
    { 0x33, 0x1C030 }, { 0x33, 0x20030 },
    { 0x33, 0x24030 }, { 0x33, 0x28030 },
    { 0x33, 0x2C030 }, { 0x33, 0x30030 },
    { 0x33, 0x34030 }, { 0x33, 0x38030 },
    { 0x33, 0x3C030 }, { 0xEF, 0x00000 },
    { 0xEF, 0x00100 }, { 0x33, 0x44001 },
    { 0x33, 0x48001 }, { 0x33, 0x4C001 },
    { 0x33, 0x50001 }, { 0x33, 0x54001 },
    { 0x33, 0x58001 }, { 0x33, 0x5C001 },
    { 0x33, 0x60001 }, { 0x33, 0x64001 },
    { 0x33, 0x68001 }, { 0x33, 0x6C001 },
    { 0x33, 0x70001 }, { 0x33, 0x74001 },
    { 0x33, 0x78001 }, { 0x33, 0x04000 },
    { 0x33, 0x08000 }, { 0x33, 0x0C000 },
    { 0x33, 0x10000 }, { 0x33, 0x14000 },
    { 0x33, 0x18001 }, { 0x33, 0x1C002 },
    { 0x33, 0x20002 }, { 0x33, 0x24002 },
    { 0x33, 0x28002 }, { 0x33, 0x2C002 },
    { 0x33, 0x30002 }, { 0x33, 0x34002 },
    { 0x33, 0x38002 }, { 0xEF, 0x00000 },
    { 0x84, 0x00000 }, { 0xEF, 0x80010 },
    { 0x30, 0x20000 }, { 0x31, 0x0006F },
    { 0x32, 0x01FF7 }, { 0xEF, 0x00000 },
    { 0x84, 0x00000 }, { 0xEF, 0x80000 },
    { 0x30, 0x30000 }, { 0x31, 0x0006F },
    { 0x32, 0xF1DF3 }, { 0xEF, 0x00000 },
    { 0x84, 0x00000 }, { 0xEF, 0x80000 },
    { 0x30, 0x38000 }, { 0x31, 0x0006F },
    { 0x32, 0xF1FF2 }, { 0xEF, 0x00000 },
    { 0x1B, 0x746CE }, { 0xEF, 0x20000 },
    { 0x33, 0x30000 }, { 0x33, 0x38000 },
    { 0x33, 0x70000 }, { 0x33, 0x78000 },
    { 0xEF, 0x00000 }, { 0xDF, 0x08000 },
    { 0xB0, 0xFFBCB }, { 0xB3, 0x06000 },
    { 0xB7, 0x18DF0 }, { 0xB8, 0x38FF0 },
    { 0xC9, 0x00600 }, { 0xDF, 0x00000 },
    { 0xB1, 0x33B8F }, { 0xB2, 0x33762 },
    { 0xB4, 0x141F0 }, { 0xB5, 0x14080 },
    { 0xB6, 0x12425 }, { 0xB9, 0xC0008 },
    { 0xBA, 0x40005 }, { 0xC2, 0x02C01 },
    { 0xC3, 0x0000B }, { 0xC4, 0x81E2F },
    { 0xC5, 0x5C28F }, { 0xC6, 0x000A0 },
    { 0xCA, 0x02000 }, { 0xFE, 0x00000 },
    { 0x18, 0x08C07 }, { 0xFE, 0x00000 },
    { 0xFE, 0x00000 }, { 0xFE, 0x00000 },
    { 0x00, 0x31DD5 },
};

static const struct rtl_rfreg RADIO_B_8192F[] = {
    { 0x00, 0x30000 }, { 0x81, 0x0FC00 },
    { 0x82, 0x003C0 }, { 0x84, 0x00005 },
    { 0x86, 0xA33A5 }, { 0x87, 0x00000 },
    { 0x88, 0x58010 }, { 0x8E, 0x64540 },
    { 0x8F, 0x282D8 }, { 0x51, 0x02C06 },
    { 0x52, 0x7A007 }, { 0x53, 0x10061 },
    { 0x54, 0x60018 }, { 0x55, 0x82020 },
    { 0x56, 0x08CC6 }, { 0x57, 0x2CC00 },
    { 0x58, 0x00000 }, { 0x5A, 0x50000 },
    { 0x5B, 0x00006 }, { 0x5C, 0x00015 },
    { 0x65, 0x20000 }, { 0x6E, 0x38319 },
    { 0xF5, 0x43180 }, { 0xEF, 0x00002 },
    { 0x33, 0x00301 }, { 0x33, 0x1032A },
    { 0x33, 0x2032A }, { 0xEF, 0x00000 },
    { 0xDF, 0x00002 }, { 0x35, 0x00000 },
    { 0xF0, 0x08008 }, { 0xEF, 0x00800 },
    { 0x33, 0x0040E }, { 0x33, 0x04845 },
    { 0x33, 0x08848 }, { 0x33, 0x0C84B },
    { 0x33, 0x1088A }, { 0x33, 0x14CC8 },
    { 0x33, 0x18CCB }, { 0x33, 0x1CCCE },
    { 0x33, 0x20CD1 }, { 0x33, 0x24CD4 },
    { 0x33, 0x28CD7 }, { 0x33, 0x4002B },
    { 0x33, 0x4402E }, { 0x33, 0x48846 },
    { 0x33, 0x4C849 }, { 0x33, 0x50888 },
    { 0x33, 0x54CC6 }, { 0x33, 0x58CC9 },
    { 0x33, 0x5CCCC }, { 0x33, 0x60CCF },
    { 0x33, 0x64CD2 }, { 0x33, 0x68CD5 },
    { 0xEF, 0x00000 }, { 0xEF, 0x00400 },
    { 0x33, 0x01D23 }, { 0x33, 0x05D23 },
    { 0x33, 0x09FA3 }, { 0x33, 0x0DFA3 },
    { 0x33, 0x11D2B }, { 0x33, 0x15D2B },
    { 0x33, 0x19FAB }, { 0x33, 0x1DFAB },
    { 0xEF, 0x00000 }, { 0xEF, 0x00200 },
    { 0x33, 0x00030 }, { 0x33, 0x04030 },
    { 0x33, 0x08030 }, { 0x33, 0x0C030 },
    { 0x33, 0x10030 }, { 0x33, 0x14030 },
    { 0x33, 0x18030 }, { 0x33, 0x1C030 },
    { 0x33, 0x20030 }, { 0x33, 0x24030 },
    { 0x33, 0x28030 }, { 0x33, 0x2C030 },
    { 0x33, 0x30030 }, { 0x33, 0x34030 },
    { 0x33, 0x38030 }, { 0x33, 0x3C030 },
    { 0xEF, 0x00000 }, { 0xEF, 0x00100 },
    { 0x33, 0x44000 }, { 0x33, 0x48000 },
    { 0x33, 0x4C000 }, { 0x33, 0x50000 },
    { 0x33, 0x54000 }, { 0x33, 0x58000 },
    { 0x33, 0x5C000 }, { 0x33, 0x60000 },
    { 0x33, 0x64000 }, { 0x33, 0x68000 },
    { 0x33, 0x6C000 }, { 0x33, 0x70000 },
    { 0x33, 0x74000 }, { 0x33, 0x78000 },
    { 0x33, 0x04000 }, { 0x33, 0x08000 },
    { 0x33, 0x0C000 }, { 0x33, 0x10000 },
    { 0x33, 0x14000 }, { 0x33, 0x18000 },
    { 0x33, 0x1C001 }, { 0x33, 0x20001 },
    { 0x33, 0x24001 }, { 0x33, 0x28001 },
    { 0x33, 0x2C001 }, { 0x33, 0x30001 },
    { 0x33, 0x34001 }, { 0x33, 0x38001 },
    { 0xEF, 0x00000 }, { 0x84, 0x00000 },
    { 0xEF, 0x80010 }, { 0x30, 0x20000 },
    { 0x31, 0x0006F }, { 0x32, 0x01FF7 },
    { 0xEF, 0x00000 }, { 0x84, 0x00000 },
    { 0xEF, 0x80000 }, { 0x30, 0x30000 },
    { 0x31, 0x0006F }, { 0x32, 0xF1DF3 },
    { 0xEF, 0x00000 }, { 0x84, 0x00000 },
    { 0xEF, 0x80000 }, { 0x30, 0x38000 },
    { 0x31, 0x0006F }, { 0x32, 0xF1FF2 },
    { 0xEF, 0x00000 }, { 0x1B, 0x746CE },
    { 0xEF, 0x20000 }, { 0x33, 0x30000 },
    { 0x33, 0x38000 }, { 0x33, 0x70000 },
    { 0x33, 0x78000 }, { 0xEF, 0x00000 },
    { 0x00, 0x31DD5 },
};

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

bool rtl_init_tables(enum rtl_chip chip, struct rtl_tables *out)
{
    memset(out, 0, sizeof(*out));
    if (chip == RTL_CHIP_8192F) {
        out->mac = MAC_8192F;
        out->mac_count = COUNT(MAC_8192F);
        out->phy = PHY_8192F;
        out->phy_count = COUNT(PHY_8192F);
        out->agc = AGC_8192F;
        out->agc_count = COUNT(AGC_8192F);
        out->radio = RADIO_A_8192F;
        out->radio_count = COUNT(RADIO_A_8192F);
        out->radio_b = RADIO_B_8192F;
        out->radio_b_count = COUNT(RADIO_B_8192F);
        return true;
    }
    if (chip != RTL_CHIP_8188E)
        return false;
    out->mac = MAC_8188E;
    out->mac_count = COUNT(MAC_8188E);
    out->phy = PHY_8188E;
    out->phy_count = COUNT(PHY_8188E);
    out->agc = AGC_8188E;
    out->agc_count = COUNT(AGC_8188E);
    out->radio = RADIO_A_8188E;
    out->radio_count = COUNT(RADIO_A_8188E);
    return true;
}
