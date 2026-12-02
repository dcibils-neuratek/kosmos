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

static int checks;
static int fails;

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

int main(void)
{
    guard_init();
    test_usb_ids();
    test_firmware();
    test_tx();
    test_rx_8192f();
    test_rx_8188e();
    test_aggregation();

    if (fails) {
        printf("FAIL: %d of %d checks (rtl8xxxu)\n", fails, checks + fails);
        return 1;
    }
    printf("PASS: %d checks (rtl8xxxu: USB table, firmware, TX and RX descriptors)\n", checks);
    return 0;
}
