/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Intel's Wi-Fi 6 radios in bytes, held on the host (`docs/wifi.md` W8a):
 * the device table `iwx_attach` decides with, and the AX201's firmware file
 * read as `iwx_read_firmware` reads it.
 *
 * The file is linux-firmware's own, `assets/firmware/intel/iwlwifi/
 * iwlwifi-QuZ-a0-hr-b0-77.ucode`, and every number expected of it was read
 * out of it by a few lines of Python walking the TLVs independently on
 * 2 December 2026. Its controls are the same file damaged: a wrong magic,
 * a TLV cut short, a TLV nobody knows, and a separator missing.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../user/drivers/net/iwx_decode.h"

#define FIRMWARE "assets/firmware/intel/iwlwifi/iwlwifi-QuZ-a0-hr-b0-77.ucode"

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

static uint8_t *slurp(const char *path, size_t *length)
{
    FILE *f = fopen(path, "rb");
    uint8_t *bytes;
    long size;

    if (f == NULL) {
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    bytes = malloc((size_t)size);
    if (bytes == NULL || fread(bytes, 1, (size_t)size, f) != (size_t)size) {
        fclose(f);
        free(bytes);
        return NULL;
    }
    fclose(f);
    *length = (size_t)size;
    return bytes;
}

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
           (uint32_t)p[3] << 24;
}

/* The byte offset of the `n`th TLV of `type`, or 0. */
static size_t tlv_at(const uint8_t *file, size_t length, uint32_t type,
                     unsigned n)
{
    size_t at = IWX_UCODE_HEADER;

    while (at + 8u <= length) {
        uint32_t t = get32(file + at), l = get32(file + at + 4);

        if (t == type && n-- == 0) {
            return at;
        }
        at += 8u + ((l + 3u) & ~3u);
    }
    return 0;
}

static void test_devices(void)
{
    struct iwx_device d;

    /* The T14's: Tiger Lake's CNVi, `WL_22500_3`, a QuZ with an HrP RF. */
    check(iwx_device_find(0xA0F0, IWX_HW_REV_QUZ, 0x0010A100, &d) &&
          d.family == IWX_FAMILY_22000 && d.integrated &&
          strcmp(d.firmware,
                 "intel/iwlwifi/iwlwifi-QuZ-a0-hr-b0-77.ucode") == 0 &&
          d.ltr_delay == IWX_LTR_DELAY_200 && d.xtal_latency == 500 &&
          strcmp(d.model, "AX201") == 0,
          "a0f0 with a QuZ revision: AX201, QuZ-a0-hr-b0, LTR 200, 500 us");

    /* The same device with a Jf RF is a 9462 on the QuZ's Jf file. */
    check(iwx_device_find(0xA0F0, IWX_HW_REV_QUZ, 0x105u << 12, &d) &&
          strstr(d.firmware, "QuZ-a0-jf-b0") != NULL,
          "a0f0, QuZ, RF type Jf2: the Jf file");
    check(iwx_device_find(0xA0F0, IWX_HW_REV_QU_C0, 0, &d) &&
          strstr(d.firmware, "Qu-c0-hr-b0") != NULL,
          "a0f0, Qu C0: Qu-c0-hr-b0");
    check(iwx_device_find(0xA0F0, IWX_HW_REV_QU_B0, 0, &d) &&
          strstr(d.firmware, "Qu-b0-hr-b0") != NULL,
          "a0f0, Qu B0: Qu-b0-hr-b0");

    /* 02f0 is QuZ only, and anything else `iwx` refuses. */
    check(iwx_device_find(0x02F0, IWX_HW_REV_QU_B0, 0, &d) &&
          d.family == IWX_FAMILY_NONE && d.firmware[0] == '\0',
          "02f0 not a QuZ: known and refused, as iwx does");
    check(iwx_device_find(0x43F0, IWX_HW_REV_QUZ, 0, &d) &&
          d.ltr_delay == IWX_LTR_DELAY_2500 && d.xtal_latency == 12000 &&
          d.low_latency_xtal,
          "43f0: LTR 2500, 12000 us, a low-latency crystal");
    check(iwx_device_find(0x2723, 0, 0, &d) && !d.integrated &&
          strcmp(d.model, "AX200") == 0 && strstr(d.firmware, "cc-a0") != NULL,
          "2723 is the AX200, discrete, on cc-a0");
    check(iwx_device_find(0x2725, 0, 0, &d) && d.family == IWX_FAMILY_AX210,
          "2725 is an AX210: a family of its own, not yet driven");
    check(!iwx_device_find(0x15F3, 0, 0, &d), "an I225 is not a radio");

    /* The register's step moves from 3:2 to 1:0 and back, as iwx_attach. */
    check(iwx_hw_rev(0x00000351u) == 0x0354u, "CSR_HW_REV 0x351 kept as 0x354");
    check(iwx_hw_rev(0x00000354u) == 0x0350u, "CSR_HW_REV 0x354 kept as 0x350");
}

static void test_firmware(const uint8_t *file, size_t length)
{
    struct iwx_firmware *f = calloc(1, sizeof(*f));
    unsigned i;
    uint32_t lmac_bytes = 0, umac_bytes = 0, paging_bytes = 0;

    check(iwx_firmware_read(file, length, f) == IWX_OK, "the AX201's file reads");
    check(strcmp(f->name, "release/core74::3cda2a2c") == 0,
          "its name, as the header says it");
    check(f->major == 77 && f->minor == 1020930604u && f->api == 0,
          "FW_VERSION 77.1020930604.0, over the header's");

    check(f->count == 51, "51 runtime sections, separators included");
    check(f->lmac == 14 && f->umac == 15 && f->paging == 20,
          "14 LMAC, 15 UMAC and 20 paging sections");
    check(f->umac_at == 15 && f->paging_at == 31,
          "UMAC from section 15, paging from 31");
    check(f->sections[14].offset == IWX_SEPARATOR_CPU1_CPU2 &&
          f->sections[30].offset == IWX_SEPARATOR_PAGING,
          "the separators where iwx_init_fw_sec looks for them");
    check(f->sections[0].offset == 0x00433000u && f->sections[0].length == 1656,
          "LMAC's first: 1656 bytes for 0x433000");
    check(f->sections[15].offset == 0x80433000u,
          "UMAC's first, for 0x80433000");
    check(f->sections[50].offset == 0x01090000u &&
          f->sections[50].length == 28672,
          "paging's last: 28672 bytes for 0x1090000");

    for (i = 0; i < f->lmac; i++) {
        lmac_bytes += f->sections[i].length;
    }
    for (i = 0; i < f->umac; i++) {
        umac_bytes += f->sections[f->umac_at + i].length;
    }
    for (i = 0; i < f->paging; i++) {
        paging_bytes += f->sections[f->paging_at + i].length;
    }
    check(lmac_bytes == 375756u, "LMAC is 375,756 bytes");
    check(umac_bytes == 393020u, "UMAC is 393,020 bytes");
    check(paging_bytes == 1656u + 18u * 32768u + 28672u,
          "paging is 620,152 bytes: its 1656, eighteen 32K pages and 28672");
    check(f->paging_bytes == 618496u, "IWX_UCODE_TLV_PAGING says 618,496");

    check(f->cpus == 2, "two CPUs");
    check(f->scan_channels == 67, "67 scan channels");
    check(f->phy_sku == 3342360u, "PHY_SKU 3342360");
    check(f->iml == NULL, "no IML: a 22000 takes none");
    check(iwx_firmware_capa(f, IWX_CAPA_UMAC_SCAN), "it scans in the UMAC");
    check(iwx_firmware_capa(f, IWX_CAPA_LAR_SUPPORT),
          "it keeps the regulatory domain itself (LAR)");
    check(!iwx_firmware_capa(f, IWX_CAPA_DQA_SUPPORT),
          "DQA not advertised (capability word 0 is 0x9def037f)");
    check(iwx_firmware_capa(f, IWX_CAPA_TLC_OFFLOAD),
          "it chooses its own rates (TLC offload)");
    check(f->cmd_count == 192, "it lists 192 commands' versions");
    check(f->umac_error_table != 0 && (f->umac_error_table & 0xC0000000u) == 0,
          "UMAC's error table, the cache bits taken off");

    free(f);
}

static void test_controls(const uint8_t *file, size_t length)
{
    struct iwx_firmware *f = calloc(1, sizeof(*f));
    uint8_t *copy = malloc(length);
    size_t at;

    memcpy(copy, file, length);
    copy[4] ^= 0x01;
    check(iwx_firmware_read(copy, length, f) == IWX_ERR_MAGIC,
          "control: a wrong magic is not a firmware file");

    memcpy(copy, file, length);
    check(iwx_firmware_read(copy, 60, f) == IWX_ERR_SHORT,
          "control: shorter than the header");

    /* A TLV that claims more bytes than the file has left. */
    memcpy(copy, file, length);
    at = tlv_at(copy, length, 36u, 0);      /* FW_VERSION */
    put32(copy + at + 4, (uint32_t)length);
    check(iwx_firmware_read(copy, length, f) == IWX_ERR_SHORT,
          "control: a TLV longer than the file");

    /* FW_VERSION made a type nobody knows. */
    memcpy(copy, file, length);
    put32(copy + at, 0x0BADu);
    check(iwx_firmware_read(copy, length, f) == IWX_ERR_UNKNOWN,
          "control: an unknown TLV refused, as iwx refuses it");

    /* The CPU1/CPU2 separator moved: LMAC and UMAC run together. */
    memcpy(copy, file, length);
    at = tlv_at(copy, length, 19u, 14);     /* the 15th section */
    put32(copy + at + 8, 0x00500000u);
    check(iwx_firmware_read(copy, length, f) == IWX_ERR_SEPARATORS,
          "control: no CPU1/CPU2 separator");

    free(copy);
    free(f);
}


static uint64_t get64(const uint8_t *p)
{
    return (uint64_t)get32(p) | (uint64_t)get32(p + 4) << 32;
}

/*
 * The context info, every field at the offset counted by hand from
 * `struct iwx_context_info`, and the values `iwx_ctxt_info_init` puts
 * there: control 0x990 (long TFDs, a 512-entry RX queue as 2^9, 4K
 * buffers), the command queue's 256 TFDs as 2^8 - 3 = 5.
 */
static void test_context_info(void)
{
    struct iwx_context_addrs *a = calloc(1, sizeof(*a));
    uint8_t out[IWX_CONTEXT_INFO_BYTES];
    char text[32];
    unsigned i;

    a->mac_id = 0x0354;
    a->rx_free = 0x1111000ull;
    a->rx_used = 0x2222000ull;
    a->rx_status = 0x3333000ull;
    a->cmd_queue = 0x123456789000ull;
    a->lmac_count = 14;
    a->umac_count = 15;
    a->paging_count = 20;
    for (i = 0; i < 64; i++) {
        a->lmac[i] = 0x10000000ull + i * 0x8000u;
        a->umac[i] = 0x20000000ull + i * 0x8000u;
        a->paging[i] = 0x30000000ull + i * 0x8000u;
    }

    check(iwx_context_info(a, out) == IWX_OK, "the context info builds");
    check(get32(out) == 0x0354u && get32(out + 4) == 448u,
          "version: mac_id 0x354, version 0, 448 words");
    check(get32(out + 8) == 0x990u, "control 0x990");
    check(get64(out + 24) == 0x1111000ull && get64(out + 32) == 0x2222000ull &&
          get64(out + 40) == 0x3333000ull,
          "the RX queue's free, used and status at 24, 32, 40");
    check(get64(out + 48) == 0x123456789000ull && out[56] == 5,
          "the command queue at 48, its size 5 at 56");
    check(get64(out + 192) == 0x20000000ull &&
          get64(out + 192 + 14 * 8) == 0x20000000ull + 14 * 0x8000u &&
          get64(out + 192 + 15 * 8) == 0,
          "UMAC's 15 from 192, and nothing after them");
    check(get64(out + 704) == 0x10000000ull &&
          get64(out + 704 + 13 * 8) == 0x10000000ull + 13 * 0x8000u &&
          get64(out + 704 + 14 * 8) == 0,
          "LMAC's 14 from 704");
    check(get64(out + 1216) == 0x30000000ull &&
          get64(out + 1216 + 19 * 8) == 0x30000000ull + 19 * 0x8000u &&
          get64(out + 1216 + 20 * 8) == 0,
          "paging's 20 from 1216");
    for (i = 64; i < 192 && out[i] == 0; i++) {
    }
    check(i == 192, "the reserved, dump, debug and PNVM fields left zero");

    a->paging_count = 65;
    check(iwx_context_info(a, out) == IWX_ERR_TOO_MANY,
          "control: 65 paging sections refused");

    iwx_version_text(77, 1020930604u, 0, text, sizeof(text));
    check(strcmp(text, "77.3cda2a2c.0") == 0, "77.3cda2a2c.0, as iwx prints it");
    iwx_version_text(34, 12, 1, text, sizeof(text));
    check(strcmp(text, "34.12.1") == 0, "before 35, the minor in decimal");
    free(a);
}

/*
 * A receive buffer as the chip writes one at alive: the notification, a
 * second packet 64 bytes on, and the end. The alive's bytes are laid out
 * here from `struct iwx_alive_resp_v6` field by field, so a field read
 * from the wrong place reads the wrong number.
 */
static void test_alive(const uint8_t *file, size_t length)
{
    static uint8_t buffer[4096];
    static struct iwx_firmware fw;
    struct iwx_rx_packet_view v;
    struct iwx_alive a;
    uint8_t *p;
    size_t at = 0;

    memset(buffer, 0, sizeof(buffer));
    put32(buffer, 4u + 144u);                   /* the header and v6 */
    buffer[4] = IWX_ALIVE_CMD;                  /* code; group 0 */
    p = buffer + 8;
    p[0] = 0xFE; p[1] = 0xCA;                   /* status 0xCAFE */
    put32(p + 4, 77);                           /* lmac[0].ucode_major */
    put32(p + 8, 0x3cda2a2cu);                  /* ...ucode_minor */
    put32(p + 4 + 16, 0x004a0000u);             /* lmac[0] error table */
    put32(p + 4 + 20, 0x004a1000u);             /* lmac[0] event log */
    put32(p + 4 + 48 + 16, 0x004b0000u);        /* lmac[1] error table */
    put32(p + 100, 77);                         /* umac major */
    put32(p + 104, 0x12345678u);
    put32(p + 108, 0x00c0ffeeu);                /* umac error log */
    put32(p + 116, 1); put32(p + 120, 2); put32(p + 124, 3);
    put32(buffer + 192, 4u + 8u);               /* the next, at 64 * 3 */
    buffer[196] = 0x0f; buffer[197] = 0x04;

    check(iwx_rx_packet(buffer, sizeof(buffer), &at, &v) &&
          v.code == IWX_ALIVE_CMD && v.group == 0 && v.payload_length == 144u &&
          v.payload == buffer + 8, "the alive packet: code 1, 144 bytes");
    check(at == 192u, "the next packet 64-byte aligned, at 192");
    check(iwx_alive_read(v.payload, v.payload_length, &a) == IWX_OK &&
          a.version == 6 && a.status == IWX_ALIVE_STATUS_OK,
          "alive v6, status 0xCAFE");
    check(a.lmac_major == 77 && a.lmac_minor == 0x3cda2a2cu &&
          a.umac_major == 77 && a.umac_minor == 0x12345678u,
          "the LMAC's and UMAC's versions");
    check(a.lmac_error[0] == 0x004a0000u && a.lmac_error[1] == 0x004b0000u &&
          a.log_event == 0x004a1000u && a.umac_error == 0x00c0ffeeu,
          "the three error logs and the event log, each from its place");
    check(a.sku[0] == 1 && a.sku[2] == 3, "the SKU's three words");
    check(iwx_rx_packet(buffer, sizeof(buffer), &at, &v) && v.code == 0x0f &&
          v.group == 4 && v.payload_length == 8u && at == 256u,
          "the second packet, group 4");
    check(!iwx_rx_packet(buffer, sizeof(buffer), &at, &v),
          "an empty header ends the buffer");
    put32(buffer + 256, IWX_RX_FRAME_INVALID);
    buffer[260] = 1;
    check(!iwx_rx_packet(buffer, sizeof(buffer), &at, &v),
          "0x55550000 ends it too");

    at = 4000;
    put32(buffer + 4000, 200);
    buffer[4004] = 1;
    check(!iwx_rx_packet(buffer, sizeof(buffer), &at, &v),
          "control: a length past the buffer refused");
    check(iwx_alive_read(v.payload, 120, &a) == IWX_ERR_MALFORMED,
          "control: an alive of 120 bytes is no version");
    check(iwx_alive_read(buffer + 8, 116, &a) == IWX_OK && a.version == 4 &&
          a.sku[0] == 0, "116 bytes is v4, with no SKU");

    if (file != NULL && iwx_firmware_read(file, length, &fw) == IWX_OK) {
        unsigned notif = iwx_firmware_notif_version(&fw, 0, IWX_ALIVE_CMD);

        printf("  the AX201's file gives ALIVE notification version %u\n",
               notif);
        check(notif == 0 || (notif >= 4 && notif <= 7),
              "the file's ALIVE version is one this reads, or unsaid");
    }
}

int main(void)
{
    size_t length = 0;
    uint8_t *file = slurp(FIRMWARE, &length);

    test_devices();
    test_context_info();
    if (file == NULL) {
        printf("  cannot read %s\n", FIRMWARE);
        fails++;
    } else {
        check(length == 1406720u, "the file is 1,406,720 bytes");
        test_firmware(file, length);
        test_controls(file, length);
    }
    test_alive(file, length);
    if (file != NULL) {
        free(file);
    }

    if (fails) {
        printf("FAIL: %d of %d checks on Intel's Wi-Fi radios\n", fails,
               checks + fails);
        return 1;
    }
    printf("PASS: %d checks on Intel's Wi-Fi radios (the device table, the "
           "AX201's firmware file read and split, its damaged copies "
           "refused, the context info laid out, and the alive packet read)\n", checks);
    return 0;
}
