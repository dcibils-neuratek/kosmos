/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firmware door (`user/drivers/firmware.c`, `docs/wifi.md` W1), on the
 * Mac, over a table shaped as `assets2c.py` writes it and filled from the
 * files the build vendors, `assets/firmware/rtlwifi/` - and each file read
 * by `rtl8xxxu_decode.c` as its driver will read it, so the files in the
 * tree are held to the versions linux-firmware's WHENCE gives them.
 *
 * Usage: test_firmware   (from the top of the repository)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "assets.h"
#include "firmware.h"
#include "rtl8xxxu_decode.h"

static unsigned passed, failed;

static void check(int ok, const char *what)
{
    if (ok) {
        passed++;
    } else {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

static unsigned char *slurp(const char *path, size_t *bytes)
{
    FILE *f = fopen(path, "rb");
    unsigned char *out;
    long n;

    if (f == NULL) {
        return NULL;
    }

    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    out = malloc((size_t)n);

    if (out == NULL || fread(out, 1, (size_t)n, f) != (size_t)n) {
        fclose(f);
        free(out);
        return NULL;
    }

    fclose(f);
    *bytes = (size_t)n;
    return out;
}

/* The image's table, as the test fills it: two near misses around the
 * real ones, so a match must be the whole name. */
static struct kosmos_asset table[8];

/* The image's, which `firmware_find` reads; empty here. */
const struct kosmos_asset assets_table[1] = { { NULL, NULL, 0 } };

int main(void)
{
    size_t e_bytes = 0, f_bytes = 0, n;
    unsigned char *e = slurp("assets/firmware/rtlwifi/rtl8188eufw.bin", &e_bytes);
    unsigned char *f = slurp("assets/firmware/rtlwifi/rtl8192fufw.bin", &f_bytes);
    static const unsigned char other[4] = { 1, 2, 3, 4 };
    const uint8_t *got;
    struct rtl_chip_info info;
    struct rtl_firmware fw;

    check(e != NULL && e_bytes == 15262, "rtl8188eufw.bin is in the tree, 15262 bytes");
    check(f != NULL && f_bytes == 31136, "rtl8192fufw.bin is in the tree, 31136 bytes");

    if (e == NULL || f == NULL) {
        printf("FAIL: %u of %u checks on the firmware door\n", failed, passed + failed);
        return 1;
    }

    table[0] = (struct kosmos_asset){ "test-pattern.png", other, sizeof(other) };
    table[1] = (struct kosmos_asset){ "firmware/rtlwifi/rtl8188eufw.bin.old", other, sizeof(other) };
    table[2] = (struct kosmos_asset){ "firmware/rtlwifi/rtl8188eufw.bin", e, e_bytes };
    table[3] = (struct kosmos_asset){ "firmware/rtlwifi/rtl8192fufw.bin", f, f_bytes };
    table[4] = (struct kosmos_asset){ "rtlwifi/rtl8192fufw.bin", other, sizeof(other) };
    table[5] = (struct kosmos_asset){ NULL, NULL, 0 };

    /* Found by linux-firmware's path, the whole name and nothing else. */
    got = firmware_find_in(table, "rtlwifi/rtl8188eufw.bin", &n);
    check(got == e && n == e_bytes, "the 8188E's file by its path");
    got = firmware_find_in(table, "rtlwifi/rtl8192fufw.bin", &n);
    check(got == f && n == f_bytes, "the 8192F's file, not the unprefixed name");
    got = firmware_find_in(table, "rtlwifi/rtl8188eufw", &n);
    check(got == NULL && n == 0, "a name's beginning is not the name");
    got = firmware_find_in(table, "rtlwifi/rtl8188eufw.bin.ol", &n);
    check(got == NULL && n == 0, "nor a longer name's beginning");
    got = firmware_find_in(table, "rtlwifi/rtl8723bu_nic.bin", &n);
    check(got == NULL && n == 0, "a file not carried is NULL and 0");
    check(firmware_find_in(table, "", &n) == NULL && n == 0, "an empty path is nothing");
    check(firmware_find_in(table, NULL, &n) == NULL && n == 0, "a NULL path is nothing");
    check(firmware_find_in(table, "test-pattern.png", NULL) == NULL,
          "the image's other files are not firmware");

    /* Each driver's own question: its chip's path, then the header. */
    check(rtl_chip_info(RTL_CHIP_8188E, &info), "the 8188E's facts");
    got = firmware_find_in(table, info.firmware, &n);
    check(got == e, "the 8188E's driver finds the file its facts name");
    check(rtl_parse_firmware(RTL_CHIP_8188E, got, n, &fw) == 0,
          "the 8188E's firmware reads as its own");
    check(fw.version == 28 && fw.subversion == 0,
          "and is WHENCE's version 28.0");

    check(rtl_chip_info(RTL_CHIP_8192F, &info), "the 8192F's facts");
    got = firmware_find_in(table, info.firmware, &n);
    check(got == f, "the 8192F's driver finds the file its facts name");
    check(rtl_parse_firmware(RTL_CHIP_8192F, got, n, &fw) == 0,
          "the 8192F's firmware reads as its own");
    check(fw.version == 7 && fw.subversion == 3,
          "and is WHENCE's version 7.3");
    check(fw.pages <= RTL_FW_PAGES_MAX, "and fits the pages the chip numbers");

    /* And the image's own door, over the image's table - empty here. */
    check(firmware_find("rtlwifi/rtl8188eufw.bin", &n) == NULL && n == 0,
          "firmware_find reads the image's table, not the test's");

    /* And the wrong file for a chip is refused, not sent. */
    check(rtl_parse_firmware(RTL_CHIP_8192F, e, e_bytes, &fw) != 0,
          "the 8188E's file refused for an 8192F");

    if (failed != 0) {
        printf("FAIL: %u of %u checks on the firmware door\n", failed, passed + failed);
        return 1;
    }

    printf("PASS: %u checks on the firmware door (rtlwifi's two files found by "
           "their paths and read as versions 28.0 and 7.3)\n", passed);
    return 0;
}
