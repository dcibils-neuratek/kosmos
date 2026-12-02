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
