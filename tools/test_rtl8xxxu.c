/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Realtek's rtl8xxxu chips in bytes, held on the host: the USB table, the
 * firmware header, the transmit descriptor and the receive one.
 *
 * Nothing in QEMU speaks like these chips, so every expected byte here is
 * worked out by hand from Linux's `drivers/net/wireless/realtek/rtl8xxxu/`
 * (master 2f77c666) - the reasoning beside each - and the firmware headers
 * are the first 32 bytes of linux-firmware's own files. A receive buffer is
 * handed over ending exactly where a page the process may not touch
 * begins, so a read one byte past it stops the test with a fault - the
 * same guard AddressSanitizer would give, without needing it (its runtime
 * does not start on this Mac).
 *
 * Same split as `tools/test_tg3decode.c`, for the same reason.
 */

#define _DARWIN_C_SOURCE        /* MAP_ANON under -std=c11 */
#define _DEFAULT_SOURCE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../user/drivers/net/rtl8xxxu_decode.h"
#include "../user/drivers/net/rtl8xxxu.h"

static int checks;
static int fails;

/* Word `n` of a transmit descriptor, little-endian. */
static uint32_t desc_word(const uint8_t *d, unsigned n)
{
    return (uint32_t)d[4 * n] | (uint32_t)d[4 * n + 1] << 8
           | (uint32_t)d[4 * n + 2] << 16 | (uint32_t)d[4 * n + 3] << 24;
}

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  %s\n", what);
    }
}

static void check_bytes(const uint8_t *got, const uint8_t *want, size_t n, const char *what)
{
    int same = memcmp(got, want, n) == 0;
    check(same, what);
    if (!same) {
        printf("    got ");
        for (size_t i = 0; i < n; i++)
            printf("%02x%s", got[i], (i % 4 == 3) ? " " : "");
        printf("\n    want");
        for (size_t i = 0; i < n; i++)
            printf("%s%02x", (i % 4 == 0) ? " " : "", want[i]);
        printf("\n");
    }
}

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}

/*---------------------------------------------------------------- USB table */

static void test_usb_ids(void)
{
    struct rtl_chip_info c;

    /* The TL-WN725N v2 and v3 enumerate with Realtek's own 0bda:8179. */
    check(rtl_chip_from_usb(0x0BDA, 0x8179, &c) && c.chip == RTL_CHIP_8188E,
          "0bda:8179 is an 8188E");
    check(rtl_chip_from_usb(0x0BDA, 0xF192, &c) && c.chip == RTL_CHIP_8192F,
          "0bda:f192 is an 8192F");
    check(rtl_chip_from_usb(0x2357, 0x0135, &c) && c.chip == RTL_CHIP_8192F,
          "2357:0135 (TL-WN823N V2) is an 8192F");
    check(rtl_chip_from_usb(0x2357, 0x010C, &c) && c.chip == RTL_CHIP_8188E,
          "2357:010c (TL-WN722N v2) is an 8188E");
    check(rtl_chip_from_usb(0x7392, 0xB811, &c) && c.chip == RTL_CHIP_8188E,
          "7392:b811 (EW-7811Un V2) is an 8188E");
    check(rtl_chip_from_usb(0x2001, 0x3328, &c) && c.chip == RTL_CHIP_8192F,
          "2001:3328, the table's last 8192F row");
    check(rtl_chip_from_usb(0x0BDA, 0xFFEF, &c) && c.chip == RTL_CHIP_8188E,
          "0bda:ffef, the table's last 8188E row");
    /* 0bda:8178 is an RTL8192CU, 0bda:f179 an RTL8188FU: the family's,
     * not one of ours. */
    check(!rtl_chip_from_usb(0x0BDA, 0x8178, &c) && c.chip == RTL_CHIP_NONE,
          "0bda:8178 (8192CU) is not ours");
    check(!rtl_chip_from_usb(0x0BDA, 0xF179, &c) && c.chip == RTL_CHIP_NONE,
          "0bda:f179 (8188FU) is not ours");
    check(!rtl_chip_from_usb(0x8179, 0x0BDA, &c), "vendor and product swapped is not ours");
    check(!rtl_chip_from_usb(0, 0, &c) && c.firmware == NULL, "0000:0000 is nothing, zeroed");

    check(rtl_chip_info(RTL_CHIP_8188E, &c), "8188E info");
    check(strcmp(c.firmware, "rtlwifi/rtl8188eufw.bin") == 0, "8188E firmware name");
    check(c.tx_desc_bytes == 32 && c.rx_desc_bytes == 24, "8188E descriptor sizes");
    check(c.page_bytes == 128 && c.tx_pages == 0xA9, "8188E pages");
    check(c.pages_hi == 0x29 && c.pages_lo == 0x1C && c.pages_norm == 0x1C, "8188E queues' pages");
    check(c.rx_align == 128 && c.rf_paths == 1 && c.fw_block_bytes == 196, "8188E align, paths, block");

    check(rtl_chip_info(RTL_CHIP_8192F, &c), "8192F info");
    check(strcmp(c.firmware, "rtlwifi/rtl8192fufw.bin") == 0, "8192F firmware name");
    check(c.tx_desc_bytes == 40 && c.rx_desc_bytes == 24, "8192F descriptor sizes");
    check(c.page_bytes == 256 && c.tx_pages == 0xF7, "8192F pages");
    check(c.pages_hi == 8 && c.pages_lo == 8 && c.pages_norm == 8, "8192F queues' pages");
    check(c.rx_align == 8 && c.rf_paths == 2 && c.fw_block_bytes == 254, "8192F align, paths, block");
    check(!rtl_chip_info(RTL_CHIP_NONE, &c), "no info for NONE");
}

/*----------------------------------------------------------------- firmware */

/* linux-firmware `rtlwifi/rtl8188eufw.bin`, 15262 bytes, sha256 2ff74315...:
 * signature 0x88E1, category 10h, version 28.0, 5 May 14:27 as written,
 * ramcodesize 0x3B7E - which is the file less its header, exactly. */
static const uint8_t FW_8188E_HEAD[32] = {
    0xe1, 0x88, 0x10, 0x00, 0x1c, 0x00, 0x00, 0x00,
    0x05, 0x05, 0x14, 0x27, 0x7e, 0x3b, 0x00, 0x00,
    0xa5, 0x4b, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};
#define FW_8188E_BYTES 15262u

/* `rtlwifi/rtl8192fufw.bin`, 31136 bytes, sha256 3001f8b5...: signature
 * 0x92F1, version 7.3, ramcodesize 0x7980, again the file less 32. */
static const uint8_t FW_8192F_HEAD[32] = {
    0xf1, 0x92, 0x10, 0x00, 0x07, 0x00, 0x03, 0x00,
    0x06, 0x22, 0x17, 0x50, 0x80, 0x79, 0x02, 0x00,
};
#define FW_8192F_BYTES 31136u

static uint8_t fw_file[32 + 8 * 4096 + 1];

static void test_firmware(void)
{
    struct rtl_firmware fw;

    memset(fw_file, 0, sizeof(fw_file));
    memcpy(fw_file, FW_8188E_HEAD, 32);
    check(rtl_parse_firmware(RTL_CHIP_8188E, fw_file, FW_8188E_BYTES, &fw) == RTL_OK,
          "8188E firmware accepted");
    check(fw.signature == 0x88E1 && fw.version == 28 && fw.subversion == 0,
          "8188E firmware 0x88E1 version 28.0");
    check(fw.month == 5 && fw.day == 5 && fw.hour == 0x14 && fw.minute == 0x27,
          "8188E firmware's date fields");
    check(fw.category == 0x10 && fw.function == 0, "8188E category and function");
    check(fw.code_at == 32 && fw.code_bytes == 15230 && fw.ramcode_bytes == 15230,
          "8188E code after 32 bytes, 15230 of it, as ramcodesize says");
    /* 15230 / 4096 = 3 whole pages and 2942 bytes over: four writes. */
    check(fw.pages == 4, "8188E firmware is four pages");
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, FW_8188E_BYTES, &fw) == RTL_ERR_SIGNATURE,
          "8188E firmware refused for an 8192F");

    memset(fw_file, 0, sizeof(fw_file));
    memcpy(fw_file, FW_8192F_HEAD, 32);
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, FW_8192F_BYTES, &fw) == RTL_OK,
          "8192F firmware accepted");
    check(fw.signature == 0x92F1 && fw.version == 7 && fw.subversion == 3,
          "8192F firmware 0x92F1 version 7.3");
    check(fw.code_bytes == 31104 && fw.ramcode_bytes == 31104, "8192F code is 31104 bytes");
    /* 31104 = 7 * 4096 + 2432: eight writes, the most the field numbers. */
    check(fw.pages == 8, "8192F firmware is eight pages");
    check(rtl_parse_firmware(RTL_CHIP_8188E, fw_file, FW_8192F_BYTES, &fw) == RTL_ERR_SIGNATURE,
          "8192F firmware refused for an 8188E");

    /* The cut nibble is ignored, as Linux's `& 0xfff0` ignores it. */
    fw_file[0] = 0xF7;
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, FW_8192F_BYTES, &fw) == RTL_OK,
          "signature 0x92F7 is still the 8192F's");
    fw_file[0] = 0x01;
    fw_file[1] = 0x93;
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, FW_8192F_BYTES, &fw) == RTL_ERR_SIGNATURE,
          "signature 0x9301 refused");
    memcpy(fw_file, FW_8192F_HEAD, 32);

    /* Exactly eight pages is the limit; one byte more is a ninth. */
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 32 + 8 * 4096, &fw) == RTL_OK && fw.pages == 8,
          "32 KB of code is eight pages, accepted");
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 32 + 8 * 4096 + 1, &fw) == RTL_ERR_TOO_BIG,
          "32 KB and a byte refused");
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 33, &fw) == RTL_OK && fw.pages == 1
          && fw.code_bytes == 1, "one byte of code is one page");

    /* Too short: a header with no code, half a header, nothing. */
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 32, &fw) == RTL_ERR_SHORT,
          "a header alone refused");
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 10, &fw) == RTL_ERR_SHORT,
          "ten bytes refused");
    check(rtl_parse_firmware(RTL_CHIP_8192F, fw_file, 0, &fw) == RTL_ERR_SHORT,
          "nothing refused");
    check(rtl_parse_firmware(RTL_CHIP_NONE, fw_file, FW_8192F_BYTES, &fw) == RTL_ERR_CHIP,
          "no chip, no firmware");
}

/*--------------------------------------------------------------- transmit */

/* A probe request to everybody (9.3.3.9): FC 40h 00h, addr1 and addr3
 * broadcast, sequence number 5 (seq_ctrl 0x0050), 64 bytes in all. */
static uint8_t probe[64];

static void make_probe(void)
{
    static const uint8_t head[24] = {
        0x40, 0x00, 0x00, 0x00,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x00,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0x50, 0x00,
    };
    memset(probe, 0, sizeof(probe));
    memcpy(probe, head, 24);
}

static void test_tx(void)
{
    struct rtl_tx_opts o;
    uint8_t d[48];

    make_probe();

    /*
     * The probe request on an 8192F, `rtl8xxxu_tx` then `_fill_txdesc_v2`:
     *   pkt_size 64 = 40 00; pkt_offset 40 = 28; txdw0 only BMC (the
     *   8192F gets no OWN/FS/LS) = 01.
     *   word 1: TXDESC_QUEUE_MGNT 12h << 8 = 0x00001200; macid 0.
     *   word 2: TXDESC40_AGG_BREAK, bit 16 = 0x00010000.
     *   word 3: TXDESC40_USE_DRIVER_RATE, bit 8 = 0x00000100.
     *   word 4: rate 0 (1 Mb/s), 6 << 18 | RETRY_LIMIT_ENABLE bit 17
     *           = 0x00180000 | 0x00020000 = 0x001A0000.
     *   words 5, 6, 8: 0.  word 9: seq 5 << 12 = 0x00005000.
     *   checksum: the 16-bit words of bytes 0-31 XORed -
     *     0040 ^ 0128 ^ 1200 ^ 0001 ^ 0100 ^ 001A = 1273 -
     *   and inverted for the 8192F: ~1273 = ED8C, so 8c ed.
     */
    static const uint8_t want_8192f_mgmt[40] = {
        0x40, 0x00, 0x28, 0x01,  0x00, 0x12, 0x00, 0x00,
        0x00, 0x00, 0x01, 0x00,  0x00, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x1a, 0x00,  0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x8c, 0xed, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x00, 0x50, 0x00, 0x00,
    };
    memset(&o, 0, sizeof(o));
    memset(d, 0xAA, sizeof(d));
    check(rtl_build_tx_desc(RTL_CHIP_8192F, probe, 64, &o, d, sizeof(d)) == 40,
          "8192F probe request: 40 bytes");
    check_bytes(d, want_8192f_mgmt, 40, "8192F probe request descriptor");
    check(d[40] == 0xAA, "8192F descriptor writes nothing past 40");
    check((uint16_t)~rtl_tx_desc_csum(d) == (uint16_t)(d[28] | d[29] << 8),
          "8192F stored checksum is the inverted XOR");

    /*
     * The same frame on an 8188E, `_fill_txdesc_v3`:
     *   40 00, pkt_offset 32 = 20, txdw0 OWN|FS|LS|BMC = 80|08|04|01 = 8d.
     *   word 1: 0x00001200 (no macid in v3).
     *   word 2: AGG_BREAK | ANTENNA_SELECT_A | _B = 0x00010000 | bits 24,
     *           25 = 0x03010000.
     *   word 3: seq 5 << 16 = 0x00050000.
     *   word 4: TXDESC32_USE_DRIVER_RATE, bit 8 = 0x00000100.
     *   word 5: rate 0, 6 << 18 | bit 17 = 0x001A0000.
     *   word 6: 0.  txdw7: ANTENNA_SELECT_C >> 16 = 0x2000.
     *   checksum: 0040 ^ 8D20 ^ 1200 ^ 0301 ^ 0005 ^ 0100 ^ 001A ^ 2000
     *     = BD7E, not inverted: 7e bd.
     */
    static const uint8_t want_8188e_mgmt[32] = {
        0x40, 0x00, 0x20, 0x8d,  0x00, 0x12, 0x00, 0x00,
        0x00, 0x00, 0x01, 0x03,  0x00, 0x00, 0x05, 0x00,
        0x00, 0x01, 0x00, 0x00,  0x00, 0x00, 0x1a, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x7e, 0xbd, 0x00, 0x20,
    };
    memset(d, 0xAA, sizeof(d));
    check(rtl_build_tx_desc(RTL_CHIP_8188E, probe, 64, &o, d, sizeof(d)) == 32,
          "8188E probe request: 32 bytes");
    check_bytes(d, want_8188e_mgmt, 32, "8188E probe request descriptor");
    check(d[32] == 0xAA, "8188E descriptor writes nothing past 32");
    check(rtl_tx_desc_csum(d) == (uint16_t)(d[28] | d[29] << 8),
          "8188E stored checksum is the XOR");
    /* The checksum skips its own field: whatever is there, same answer. */
    d[28] = 0x12;
    d[29] = 0x34;
    check(rtl_tx_desc_csum(d) == 0xBD7E, "checksum ignores its own field");

    /*
     * A data frame to the access point on an 8192F: FC 08h 01h (data, To
     * DS), addr1 the BSSID, addr3 broadcast - an ARP request - so the DA
     * is addr3 and multicast. Sequence 0x123 (seq_ctrl 0x1230), 100 bytes,
     * macid 1, hardware sequence, CCMP in the chip, best effort.
     *   64 00 28 01.
     *   word 1: queue BE 0 | TXDESC_SEC_AES 0x00C00000 | macid 1 = 0x00C00001.
     *   word 2: 0x00010000.  word 3: 0 (no USE_DRIVER_RATE for data).
     *   word 4: 0x1F << TXDESC40_DATA_RATE_FB_SHIFT 8 = 0x00001F00.
     *   word 8: TXDESC40_HW_SEQ_ENABLE bit 15 = 0x00008000.
     *   word 9: 0x123 << 12 = 0x00123000.
     *   checksum: 0064 ^ 0128 ^ 0001 ^ 00C0 ^ 0001 ^ 1F00 = 1E8C; ~ = E173.
     */
    static const uint8_t want_8192f_data[40] = {
        0x64, 0x00, 0x28, 0x01,  0x01, 0x00, 0xc0, 0x00,
        0x00, 0x00, 0x01, 0x00,  0x00, 0x00, 0x00, 0x00,
        0x00, 0x1f, 0x00, 0x00,  0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x73, 0xe1, 0x00, 0x00,
        0x00, 0x80, 0x00, 0x00,  0x00, 0x30, 0x12, 0x00,
    };
    static const uint8_t data_head[24] = {
        0x08, 0x01, 0x00, 0x00,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x01,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x00,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0x30, 0x12,
    };
    uint8_t frame[100];
    memset(frame, 0, sizeof(frame));
    memcpy(frame, data_head, 24);
    memset(&o, 0, sizeof(o));
    o.ac_queue = RTL_QUEUE_BE;
    o.macid = 1;
    o.hw_seq = true;
    o.security = RTL_SEC_AES;
    memset(d, 0xAA, sizeof(d));
    check(rtl_build_tx_desc(RTL_CHIP_8192F, frame, 100, &o, d, sizeof(d)) == 40,
          "8192F data frame: 40 bytes");
    check_bytes(d, want_8192f_data, 40, "8192F data frame descriptor");

    /* Before the join, a data frame on an 8192F goes at the driver's rate:
     * USE_DRIVER_RATE in word 3, the rate and six retries in word 4. */
    o.driver_rate = true;
    o.rate = RTL_RATE_24M;
    o.security = RTL_SEC_NONE;
    rtl_build_tx_desc(RTL_CHIP_8192F, frame, 100, &o, d, sizeof(d));
    check((desc_word(d, 3) & (1u << 8)) != 0,
          "8192F data before the join: USE_DRIVER_RATE");
    check(desc_word(d, 4) == (RTL_RATE_24M | 6u << 18 | 1u << 17),
          "8192F data before the join: 24 Mbit/s, six retries");
    o.driver_rate = false;
    rtl_build_tx_desc(RTL_CHIP_8192F, frame, 100, &o, d, sizeof(d));
    check((desc_word(d, 3) & (1u << 8)) == 0 && desc_word(d, 4) == 0x1Fu << 8,
          "8192F data after the join: the firmware's rate, fallback to 0x1F");

    /*
     * A QoS data frame on an 8188E: FC 88h 01h, addr3 unicast
     * 02:00:00:00:00:09, sequence 7 (0x0070), 512 bytes, video, the rate
     * adaptation's MCS7 (13h) at stage 3, short preamble.
     *   00 02 20 8c (OWN|FS|LS, no BMC).
     *   word 1: VI 5 << 8 = 0x00000500.
     *   word 2: 0x03010000.  word 3: 7 << 16 = 0x00070000.
     *   word 4: USE_DRIVER_RATE 0x100 | 3 << 15 = 0x18000 | QOS 0x40 |
     *           SHORT_PREAMBLE bit 24 = 0x01018140.
     *   word 5: 13h | 0x0001FF00 = 0x0001FF13.  txdw7 0x2000.
     *   checksum: 0200 ^ 8C20 ^ 0500 ^ 0301 ^ 0007 ^ 8140 ^ 0101 ^ FF13 ^
     *     0001 ^ 2000 = D775.
     */
    static const uint8_t want_8188e_qos[32] = {
        0x00, 0x02, 0x20, 0x8c,  0x00, 0x05, 0x00, 0x00,
        0x00, 0x00, 0x01, 0x03,  0x00, 0x00, 0x07, 0x00,
        0x40, 0x81, 0x01, 0x01,  0x13, 0xff, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x75, 0xd7, 0x00, 0x20,
    };
    static uint8_t qos[512];
    static const uint8_t qos_head[24] = {
        0x88, 0x01, 0x00, 0x00,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x01,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x00,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x09,
        0x70, 0x00,
    };
    memcpy(qos, qos_head, 24);
    memset(&o, 0, sizeof(o));
    o.ac_queue = RTL_QUEUE_VI;
    o.rate = 0x13;
    o.pt_stage = 3;
    o.short_preamble = true;
    check(rtl_build_tx_desc(RTL_CHIP_8188E, qos, 512, &o, d, sizeof(d)) == 32,
          "8188E QoS data frame: 32 bytes");
    check_bytes(d, want_8188e_qos, 32, "8188E QoS data frame descriptor");

    /* Without To DS the DA is addr1: the same QoS frame, FC 88h 00h, to
     * a unicast addr1, is not multicast even with a multicast addr3. */
    qos[1] = 0x00;
    qos[16] = 0x01;
    rtl_build_tx_desc(RTL_CHIP_8188E, qos, 512, &o, d, sizeof(d));
    check(d[3] == 0x8C, "without To DS: DA is addr1, unicast");
    qos[1] = 0x01;
    rtl_build_tx_desc(RTL_CHIP_8188E, qos, 512, &o, d, sizeof(d));
    check(d[3] == 0x8D, "To DS frame: DA is addr3, multicast");

    /* A beacon goes to the beacon queue, 10h << 8. */
    probe[0] = 0x80;
    memset(&o, 0, sizeof(o));
    rtl_build_tx_desc(RTL_CHIP_8192F, probe, 64, &o, d, sizeof(d));
    check(d[5] == 0x10 && d[4] == 0, "a beacon is queued as TXDESC_QUEUE_BEACON");
    /* RC4 sets word 1's bit 22. */
    probe[0] = 0x40;
    o.security = RTL_SEC_RC4;
    rtl_build_tx_desc(RTL_CHIP_8188E, probe, 64, &o, d, sizeof(d));
    check(d[6] == 0x40 && d[5] == 0x12, "RC4 is TXDESC_SEC_RC4, queue kept");
    o.security = RTL_SEC_NONE;

    /* What is refused. */
    probe[0] = 0xB4;                    /* RTS, a control frame */
    check(rtl_build_tx_desc(RTL_CHIP_8192F, probe, 64, &o, d, sizeof(d)) == RTL_ERR_FRAME,
          "a control frame refused");
    probe[0] = 0x40;
    check(rtl_build_tx_desc(RTL_CHIP_8192F, probe, 64, &o, d, 39) == RTL_ERR_SHORT,
          "39 bytes of room refused on an 8192F");
    check(rtl_build_tx_desc(RTL_CHIP_8188E, probe, 64, &o, d, 32) == 32,
          "32 bytes of room enough on an 8188E");
    check(rtl_build_tx_desc(RTL_CHIP_8188E, probe, 23, &o, d, sizeof(d)) == RTL_ERR_SHORT,
          "a frame shorter than its header refused");
    check(rtl_build_tx_desc(RTL_CHIP_8192F, probe, 65535 - 40, &o, d, sizeof(d)) == 40,
          "65495 bytes fits beside a 40-byte descriptor");
    check(d[0] == 0xD7 && d[1] == 0xFF, "pkt_size 65495 = FFD7");
    check(rtl_build_tx_desc(RTL_CHIP_8192F, probe, 65535 - 40 + 1, &o, d, sizeof(d))
          == RTL_ERR_TOO_BIG, "65496 bytes refused on an 8192F");
    check(rtl_build_tx_desc(RTL_CHIP_NONE, probe, 64, &o, d, sizeof(d)) == RTL_ERR_CHIP,
          "no chip, no descriptor");

    /*
     * **What the joined station sends** (`xhci.c`, `wifi_send`): a plain
     * data frame to the access point on an 8188E, CCMP in the chip - FC
     * 08h 41h (data; To DS, Protected), addr3 a unicast DA, sequence 42
     * (seq_ctrl 0x02A0), 60 bytes with its CCMP header, best effort, at a
     * fixed 24 Mb/s (DESC_RATE_24M 08h) and stage 0: `rtl8xxxu_tx` and
     * `_fill_txdesc_v3` with `ra->decision_rate` 08h.
     *   3c 00 20 8c (OWN|FS|LS, unicast).
     *   word 1: BE 0 << 8 | TXDESC_SEC_AES 0x00C00000 = 0x00C00000.
     *   word 2: AGG_BREAK | ANTENNA_SELECT_A | _B = 0x03010000.
     *   word 3: 42 << 16 = 0x002A0000.
     *   word 4: USE_DRIVER_RATE 0x100, PT stage 0 = 0x00000100.
     *   word 5: 08h | 0x0001FF00 = 0x0001FF08.  txdw7 0x2000.
     *   checksum: 003C ^ 8C20 ^ 00C0 ^ 0301 ^ 002A ^ 0100 ^ FF08 ^ 0001 ^
     *     2000 = 51FE.
     */
    static const uint8_t want_8188e_ccmp[32] = {
        0x3c, 0x00, 0x20, 0x8c,  0x00, 0x00, 0xc0, 0x00,
        0x00, 0x00, 0x01, 0x03,  0x00, 0x00, 0x2a, 0x00,
        0x00, 0x01, 0x00, 0x00,  0x08, 0xff, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00,  0xfe, 0x51, 0x00, 0x20,
    };
    static const uint8_t ccmp_head[24] = {
        0x08, 0x41, 0x00, 0x00,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x01,
        0x00, 0xe0, 0x4c, 0x81, 0x88, 0x01,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x09,
        0xa0, 0x02,
    };
    memset(frame, 0, sizeof(frame));
    memcpy(frame, ccmp_head, 24);
    memset(&o, 0, sizeof(o));
    o.ac_queue = RTL_QUEUE_BE;
    o.rate = RTL_RATE_24M;
    o.security = RTL_SEC_AES;
    memset(d, 0xAA, sizeof(d));
    check(rtl_build_tx_desc(RTL_CHIP_8188E, frame, 60, &o, d, sizeof(d)) == 32,
          "8188E CCMP data frame: 32 bytes");
    check_bytes(d, want_8188e_ccmp, 32, "8188E CCMP data frame descriptor, as Linux lays it");
    /* The negative control: the same frame with the cipher left out must
     * not pass for it - word 1's bits 22-23 are what the chip encrypts by. */
    o.security = RTL_SEC_NONE;
    rtl_build_tx_desc(RTL_CHIP_8188E, frame, 60, &o, d, sizeof(d));
    check(memcmp(d, want_8188e_ccmp, 32) != 0 && d[6] == 0x00,
          "control: without TXDESC_SEC_AES the descriptor differs, and is caught");
}

/*------------------------------------------------------------------- CCMP */

/*
 * The CCMP header as mac80211 builds it for this family (`ccmp_pn2hdr`,
 * `net/mac80211/wpa.c`): PN0 PN1 00 (keyid << 6 | ExtIV 20h) PN2 PN3 PN4
 * PN5, after the 802.11 header, the Protected bit set; and a frame the
 * chip decrypted put back as it was sent, its packet number read.
 */
static void test_ccmp(void)
{
    static const uint8_t head[24] = {
        0x08, 0x01, 0x00, 0x00,
        0x02, 0x4b, 0x4f, 0x53, 0x57, 0x01,
        0x00, 0xe0, 0x4c, 0x81, 0x88, 0x01,
        0x02, 0x00, 0x00, 0x00, 0x00, 0x09,
        0x10, 0x00,
    };
    static const uint8_t iv_1[8] = { 0x01, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00 };
    static const uint8_t iv_big[8] = { 0xbc, 0x9a, 0x00, 0xa0, 0x78, 0x56, 0x34, 0x12 };
    uint8_t plain[40], out[64], back[64];
    size_t start = 0, n = 0;
    uint64_t pn = 0;
    unsigned key = 9;

    memcpy(plain, head, 24);
    for (unsigned i = 24; i < 40; i++)
        plain[i] = (uint8_t)i;

    check(rtl_80211_hdrlen(plain, 40) == 24, "a plain data header is 24 bytes");
    plain[0] = 0x88;
    check(rtl_80211_hdrlen(plain, 40) == 26, "a QoS data header is 26");
    plain[1] = 0x83;
    check(rtl_80211_hdrlen(plain, 40) == 36, "four addresses, QoS, HT Control: 36");
    plain[0] = 0xB4;
    check(rtl_80211_hdrlen(plain, 40) == 0, "a control frame has none here");
    memcpy(plain, head, 24);

    check(rtl_ccmp_wrap(out, sizeof(out), plain, 40, 1, 0) == 48, "wrapped: 8 bytes more");
    check(out[1] == 0x41 && memcmp(out, plain, 1) == 0 && memcmp(out + 2, plain + 2, 22) == 0,
          "the header kept, the Protected bit set");
    check_bytes(out + 24, iv_1, 8, "PN 1, key 0: 01 00 00 20 00 00 00 00");
    check(memcmp(out + 32, plain + 24, 16) == 0, "the body after the CCMP header");
    check(rtl_ccmp_wrap(out, sizeof(out), plain, 40, 0x123456789ABCull, 2) == 48,
          "a 48-bit PN, key 2");
    check_bytes(out + 24, iv_big, 8, "PN 123456789ABC, key 2: bc 9a 00 a0 78 56 34 12");
    check(rtl_ccmp_wrap(out, sizeof(out), plain, 40, 0, 0) == RTL_ERR_MALFORMED
          && rtl_ccmp_wrap(out, sizeof(out), plain, 40, RTL_PN_MAX + 1, 0) == RTL_ERR_MALFORMED
          && rtl_ccmp_wrap(out, sizeof(out), plain, 40, 1, 4) == RTL_ERR_MALFORMED,
          "PN 0, PN past 48 bits and key 4 refused");
    check(rtl_ccmp_wrap(out, 47, plain, 40, 1, 0) == RTL_ERR_TOO_BIG, "no room refused");

    /* What the chip hands up: the wrapped frame, the MIC on its end. */
    memcpy(back, out, 48);
    memset(back + 48, 0xEE, 8);
    check(rtl_ccmp_unwrap(back, 56, &start, &n, &pn, &key) == RTL_OK
          && start == 8 && n == 40, "unwrapped: 16 bytes fewer, starting 8 in");
    check(memcmp(back + start, plain, 40) == 0, "the frame as it was sent, Protected cleared");
    check(pn == 0x123456789ABCull && key == 2, "its packet number and key id read");

    memcpy(back, plain, 40);
    check(rtl_ccmp_unwrap(back, 40, &start, &n, &pn, &key) == RTL_ERR_FRAME,
          "an unprotected frame is not unwrapped");
    memcpy(back, out, 48);
    memset(back + 48, 0, 8);
    back[27] &= (uint8_t)~0x20u;
    check(rtl_ccmp_unwrap(back, 56, &start, &n, &pn, &key) == RTL_ERR_FRAME,
          "a header without ExtIV is not CCMP's");
    memcpy(back, out, 48);
    check(rtl_ccmp_unwrap(back, 24 + 8 + 7, &start, &n, &pn, &key) == RTL_ERR_SHORT,
          "too short for a header, a CCMP header and a MIC");
}

/*----------------------------------------------------------------- receive */

/*
 * Receive descriptors, as `rtl8xxxu_rxdesc16` and `_24` lay their words.
 * Word 0: pktlen | drvinfo_sz << 16 | shift << 24 | phy_stats << 26.
 */
static size_t rx_desc(uint8_t *p, uint32_t len, uint32_t drvinfo, uint32_t shift,
                      int phy, uint32_t w2, uint32_t w3, uint32_t w4, uint32_t tsf)
{
    memset(p, 0, 24);
    put32(p, len | drvinfo << 16 | shift << 24 | (phy ? 1u << 26 : 0));
    put32(p + 8, w2);
    put32(p + 12, w3);
    put32(p + 16, w4);
    put32(p + 20, tsf);
    return 24;
}

/*
 * A page the test may write, then one nobody may touch. `guarded` copies
 * `bytes` of `src` to the end of the first, so the byte after the last is
 * the guard's first and reading it faults.
 */
static uint8_t *guard_base;
static size_t guard_page;

static void guard_init(void)
{
    guard_page = (size_t)sysconf(_SC_PAGESIZE);
    guard_base = mmap(NULL, 2 * guard_page, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
    if (guard_base == MAP_FAILED || mprotect(guard_base + guard_page, guard_page, PROT_NONE)) {
        printf("FAIL: no guard page\n");
        exit(1);
    }
}

static uint8_t *guarded(const uint8_t *src, size_t bytes)
{
    uint8_t *p = guard_base + guard_page - bytes;
    memcpy(p, src, bytes);
    return p;
}

/* Hands `bytes` of `src` over ending at the guard. */
static int parse_exact(const struct rtl_rx_ctx *ctx, const uint8_t *src, size_t bytes,
                       struct rtl_rx *out)
{
    return rtl_parse_rx(ctx, guarded(src, bytes), bytes, out);
}

/* Every prefix shorter than `whole` is refused, and `whole` accepted. */
static void check_prefixes(const struct rtl_rx_ctx *ctx, const uint8_t *buf, size_t whole,
                           const char *what)
{
    struct rtl_rx rx;
    int all_short = 1;

    for (size_t n = 0; n < whole; n++)
        if (parse_exact(ctx, buf, n, &rx) != RTL_ERR_SHORT)
            all_short = 0;
    check(all_short, what);
    check(parse_exact(ctx, buf, whole, &rx) == RTL_OK, what);
}

/* An 8192F frame: 30 bytes of frame, 32 of PHY status (drvinfo 4), no
 * shift, 54 Mb/s (rxmcs 0Bh), OFDM page 1 with path A at 40h and path B at
 * 50h - the stronger, so 80 - 110 = -30 dBm. 24 + 32 + 30 = 86 bytes. */
static size_t make_8192f_frame(uint8_t *p)
{
    size_t n = rx_desc(p, 30, 4, 0, 1, 0, 0x0B, 0, 0x11223344);
    memset(p + n, 0, 32);
    p[n] = 1;
    p[n + 1] = 0x40;
    p[n + 2] = 0x50;
    n += 32;
    memset(p + n, 0x5A, 30);
    p[n] = 0x80;                        /* a beacon's frame control */
    return n + 30;
}

static void test_rx_8192f(void)
{
    struct rtl_rx_ctx ctx = { .chip = RTL_CHIP_8192F, .chip_cut = 0, .cck_new_agc = false };
    struct rtl_rx rx;
    uint8_t b[512];

    size_t n = make_8192f_frame(b);
    check(n == 86, "8192F frame is 86 bytes");
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK, "8192F frame parses");
    check(rx.kind == RTL_RX_FRAME && rx.report == 0, "8192F: a frame");
    check(rx.length == 30 && rx.drvinfo_bytes == 32 && rx.shift == 0, "8192F lengths");
    check(rx.payload_at == 56 && b[rx.payload_at] == 0x80, "8192F frame at 24 + 32");
    check(rx.next_at == 88, "8192F next packet at 86 rounded to 8");
    check(rx.rate == 0x0B && !rx.ht && !rx.bw40, "8192F 54 Mb/s, legacy, 20 MHz");
    check(rtl_rate_100kbps(rx.rate) == 540 && rtl_rate_100kbps(2) == 55
          && rtl_rate_100kbps(RTL_RATE_MCS0) == 0, "a legacy rate as a speed");
    check(rx.has_rssi && rx.rssi == -30, "8192F OFDM RSSI: the stronger path, -30");
    check(rx.tsf_low == 0x11223344, "8192F TSF");
    check(!rx.crc_error && !rx.icv_error && !rx.decrypted, "8192F no errors");
    check_prefixes(&ctx, b, n, "8192F frame: every prefix short, whole accepted");

    /* Page 2 is read the same way; an unknown page has no RSSI. */
    b[24] = 2;
    parse_exact(&ctx, b, n, &rx);
    check(rx.has_rssi && rx.rssi == -30, "8192F page 2 RSSI");
    b[24] = 3;
    parse_exact(&ctx, b, n, &rx);
    check(!rx.has_rssi, "8192F page 3: no RSSI, as Linux sets none");
    /* No phy_stats bit, no RSSI. */
    b[3] &= (uint8_t)~0x04;
    b[24] = 1;
    parse_exact(&ctx, b, n, &rx);
    check(!rx.has_rssi, "8192F without phy_stats: no RSSI");

    /*
     * CCK, page 0. `rtl8192f_cck_rssi` with the old AGC: byte 13 is vga
     * (bits 0-4) and lna_l (5-7), byte 14 bit 7 lna_h. 0x65 = lna_l 3,
     * vga 5: lna 3, -10 - 2 * 5 = -20.
     */
    n = rx_desc(b, 14, 4, 0, 1, 0, 0x01, 0, 0);
    memset(b + n, 0, 32);
    b[n + 1] = 70;                      /* pwdb */
    b[n + 13] = 0x65;
    n += 32 + 14;
    parse_exact(&ctx, b, n, &rx);
    check(rx.has_rssi && rx.rssi == -20, "8192F CCK, LNA 3, VGA 5: -20");
    b[24 + 13] = 0xE2;                  /* lna_l 7, vga 2: -44 - 4 */
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -48, "8192F CCK, LNA 7, VGA 2: -48");
    b[24 + 13] = 0xA0;                  /* lna 5, vga 0 */
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -28, "8192F CCK, LNA 5: -28");
    b[24 + 13] = 0x1F;                  /* lna 0, vga 31: 14 - 62 */
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -48, "8192F CCK, LNA 0, VGA 31: -48");
    b[24 + 13] = 0x01;
    b[24 + 14] = 0x80;                  /* lna_h: lna 8, no row */
    parse_exact(&ctx, b, n, &rx);
    check(rx.has_rssi && rx.rssi == 0, "8192F CCK, LNA 8: 0, Linux's default");
    ctx.cck_new_agc = true;
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -40, "8192F CCK with the new AGC: pwdb 70 - 110");
    /* With a PHY status of 8 bytes the old AGC's byte 14 is not there. */
    ctx.cck_new_agc = false;
    n = rx_desc(b, 14, 1, 0, 1, 0, 0x01, 0, 0);
    memset(b + n, 0, 8 + 14);
    n += 8 + 14;
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK && !rx.has_rssi,
          "8192F CCK: a short PHY status gives no RSSI, reads nothing past it");

    /* A C2H report: word 2 bit 28, 8 bytes, no PHY status. */
    n = rx_desc(b, 8, 0, 0, 0, 1u << 28, 0, 0, 0);
    memset(b + n, 0xC2, 8);
    n += 8;
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK, "8192F C2H parses");
    check(rx.kind == RTL_RX_C2H && rx.report == 1 && rx.payload_at == 24 && rx.length == 8,
          "8192F C2H: report 1, 8 bytes at 24");
    check_prefixes(&ctx, b, n, "8192F C2H: every prefix short");

    /* Flags; HT is a rate from MCS0 up; bandwidth in word 4 bits 4-5. */
    n = rx_desc(b, 24, 0, 0, 0, 0, 0x13, 1u << 4, 0);
    put32(b, 24 | 1u << 14 | 1u << 15 | 4u << 20);      /* crc, icv, AES */
    memset(b + n, 0, 24);
    n += 24;
    parse_exact(&ctx, b, n, &rx);
    check(rx.crc_error && rx.icv_error, "8192F CRC and ICV errors");
    check(rx.decrypted, "8192F decrypted by the chip (security, no swdec)");
    check(rx.ht && rx.rate == 0x13 && rx.bw40, "8192F MCS7 at 40 MHz");
    put32(b, 24 | 4u << 20 | 1u << 27);                  /* swdec */
    parse_exact(&ctx, b, n, &rx);
    check(!rx.decrypted && !rx.crc_error, "8192F swdec: not decrypted by the chip");

    /* A shift of 2 moves the frame by two. */
    n = rx_desc(b, 20, 1, 2, 0, 0, 0, 0, 0);
    memset(b + n, 0, 8 + 2 + 20);
    n += 8 + 2 + 20;
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK && rx.payload_at == 34 && rx.next_at == 56,
          "8192F shift 2: frame at 24 + 8 + 2, next at 54 rounded to 56");
    check_prefixes(&ctx, b, n, "8192F shifted frame: every prefix short");

    /* A pktlen that walks past the end: short, not half a frame. */
    n = rx_desc(b, 0x3FFF, 15, 3, 1, 0, 0, 0, 0);
    memset(b + n, 0, 200);
    check(parse_exact(&ctx, b, n + 200, &rx) == RTL_ERR_SHORT,
          "8192F pktlen 16383 in 224 bytes refused");
}

static void test_rx_8188e(void)
{
    struct rtl_rx_ctx ctx = { .chip = RTL_CHIP_8188E, .chip_cut = 0 };
    struct rtl_rx rx;
    uint8_t b[512];

    /*
     * An 8188E frame: 40 bytes, drvinfo 4 (32), shift 2, 24 Mb/s (rxmcs
     * 08h, rxht 0) at 40 MHz (word 3 bit 9), pkt_cnt 1 (word 2 bits
     * 16-23). PHY status byte 4, `cck_sig_qual_ofdm_pwdb_all`, 60h:
     * (96 >> 1) - 110 = -62. 24 + 32 + 2 + 40 = 98 bytes.
     */
    size_t n = rx_desc(b, 40, 4, 2, 1, 1u << 16, 0x08 | 1u << 9, 0, 7);
    memset(b + n, 0, 34);
    b[n + 4] = 0x60;
    n += 34;
    memset(b + n, 0x5A, 40);
    n += 40;
    check(n == 98, "8188E frame is 98 bytes");
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK, "8188E frame parses");
    check(rx.kind == RTL_RX_FRAME && rx.length == 40, "8188E: a 40-byte frame");
    check(rx.payload_at == 58, "8188E frame at 24 + 32 + 2");
    check(rx.next_at == 128, "8188E next packet at 98 rounded to 128");
    check(rx.rate == 0x08 && !rx.ht && rx.bw40, "8188E 24 Mb/s at 40 MHz");
    check(rx.has_rssi && rx.rssi == -62, "8188E OFDM RSSI -62");
    check(rx.tsf_low == 7, "8188E TSF");
    check_prefixes(&ctx, b, n, "8188E frame: every prefix short, whole accepted");

    /* rxht is its own bit on this descriptor. */
    put32(b + 12, 0x0C | 1u << 6);
    parse_exact(&ctx, b, n, &rx);
    check(rx.ht && rx.rate == 0x0C && !rx.bw40, "8188E rxht, MCS0, 20 MHz");

    /*
     * CCK at 5.5 Mb/s (rxmcs 02h): `rtl8188e_cck_rssi`, byte 5 with lna in
     * bits 5-7 and vga in 0-4. 0x64 = lna 3, vga 4. Before cut I (TSMC):
     * table 1, 3 - 8 = -5; from cut I (SMIC): table 0, -29 - 8 = -37.
     */
    put32(b + 12, 0x02);
    b[24 + 5] = 0x64;
    parse_exact(&ctx, b, n, &rx);
    check(rx.has_rssi && rx.rssi == -5, "8188E CCK, TSMC cut: -5");
    ctx.chip_cut = 8;
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -37, "8188E CCK, cut I: -37");
    b[24 + 5] = 0xFF;                   /* lna 7, vga 31: -41 - 62 */
    parse_exact(&ctx, b, n, &rx);
    check(rx.rssi == -103, "8188E CCK, the lowest there is: -103");
    ctx.chip_cut = 0;

    /* A PHY status of 0 bytes with phy_stats set: no RSSI, nothing read. */
    n = rx_desc(b, 10, 0, 0, 1, 0, 0x08, 0, 0);
    memset(b + n, 0, 10);
    n += 10;
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK && !rx.has_rssi,
          "8188E: no PHY status, no RSSI");

    /*
     * A C2H report, rpt_sel 2 (word 3 bits 14-15): TX report type 2, 16
     * bytes. Linux pulls only the descriptor before handing it to
     * `rtl8188e_c2hcmd_callback`, so the report starts at 24 even with a
     * drvinfo size given.
     */
    n = rx_desc(b, 16, 4, 0, 0, 0, 2u << 14, 0, 0);
    memset(b + n, 0xC2, 16);
    n += 16;
    check(parse_exact(&ctx, b, n, &rx) == RTL_OK, "8188E C2H parses");
    check(rx.kind == RTL_RX_C2H && rx.report == 2 && rx.payload_at == 24 && !rx.has_rssi,
          "8188E C2H: report 2 at 24");
    check_prefixes(&ctx, b, n, "8188E C2H: every prefix short");
    put32(b + 12, 3u << 14);
    parse_exact(&ctx, b, n, &rx);
    check(rx.report == 3, "8188E C2H: report 3, the USB interrupt one");
}

/*--------------------------------------------------------------- aggregation */

static void test_aggregation(void)
{
    struct rtl_rx_ctx ctx = { .chip = RTL_CHIP_8192F };
    struct rtl_rx_walk w;
    struct rtl_rx rx;
    uint8_t b[600];
    int r;

    /*
     * Three packets in one 8192F transfer, each at the last one's end
     * rounded to 8: the 86-byte frame (next at 88), a 13-byte frame with no
     * PHY status at 88 (24 + 13 = 37, next at 88 + 40 = 128), and an 8-byte
     * C2H report at 128, ending at 160.
     */
    memset(b, 0xEE, sizeof(b));
    make_8192f_frame(b);
    rx_desc(b + 88, 13, 0, 0, 0, 0, 0x04, 0, 0);
    memset(b + 112, 0x13, 13);
    rx_desc(b + 128, 8, 0, 0, 0, 1u << 28, 0, 0, 0);
    memset(b + 152, 0xC2, 8);

    uint8_t *t = guarded(b, 160);
    memset(&w, 0, sizeof(w));
    r = rtl_rx_next(&ctx, t, 160, &w, &rx);
    check(r == 1 && rx.kind == RTL_RX_FRAME && rx.payload_at == 56 && rx.length == 30,
          "8192F transfer: first packet, frame at 56");
    r = rtl_rx_next(&ctx, t, 160, &w, &rx);
    check(r == 1 && rx.kind == RTL_RX_FRAME && rx.payload_at == 112 && rx.length == 13
          && t[rx.payload_at] == 0x13, "8192F transfer: second packet at 88, frame at 112");
    r = rtl_rx_next(&ctx, t, 160, &w, &rx);
    check(r == 1 && rx.kind == RTL_RX_C2H && rx.payload_at == 152 && rx.length == 8,
          "8192F transfer: third packet at 128, a report at 152");
    check(rtl_rx_next(&ctx, t, 160, &w, &rx) == 0, "8192F transfer: then done");
    check(rtl_rx_next(&ctx, t, 160, &w, &rx) == 0, "8192F transfer: and stays done");

    /* Five bytes of padding after the last: fewer than a descriptor, the end. */
    t = guarded(b, 165);
    memset(&w, 0, sizeof(w));
    int got = 0;
    while ((r = rtl_rx_next(&ctx, t, 165, &w, &rx)) == 1)
        got++;
    check(got == 3 && r == 0, "8192F transfer with five bytes over: three, then done");

    /* Cut in the third packet's report: two, then short, then nothing. */
    t = guarded(b, 155);
    memset(&w, 0, sizeof(w));
    got = 0;
    while ((r = rtl_rx_next(&ctx, t, 155, &w, &rx)) == 1)
        got++;
    check(got == 2 && r == RTL_ERR_SHORT, "8192F transfer cut in the third: two, then short");
    check(rtl_rx_next(&ctx, t, 155, &w, &rx) == 0, "8192F transfer after an error: done");

    /* Every length of the transfer: never a read past it (ASan), and the
     * packets returned are the ones that fit whole. */
    int sane = 1;
    for (size_t len = 0; len <= 160; len++) {
        t = guarded(b, len);
        memset(&w, 0, sizeof(w));
        got = 0;
        while ((r = rtl_rx_next(&ctx, t, len, &w, &rx)) == 1)
            got++;
        int want = len >= 160 ? 3 : len >= 125 ? 2 : len >= 86 ? 1 : 0;
        if (got != want)
            sane = 0;
        if (len < 24 && r != RTL_ERR_SHORT)
            sane = 0;
    }
    check(sane, "8192F transfer at every length: whole packets only");

    /*
     * Three in one 8188E transfer, each at the last one's end rounded to
     * 128 (`rtl8xxxu_parse_rxdesc16`), pkt_cnt 3 in the first descriptor:
     * a 98-byte frame (next at 128), a 20-byte frame with no PHY status at
     * 128 (24 + 20 = 44, next at 256), a 50-byte frame with drvinfo 4 at
     * 256 (24 + 32 + 50 = 106, ending at 362). A fourth, well formed, at
     * 384 is past the count and is not read.
     */
    ctx.chip = RTL_CHIP_8188E;
    memset(b, 0xEE, sizeof(b));
    rx_desc(b, 40, 4, 2, 1, 3u << 16, 0x08, 0, 0);
    memset(b + 24, 0, 34);
    b[28] = 0x60;
    rx_desc(b + 128, 20, 0, 0, 0, 0, 0x08, 0, 0);
    memset(b + 152, 0x20, 20);
    rx_desc(b + 256, 50, 4, 0, 1, 0, 0x0B, 0, 0);
    memset(b + 280, 0, 32);
    b[284] = 0x80;                      /* (128 >> 1) - 110 = -46 */
    memset(b + 312, 0x50, 50);
    rx_desc(b + 384, 10, 0, 0, 0, 0, 0, 0, 0);

    t = guarded(b, 420);
    memset(&w, 0, sizeof(w));
    r = rtl_rx_next(&ctx, t, 420, &w, &rx);
    check(r == 1 && rx.payload_at == 58 && rx.rssi == -62, "8188E transfer: first at 0");
    r = rtl_rx_next(&ctx, t, 420, &w, &rx);
    check(r == 1 && rx.payload_at == 152 && rx.length == 20 && !rx.has_rssi,
          "8188E transfer: second at 128");
    r = rtl_rx_next(&ctx, t, 420, &w, &rx);
    check(r == 1 && rx.payload_at == 312 && rx.length == 50 && rx.rssi == -46,
          "8188E transfer: third at 256");
    check(rtl_rx_next(&ctx, t, 420, &w, &rx) == 0, "8188E transfer: pkt_cnt 3 reached, done");

    /* pkt_cnt 0 reads as 1: one packet, whatever follows. */
    put32(b + 8, 0);
    t = guarded(b, 420);
    memset(&w, 0, sizeof(w));
    got = 0;
    while ((r = rtl_rx_next(&ctx, t, 420, &w, &rx)) == 1)
        got++;
    check(got == 1 && r == 0, "8188E pkt_cnt 0: one packet");

    /* pkt_cnt 3 but the transfer ends after the second: two, then done. */
    put32(b + 8, 3u << 16);
    t = guarded(b, 256);
    memset(&w, 0, sizeof(w));
    got = 0;
    while ((r = rtl_rx_next(&ctx, t, 256, &w, &rx)) == 1)
        got++;
    check(got == 2 && r == 0, "8188E transfer shorter than pkt_cnt: two, then done");

    /* A transfer shorter than a descriptor is an error, not an empty one. */
    memset(&w, 0, sizeof(w));
    check(rtl_rx_next(&ctx, b, 23, &w, &rx) == RTL_ERR_SHORT, "23-byte transfer refused");
}

/*========================================================== the bring-up */

/*
 * Everything below drives `rtl8xxxu.c` over a model of the chip: 64 KB of
 * registers that remember what was written, with the few behaviours the
 * bring-up waits on - power coming ready, the MAC-enable bit clearing
 * itself, the efuse answering a read, the firmware's checksum and its
 * start, the page table taking an entry, and the radio's registers behind
 * the baseband's LSSI and HSSI. Each behaviour is Linux's expectation of
 * the chip, read from the loop that waits on it, and each can be withheld
 * to prove the driver stops at that stage and says so.
 */

#define FW_8188E_PATH "assets/firmware/rtlwifi/rtl8188eufw.bin"

struct logged {
    uint16_t addr;
    uint8_t  len;
    uint32_t val;
};

#define LOG_MAX 16384

static struct chip {
    uint8_t  reg[0x10000];
    uint8_t  efuse[1024];
    uint8_t  fw_ram[8 * 4096];
    size_t   fw_written;            /* bytes that reached the firmware's RAM */
    unsigned fw_blocks;             /* control writes to it */
    unsigned fw_largest;
    uint16_t fw_base;               /* its 4 KB window: 0x1000, the 8192F's 0x4000 */
    uint32_t rf[256];
    uint8_t  rf_latched;
    uint32_t rf_b[256];             /* the 8192F's path B */
    uint8_t  rf_b_latched;
    uint32_t lssi_b[1024];
    unsigned lssi_b_count;
    uint32_t lssi[1024];            /* every LSSI word, in order */
    unsigned lssi_count;
    uint8_t  llt[256];
    unsigned llt_writes;
    struct logged log[LOG_MAX];
    unsigned log_count;
    unsigned transfers;
    bool     cpu_was_off;           /* SYS_FUNC's CPU bit went to 0 after READY */
    bool     fw_ready_armed;
    unsigned fail_at;               /* the transfer that fails, from 1; 0 never */
    bool     no_power;
    bool     no_csum;
    bool     no_start;
    bool     no_feature;            /* the 8192F's hardware report never comes */
    bool     no_auto_llt;           /* its page table never fills itself */
    bool     lc_polled;             /* the 8192F polls LC's end; the 8188E sleeps */
    unsigned long paused;
    uint64_t clock;                 /* microseconds, the bus's `now_us` */
    unsigned us_per_transfer;       /* what each transfer takes; 125 */
} chip;

static uint32_t reg32(uint16_t a)
{
    return (uint32_t)chip.reg[a] | (uint32_t)chip.reg[a + 1] << 8
           | (uint32_t)chip.reg[a + 2] << 16 | (uint32_t)chip.reg[a + 3] << 24;
}

static uint16_t reg16(uint16_t a)
{
    return (uint16_t)(chip.reg[a] | chip.reg[a + 1] << 8);
}

static void chip_reset(void)
{
    memset(&chip, 0, sizeof(chip));
    chip.us_per_transfer = 125;     /* a high-speed control transfer, about */
    chip.fw_base = 0x1000;
    /* SYS_CFG: chip version 2 (cut C), TSMC; 0xA9C with CCK's new AGC. */
    chip.reg[0xF1] = 0x20;
    chip.reg[0xA9E] = 0x02;
}

/* Does [addr, addr + len) cover register `r`? */
static bool covers(uint16_t addr, unsigned len, uint16_t r)
{
    return r >= addr && r < addr + len;
}

static int chip_read(void *ctx, uint16_t addr, uint8_t *buf, unsigned len)
{
    (void)ctx;
    chip.transfers++;
    chip.clock += chip.us_per_transfer;
    if (chip.fail_at && chip.transfers == chip.fail_at)
        return -1;
    if (len == 0 || len > RTL_REG_MAX)
        return -1;

    /* The power-ready bit is the chip's, set once power is up. */
    if (covers(addr, len, 0x06)) {
        if (chip.no_power)
            chip.reg[0x06] &= (uint8_t)~0x02;
        else
            chip.reg[0x06] |= 0x02;
    }
    /* The RF readback: whichever of LSSI or HSPI parameter 1 picks. */
    if (covers(addr, len, 0x8A0) || covers(addr, len, 0x8B8)) {
        uint32_t v = chip.rf[chip.rf_latched];
        for (int i = 0; i < 4; i++) {
            chip.reg[0x8A0 + i] = (uint8_t)(v >> (8 * i));
            chip.reg[0x8B8 + i] = (uint8_t)(v >> (8 * i));
        }
    }
    if (covers(addr, len, 0x8A4) || covers(addr, len, 0x8BC)) {
        uint32_t v = chip.rf_b[chip.rf_b_latched];
        for (int i = 0; i < 4; i++) {
            chip.reg[0x8A4 + i] = (uint8_t)(v >> (8 * i));
            chip.reg[0x8BC + i] = (uint8_t)(v >> (8 * i));
        }
    }
    memcpy(buf, chip.reg + addr, len);
    return 0;
}

static void chip_wrote(uint16_t addr, unsigned len, const uint8_t *buf)
{
    uint32_t v = 0;

    for (unsigned i = 0; i < len && i < 4; i++)
        v |= (uint32_t)buf[i] << (8 * i);
    if (len <= 4 && chip.log_count < LOG_MAX) {
        chip.log[chip.log_count].addr = addr;
        chip.log[chip.log_count].len = (uint8_t)len;
        chip.log[chip.log_count].val = v;
        chip.log_count++;
    }
}

static int chip_write(void *ctx, uint16_t addr, const uint8_t *buf, unsigned len)
{
    uint8_t old_dl = chip.reg[0x80];
    uint16_t old_func = reg16(0x02);
    uint32_t old_hssi = reg32(0x824);

    (void)ctx;
    chip.transfers++;
    chip.clock += chip.us_per_transfer;
    if (chip.fail_at && chip.transfers == chip.fail_at)
        return -1;
    if (len == 0 || len > RTL_REG_MAX)
        return -1;
    chip_wrote(addr, len, buf);

    /* The firmware's RAM, 4 KB a page at its window, while downloading. */
    if (addr >= chip.fw_base && addr + len <= chip.fw_base + 0x1000u) {
        if (chip.reg[0x80] & 0x01) {
            size_t at = (size_t)(chip.reg[0x82] & 7) * 4096 + (addr - chip.fw_base);
            memcpy(chip.fw_ram + at, buf, len);
            chip.fw_written += len;
            chip.fw_blocks++;
            if (len > chip.fw_largest)
                chip.fw_largest = len;
        }
        return 0;
    }
    if (covers(addr, len, 0x1CC)) {                 /* HMTFR: a 1 frees a mailbox */
        uint8_t old = chip.reg[0x1CC];
        memcpy(chip.reg + addr, buf, len);
        chip.reg[0x1CC] = (uint8_t)(old & ~buf[0x1CC - addr]);
    } else {
        memcpy(chip.reg + addr, buf, len);
    }

    /* MAC enable and MAC off are asked by setting them, done when they
     * read back 0; so is the 8192F's automatic page table. */
    if (covers(addr, len, 0x05))
        chip.reg[0x05] &= (uint8_t)~0x03;
    if (covers(addr, len, 0x226) && !chip.no_auto_llt)
        chip.reg[0x226] &= (uint8_t)~0x01;

    /* The efuse: bit 31 cleared asks for the byte at bits 8-17. */
    if (covers(addr, len, 0x33) && !(chip.reg[0x33] & 0x80)) {
        unsigned at = chip.reg[0x31] | (chip.reg[0x32] & 3u) << 8;
        chip.reg[0x30] = chip.efuse[at];
        chip.reg[0x33] |= 0x80;
    }

    /* REG_MCU_FW_DL: writing the checksum bit clears it; the download's
     * end reports it; READY and the 8051's reset start the firmware. */
    if (covers(addr, len, 0x80)) {
        uint8_t now = chip.reg[0x80];
        if ((now & 0x04) && (now & 0x01))
            chip.reg[0x80] &= (uint8_t)~0x04;
        if ((old_dl & 0x01) && !(now & 0x01) && chip.fw_written && !chip.no_csum)
            chip.reg[0x80] |= 0x04;
        if (chip.reg[0x80] & 0x02)
            chip.fw_ready_armed = true;
        if (now == 0)
            chip.fw_ready_armed = false;
    }
    if (covers(addr, len, 0x03)) {
        uint16_t func = reg16(0x02);
        if (chip.fw_ready_armed && (old_func & 0x400) && !(func & 0x400))
            chip.cpu_was_off = true;
        if (chip.fw_ready_armed && chip.cpu_was_off && (func & 0x400) && !chip.no_start) {
            chip.reg[0x80] |= 0x40 | 0x80;          /* WINT_INIT_READY, RAM_SEL */
            if (chip.reg[0x1A0] == 0xFD && !chip.no_feature)
                chip.reg[0x1A0] = 0x19;             /* C2H_HW_FEATURE_REPORT */
        }
    }

    /* The page table takes an entry at once. */
    if (addr == 0x1E0 && len == 4) {
        uint32_t w = reg32(0x1E0);
        if ((w >> 30) == 1) {
            chip.llt[(w >> 8) & 0xFF] = (uint8_t)w;
            chip.llt_writes++;
        }
        chip.reg[0x1E3] &= 0x3F;
    }

    /* The radio: LSSI writes a register, HSSI's read edge on path A
     * latches one on both paths. Where the driver polls for LC
     * calibration's end, it ends at once: bit 15 of 0x18 is not kept. */
    if (addr == 0x840 && len == 4) {
        uint32_t w = reg32(0x840);
        uint8_t r = (uint8_t)(w >> 20);
        chip.rf[r] = w & 0xFFFFF;
        if (r == 0x18 && chip.lc_polled)
            chip.rf[r] &= ~0x8000u;
        if (chip.lssi_count < 1024)
            chip.lssi[chip.lssi_count++] = w;
    }
    if (addr == 0x844 && len == 4) {
        uint32_t w = reg32(0x844);
        uint8_t r = (uint8_t)(w >> 20);
        chip.rf_b[r] = w & 0xFFFFF & (r == 0x18 && chip.lc_polled ? ~0x8000u : ~0u);
        if (chip.lssi_b_count < 1024)
            chip.lssi_b[chip.lssi_b_count++] = w;
    }
    if (addr == 0x824 && len == 4) {
        uint32_t w = reg32(0x824);
        if (!(old_hssi & 0x80000000u) && (w & 0x80000000u)) {
            chip.rf_latched = (uint8_t)(w >> 23);
            chip.rf_b_latched = (uint8_t)(reg32(0x82C) >> 23);
        }
    }
    return 0;
}

static void chip_pause(void *ctx, unsigned us)
{
    (void)ctx;
    chip.paused += us;
}

static uint64_t chip_now(void *ctx)
{
    (void)ctx;
    return chip.clock;
}

static const struct rtl_bus BUS = { NULL, chip_read, chip_write, chip_pause, chip_now };

/*
 * **The bring-up driven in steps**, as the xHCI driver drives it from its
 * watch: a step at the model's time; when it says to come back later, a
 * step before then - which must send nothing and say the same time - and
 * then the clock moved on to it, as the watch's next pass would be. Every
 * step's transfers are counted against the bound.
 */
#define JOURNAL_MAX 65536u

static struct rtl_stepper stepper;
static struct rtl_journal journal[JOURNAL_MAX];
static unsigned most_per_step;      /* transfers, in any one step */
static unsigned early_sent;         /* steps before their wake that sent */
static unsigned wakes;              /* steps told to come back later */

static int run_steps(void)
{
    uint64_t wake = 0;
    unsigned before, n;
    int r = RTL_MORE;

    for (n = 0; n < 1000000u && r == RTL_MORE; n++) {
        before = chip.transfers;
        r = rtl_stepper_step(&stepper, chip.clock, &wake);
        if (chip.transfers - before > most_per_step)
            most_per_step = chip.transfers - before;
        if (r == RTL_MORE && wake > chip.clock) {
            uint64_t again = 0;

            wakes++;
            before = chip.transfers;
            if (rtl_stepper_step(&stepper, chip.clock, &again) != RTL_MORE
                || again != wake || chip.transfers != before)
                early_sent++;
            chip.clock = wake;
        }
    }
    return r;
}

static int probe_ids(struct rtl_dev *d, uint16_t vendor, uint16_t product,
                     unsigned out_eps)
{
    rtl_stepper_begin(&stepper, d, &BUS, vendor, product, out_eps, NULL, 0,
                      journal, JOURNAL_MAX, chip.clock);
    return run_steps();
}

static int start_chip(struct rtl_dev *d, const uint8_t *fw, size_t bytes)
{
    (void)d;
    rtl_stepper_firmware(&stepper, fw, bytes);
    return run_steps();
}

static int tune_steps(struct rtl_dev *d, unsigned channel)
{
    rtl_stepper_tune(&stepper, d, channel, journal, JOURNAL_MAX, chip.clock);
    return run_steps();
}

/* The last value written to `addr` with `len` bytes, or ~0. */
static uint32_t last_write(uint16_t addr, unsigned len)
{
    for (unsigned i = chip.log_count; i-- > 0;)
        if (chip.log[i].addr == addr && chip.log[i].len == len)
            return chip.log[i].val;
    return 0xFFFFFFFFu;
}

/* The first logged write at or after `from` matching all three, or ~0. */
static unsigned find_write(unsigned from, uint16_t addr, unsigned len, uint32_t val)
{
    for (unsigned i = from; i < chip.log_count; i++)
        if (chip.log[i].addr == addr && chip.log[i].len == len && chip.log[i].val == val)
            return i;
    return ~0u;
}

/*--------------------------------------------------------- an efuse log */

/*
 * A physical efuse as a chip ships it, written by hand from the layout of
 * `struct rtl8188eu_efuse`: rtl_id 0x8129, the transmit power at 0x10, the
 * channel plan, crystal and thermal meter at 0xB8, the MAC at 0xD7. A
 * section past 15 needs the extended header, and one extended header with
 * every word disabled is skipped, as Linux skips it.
 */
static const uint8_t MAC_ADDR[6] = { 0x00, 0xE0, 0x4C, 0x81, 0x88, 0x01 };

static unsigned efuse_log(uint8_t *p)
{
    unsigned n = 0;

    /* Section 0, word 0 only: rtl_id. Mask 1110b: words 1-3 absent. */
    p[n++] = 0x0E;
    p[n++] = 0x29; p[n++] = 0x81;
    /* Section 2, every word: 0x10-0x17, CCK 0x20-0x25 and HT40 0x30, 0x31. */
    p[n++] = 0x20;
    p[n++] = 0x20; p[n++] = 0x21; p[n++] = 0x22; p[n++] = 0x23;
    p[n++] = 0x24; p[n++] = 0x25; p[n++] = 0x30; p[n++] = 0x31;
    /* Section 3, words 0 and 1: HT40 0x32-0x34, then 0x18-0x1B's rest. */
    p[n++] = 0x3C;
    p[n++] = 0x32; p[n++] = 0x33; p[n++] = 0x34; p[n++] = 0x00;
    /* An extended header with all words disabled: skipped. */
    p[n++] = 0x2F; p[n++] = 0x1F;
    /* Section 23 (0xB8), word 0 and 1, extended: 0xEF, then 2 << 4 | 1100b. */
    p[n++] = 0xEF; p[n++] = 0x2C;
    p[n++] = 0x01; p[n++] = 0xE5; p[n++] = 0x1B; p[n++] = 0x00;
    /* Section 26 (0xD0), word 3: 0xD6 and the MAC's first byte at 0xD7. */
    p[n++] = 0x4F; p[n++] = 0x37;
    p[n++] = 0x00; p[n++] = MAC_ADDR[0];
    /* Section 27 (0xD8), words 0-2: the MAC's other five and a pad. */
    p[n++] = 0x6F; p[n++] = 0x38;
    p[n++] = MAC_ADDR[1]; p[n++] = MAC_ADDR[2]; p[n++] = MAC_ADDR[3];
    p[n++] = MAC_ADDR[4]; p[n++] = MAC_ADDR[5]; p[n++] = 0x00;
    p[n++] = 0xFF;                                  /* the log's end */
    return n;
}

static void test_efuse(void)
{
    struct rtl_efuse_walk w;
    struct rtl_efuse_8188e e;
    uint8_t log[64];
    unsigned n = efuse_log(log), i;
    int r = 1;

    rtl_efuse_begin(&w);
    for (i = 0; i < n && r == 1; i++) {
        check(w.at == i, "efuse: the walk asks for the next address in turn");
        r = rtl_efuse_feed(&w, log[i]);
    }
    check(r == 0 && i == n, "efuse: whole at the 0xFF header, not before");
    check(w.map[0] == 0x29 && w.map[1] == 0x81 && w.map[2] == 0xFF,
          "efuse: section 0 word 0 only; the rest left 0xFF");
    check(w.map[0x10] == 0x20 && w.map[0x15] == 0x25 && w.map[0x17] == 0x31
          && w.map[0x1A] == 0x34 && w.map[0x1C] == 0xFF,
          "efuse: sections 2 and 3 where the mask says");
    check(w.map[0xB8] == 0x01 && w.map[0xB9] == 0xE5 && w.map[0xBA] == 0x1B
          && w.map[0xBC] == 0xFF, "efuse: an extended header's section 23");
    check(memcmp(w.map + 0xD7, MAC_ADDR, 6) == 0, "efuse: the MAC across two sections");

    check(rtl_efuse_parse_8188e(w.map, &e) == RTL_OK, "efuse: 0x8129 parsed");
    check(memcmp(e.mac, MAC_ADDR, 6) == 0, "efuse: the MAC address");
    check(e.cck_base[0] == 0x20 && e.cck_base[5] == 0x25, "efuse: CCK power bases");
    check(e.ht40_base[0] == 0x30 && e.ht40_base[4] == 0x34, "efuse: HT40 power bases");
    check(e.channel_plan == 0x01 && e.crystal_cap == 0x25 && e.thermal_meter == 0x1B,
          "efuse: channel plan, crystal (0xE5 & 0x3F) and thermal meter");

    w.map[0] = 0x28;
    check(rtl_efuse_parse_8188e(w.map, &e) == RTL_ERR_SIGNATURE, "efuse: rtl_id 0x8128 refused");

    /* A section past the map's end: extended offset 7 | 0x78 = 0x7F, at
     * 0x3F8 - Linux's "efuse corrupt!". */
    rtl_efuse_begin(&w);
    check(rtl_efuse_feed(&w, 0xEF) == 1 && rtl_efuse_feed(&w, 0xFE) == 1,
          "efuse: an extended header for section 0x7F");
    check(rtl_efuse_feed(&w, 0x00) == RTL_ERR_MALFORMED, "efuse: section 0x7F refused");

    /* Section 31 (0xF8), word 3 alone, lands at 0xFE. */
    rtl_efuse_begin(&w);
    rtl_efuse_feed(&w, 0xEF);
    rtl_efuse_feed(&w, 0x37);                       /* 7 | 3 << 3 = 31, mask 0111b */
    check(rtl_efuse_feed(&w, 0xAA) == 1 && rtl_efuse_feed(&w, 0xBB) == 1
          && w.map[0xFE] == 0xAA && w.map[0xFF] == 0xBB, "efuse: section 31 word 3 at 0xFE");

    /* The map's last word: section 63 word 3 at 510, which Linux allows
     * (`map_addr >= EFUSE_MAP_LEN - 1` is 511); section 64 is past it. */
    rtl_efuse_begin(&w);
    rtl_efuse_feed(&w, 0xEF);
    rtl_efuse_feed(&w, 0x77);                       /* 7 | 7 << 3 = 63 */
    check(rtl_efuse_feed(&w, 0x5A) == 1 && rtl_efuse_feed(&w, 0xA5) == 1
          && w.map[510] == 0x5A && w.map[511] == 0xA5, "efuse: section 63 word 3, the map's end");
    rtl_efuse_begin(&w);
    rtl_efuse_feed(&w, 0x0F);
    rtl_efuse_feed(&w, 0x87);                       /* 0 | 8 << 3 = 64 */
    check(rtl_efuse_feed(&w, 0x00) == RTL_ERR_MALFORMED, "efuse: section 64 refused");

    /* A log that fills the physical efuse ends there with no 0xFF. */
    rtl_efuse_begin(&w);
    r = 1;
    for (i = 0; i < 600 && r == 1; i++)
        r = rtl_efuse_feed(&w, (i % 3 == 0) ? 0x0E : 0x11);  /* section 0 word 0, over */
    /* The header at 510 begins a section that is read to its end, 511 and
     * 512, as Linux's inner loop reads it; then no header past 512. */
    check(r == 0 && w.at == 513, "efuse: no header looked for past 512");
}

/*------------------------------------------------------ the pure pieces */

static uint32_t table_hash(const void *t, size_t n, int kind)
{
    uint32_t h = 0;
    for (size_t i = 0; i < n; i++) {
        uint32_t r, v;
        if (kind == 8) {
            r = ((const struct rtl_reg8 *)t)[i].reg;
            v = ((const struct rtl_reg8 *)t)[i].val;
        } else if (kind == 32) {
            r = ((const struct rtl_reg32 *)t)[i].reg;
            v = ((const struct rtl_reg32 *)t)[i].val;
        } else {
            r = ((const struct rtl_rfreg *)t)[i].reg;
            v = ((const struct rtl_rfreg *)t)[i].val;
        }
        h = h * 31 + r;
        h = h * 31 + v;
    }
    return h;
}

static void test_pieces(void)
{
    struct rtl_setup s;
    struct rtl_chip_info info;
    struct rtl_tables t;
    struct rtl_queue_plan q;
    struct rtl_cam_write cam[6];
    struct rtl_efuse_8188e e;
    struct rtl_tx_power p;
    struct rtl_firmware fw;
    struct rtl_fw_block b;
    uint8_t a, d;
    static const uint8_t mac[6] = { 0x00, 0x11, 0x22, 0x33, 0x44, 0x55 };
    uint8_t key[16];

    /* The setup stage: `usb_control_msg(..., REALTEK_USB_CMD_REQ,
     * REALTEK_USB_READ, addr, 0, ...)`. */
    check(rtl_reg_setup(false, 0x00F0, 4, &s) == RTL_OK && s.request_type == 0xC0
          && s.request == 0x05 && s.value == 0x00F0 && s.index == 0 && s.length == 4,
          "a read of REG_SYS_CFG: C0 05 F000 0000 0400");
    check(rtl_reg_setup(true, 0x1000, 196, &s) == RTL_OK && s.request_type == 0x40
          && s.length == 196, "a firmware block: 40 05, 196 bytes");
    check(rtl_reg_setup(true, 0, 255, &s) == RTL_ERR_TOO_BIG, "255 bytes refused");
    check(rtl_reg_setup(true, 0, 0, &s) == RTL_ERR_SHORT, "no bytes refused");

    /* Linux's tables, counted and hashed from `8188e.c` when written:
     * h = h * 31 + reg, h = h * 31 + val over every entry, no marker. */
    check(rtl_init_tables(RTL_CHIP_8188E, &t), "8188E has tables");
    check(t.mac_count == 92 && table_hash(t.mac, t.mac_count, 8) == 0x5576F8A1u,
          "MAC table: 92 entries, as Linux's");
    check(t.phy_count == 192 && table_hash(t.phy, t.phy_count, 32) == 0x685AE219u,
          "PHY table: 192 entries, as Linux's");
    check(t.agc_count == 130 && table_hash(t.agc, t.agc_count, 32) == 0xF63ACBA2u,
          "AGC table: 130 entries, as Linux's");
    check(t.radio_count == 95 && table_hash(t.radio, t.radio_count, 20) == 0x649A9F5Cu,
          "radio table: 95 entries, as Linux's");
    check(t.radio[36].reg == 0x52 && t.radio[36].val == 0x7E49D, "radio 0x52 is USB's 0x7E49D");
    check(rtl_init_tables(RTL_CHIP_8192F, &t) && t.radio_b != NULL && t.radio_b_count > 0,
          "8192F has tables, path B's among them");

    check(rtl_lssi_word(0x18, 0xFFF407) == 0x018FF407u, "LSSI: register 0x18, 20 bits of value");
    check(rtl_rf_channel(0xF407, 11) == 0xF40B, "MODE_AG: channel field replaced");
    check(rtl_rf_bw20(0xF40B) == 0xFC0B, "MODE_AG: 20 MHz is bits 10 and 11");
    check(rtl_rf_delay_us(0xFE) == 50000 && rtl_rf_delay_us(0xF9) == 1
          && rtl_rf_delay_us(0x18) == 0, "radio table pauses");
    check(!rtl_channel_valid(0) && rtl_channel_valid(1) && rtl_channel_valid(14)
          && !rtl_channel_valid(15), "channels 1 to 14");

    /* Power: rtl8188f_channel_to_group. */
    memset(&e, 0, sizeof(e));
    for (unsigned i = 0; i < 6; i++)
        e.cck_base[i] = (uint8_t)(0x20 + i);
    for (unsigned i = 0; i < 5; i++)
        e.ht40_base[i] = (uint8_t)(0x30 + i);
    check(rtl_tx_power_8188e(&e, 1, &p) == RTL_OK && p.cck == 0x20 && p.ofdm == 0x30
          && p.mcs == 0x30, "channel 1: group 0");
    check(rtl_tx_power_8188e(&e, 5, &p) == RTL_OK && p.cck == 0x21 && p.ofdm == 0x31,
          "channel 5: group 1");
    check(rtl_tx_power_8188e(&e, 11, &p) == RTL_OK && p.cck == 0x23 && p.ofdm == 0x33,
          "channel 11: group 3");
    check(rtl_tx_power_8188e(&e, 13, &p) == RTL_OK && p.cck == 0x24 && p.ofdm == 0x34,
          "channel 13: group 4");
    check(rtl_tx_power_8188e(&e, 14, &p) == RTL_OK && p.cck == 0x25 && p.ofdm == 0x34,
          "channel 14: CCK group 5");
    check(rtl_tx_power_8188e(&e, 15, &p) == RTL_ERR_MALFORMED, "channel 15 refused");

    /* The page table: 0..168 chained, 169 the end, 170..175 a ring. */
    rtl_chip_info(RTL_CHIP_8188E, &info);
    check(rtl_llt_count(&info) == 176, "8188E: 176 page table entries");
    check(rtl_llt_entry(&info, 0, &a, &d) && a == 0 && d == 1, "LLT 0 -> 1");
    check(rtl_llt_entry(&info, 168, &a, &d) && d == 169, "LLT 168 -> 169");
    check(rtl_llt_entry(&info, 169, &a, &d) && d == 0xFF, "LLT 169 (TX's last) -> 0xFF");
    check(rtl_llt_entry(&info, 174, &a, &d) && d == 175, "LLT 174 -> 175");
    check(rtl_llt_entry(&info, 175, &a, &d) && a == 175 && d == 170, "LLT 175 -> 170, the ring");
    check(!rtl_llt_entry(&info, 176, &a, &d), "no LLT 176");
    check(rtl_llt_word(175, 170) == 0x4000AFAAu, "LLT_OP_WRITE | 175 << 8 | 170");
    rtl_chip_info(RTL_CHIP_8192F, &info);
    check(rtl_llt_count(&info) == 0, "8192F builds its own page table");

    /* Queues, by OUT endpoints. */
    rtl_chip_info(RTL_CHIP_8188E, &info);
    check(rtl_queue_plan(&info, 1, &q) == RTL_OK && q.tx_eps == 1 && q.high && !q.normal
          && q.rqpn_npq == 0 && q.rqpn == 0x807F0029u && q.trxdma == 0xFFF0u,
          "one OUT: everything on the high queue, 0x7F public pages");
    check(rtl_queue_plan(&info, 2, &q) == RTL_OK && q.tx_eps == 2 && q.high && q.normal
          && !q.low && q.rqpn_npq == 0x1C && q.rqpn == 0x80630029u && q.trxdma == 0xFAF0u,
          "two OUTs: BE and BK on normal, 0x63 public pages");
    check(q.ep_vo == 0 && q.ep_mgnt == 0 && q.ep_be == 1 && q.ep_bk == 1
          && rtl_queue_endpoint(&q, RTL_QUEUE_BE) == 1
          && rtl_queue_endpoint(&q, RTL_QUEUE_MGNT) == 0, "two OUTs: endpoints");
    check(rtl_queue_plan(&info, 3, &q) == RTL_OK && q.tx_eps == 3 && q.low
          && q.rqpn == 0x80471C29u && q.trxdma == 0xF5B0u,
          "three OUTs: 0x47 public pages, TX_PAGE_NUM_PUBQ_8188E");
    check(q.ep_be == 2 && q.ep_bk == 2 && q.ep_vi == 1 && q.ep_vo == 1 && q.ep_mgnt == 0,
          "three OUTs: endpoints, VO on VI's as Linux has it");
    check(rtl_queue_plan(&info, 0, &q) == RTL_ERR_MALFORMED
          && rtl_queue_plan(&info, 7, &q) == RTL_ERR_MALFORMED, "0 or 7 OUTs refused");

    /* A key: slot 0, CCMP, pairwise; and slot 1, TKIP, group key 1. */
    for (unsigned i = 0; i < 16; i++)
        key[i] = (uint8_t)i;
    check(rtl_cam_entry(0, RTL_CIPHER_CCMP, 0, true, mac, key, cam) == RTL_OK,
          "CAM: a CCMP pairwise key");
    check(cam[0].data == 0x0F0E0D0Cu && cam[0].cmd == 0x80010005u
          && cam[3].data == 0x03020100u && cam[3].cmd == 0x80010002u
          && cam[4].data == 0x55443322u && cam[4].cmd == 0x80010001u
          && cam[5].data == 0x11008010u && cam[5].cmd == 0x80010000u,
          "CAM: words 5 to 0, the valid word last");
    check(rtl_cam_entry(1, RTL_CIPHER_TKIP, 1, false, mac, key, cam) == RTL_OK
          && cam[5].data == 0x11008049u && cam[5].cmd == 0x80010008u
          && cam[0].cmd == 0x8001000Du, "CAM: a TKIP group key in slot 1");
    check(rtl_cam_entry(32, RTL_CIPHER_CCMP, 0, true, mac, key, cam) == RTL_ERR_TOO_BIG
          && rtl_cam_entry(0, 3, 0, true, mac, key, cam) == RTL_ERR_FRAME
          && rtl_cam_entry(0, RTL_CIPHER_CCMP, 4, true, mac, key, cam) == RTL_ERR_TOO_BIG,
          "CAM: slot 32, cipher 3 and key index 4 refused");

    /* The 8192F's download: 254-byte blocks at 0x4000. */
    memset(fw_file, 0, sizeof(fw_file));
    memcpy(fw_file, FW_8192F_HEAD, 32);
    rtl_parse_firmware(RTL_CHIP_8192F, fw_file, FW_8192F_BYTES, &fw);
    rtl_chip_info(RTL_CHIP_8192F, &info);
    check(rtl_fw_block(&info, &fw, 0, &b) && b.addr == 0x4000 && b.bytes == 254
          && b.from == 32 && b.new_page && b.page == 0, "8192F: the first block");
    /* 4096 = 16 * 254 + 32: 17 blocks a page, the 17th 32 bytes. */
    check(rtl_fw_block(&info, &fw, 16, &b) && b.bytes == 32 && b.addr == 0x4000 + 16 * 254,
          "8192F: a page's last block");
    check(rtl_fw_block(&info, &fw, 17, &b) && b.page == 1 && b.new_page && b.addr == 0x4000
          && b.from == 32 + 4096, "8192F: page 1 starts again at 0x4000");
    /* Seven pages of 17, then 2432 = 9 * 254 + 146: ten. */
    check(rtl_fw_block(&info, &fw, 7 * 17 + 9, &b) && b.page == 7 && b.bytes == 146,
          "8192F: the file's last block");
    check(!rtl_fw_block(&info, &fw, 7 * 17 + 10, &b), "8192F: nothing past it");
}

/*----------------------------------------------------- the whole bring-up */

static uint8_t *fw_real;
static size_t fw_real_bytes;

static bool load_firmware(void)
{
    FILE *f = fopen(FW_8188E_PATH, "rb");
    long n;

    if (f == NULL)
        return false;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    fw_real = malloc((size_t)n);
    fw_real_bytes = fw_real != NULL ? fread(fw_real, 1, (size_t)n, f) : 0;
    fclose(f);
    return fw_real_bytes == (size_t)n;
}

/* A fresh chip with the efuse above, probed with `out_eps` OUTs. */
static int probe_chip(struct rtl_dev *d, unsigned out_eps)
{
    chip_reset();
    efuse_log(chip.efuse);
    return probe_ids(d, 0x0BDA, 0x8179, out_eps);
}

/* Do the logged writes from `at` match `t`, entry for entry? */
static bool log_matches8(unsigned at, const struct rtl_reg8 *t, size_t n)
{
    if (at == ~0u || at + n > chip.log_count)
        return false;
    for (size_t i = 0; i < n; i++)
        if (chip.log[at + i].addr != t[i].reg || chip.log[at + i].len != 1
            || chip.log[at + i].val != t[i].val)
            return false;
    return true;
}

static bool log_matches32(unsigned at, const struct rtl_reg32 *t, size_t n)
{
    if (at == ~0u || at + n > chip.log_count)
        return false;
    for (size_t i = 0; i < n; i++)
        if (chip.log[at + i].addr != t[i].reg || chip.log[at + i].len != 4
            || chip.log[at + i].val != t[i].val)
            return false;
    return true;
}

static void test_bringup(void)
{
    struct rtl_dev d;
    struct rtl_tables t;
    struct rtl_firmware fw;
    struct rtl_rx_ctx ctx;
    unsigned at, i, rf_n;
    bool same;

    check(load_firmware(), "the 8188E's firmware read from " FW_8188E_PATH);
    if (fw_real == NULL)
        return;
    rtl_init_tables(RTL_CHIP_8188E, &t);
    rtl_parse_firmware(RTL_CHIP_8188E, fw_real, fw_real_bytes, &fw);

    check(probe_chip(&d, 2) == RTL_OK, "probe: identified and the efuse read");
    check(memcmp(d.mac, MAC_ADDR, 6) == 0, "probe: the MAC from the efuse");
    check(d.chip_cut == 2 && !d.vendor_umc, "probe: cut C, TSMC");
    check(last_write(0xCF, 1) == 0x00 && find_write(0, 0xCF, 1, 0x69) != ~0u,
          "probe: efuse access opened (0x69) and closed");
    check(d.queues.tx_eps == 2, "probe: two OUT endpoints in use");

    check(start_chip(&d, fw_real, fw_real_bytes) == RTL_OK, "start: the bring-up runs");
    check(d.stage == RTL_STAGE_RUNNING, "start: running");

    /* The firmware, byte for byte where the chip keeps it. */
    check(chip.fw_written == fw.code_bytes
          && memcmp(chip.fw_ram, fw_real + 32, fw.code_bytes) == 0,
          "firmware: all 15230 bytes of code in the chip's RAM, in place");
    check(chip.fw_blocks == 3 * 21 + 16 && chip.fw_largest == 196,
          "firmware: 79 writes of 196 bytes at most");
    check(!(chip.reg[0x80] & 0x01), "firmware: download disabled after");
    check((chip.reg[0x80] & 0x46) == 0x46, "firmware: checksum, ready and running");

    /* The page table. */
    same = chip.llt_writes == 176;
    for (i = 0; i < 169; i++)
        same = same && chip.llt[i] == i + 1;
    same = same && chip.llt[169] == 0xFF && chip.llt[174] == 175 && chip.llt[175] == 170;
    check(same, "LLT: 176 entries, the TX chain and the RX ring");

    /* The tables, in Linux's order, each straight after the one before. */
    at = find_write(0, t.mac[0].reg, 1, t.mac[0].val);
    check(log_matches8(at, t.mac, t.mac_count), "MAC table written entry for entry");
    check(chip.log[at + t.mac_count].addr == 0x4CA && chip.log[at + t.mac_count].val == 0x0707,
          "MAX_AGGR_NUM 0x0707 after the MAC table");
    at = find_write(at, t.phy[0].reg, 4, t.phy[0].val);
    check(log_matches32(at, t.phy, t.phy_count), "PHY table written entry for entry");
    check(log_matches32(at + (unsigned)t.phy_count, t.agc, t.agc_count),
          "AGC table straight after it");

    /* The PHY table's own write to 0x840 is an LSSI word too - radio
     * register 0 set to 0x10000 - and the radio table follows it. */
    check(chip.lssi_count > 0 && chip.lssi[0] == 0x00010000u,
          "the PHY table's 0x840 reaches the radio first");
    rf_n = 1;
    same = true;
    for (i = 0; i < t.radio_count; i++) {
        if (rtl_rf_delay_us(t.radio[i].reg))
            continue;
        same = same && rf_n < chip.lssi_count
               && chip.lssi[rf_n] == rtl_lssi_word(t.radio[i].reg, t.radio[i].val);
        rf_n++;
    }
    check(same && rf_n == 92, "radio table: 91 registers through LSSI, in order");
    check(d.paused_us >= 4 * 50000 + 100000 && stepper.waited_us >= 4 * 50000 + 100000
          && chip.paused == 0,
          "the radio's 50 ms pauses and LC's 100 ms, as wake times, none through pause_us");

    /* The 88E's ordering: MAC TX and RX on only after the RX boundary. */
    {
        unsigned bndy = find_write(0, 0x116, 2, 0x25FF);
        unsigned cr_on = ~0u;
        for (i = 0; i < chip.log_count; i++)
            if (chip.log[i].addr == 0x100 && chip.log[i].len == 2 && (chip.log[i].val & 0xC0)) {
                cr_on = i;
                break;
            }
        check(bndy != ~0u && cr_on != ~0u && bndy < cr_on,
              "CR's MAC TX/RX after REG_TRXFF_BNDY + 2 (the 88E's bug)");
    }
    check(last_write(0x200, 4) == 0x80630029u && last_write(0x214, 4) == 0x1C,
          "RQPN for two OUTs");
    check((reg16(0x10C) & 0xFFF8) == 0xFAF0, "TRXDMA_CTRL's queue map");
    check(chip.reg[0x424] == 0xAA && chip.reg[0x114] == 0xAA && chip.reg[0x209] == 0xAA,
          "TX buffer boundary 0xAA");
    check(chip.reg[0x104] == 0x11, "PBP: 128-byte pages each way");
    check(chip.reg[0x60F] == 4, "RX driver info: 4 x 8 bytes of PHY status");
    check(reg32(0x508) == 0x005EA42Bu && reg32(0x500) == 0x002FA226u, "EDCA BE and VO");
    check(chip.reg[0x652] == 0xEB, "NAV upper: 30000 us in 128s, rounded up");
    check(reg16(0x428) == 0x100A && reg16(0x42A) == 0x3030, "SIFS and retry limits");
    check(reg32(0x870) == 0x07000760u, "RF switch control");
    check(chip.rf[0x42] == 0x37CF8, "thermal meter on");
    check((chip.reg[0x80] & 0x80) && (reg16(0x02) & 0x400), "8051 running from RAM");
    check(d.cck_new_agc, "0xA9C bit 17 read: CCK's new AGC");
    rtl_dev_rx_ctx(&d, &ctx);
    check(ctx.chip == RTL_CHIP_8188E && ctx.chip_cut == 2 && ctx.cck_new_agc,
          "the receive context from the chip");

    /* Started: the radio on, a station, the filter open. */
    check(chip.reg[0x1F] == 0x07 && chip.reg[0x522] == 0x00, "RF on, TX unpaused");
    check(reg16(0x6A0) == 0xFFFF && reg16(0x6A4) == 0xFFFF, "every data and management frame");
    check((reg32(0xC50) & 0x7F) == 0x1E, "initial gain 0x1E");
    check((chip.reg[0x102] & 3) == 2, "link type: station");
    check(memcmp(chip.reg + 0x610, MAC_ADDR, 6) == 0, "REG_MACID is the efuse's MAC");
    check(reg32(0x608) == 0x7000600Eu, "RCR: a scan's, no BSSID check");
    check(chip.reg[0xE09] == 0x20 && reg32(0xE00) == 0x30303030u, "power for channel 1");

    /* Tuning. */
    check(rtl_dev_tune(&d, 11) == RTL_OK && d.channel == 11, "tuned to 11");
    check(chip.rf[0x18] == 0xFC0B, "MODE_AG: channel 11, 20 MHz (0xF407 from the table)");
    check((chip.reg[0x603] & 4) && !(reg32(0x800) & 1) && !(reg32(0x900) & 1),
          "20 MHz in BW_OPMODE and both RF modes");
    check(chip.reg[0xE09] == 0x23 && reg32(0xE10) == 0x33333333u
          && reg32(0x86C) >> 8 == 0x232323, "power for channel 11's group");
    check(rtl_dev_tune(&d, 14) == RTL_OK && (chip.rf[0x18] & 0x3FF) == 14
          && chip.reg[0xE09] == 0x25, "tuned to 14, CCK's group of its own");
    check(rtl_dev_tune(&d, 0) == RTL_ERR_MALFORMED && rtl_dev_tune(&d, 36) == RTL_ERR_MALFORMED,
          "channels 0 and 36 refused");

    /* Joining, keys, leaving. */
    {
        static const uint8_t bssid[6] = { 0x02, 0x00, 0x00, 0x77, 0x00, 0x01 };
        uint8_t ptk[16];
        unsigned cam_from;
        int slot;

        for (i = 0; i < 16; i++)
            ptk[i] = (uint8_t)(0xA0 + i);
        check(rtl_dev_join(&d, bssid, 1) == RTL_OK && d.joined, "joined");
        check(memcmp(chip.reg + 0x618, bssid, 6) == 0, "REG_BSSID");
        check(reg16(0x6A8) == 0xC001, "BCN_PSR_RPT 0xC000 | AID 1");
        check(last_write(0x1D0, 4) == 0x00002101u, "H2C mailbox 0: media status, connected");
        check(reg32(0x608) == 0x700060CEu, "RCR: the BSS only");

        cam_from = chip.log_count;
        slot = rtl_dev_set_key(&d, true, 0, bssid, RTL_CIPHER_CCMP, ptk, 16);
        check(slot == 0, "pairwise key in CAM slot 0");
        check((reg16(0x100) & 0x200) && chip.reg[0x680] == 0xCF, "security on, CAM keys both ways");
        check(find_write(cam_from, 0x674, 4, 0xAFAEADACu) != ~0u
              && last_write(0x670, 4) == 0x80010000u
              && last_write(0x674, 4) == (0x8010u | 0x02u << 16 | 0x00u << 24),
              "CAM words written, the valid word last");
        slot = rtl_dev_set_key(&d, false, 1, bssid, RTL_CIPHER_CCMP, ptk, 16);
        check(slot == 1 && last_write(0x670, 4) == 0x80010008u, "group key 1 in slot 1");
        check(rtl_dev_set_key(&d, true, 0, bssid, 3, ptk, 16) == RTL_ERR_FRAME,
              "an unknown cipher refused");
        check(rtl_dev_set_key(&d, true, 0, bssid, RTL_CIPHER_CCMP, ptk, 17) == RTL_ERR_TOO_BIG,
              "a 17-byte key refused");

        check(rtl_dev_leave(&d) == RTL_OK && !d.joined && d.cam_used == 0, "left");
        check(last_write(0x1D4, 4) == 0x00002001u, "H2C mailbox 1: disconnected");
        check(last_write(0x670, 4) == 0x80010008u && last_write(0x674, 4) == 0,
              "keys cleared: slot 1's first word zeroed last");
        check(reg32(0x608) == 0x7000600Eu, "RCR open again");
    }

    /* Frames out, by queue to endpoint. */
    {
        static uint8_t buf[2048];
        static uint8_t data[64];
        struct rtl_tx_opts o = { 0 };
        size_t n;
        unsigned ep;

        make_probe();
        check(rtl_dev_frame_out(&d, probe, 64, &o, buf, sizeof(buf), &n, &ep) == RTL_OK
              && n == 96 && ep == 0 && memcmp(buf + 32, probe, 64) == 0,
              "a probe request: descriptor and frame, the management endpoint");
        memset(data, 0, sizeof(data));
        data[0] = 0x08;                             /* data */
        data[1] = 0x01;                             /* To DS */
        o.ac_queue = RTL_QUEUE_BE;
        o.rate = RTL_RATE_24M;
        check(rtl_dev_frame_out(&d, data, 64, &o, buf, sizeof(buf), &n, &ep) == RTL_OK
              && ep == 1, "a BE data frame: the normal queue's endpoint");
        check(rtl_dev_frame_out(&d, data, 64, &o, buf, 90, &n, &ep) == RTL_ERR_SHORT && n == 0,
              "no room for the frame after its descriptor");
    }

    /* Stopping. */
    rtl_dev_stop(&d);
    check(chip.reg[0x80] == 0 && !(reg16(0x02) & 0x400), "stopped: the MCU reset");
    check(chip.reg[0x1F] == 0 && (reg16(0x04) & 0x800), "stopped: RF off, suspended");
    check(rtl_dev_tune(&d, 6) == RTL_ERR_SHORT, "nothing tunes a stopped radio");
}

/*
 * **The steps themselves**: no step past the bound, every pause a wake
 * time honoured rather than waited inside a step, the same writes in the
 * same order however the steps fall, and a journal that disagrees with
 * the run, or runs out, stopping it.
 */
static struct logged fast_log[LOG_MAX];
static unsigned fast_count;

static void test_steps(void)
{
    struct rtl_dev d;
    uint64_t wake = 0;
    unsigned i, mark;
    bool same;
    int r;

    if (fw_real == NULL)
        return;

    /* A high-speed bus: about 125 us a transfer. */
    most_per_step = early_sent = wakes = 0;
    probe_chip(&d, 2);
    r = start_chip(&d, fw_real, fw_real_bytes);
    check(r == RTL_OK && d.stage == RTL_STAGE_RUNNING, "steps: the bring-up ends running");
    check(most_per_step <= RTL_STEP_TRANSFERS && stepper.most_sent <= RTL_STEP_TRANSFERS,
          "steps: none sent more than RTL_STEP_TRANSFERS");
    check(wakes >= 5 && early_sent == 0,
          "steps: every pause a wake time, and a step before it sends nothing");
    check(chip.paused == 0, "steps: nothing paused through the bus");
    check(stepper.done > chip.transfers && stepper.done < JOURNAL_MAX / 4,
          "steps: every transfer and pause journalled, well inside its room");
    printf("  steps: %u transfers, %u journal entries, %u steps, %lu entries replayed, "
           "%llu us waited out\n", chip.transfers, stepper.done, stepper.steps,
           stepper.replayed, (unsigned long long)stepper.waited_us);
    fast_count = chip.log_count;
    memcpy(fast_log, chip.log, sizeof(chip.log[0]) * chip.log_count);

    /* A slow bus, a millisecond a transfer: steps end on time, not count,
     * and the chip sees exactly the same writes. */
    most_per_step = early_sent = 0;
    chip_reset();
    efuse_log(chip.efuse);
    chip.us_per_transfer = 1000;
    probe_ids(&d, 0x0BDA, 0x8179, 2);
    r = start_chip(&d, fw_real, fw_real_bytes);
    check(r == RTL_OK && most_per_step <= RTL_STEP_US / 1000 && early_sent == 0,
          "steps: on a slow bus, a step stops once RTL_STEP_US has passed");
    same = chip.log_count == fast_count;
    for (i = 0; same && i < fast_count; i++)
        same = chip.log[i].addr == fast_log[i].addr && chip.log[i].len == fast_log[i].len
               && chip.log[i].val == fast_log[i].val;
    check(same, "steps: the same writes in the same order, however the steps fall");

    /* A tune in steps writes what a whole tune writes. */
    most_per_step = early_sent = 0;
    mark = chip.log_count;
    r = tune_steps(&d, 6);
    check(r == RTL_OK && d.channel == 6 && (chip.rf[0x18] & 0x3FF) == 6 && chip.paused == 0
          && most_per_step <= RTL_STEP_TRANSFERS,
          "steps: tuned to 6 in steps, nothing paused through the bus");
    /* From a radio already on 6 - the first tune changed its bandwidth
     * bits - a whole tune, then one in steps from the same state. */
    {
        unsigned whole, stepped, k;

        mark = chip.log_count;
        check(rtl_dev_tune(&d, 6) == RTL_OK, "steps: a whole tune to 6 after it");
        whole = chip.log_count - mark;
        check(tune_steps(&d, 6) == RTL_OK, "steps: and one in steps after that");
        stepped = chip.log_count - mark - whole;
        same = whole > 0 && stepped == whole;
        for (k = 0; same && k < whole; k++)
            same = chip.log[mark + k].addr == chip.log[mark + whole + k].addr
                   && chip.log[mark + k].len == chip.log[mark + whole + k].len
                   && chip.log[mark + k].val == chip.log[mark + whole + k].val;
        check(same, "steps: the stepped tune's writes are the whole tune's");
    }

    /* A journal that disagrees with the run stops it. */
    chip_reset();
    efuse_log(chip.efuse);
    rtl_stepper_begin(&stepper, &d, &BUS, 0x0BDA, 0x8179, 2, NULL, 0,
                      journal, JOURNAL_MAX, chip.clock);
    for (i = 0; i < 3; i++)
        (void)rtl_stepper_step(&stepper, chip.clock, &wake);
    journal[5].tag ^= 0x0001u;
    chip.clock += 1000000;
    check(rtl_stepper_step(&stepper, chip.clock, &wake) == RTL_ERR_REPLAY,
          "steps: a run that asks for another register stops (RTL_ERR_REPLAY)");
    check(rtl_stepper_step(&stepper, chip.clock, &wake) == RTL_ERR_REPLAY,
          "steps: and keeps that answer");

    /* And one that runs out of room. */
    chip_reset();
    efuse_log(chip.efuse);
    rtl_stepper_begin(&stepper, &d, &BUS, 0x0BDA, 0x8179, 2, NULL, 0,
                      journal, 50, chip.clock);
    check(run_steps() == RTL_ERR_TOO_BIG && stepper.done == 50,
          "steps: a journal too small stops it (RTL_ERR_TOO_BIG)");
}

/*
 * **Joining, a key and leaving in steps**, as `xhci.c` drives them from
 * the station's ring: each one's writes the whole call's, register for
 * register, and the join's and the key's held to the order Linux writes
 * them in - `rtl8xxxu_set_bssid`, then BSS_CHANGED_ASSOC in
 * `rtl8xxxu_bss_info_changed` (`rtl8xxxu_set_linktype`, BCN_MAX_ERR,
 * `rtl8xxxu_stop_tx_beacon`, the joinbss word, `rtl8xxxu_gen2_report_
 * connect`), then `rtl8xxxu_configure_filter` without
 * FIF_BCN_PRBRESP_PROMISC; and `rtl8xxxu_set_key`'s CR and SECURITY_CFG
 * before `rtl8xxxu_cam_write`'s six pairs, j from 5 down to 0.
 */
struct want {
    uint16_t addr;
    uint8_t  len;
    uint32_t val;
};

/* The writes from `at` against `w`, entry for entry; the first that
 * differs, or `n` when all match. */
static unsigned writes_match(unsigned at, const struct want *w, unsigned n)
{
    for (unsigned i = 0; i < n; i++)
        if (at + i >= chip.log_count || chip.log[at + i].addr != w[i].addr
            || chip.log[at + i].len != w[i].len || chip.log[at + i].val != w[i].val)
            return i;
    return n;
}

static int task_steps(void)
{
    most_per_step = early_sent = 0;
    return run_steps();
}

static bool same_writes(unsigned a, unsigned b, unsigned n)
{
    for (unsigned k = 0; k < n; k++)
        if (chip.log[a + k].addr != chip.log[b + k].addr
            || chip.log[a + k].len != chip.log[b + k].len
            || chip.log[a + k].val != chip.log[b + k].val)
            return false;
    return n > 0;
}

static void test_join_steps(void)
{
    static const uint8_t bssid[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x57, 0x01 };
    struct rtl_dev d, whole;
    uint8_t tk[16], gtk[16];
    unsigned mark, n_whole, n_step, i;
    uint8_t msr, txq, tbtt;
    uint32_t rcr;

    if (!load_firmware())
        return;
    probe_chip(&d, 2);
    check(start_chip(&d, fw_real, fw_real_bytes) == RTL_OK, "join steps: a radio up");
    check(tune_steps(&d, 6) == RTL_OK, "join steps: tuned to 6");
    for (i = 0; i < 16; i++) {
        tk[i] = (uint8_t)(0x10 + i);
        gtk[i] = (uint8_t)(0x80 + i);
    }

    /* The join, in steps, against Linux's order. The read-modify-writes
     * take what the chip held, so those are read from the model first. */
    msr = chip.reg[0x102];
    txq = chip.reg[0x422];
    tbtt = chip.reg[0x542];
    rcr = d.rcr;
    {
        const struct want join[] = {
            { 0x618, 1, 0x02 }, { 0x619, 1, 0x4b }, { 0x61A, 1, 0x4f },
            { 0x61B, 1, 0x53 }, { 0x61C, 1, 0x57 }, { 0x61D, 1, 0x01 },
            { 0x102, 1, (uint32_t)((msr & 0x0C) | 0x02) },   /* MSR: station */
            { 0x55D, 1, 0xFF },                              /* BCN_MAX_ERR */
            { 0x422, 1, (uint32_t)(txq & ~0x40u) },          /* stop_tx_beacon */
            { 0x541, 1, 0x64 },
            { 0x542, 1, (uint32_t)(tbtt & ~0x01u) },
            { 0x6A8, 2, 0xC000u | 3u },                      /* joinbss, AID 3 */
            { 0x1D0, 4, 0x00002101u },                       /* H2C mailbox 0 */
            { 0x608, 4, rcr | 0xC0u },                       /* RCR: the BSS */
        };
        const unsigned n = sizeof(join) / sizeof(join[0]);
        struct want broken[sizeof(join) / sizeof(join[0])];

        mark = chip.log_count;
        rtl_stepper_join(&stepper, &d, bssid, 3, journal, JOURNAL_MAX, chip.clock);
        check(task_steps() == RTL_OK && d.joined, "join steps: joined");
        check(most_per_step <= RTL_STEP_TRANSFERS && early_sent == 0 && chip.paused == 0,
              "join steps: within a step's bound, nothing paused through the bus");
        check(chip.log_count - mark == n && writes_match(mark, join, n) == n,
              "join steps: BSSID, MSR, BCN_MAX_ERR, beacons stopped, joinbss, "
              "media status, RCR - Linux's writes in Linux's order");

        /* The control: one field broken - the AID's bits in the joinbss
         * word - and the comparison says where. */
        memcpy(broken, join, sizeof(join));
        broken[11].val = 0xC000u | 4u;
        check(writes_match(mark, broken, n) == 11,
              "control: a joinbss word with the wrong AID is caught at its write");

        /* The same join as a whole call writes the same. */
        whole = d;
        whole.joined = false;
        whole.next_mbox = 0;
        mark = chip.log_count;
        check(rtl_dev_join(&whole, bssid, 3) == RTL_OK, "join steps: and a whole join");
        n_whole = chip.log_count - mark;
        check(n_whole == n && same_writes(mark - n, mark, n),
              "join steps: the stepped join's writes are the whole join's");
    }

    /* The pairwise key, then the group key, in steps. */
    {
        const uint32_t ctrl_pair = (4u << 2) | 0u | 0x8000u;          /* CCMP, id 0, valid */
        const uint32_t ctrl_group = (4u << 2) | 1u | 0x8000u | 0x40u; /* id 1, group */
        const uint16_t cr = (uint16_t)(chip.reg[0x100] | chip.reg[0x101] << 8);
        const struct want pair[] = {
            { 0x100, 2, (uint32_t)(cr | 0x200u) },          /* CR_SECURITY_ENABLE */
            { 0x680, 1, 0xCF },                             /* SECURITY_CFG */
            { 0x674, 4, 0x1F1E1D1Cu }, { 0x670, 4, 0x80010005u },   /* j 5: key 12-15 */
            { 0x674, 4, 0x1B1A1918u }, { 0x670, 4, 0x80010004u },
            { 0x674, 4, 0x17161514u }, { 0x670, 4, 0x80010003u },
            { 0x674, 4, 0x13121110u }, { 0x670, 4, 0x80010002u },   /* j 2: key 0-3 */
            { 0x674, 4, 0x0157534Fu }, { 0x670, 4, 0x80010001u },  /* j 1: mac 2-5 */
            { 0x674, 4, ctrl_pair | 0x02u << 16 | 0x4bu << 24 },
            { 0x670, 4, 0x80010000u },                      /* j 0, the valid word last */
        };
        const unsigned n = sizeof(pair) / sizeof(pair[0]);

        mark = chip.log_count;
        rtl_stepper_key(&stepper, &d, true, 0, bssid, RTL_CIPHER_CCMP, tk, 16,
                        journal, JOURNAL_MAX, chip.clock);
        check(task_steps() == RTL_OK && stepper.slot == 0 && (d.cam_used & 1u),
              "key steps: the pairwise key in CAM slot 0");
        check(chip.log_count - mark == n && writes_match(mark, pair, n) == n,
              "key steps: CR, SECURITY_CFG, then the CAM's six pairs from j 5 to 0");
        check(chip.paused == 0 && early_sent == 0, "key steps: each 100 us a wake time");
        {
            bool wiped = true;
            for (i = 0; i < sizeof(stepper.key); i++)
                wiped = wiped && stepper.key[i] == 0;
            check(wiped, "key steps: the key wiped from the stepper once ended");
        }

        mark = chip.log_count;
        rtl_stepper_key(&stepper, &d, false, 1, bssid, RTL_CIPHER_CCMP, gtk, 16,
                        journal, JOURNAL_MAX, chip.clock);
        check(task_steps() == RTL_OK && stepper.slot == 1 && d.cam_used == 3u,
              "key steps: the group key in slot 1");
        check(last_write(0x670, 4) == 0x80010008u
              && last_write(0x674, 4) == (ctrl_group | 0x02u << 16 | 0x4bu << 24),
              "key steps: slot 1's valid word, group bit and key id 1, last");
        check(find_write(mark, 0x674, 4, 0x8F8E8D8Cu) != ~0u, "key steps: the group key's words");

        rtl_stepper_key(&stepper, &d, true, 0, bssid, RTL_CIPHER_CCMP, tk, 17,
                        journal, JOURNAL_MAX, chip.clock);
        check(task_steps() == RTL_ERR_TOO_BIG && stepper.slot == -1,
              "key steps: a key too long refused, as whole");
    }

    /* Leaving, in steps: the firmware told, every key out, the filter open. */
    mark = chip.log_count;
    rtl_stepper_leave(&stepper, &d, journal, JOURNAL_MAX, chip.clock);
    check(task_steps() == RTL_OK && !d.joined && d.cam_used == 0, "leave steps: left");
    n_step = chip.log_count - mark;
    check(last_write(0x1D4, 4) == 0x00002001u && reg32(0x608) == rcr,
          "leave steps: media status disconnected, RCR as it was");
    check(find_write(mark, 0x674, 4, 0) != ~0u && last_write(0x670, 4) == 0x80010008u,
          "leave steps: both slots' first words zeroed");

    /* A leave on a joined radio as a whole call writes as the stepped one
     * did, from the same state. */
    {
        struct rtl_dev again = d;

        again.joined = true;
        again.cam_used = 3u;
        again.next_mbox = 1;
        mark = chip.log_count;
        check(rtl_dev_leave(&again) == RTL_OK, "leave steps: and a whole leave");
        n_whole = chip.log_count - mark;
        check(n_whole == n_step && same_writes(mark - n_step, mark, n_step),
              "leave steps: the stepped leave's writes are the whole leave's");
    }
}

/*------------------------------------------------------- the RTL8192FU */

#define FW_8192F_PATH "assets/firmware/rtlwifi/rtl8192fufw.bin"
static const uint8_t MAC_8192F[6] = { 0x00, 0xE0, 0x4C, 0x92, 0xF1, 0x01 };

static uint8_t *fw_f;
static size_t fw_f_bytes;

static bool load_firmware_8192f(void)
{
    FILE *f = fopen(FW_8192F_PATH, "rb");

    if (f == NULL)
        return false;
    fw_f = malloc(64 * 1024);
    fw_f_bytes = fw_f != NULL ? fread(fw_f, 1, 64 * 1024, f) : 0;
    fclose(f);
    return fw_f_bytes == FW_8192F_BYTES;
}

/* A physical efuse log holding `map`: every word that is not 0xFFFF, a
 * section at a time, extended headers from section 15. */
static unsigned efuse_encode(const uint8_t *map, unsigned map_bytes, uint8_t *p)
{
    unsigned n = 0;

    for (unsigned sec = 0; sec * 8 < map_bytes; sec++) {
        uint8_t absent = 0;
        for (unsigned w = 0; w < 4; w++)
            if (map[sec * 8 + w * 2] == 0xFF && map[sec * 8 + w * 2 + 1] == 0xFF)
                absent |= (uint8_t)(1u << w);
        if (absent == 0x0F)
            continue;
        if (sec < 15) {
            p[n++] = (uint8_t)(sec << 4 | absent);
        } else {
            p[n++] = (uint8_t)((sec & 7) << 5 | 0x0F);
            p[n++] = (uint8_t)((sec >> 3) << 4 | absent);
        }
        for (unsigned w = 0; w < 4; w++)
            if (!(absent & (1u << w))) {
                p[n++] = map[sec * 8 + w * 2];
                p[n++] = map[sec * 8 + w * 2 + 1];
            }
    }
    p[n++] = 0xFF;
    return n;
}

/*
 * The 8192F's map, as `struct rtl8192fu_efuse` lays it out: path A's power
 * at 0x10 (CCK 0x20-0x25, HT40 0x30-0x34, A's HT20 difference +2 in the
 * high nibble of 0x1B), path B's at 0x3A (CCK 0x28-0x2D, HT40 0x38-0x3C,
 * HT20 -1 and OFDM +1 in the low nibbles of 0x46 and 0x47), the crystal at
 * 0xB9, RFE type 5 at 0xCA and the MAC at 0x107. The kfree bytes sit in
 * the physical efuse at 0x1EA-0x1EE, A's in the low nibble.
 */
static void chip_8192f(void)
{
    uint8_t map[0x110];

    chip_reset();
    chip.fw_base = 0x4000;
    chip.lc_polled = true;
    memset(map, 0xFF, sizeof(map));
    map[0] = 0x29; map[1] = 0x81;
    for (unsigned i = 0; i < 6; i++) {
        map[0x10 + i] = (uint8_t)(0x20 + i);
        map[0x3A + i] = (uint8_t)(0x28 + i);
    }
    for (unsigned i = 0; i < 5; i++) {
        map[0x16 + i] = (uint8_t)(0x30 + i);
        map[0x40 + i] = (uint8_t)(0x38 + i);
    }
    map[0x1B] = 0x20;
    map[0x46] = 0x0F;
    map[0x47] = 0x01;
    map[0xB9] = 0xE5;
    map[0xCA] = 0x05;
    memcpy(map + 0x107, MAC_8192F, 6);
    efuse_encode(map, sizeof(map), chip.efuse);
    chip.efuse[0x1EC] = 0x21;
    chip.efuse[0x1EE] = 0x43;
    chip.efuse[0x1EA] = 0x65;
}

/* Was any write made to `addr` with `len` bytes from `from` on? */
static bool wrote(unsigned from, uint16_t addr, unsigned len)
{
    for (unsigned i = from; i < chip.log_count; i++)
        if (chip.log[i].addr == addr && chip.log[i].len == len)
            return true;
    return false;
}

/* The RTL8192FU brought up, tuned, joined and stopped over the model. */
static void test_bringup_8192f(void)
{
    static const uint8_t bssid[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x57, 0x02 };
    struct rtl_dev d;
    struct rtl_tables t;
    struct rtl_firmware fw;
    struct rtl_efuse_8192f e;
    unsigned at, mark;

    check(load_firmware_8192f(), "8192F: its firmware read from " FW_8192F_PATH);
    if (fw_f == NULL)
        return;
    rtl_init_tables(RTL_CHIP_8192F, &t);
    rtl_parse_firmware(RTL_CHIP_8192F, fw_f, fw_f_bytes, &fw);

    chip_8192f();
    check(probe_ids(&d, 0x0BDA, 0xF192, 3) == RTL_OK, "8192F probe: identified, efuse read");
    check(memcmp(d.mac, MAC_8192F, 6) == 0, "8192F probe: the MAC from 0x107");
    check(find_write(0, 0x34, 4, 0) != ~0u && find_write(0, 0x34, 4, 0) < find_write(0, 0xCF, 1, 0x69),
          "8192F probe: Wi-Fi's efuse selected before access is opened");
    check(d.has_kfree && d.kfree[0] == 0x21 && d.kfree[1] == 0x43 && d.kfree[2] == 0x65,
          "8192F probe: the kfree bytes from 0x1EC, 0x1EE and 0x1EA");
    e = d.efuse_f;
    check(e.ht20_diff[0] == 2 && e.ofdm_diff[0] == 0 && e.ht20_diff[1] == -1
          && e.ofdm_diff[1] == 1 && e.crystal_cap == 0x25 && e.rfe_type == 5,
          "8192F efuse: both paths' differences, crystal and RFE type");

    check(start_chip(&d, fw_f, fw_f_bytes) == RTL_OK && d.stage == RTL_STAGE_RUNNING,
          "8192F start: the bring-up runs");
    /* xhci.c's journal is 32 pages: 16384 entries. */
    check(stepper.done < 16384 / 2 && most_per_step <= RTL_STEP_TRANSFERS && early_sent == 0,
          "8192F start: in steps, inside half of the driver's journal");
    printf("  8192F steps: %u transfers, %u journal entries, %u steps\n",
           chip.transfers, stepper.done, stepper.steps);
    check(chip.fw_written == fw.code_bytes
          && memcmp(chip.fw_ram, fw_f + 32, fw.code_bytes) == 0,
          "8192F firmware: all 31104 bytes in the chip's RAM, in place");
    check(chip.fw_largest == 254, "8192F firmware: 254-byte blocks");
    at = find_write(0, 0x1A0, 1, 0xFD);
    check(at != ~0u && at < find_write(0, 0x80, 1, 0x05)
          && find_write(at, 0x1A0, 1, 0x00) != ~0u && find_write(0, 0x1CC, 1, 0x0F) != ~0u,
          "8192F: the hardware report asked before the download, cleared after, HMTFR 0x0F");
    check(find_write(0, 0xFE4C, 1, 0x80) != ~0u && (chip.reg[0x06] & 0x01)
          && chip.reg[0x7B] == 0x07 && chip.reg[0xDC] == 0xCC && reg32(0x1050) == 0xFFFFFFFFu,
          "8192F power: USB timeout, WLON reset, both RF paths on, AFE and GPIO pulls");
    check(wrote(0, 0x10C, 4) && chip.llt_writes == 0 && find_write(0, 0x224, 4, 0x10000u) != ~0u,
          "8192F queues: TRXDMA written 32 bits wide, the page table filled by the chip");
    check(last_write(0x104, 1) == 0x22 && last_write(0x116, 2) == 0x3F3F,
          "8192F: 256-byte pages both ways, RX boundary 0x3F3F");

    at = find_write(0, t.mac[0].reg, 1, t.mac[0].val);
    check(log_matches8(at, t.mac, t.mac_count), "8192F MAC table written entry for entry");
    check(find_write(0, 0x4CA, 2, 0x0707) == ~0u && last_write(0x4CA, 2) == 0x1F1F,
          "8192F: MAX_AGGR_NUM is init_burst's 0x1F1F, never the 8188E's");
    at = find_write(at, t.phy[0].reg, 4, t.phy[0].val);
    check(log_matches32(at, t.phy, t.phy_count)
          && log_matches32(at + (unsigned)t.phy_count, t.agc, t.agc_count),
          "8192F PHY and AGC tables, in order");
    {
        unsigned n = 0, first = 0;
        bool same = true;

        while (first < chip.lssi_b_count && chip.lssi_b[first]
               != rtl_lssi_word(t.radio_b[0].reg, t.radio_b[0].val))
            first++;
        for (size_t i = 0; i < t.radio_b_count; i++) {
            if (rtl_rf_delay_us(t.radio_b[i].reg))
                continue;
            same = same && first + n < chip.lssi_b_count && chip.lssi_b[first + n]
                   == rtl_lssi_word(t.radio_b[i].reg, t.radio_b[i].val);
            n++;
        }
        check(same && n > 100, "8192F: path B's radio table through its own LSSI, in order");
    }
    check((reg32(0x28) >> 1 & 0x3F) == 0x25 && (reg32(0x24) >> 25 & 0x3F) == 0x25,
          "8192F crystal: 0x25 in both AFE fields");
    check((reg16(0x78) & 0x8010) == 0x8010, "8192F: the MAC's APLL bits after the radio");
    check(!wrote(0, 0xB0, 4) && !wrote(0, 0x620, 4) && last_write(0x6A2, 2) == 0x0400
          && !wrote(0, 0x558, 1) && !wrote(0, 0xFE58, 1),
          "8192F: no interrupts, filter maps instead of MAR, no early int or HRPWM");
    check((chip.reg[0x4EC] & 0x03) == 0x02 && last_write(0x2BC, 1) == 0,
          "8192F: the TX report's timer only, early mode off");
    check((reg32(0xC04) & 0xFF) == 0x33, "8192F enable_rf: both paths receive and send");
    check((reg32(0x838) & 0x7F7F7F00u) == 0x28282800u && (reg32(0x86C) & 0x7F) == 0x28
          && (reg32(0xE08) & 0x7F00) == 0x2000 && (reg32(0x830) & 0x7F) == 0x39
          && (reg32(0x83C) & 0x7F) == 0x37 && (reg32(0xE10) & 0x7F) == 0x32,
          "8192F power at channel 1: CCK, OFDM and MCS on both paths, as Linux sums them");

    mark = chip.log_count;
    {
        unsigned b_from = chip.lssi_b_count, b_mode = 0;

        check(tune_steps(&d, 6) == RTL_OK && d.channel == 6, "8192F tune: channel 6");
        for (unsigned i = b_from; i < chip.lssi_b_count; i++)
            if (chip.lssi_b[i] >> 20 == 0x18 && (chip.lssi_b[i] & 0xFF) == 6)
                b_mode++;
        check((chip.rf[0x18] & 0xFF) == 6 && (chip.rf[0x18] & 0xC00) == 0xC00
              && (chip.rf_b[0x18] & 0xC00) == 0xC00 && b_mode == 2,
              "8192F tune: both paths on 6, then at 20 MHz, each written twice");
    }
    check((reg32(0x948) & 0x1FF) == 0x1A3 && (reg32(0x800) & 0x700) == 0x400
          && (reg32(0xC10) >> 28 & 3) == 2, "8192F tune: ADC, DFIR and downsampling for 20 MHz");
    check((chip.rf[0x33] & 0x3F) == 0x3 && (chip.rf_b[0x33] & 0x3F) == 0x4
          && (chip.rf[0x33] >> 16 & 7) == 3, "8192F tune: kfree, channel 6's third, each path's nibble");
    check(wrote(mark, 0xA20, 4), "8192F tune: the CCK filter");

    rtl_stepper_join(&stepper, &d, bssid, 3, journal, JOURNAL_MAX, chip.clock);
    mark = chip.log_count;
    check(run_steps() == RTL_OK && d.joined, "8192F join: joined");
    check(find_write(0, 0x1F0, 4, 0x00000FFFu) != ~0u && find_write(0, 0x1D0, 4, 0x00000040u) != ~0u,
          "8192F join: macid 0's rates, every 11b and 11g one, to the firmware");

    mark = chip.log_count;
    rtl_dev_stop(&d);
    check(d.stage == RTL_STAGE_NONE && find_write(mark, 0x07, 1, 0x20) != ~0u
          && (reg32(0x48) & 0x10000u) && !(reg16(0x02) & 0x400),
          "8192F stop: the MCU off, MAC off, suspended with GPIO9 to wake it");

    /* Negative controls: what Linux waits on, withheld. */
    chip_8192f();
    chip.no_feature = true;
    probe_ids(&d, 0x0BDA, 0xF192, 3);
    check(start_chip(&d, fw_f, fw_f_bytes) != RTL_OK && d.stage == RTL_STAGE_FIRMWARE_START,
          "8192F: no hardware report, the bring-up stops at the firmware");
    chip_8192f();
    chip.no_auto_llt = true;
    probe_ids(&d, 0x0BDA, 0xF192, 3);
    check(start_chip(&d, fw_f, fw_f_bytes) != RTL_OK && d.stage == RTL_STAGE_LLT,
          "8192F: a page table that never fills stops it there");
}

/* Each stage, made to fail, stops the bring-up there and says it. */
static void test_failures(void)
{
    struct rtl_dev d;
    unsigned before;
    int r;

    if (fw_real == NULL)
        return;

    check(probe_ids(&d, 0x0BDA, 0x0000, 2) == RTL_ERR_CHIP,
          "a product the table does not know is refused");
    check(probe_ids(&d, 0x0BDA, 0x8176, 2) == RTL_ERR_CHIP, "an unknown id refused");

    chip_reset();
    efuse_log(chip.efuse);
    chip.reg[0xF2] = 0x80;                          /* SYS_CFG_TRP_VAUX_EN */
    check(probe_ids(&d, 0x0BDA, 0x8179, 2) == RTL_ERR_CHIP
          && d.stage == RTL_STAGE_IDENTIFY, "a test chip refused");
    chip_reset();
    efuse_log(chip.efuse);
    chip.reg[0xF1] = 0x80;                          /* cut I */
    check(probe_ids(&d, 0x0BDA, 0x8179, 2) == RTL_ERR_CHIP, "cut I refused");

    chip_reset();
    efuse_log(chip.efuse);
    chip.efuse[1] = 0x28;
    check(probe_ids(&d, 0x0BDA, 0x8179, 2) == RTL_ERR_SIGNATURE
          && d.stage == RTL_STAGE_EFUSE, "an efuse that is not the 8188E's refused");
    check(probe_ids(&d, 0x0BDA, 0x8179, 0) != RTL_OK, "no OUT endpoint refused");

    probe_chip(&d, 2);
    before = chip.log_count;
    memcpy(fw_file, FW_8192F_HEAD, 32);
    check(start_chip(&d, fw_file, FW_8192F_BYTES) == RTL_ERR_SIGNATURE
          && chip.log_count == before, "the 8192F's firmware refused before a write");

    probe_chip(&d, 2);
    chip.no_power = true;
    check(start_chip(&d, fw_real, fw_real_bytes) != RTL_OK && d.stage == RTL_STAGE_POWER,
          "no power: stopped at power");

    probe_chip(&d, 2);
    chip.no_csum = true;
    check(start_chip(&d, fw_real, fw_real_bytes) != RTL_OK
          && d.stage == RTL_STAGE_FIRMWARE_CSUM, "no checksum: stopped there");

    probe_chip(&d, 2);
    chip.no_start = true;
    check(start_chip(&d, fw_real, fw_real_bytes) != RTL_OK
          && d.stage == RTL_STAGE_FIRMWARE_START, "firmware never running: stopped there");

    /* A transfer refused in the middle of the download: the stage says so
     * and the download is still turned off, as Linux's fw_abort does. */
    probe_chip(&d, 2);
    chip.fail_at = chip.transfers + 60;
    r = start_chip(&d, fw_real, fw_real_bytes);
    check(r == RTL_ERR_SHORT && d.stage == RTL_STAGE_FIRMWARE && chip.fw_blocks > 0
          && chip.fw_blocks < 79, "a refused block: stopped in the download");
    check(!(chip.reg[0x80] & 0x01), "and the download turned off after it");
    check(rtl_dev_tune(&d, 1) == RTL_ERR_SHORT, "nothing tunes a radio that never came up");

    /* A refused transfer in the efuse read: probe stops there. */
    chip_reset();
    efuse_log(chip.efuse);
    chip.fail_at = 20;
    check(probe_ids(&d, 0x0BDA, 0x8179, 2) == RTL_ERR_SHORT
          && d.stage == RTL_STAGE_EFUSE, "a refused efuse read: stopped there");

    free(fw_real);
    fw_real = NULL;
}

int main(void)
{
    guard_init();
    test_usb_ids();
    test_firmware();
    test_tx();
    test_rx_8192f();
    test_rx_8188e();
    test_aggregation();
    test_efuse();
    test_pieces();
    test_bringup();
    test_steps();
    test_join_steps();
    test_bringup_8192f();
    test_ccmp();
    test_failures();

    if (fails) {
        printf("FAIL: %d of %d checks (rtl8xxxu)\n", fails, checks + fails);
        return 1;
    }
    printf("PASS: %d checks (rtl8xxxu: USB table, firmware, descriptors, efuse, tables, "
           "queues, keys, CCMP, the 8188E brought up, joined and keyed and the 8192F brought up, tuned, joined and stopped in steps over "
           "a model of its registers)\n", checks);
    return 0;
}
